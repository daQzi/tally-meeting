import AppKit
import SwiftUI
@preconcurrency import Speech
@preconcurrency import UserNotifications
import TallySharedCore
import TallyMeetingCore
import TallySharedUI

extension MeetingAudioSource {
    var title: String {
        switch self {
        case .microphone: L10n.tr("audio.mic", default: "Microphone")
        case .system: L10n.tr("audio.system", default: "System audio")
        case .both: L10n.tr("workspace.both", default: "Mic + system audio")
        }
    }

    var testHint: String {
        switch self {
        case .both: "setup.guide"
        case .system: "setup.play"
        case .microphone: "setup.speak"
        }
    }

    var symbol: String {
        switch self {
        case .microphone: "mic"
        case .system: "speaker.wave.2"
        case .both: "waveform.and.mic"
        }
    }
}

struct MeetingAudioSourcePicker: View {
    @Bindable var appState: MeetingAppState

    var body: some View {
        MeetingSegments(title: L10n.tr("audio.source", default: "Audio source"),
                        values: [MeetingAudioSource.microphone, .system, .both], selection: Binding(
            get: { appState.persisted.listenConfig.audioSource },
            set: { appState.selectAudioSource($0) }
        ), label: { $0.title }, symbol: { $0.symbol })
    }
}

struct MeetingAudioTestView: View {
    @Bindable var appState: MeetingAppState
    let palette: PrismPalette
    @State private var monitor = AudioLevelTestMonitor()
    private var config: ListenSettingsConfig { appState.persisted.listenConfig }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button(monitor.isTesting ? L10n.tr("common.cancel", default: "Cancel")
                                        : L10n.tr("audio.test", default: "Test audio")) {
                    if monitor.isTesting { monitor.stop() }
                    else {
                        appState.verifiedAudioSource = nil
                        monitor.start(config: config, permissions: appState.permissionManager)
                    }
                }
                .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                .disabled(appState.standaloneListenCoordinator?.canStartRecording == false)
                if monitor.isTesting {
                    VStack(alignment: .leading, spacing: 4) {
                        if config.requiresMicrophone {
                            ProgressView(value: monitor.inputLevel) { Text(L10n.tr("audio.mic", default: "Microphone")) }
                        }
                        if config.requiresSystemAudio {
                            ProgressView(value: monitor.systemAudioLevel) { Text(L10n.tr("audio.system", default: "System audio")) }
                        }
                    }
                    .font(.caption)
                    .tint(palette.homeSwitchAccent)
                }
            }
            if let message = monitor.statusMessage {
                Text(message).font(.caption).fixedSize(horizontal: false, vertical: true)
            }
        }
        .onChange(of: monitor.signalVerified) { _, verified in
            if verified { appState.verifiedAudioSource = config.audioSource }
        }
        .onDisappear { monitor.stop() }
        .onChange(of: config.audioSource) { _, _ in monitor.stop() }
        .onChange(of: config.preferredMicDeviceUID) { _, _ in appState.verifiedAudioSource = nil; monitor.stop() }
        .onChange(of: appState.isListenActive) { _, _ in monitor.stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in monitor.stop() }
    }
}

/// The sheet never starts a recording or requests a system permission on appearance.
struct MeetingPermissionGuideSheet: View {
    static let resumeKey = "meeting.setup.resume"
    @Bindable var appState: MeetingAppState
    let palette: PrismPalette
    @Environment(\.dismiss) private var dismiss
    @AppStorage("meeting.setup.notify") private var notify = false
    @AppStorage("meeting.setup.calendar") private var calendar = false
    @State private var phase = 0
    @State private var requesting = false
    @State private var checked = false
    @State private var granted = Set<Item>()
    @State private var denied = Set<Item>()
    @State private var restartOffered = false
    @State private var restartError: String?
    @State private var appleAvailable: Bool?

    private enum Item: Hashable {
        case system, microphone, speech, notification, calendar

        var title: String {
            switch self {
            case .system: L10n.tr("record.systemAudio", default: "Screen & system audio")
            case .microphone: L10n.tr("setup.mic", default: "Microphone · your voice")
            case .speech: L10n.tr("speech.apple", default: "Apple Speech")
            case .notification: L10n.tr("detection.notifications", default: "Notifications")
            case .calendar: L10n.tr("detection.calendar", default: "Calendar reminders")
            }
        }
    }

