import AppKit
import SwiftUI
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
                    else { monitor.start(config: config, permissions: appState.permissionManager) }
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
        .onDisappear { monitor.stop() }
        .onChange(of: config.audioSource) { _, _ in monitor.stop() }
        .onChange(of: config.preferredMicDeviceUID) { _, _ in monitor.stop() }
        .onChange(of: appState.isListenActive) { _, _ in monitor.stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in monitor.stop() }
    }
}

/// The sheet never starts a recording or requests a system permission on appearance.
struct MeetingPermissionGuideSheet: View {
    @Bindable var appState: MeetingAppState
    let palette: PrismPalette
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @State private var screen = false
    @State private var microphone = false
    @State private var speech = false
    @State private var requesting = false
    @State private var restartOffered = false
    @State private var restartError: String?

    private var paper: BrushedReelTokens.Palette {
        ThemeManager.shared.effectiveIsDark(systemScheme: colorScheme)
            ? BrushedReelTokens.dark : BrushedReelTokens.light
    }

    private var manager: MeetingPermissionManager { appState.permissionManager }
    private var config: ListenSettingsConfig { appState.persisted.listenConfig }
    private var needsSpeech: Bool { config.requiresAppleSpeech && !appState.prefersManagedSpeech }
    private var ready: Bool {
        (!config.requiresSystemAudio || screen) && (!config.requiresMicrophone || microphone)
            && (!needsSpeech || speech)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                TallyLogo().frame(width: 42, height: 42)
                VStack(alignment: .leading, spacing: 4) {
                    Text(MeetingEdition.appName).font(.caption).foregroundStyle(paper.secondary)
                    Text(config.ambientNoAudioMode
                         ? L10n.tr("record.notesPermission", default: "No recording permissions needed")
                         : L10n.tr("audio.source", default: "What would you like to record?"))
                        .font(.system(size: 19, weight: .semibold))
                }
            }
            if !config.ambientNoAudioMode {
                Text(L10n.tr("audio.guide", default: "Choose the inputs for your next recording."))
                    .foregroundStyle(paper.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                MeetingAudioSourcePicker(appState: appState)
                    .disabled(requesting || appState.standaloneListenCoordinator?.canStartRecording == false)
                VStack(spacing: 8) {
                    if config.requiresMicrophone {
                        permission("mic", L10n.tr("audio.mic", default: "Microphone"), microphone,
                                   settings: manager.isMicrophoneDenied()) {
                            await manager.guideMicrophoneAccess()
                        }
                    }
                    if config.requiresSystemAudio {
                        permission("speaker.wave.2", L10n.tr("record.systemAudio", default: "Screen & system audio"),
                                   screen, settings: manager.hasPromptedScreenRecording) {
                            _ = manager.requestScreenRecordingAccess()
                            restartOffered = true
                        }
                    }
                    if needsSpeech {
                        permission("waveform", L10n.tr("speech.apple", default: "Apple Speech"), speech,
                                   settings: manager.isSpeechRecognitionDenied()) {
                            await manager.guideSpeechAccess()
                        }
                    }
                }
                if (!config.requiresMicrophone || microphone) && (!config.requiresSystemAudio || screen) {
                    MeetingAudioTestView(appState: appState, palette: palette)
                }
                if config.requiresSystemAudio && restartOffered {
                    Text(L10n.tr("audio.restartHint", default: "If macOS requests a restart, save your work first."))
                        .font(.caption).foregroundStyle(paper.secondary)
                    if let restartError { Text(restartError).foregroundStyle(paper.stateAlert) }
                }
            }
            Divider()
            HStack {
                if config.requiresSystemAudio && restartOffered {
                    Button(L10n.tr("audio.restart", default: "Reopen app")) {
                        do { try appState.relaunchApplication() }
                        catch { restartError = error.localizedDescription }
                    }
                    .disabled(appState.standaloneListenCoordinator?.canStartRecording == false)
                }
                Spacer()
                Button(ready ? L10n.tr("audio.done", default: "Continue")
                             : L10n.tr("audio.skip", default: "Set up later")) { dismiss() }
                    .buttonStyle(DingPinButtonStyle(.primary, size: .regular, palette: palette))
                    .keyboardShortcut(.defaultAction)
            }
            .disabled(requesting)
        }
        .padding(24)
        .frame(width: 496)
        .background(paper.surface)
        .foregroundStyle(paper.ink)
        .preferredColorScheme(ThemeManager.shared.preferredSwiftUIColorScheme)
        .interactiveDismissDisabled(requesting)
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
    }

    private func permission(_ icon: String, _ title: String, _ granted: Bool, settings: Bool,
                            action: @escaping @MainActor () async -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(paper.meetingAccent)
                .frame(width: 32, height: 32)
                .background(paper.meetingAccentSoft, in: RoundedRectangle(cornerRadius: 9))
            Text(title).fontWeight(.medium)
            Spacer(minLength: 4)
            if granted {
                Image(systemName: "checkmark.circle.fill")
                    .accessibilityLabel(L10n.tr("speech.available", default: "Ready"))
                    .foregroundStyle(paper.stateOk)
            } else {
                Button(settings ? L10n.tr("audio.settings", default: "Open settings")
                                : L10n.tr("audio.allow", default: "Review access")) {
                    guard !requesting else { return }
                    requesting = true
                    Task { @MainActor in
                        defer { requesting = false }
                        await action()
                        refresh()
                    }
                }
                .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                .disabled(requesting)
            }
        }
        .padding(12)
        .background(paper.plateTop, in: RoundedRectangle(cornerRadius: 12))
    }

    private func refresh() {
        screen = manager.hasScreenRecordingAccess()
        microphone = manager.hasMicrophoneAccess()
        speech = manager.hasSpeechRecognitionAccess()
    }
}
