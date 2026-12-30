import AppKit
import Darwin
import SwiftUI
import TallyMeetingCore
import TallySharedCore
import TallySharedUI

@MainActor
final class TallyMeetingAppDelegate: NSObject, NSApplicationDelegate {
    let appState = MeetingAppState()
    private var mainWindow: NSWindow?
    private var compactFrame: NSRect?
    private var readingSize = NSSize(width: 1000, height: 680)

    private func setWorkspaceExpanded(_ expanded: Bool) {
        guard let window = mainWindow, expanded != (compactFrame != nil),
              !window.styleMask.contains(.fullScreen) else { return }
        let screen = window.screen ?? NSScreen.main
        let bounds = screen?.visibleFrame ?? window.frame
        var target = window.frame
        if expanded {
            compactFrame = window.frame
            let size = NSSize(width: min(bounds.width, max(target.width, readingSize.width)),
                              height: min(bounds.height, max(target.height, readingSize.height)))
            target = NSRect(x: target.midX - size.width / 2, y: target.midY - size.height / 2,
                            width: size.width, height: size.height)
            window.minSize = NSSize(width: min(bounds.width, 820), height: min(bounds.height, 560))
        } else if let previous = compactFrame {
            readingSize = window.frame.size
            target = previous
            compactFrame = nil
            window.minSize = NSSize(width: 390, height: 480)
        }
        target.origin.x = max(bounds.minX, min(bounds.maxX - target.width, target.minX))
        target.origin.y = max(bounds.minY, min(bounds.maxY - target.height, target.minY))
        window.setFrame(target, display: true)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if activateExistingLiveInstanceIfPresent() {
            appState.shutdown()
            Darwin.exit(0)
        }
        NSApp.setActivationPolicy(.regular)
        appState.onExpandWorkspace = { [weak self] in self?.setWorkspaceExpanded($0) }
        appState.onMinimizeToCapsule = { [weak self] in
            self?.appState.showCapsule()
            self?.mainWindow?.orderOut(nil)
        }
        appState.onShowMainWindow = { [weak self] section, settingsSection in
            self?.showMainWindow(section: section, settingsSection: settingsSection)
        }
        appState.onAppearanceChanged = { [weak self] in
            self?.refreshAppearance()
        }
        showMainWindow(section: .meetingAndQA, settingsSection: nil)
    }

    /// Defense-in-depth single-instance guard: if another live Tally Meeting instance
    /// (same bundle ID, launched earlier or lower PID tie-breaker) is already running,
    /// focus it instead of spawning duplicate Dock icons.
    private func activateExistingLiveInstanceIfPresent() -> Bool {
        guard let bundleID = Bundle.main.bundleIdentifier, !bundleID.isEmpty else { return false }
        let current = NSRunningApplication.current
        let myPID = current.processIdentifier
        let myLaunch = current.launchDate ?? .distantFuture
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).filter { other in
            guard other.processIdentifier != myPID, !other.isTerminated else { return false }
            guard kill(other.processIdentifier, 0) == 0 else { return false }
            let otherLaunch = other.launchDate ?? .distantPast
            if otherLaunch != myLaunch {
                return otherLaunch < myLaunch
            }
            return other.processIdentifier < myPID
        }
        guard let existing = others.first else { return false }
        existing.activate(options: [.activateAllWindows])
        return true
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            showMainWindow(section: appState.selectedMainSection, settingsSection: nil)
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        appState.shutdown()
    }

    func refreshAppearance() {
        let appearance = ThemeManager.shared.preferredNSAppearance
        NSApp.appearance = appearance
        mainWindow?.appearance = appearance
    }

    func showMainWindow(section: MeetingMainSection, settingsSection: MeetingSettingsSection?) {
        appState.selectedMainSection = section
        if let settingsSection {
            appState.selectedSettingsSection = settingsSection
        }
        if let existing = mainWindow {
            existing.appearance = ThemeManager.shared.preferredNSAppearance
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }
        let win = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 420, height: 560),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = MeetingEdition.appName
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.appearance = ThemeManager.shared.preferredNSAppearance
        win.minSize = NSSize(width: 390, height: 480)
        win.isReleasedWhenClosed = false
        let hosting = NSHostingController(rootView: MeetingMainRootView(appState: appState))
        hosting.sizingOptions = []
        win.contentViewController = hosting
        win.setContentSize(NSSize(width: 420, height: 560))
        win.center()
        mainWindow = win
        setWorkspaceExpanded(appState.requiresLogin)
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }
}

@main
struct TallyMeetingApp: App {
    @NSApplicationDelegateAdaptor(TallyMeetingAppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            VStack(alignment: .leading, spacing: 6) {
                Button("打开 \(MeetingEdition.appName) 主页") {
                    delegate.showMainWindow(section: .meetingAndQA, settingsSection: nil)
                }
                Divider()
                Button(delegate.appState.meetingActionTitle) {
                    delegate.appState.toggleDualLineListen(modeID: "meeting")
                }
                Button(delegate.appState.isLiveQAActive ? "展开实时解答" : "开始实时解答") {
                    delegate.appState.toggleDualLineListen(modeID: "interview")
                }
                Divider()
                if !delegate.appState.requiresLogin {
                    Button(L10n.tr("record.permission", default: "授权当前录音所需权限")) {
                        delegate.showMainWindow(section: .meetingAndQA, settingsSection: nil)
                        delegate.appState.openPermissionGuide()
                    }
                }
                Button("设置…") {
                    delegate.showMainWindow(section: .settings, settingsSection: .root)
                }
                Button("退出 \(MeetingEdition.appName)") {
                    NSApp.terminate(nil)
                }
            }
            .padding(6)
        } label: {
            Image(systemName: delegate.appState.isListenActive ? "waveform.circle.fill" : "waveform.and.mic")
                .accessibilityLabel(MeetingEdition.appName)
        }
    }
}