    private var manager: MeetingPermissionManager { appState.permissionManager }
    private var config: ListenSettingsConfig { appState.persisted.listenConfig }
    private var required: [Item] {
        var result: [Item] = []
        if config.requiresSystemAudio { result.append(.system) }
        if config.requiresMicrophone { result.append(.microphone) }
        if config.requiresAppleSpeech && !appState.prefersManagedSpeech { result.append(.speech) }
        return result
    }
    private var items: [Item] { required + (notify ? [.notification] : []) + (calendar ? [.calendar] : []) }
    private var pending: [Item] { items.filter { !granted.contains($0) } }
    private var selection: Item? { pending.first { !denied.contains($0) } ?? pending.first }
    private var busy: Bool { appState.standaloneListenCoordinator?.canStartRecording == false }
    private var engineConfigured: Bool {
        if appState.prefersManagedSpeech { return appState.usesManagedSTT }
        switch config.sttEngine {
        case .localONNX:
            return appState.localONNXManager.isRuntimeInstalled &&
                appState.localONNXManager.installedModelIDs.contains(config.localONNXModelId)
        case .appleNative: return appleAvailable == true
        case .openAICompatibleSTT:
            return URL(string: config.sttBaseURL)?.host != nil && !config.sttModel.isEmpty && !config.sttAPIKey.isEmpty
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            guideHeader
            steps
            Divider()
            guideContent
            Divider()
            footer
        }
        .frame(width: 514)
        .background(palette.homeSurface).foregroundStyle(palette.homeInk)
        .preferredColorScheme(ThemeManager.shared.preferredSwiftUIColorScheme)
        .disabled(requesting).interactiveDismissDisabled()
        .task {
            await refresh()
            checked = true
            if UserDefaults.standard.bool(forKey: Self.resumeKey) && !busy {
                phase = 1
                if pending.isEmpty { advance() }
                restartOffered = manager.hasPromptedScreenRecording
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refresh() }
        }
        .onChange(of: items) { _, _ in Task { await refresh() } }
        .onChange(of: appState.isListenActive) { _, active in if active { dismiss() } }
    }

