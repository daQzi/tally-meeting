import AppKit
import SwiftUI
import TallyMeetingCore
import TallySharedUI

/// 独立可缩放 Pop-out 会议笔记窗口（minWidth: 420pt），方便停靠在 Zoom / 腾讯会议 / 飞书旁专注记速记或查阅纪要。
@MainActor
final class MeetingNotePopoutManager {
    static let shared = MeetingNotePopoutManager()
    private var windows: [String: NSWindow] = [:]

    func openPopout(for sessionID: String, coordinator: ListenSessionCoordinator) {
        if let existing = windows[sessionID] {
            existing.appearance = ThemeManager.shared.preferredNSAppearance
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let title = coordinator.selectedRecord?.id == sessionID
            ? (coordinator.selectedRecord?.windowTitle ?? "Tally 会议笔记")
            : (coordinator.pastSessions.first(where: { $0.id == sessionID })?.windowTitle ?? "Tally 会议笔记")

        let win = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 520, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = title
        win.minSize = NSSize(width: 420, height: 480)
        win.appearance = ThemeManager.shared.preferredNSAppearance
        win.isReleasedWhenClosed = false

        let root = MeetingNotePopoutRootView(coordinator: coordinator, sessionID: sessionID)
        let hosting = NSHostingController(rootView: root)
        hosting.sizingOptions = []
        win.contentViewController = hosting
        win.center()

        NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: win,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.windows.removeValue(forKey: sessionID)
            }
        }

        windows[sessionID] = win
        win.makeKeyAndOrderFront(nil)
    }
}

private struct MeetingNotePopoutRootView: View {
    @Environment(\.colorScheme) private var systemColorScheme
    @Bindable var coordinator: ListenSessionCoordinator
    let sessionID: String

    private var palette: PrismPalette {
        ThemeManager.shared.resolvedPalette(for: systemColorScheme)
    }

    private var paper: BrushedReelTokens.Palette {
        ThemeManager.shared.effectiveIsDark(systemScheme: systemColorScheme)
            ? BrushedReelTokens.dark
            : BrushedReelTokens.light
    }

    var body: some View {
        SingleMeetingWorkspaceDetailView(
            coordinator: coordinator,
            palette: palette,
            paper: paper,
            isPopoutWindow: true
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(paper.plateTop)
        .preferredColorScheme(ThemeManager.shared.preferredSwiftUIColorScheme)
        .onAppear {
            if coordinator.selectedPastSessionID != sessionID,
               let match = coordinator.pastSessions.first(where: { $0.id == sessionID }) {
                coordinator.selectPastSession(match)
            }
        }
    }
}