    private var guideHeader: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(MeetingEdition.appName + " · " + L10n.tr("setup.title", default: "Permissions & checks"), systemImage: "waveform")
                .font(.caption).foregroundStyle(.white.opacity(0.8))
            Text(L10n.tr("setup.meeting", default: "Check meeting audio"))
                .font(.title2.weight(.semibold)).foregroundStyle(.white)
        }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        .background(BrushedReelTokens.dark.stageBg)
    }

    private var steps: some View {
        HStack {
            ForEach(Array(["list", "access", "test"].enumerated()), id: \.offset) { index, key in
                if index != 0 { Spacer() }
                let icon = index < phase ? "checkmark.circle.fill" : "\(index + 1).circle\(phase == index ? ".fill" : "")"
                Label(L10n.tr("setup." + key, default: key), systemImage: icon)
                    .foregroundStyle(index == phase ? palette.homeSwitchAccent : palette.homeMuted)
            }
        }
        .font(.callout.weight(.medium)).padding(15)
    }

    private var guideContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if config.ambientNoAudioMode {
                    Text(L10n.tr("record.notesPermission", default: "No recording permissions needed"))
                } else if phase == 2 {
                    testPanel
                } else {
                    if phase == 0 {
                        Text(L10n.tr("audio.source", default: "Audio source")).font(.headline)
                        MeetingAudioSourcePicker(appState: appState).disabled(busy)
                    }
                    ProgressView(value: Double(items.count - pending.count), total: Double(max(1, items.count))) {
                        Text("\(items.count - pending.count) / \(items.count)").monospacedDigit()
                    }.tint(palette.homeSwitchAccent)
                    ForEach(phase == 0 ? required : items, id: \.self) { item in row(item) }
                    if phase == 0 {
                        Divider()
                        Text(L10n.tr("setup.extra", default: "Optional")).font(.caption).foregroundStyle(palette.homeMuted)
                        Toggle(Item.notification.title, isOn: $notify)
                        Toggle(Item.calendar.title, isOn: $calendar)
                    } else if let selection, denied.contains(selection) {
                        Text(L10n.tr("setup.repair", default: "Check System Settings and return.")).font(.callout)
                    }
                    if restartOffered && config.requiresSystemAudio && !granted.contains(.system) {
                        Text(L10n.tr("audio.restartHint", default: "Save before reopening.")).font(.caption)
                        Button(L10n.tr("audio.restart", default: "Reopen app")) {
                            do { try appState.relaunchApplication() }
                            catch { restartError = error.localizedDescription }
                        }.disabled(busy)
                    }
                    if let restartError { Text(restartError).foregroundStyle(.orange) }
                }
            }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: 350)
    }

    private var advanceLabelKey: String {
        if phase == 2 {
            return engineConfigured && appState.verifiedAudioSource == config.audioSource ? "setup.done" : "setup.later"
        }
        if config.ambientNoAudioMode { return "setup.done" }
        return phase == 0 && !pending.isEmpty ? "setup.start" : "setup.next"
    }

    private var footer: some View {
        HStack {
            if phase > 0 {
                Button(L10n.tr("setup.back", default: "Back to list")) { phase = 0 }
            }
            Spacer()
            if phase != 2 && !config.ambientNoAudioMode {
                Button(L10n.tr("setup.later", default: "Continue later")) { close() }
            }
            Button(action: advance) {
                Text(L10n.tr(advanceLabelKey, default: "Next"))
            }
            .disabled(!checked || busy && phase != 2 && !config.ambientNoAudioMode)
            .buttonStyle(DingPinButtonStyle(.primary, size: .regular, palette: palette))
        }
        .buttonStyle(.plain).padding(16)
    }

    private var testPanel: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text(config.audioSource.title).font(.headline)
            Text(L10n.tr(config.audioSource.testHint, default: "Check audio for five seconds."))
            MeetingAudioTestView(appState: appState, palette: palette)
            Divider()
            Label(appState.prefersManagedSpeech ? "Tally Cloud" : config.sttEngine.settingsTitle, systemImage: "captions.bubble")
            if config.sttEngine == .appleNative && !appState.prefersManagedSpeech && appleAvailable == nil {
                ProgressView().controlSize(.small)
            } else if !engineConfigured {
                Button(L10n.tr("setup.engine", default: "Check transcription settings")) {
                    close()
                    appState.openSettings(initialSection: .voiceAndMeeting)
                }.buttonStyle(.link)
            }
        }
        .task {
            guard !appState.prefersManagedSpeech else { return }
            if config.sttEngine == .localONNX { appState.localONNXManager.refreshInventory() }
            if config.sttEngine == .appleNative {
                let id = config.speechLocaleIdentifier
                let status = await SpeechTranscriptionService.inspectModernAnalyzerStatus(localeIdentifier: id)
                let locale = SpeechTranscriptionService.resolveAppleSpeechLocale(for: id)
                let fallback = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer()
                appleAvailable = status.isInstalled || fallback?.isAvailable == true && fallback?.supportsOnDeviceRecognition == true
            }
        }
    }

    private func row(_ item: Item) -> some View {
        let ok = granted.contains(item)
        return HStack {
            Image(systemName: ok ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(ok ? Color.green : palette.homeMuted)
            VStack(alignment: .leading) {
                Text(item.title)
                if item == .system {
                    Text(L10n.tr("setup.system", default: "Sound from your computer")).font(.caption).foregroundStyle(palette.homeMuted)
                }
            }
            Spacer()
            if phase == 1 && !ok {
                Button(L10n.tr(denied.contains(item) ? "setup.open" : "setup.allow", default: "Review access")) {
                    request(item)
                }.buttonStyle(DingPinButtonStyle(item == selection ? .primary : .secondary, size: .compact, palette: palette))
            } else {
                Text(L10n.tr(ok ? "setup.ok" : "setup.missing", default: "Setup"))
                    .font(.caption).foregroundStyle(palette.homeMuted)
            }
        }.padding(.vertical, 3)
    }

    private func close() {
        UserDefaults.standard.removeObject(forKey: Self.resumeKey)
        if phase == 2 {
            notify = false
            calendar = false
        }
        dismiss()
    }

    private func advance() {
        if phase == 2 || config.ambientNoAudioMode { close(); return }
        if let selection {
            phase = 1
            request(selection)
        } else {
            if notify { appState.persisted.detectionNotifications = true }
            if calendar { appState.persisted.calendarSyncEnabled = true }
            if notify || calendar {
                appState.refreshCalendarConfig()
                appState.schedulePersist()
            }
            phase = 2
        }
    }

    private func request(_ item: Item) {
        guard !requesting, !busy, !appState.requiresLogin, NSApp.isActive else { return }
        requesting = true
        UserDefaults.standard.set(true, forKey: Self.resumeKey)
        Task { @MainActor in
            defer { requesting = false }
            switch item {
            case .microphone: await manager.guideMicrophoneAccess()
            case .system:
                manager.requestScreenRecordingAccess()
                restartOffered = true
            case .speech: await manager.guideSpeechAccess()
            case .notification:
                if denied.contains(.notification) {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension"),
                       !NSWorkspace.shared.open(url) { restartError = L10n.tr("detection.permission", default: "Notifications unavailable") }
                } else { _ = await appState.meetingDetector.requestNotifications() }
            case .calendar:
                if manager.isCalendarDenied() { manager.openCalendarPreferences() }
                else { _ = await manager.requestCalendarAccess() }
            }
            await refresh()
        }
    }

    private func refresh() async {
        var yes = Set<Item>(), no = Set<Item>()
        if Bundle.main.bundleIdentifier != nil && notify {
            let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
            if [.authorized, .provisional].contains(status) { yes.insert(.notification) }
            if status == .denied { no.insert(.notification) }
        }
        guard !Task.isCancelled, !appState.requiresLogin else { return }
        if manager.hasScreenRecordingAccess() { yes.insert(.system) }
        else if manager.hasPromptedScreenRecording { no.insert(.system) }
        if manager.hasMicrophoneAccess() { yes.insert(.microphone) }
        else if manager.isMicrophoneDenied() { no.insert(.microphone) }
        if manager.hasSpeechRecognitionAccess() { yes.insert(.speech) }
        else if manager.isSpeechRecognitionDenied() { no.insert(.speech) }
        if manager.hasCalendarAccess() { yes.insert(.calendar) }
        else if manager.isCalendarDenied() { no.insert(.calendar) }
        granted = yes
        denied = no
        if phase == 2 && !pending.isEmpty { phase = 1 }
        if !required.allSatisfy(yes.contains) { appState.verifiedAudioSource = nil }
    }
}
