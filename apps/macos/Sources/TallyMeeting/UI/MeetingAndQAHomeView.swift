import AppKit
import SwiftUI
import TallyMeetingCore
import TallySharedCore
import TallySharedUI

struct MeetingAndQAHomeView: View {
    @Bindable var appState: MeetingAppState
    let palette: PrismPalette
    @Environment(\.colorScheme) private var colorScheme
    @State private var permissionRefreshNonce = 0

    private var paper: BrushedReelTokens.Palette {
        ThemeManager.shared.effectiveIsDark(systemScheme: colorScheme)
            ? BrushedReelTokens.dark
            : BrushedReelTokens.light
    }

    private var activeCoordinator: ListenSessionCoordinator? {
        appState.resolveListenHubCoordinator()
    }

    private var stageGradient: LinearGradient {
        LinearGradient(
            stops: [
                .init(color: paper.stageShadow, location: 0.0),
                .init(color: paper.stageBg, location: 0.58),
                .init(color: paper.stageBg, location: 1.0)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    private var sttEngineDisplayName: String {
        if let coordinator = activeCoordinator, coordinator.isListening { return coordinator.activeEngineBadge }
        if appState.usesManagedSTT { return L10n.tr("speech.cloud", default: "Tally Cloud") }
        return appState.persisted.listenConfig.sttEngine.settingsTitle
    }

    var body: some View {
        let _ = permissionRefreshNonce
        ScrollView {
            if let coordinator = activeCoordinator {
                VStack(alignment: .leading, spacing: 20) {
                    stage(coordinator)
                    if !appState.isListenActive && !appState.persisted.listenConfig.ambientNoAudioMode { inlinePermissionsBanner }
                    if let call = appState.meetingDetector.pendingMeetingSuggestion { detectedCallBanner(call) }
                    if let error = coordinator.errorBanner {
                        Text(error).font(.caption).foregroundStyle(paper.stateAlert)
                    }
                    if !coordinator.isListening && !coordinator.isPaused {
                        recent(coordinator)
                    } else {
                        Button { appState.openActiveListenDrawer() } label: {
                            Label(L10n.tr("record.expand", default: "Live captions & notes"), systemImage: "rectangle.expand.vertical")
                        }
                        .buttonStyle(DingPinButtonStyle(.secondary, size: .regular, fullWidth: true, palette: palette))
                        ForEach(coordinator.entries.suffix(3)) { entry in
                            Text(entry.text).font(.system(size: 13)).lineLimit(2)
                        }
                    }
                }
                .frame(maxWidth: 1080).padding(.horizontal, 28).padding(.bottom, 28)
                .frame(maxWidth: .infinity)
            }
        }
        .background(paper.plateTop)
        .onAppear {
            permissionRefreshNonce &+= 1
            activeCoordinator?.reloadPastSessions()
        }
        .onChange(of: appState.isShowingPermissionGuide) { _, _ in permissionRefreshNonce &+= 1 }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if appState.hasMissingCorePermissions { appState.verifiedAudioSource = nil }
            permissionRefreshNonce &+= 1
        }
    }

    private var inlinePermissionsBanner: some View {
        let screenOK = appState.permissionManager.hasScreenRecordingAccess()
        let micOK = appState.permissionManager.hasMicrophoneAccess()
        let speechOK = appState.permissionManager.hasSpeechRecognitionAccess()
        let config = appState.persisted.listenConfig
        let needsSpeech = !appState.prefersManagedSpeech && config.requiresAppleSpeech

        var missing: [String] = []
        if config.requiresSystemAudio && !screenOK { missing.append(L10n.tr("record.systemAudio", default: "Screen & system audio")) }
        if config.requiresMicrophone && !micOK { missing.append(L10n.tr("audio.mic", default: "Microphone")) }
        if needsSpeech && !speechOK { missing.append(L10n.tr("speech.apple", default: "Apple Speech")) }

        let verified = missing.isEmpty && appState.verifiedAudioSource == config.audioSource
        let status = missing.isEmpty
            ? L10n.tr(verified ? "setup.signal" : "setup.pending", default: "Test audio")
            : L10n.tr("setup.missing", default: "Review access") + " · " + missing.joined(separator: " · ")
        return HStack(spacing: 12) {
            Image(systemName: verified ? "checkmark.circle.fill" : missing.isEmpty ? "waveform" : "exclamationmark.circle")
                .foregroundStyle(verified ? Color.green : missing.isEmpty ? paper.secondary : paper.stateCaution)
            Text(config.audioSource.title + " · " + status).font(.callout).foregroundStyle(paper.ink)
            Spacer(minLength: 8)
            Button(L10n.tr("setup.title", default: "Permissions & checks")) {
                appState.openPermissionGuide()
            }
            .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(palette.homeSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func detectedCallBanner(_ banner: MeetingQuickStartBanner) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle()
                    .fill(paper.meetingAccent)
                    .frame(width: 8, height: 8)
                Text(banner.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(paper.ink)
            }
            Text(banner.subtitle).font(.system(size: 11)).foregroundStyle(paper.secondary)
            ViewThatFits(in: .horizontal) {
                HStack { reminderActions(banner) }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading) { reminderActions(banner) }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(paper.meetingAccentSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(paper.meetingAccent.opacity(0.45), lineWidth: 0.8)
        )
    }

    @ViewBuilder
    private func reminderActions(_ banner: MeetingQuickStartBanner) -> some View {
        if !banner.ending, let item = banner.meetingItem, !item.seriesID.isEmpty, let coord = activeCoordinator {
            Button(followText("brief")) {
                _ = coord.createBlankMeetingSession(title: item.title, seriesID: item.seriesID)
                coord.requestedNoteSubtab = "followUps"
                appState.requestedHubSection = .pastMeetings
                appState.selectedMainSection = .knowledgeAndHistory
            }
            .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
        }
        Button(detectionText(banner.ending ? "continue" : "ignore")) {
            appState.meetingDetector.dismissCurrentSuggestion()
        }
        .buttonStyle(DingPinButtonStyle(.subtle, size: .compact, palette: palette))
        if !banner.ending {
            Button(detectionText("later")) { appState.meetingDetector.snooze() }
                .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
        }
        Button(detectionText(banner.ending ? "stop" : "start")) {
            if banner.ending {
                appState.meetingDetector.dismissCurrentSuggestion()
                guard let active = appState.standaloneListenCoordinator, active.isListening,
                      banner.recordingID == active.currentSessionID else { return }
                active.endWorkspaceSession()
            } else {
                appState.startDetectedMeeting()
            }
        }
        .buttonStyle(DingPinButtonStyle(.primary, size: .compact, palette: palette))
        .disabled(!banner.ending && (activeCoordinator?.isPaused == true || activeCoordinator?.canStartRecording == false))
    }

    private func stage(_ coordinator: ListenSessionCoordinator) -> some View {
        let inSession = coordinator.isListening || coordinator.isPaused
        let clock = inSession ? coordinator.elapsedClockText : "00:00:00"
        return VStack(alignment: .leading, spacing: 20) {
            HStack {
                HStack(spacing: 8) {
                    Circle().fill(inSession && !coordinator.isPaused ? paper.stateAlert : BrushedReelTokens.dark.meetingAccent)
                        .frame(width: 8, height: 8)
                    Text(inSession ? L10n.tr(coordinator.isPaused ? "record.paused" : "record.listening", default: "Recording")
                                   : L10n.tr("record.new", default: "New meeting"))
                        .font(.system(size: 15, weight: .semibold))
                }
                Spacer()
                Button { appState.openSettings(initialSection: .voiceAndMeeting) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: appState.usesManagedSTT ? "cloud" : "waveform")
                        Text(sttEngineDisplayName).lineLimit(1)
                        Image(systemName: "chevron.right").font(.caption)
                    }
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.85))
                    .padding(.vertical, 4)
                }
                .buttonStyle(.plain)
            }
            HStack(spacing: 36) {
                Text(clock.count == 5 ? "00:" + clock : clock)
                    .font(.system(size: 54, weight: .medium, design: .rounded).monospacedDigit()).fixedSize()
                MeetingWaveform(meter: coordinator.audioMeter, active: coordinator.isListening)
                    .frame(height: 76)
            }
            HStack(spacing: 12) {
                Button {
                    if inSession { coordinator.toggleListening() }
                    else { appState.toggleDualLineListen(modeID: "meeting", showDrawer: false) }
                } label: {
                    HStack {
                        Image(systemName: coordinator.isListening ? "pause.fill" : coordinator.isPaused ? "play.fill" : "circle.fill")
                            .foregroundStyle(inSession ? BrushedReelTokens.light.ink : paper.stateAlert)
                        Text(!inSession && coordinator.canStartRecording ? L10n.tr("compact.start", default: "Record") : coordinator.recordingActionTitle)
                    }
                    .frame(minWidth: 98)
                }
                .buttonStyle(MeetingButtonStyle(kind: .record))
                .disabled(!coordinator.canStartRecording && !coordinator.isListening)
                Button {
                    if inSession { coordinator.stopAndSummarize() }
                    else { appState.toggleDualLineListen(modeID: "interview") }
                } label: {
                    Label(inSession ? L10n.tr("record.end", default: "End") : L10n.tr("compact.qa", default: "Live Q&A"),
                          systemImage: inSession ? "stop.fill" : "bubble.left.and.bubble.right")
                        .frame(minWidth: 86)
                }
                .buttonStyle(MeetingButtonStyle(kind: inSession ? .stop : .stage))
                .disabled(!inSession && !coordinator.canStartRecording)
                Spacer(minLength: 0)
                if !appState.persisted.listenConfig.ambientNoAudioMode {
                    audioSourceMenu.disabled(!coordinator.canStartRecording || inSession)
                }
            }
            .lineLimit(1).minimumScaleFactor(0.8)
        }
        .foregroundStyle(.white).padding(.horizontal, 28).padding(.vertical, 24)
        .background(stageGradient, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var audioSourceMenu: some View {
        let source = appState.persisted.listenConfig.audioSource
        let title = L10n.tr("audio.source", default: "Audio source")
        return Menu {
            Picker(title, selection: Binding(get: { appState.persisted.listenConfig.audioSource },
                                             set: { appState.selectAudioSource($0) })) {
                ForEach(MeetingAudioSource.allCases, id: \.self) { item in
                    Label(item.title, systemImage: item.symbol).tag(item)
                }
            }.pickerStyle(.inline)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: source.symbol)
                Text(source.title)
                Image(systemName: "chevron.down").font(.caption)
            }
            .font(.system(size: 13, weight: .medium)).foregroundStyle(.white)
            .padding(.horizontal, 14).frame(height: 40)
            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.17)))
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .accessibilityLabel(title).accessibilityValue(source.title)
    }

    private func recent(_ coordinator: ListenSessionCoordinator) -> some View {
        VStack(spacing: 14) {
            HStack(spacing: 10) {
                Text(L10n.tr("compact.recent", default: "Recent meetings")).font(.system(size: 18, weight: .bold))
                if let folder = coordinator.selectedFolderFilter {
                    Button { coordinator.setFolderFilter(nil) } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "folder")
                            Text(folder).lineLimit(1).truncationMode(.middle)
                            Image(systemName: "xmark").font(.caption2)
                        }
                        .frame(maxWidth: 130).foregroundStyle(paper.secondary)
                    }
                    .help(folder)
                }
                Button {
                    if coordinator.selectedFolderFilter != nil { coordinator.setFolderFilter(nil) }
                    appState.openKnowledgeHub(section: .pastMeetings)
                } label: {
                    HStack(spacing: 4) {
                        Text(L10n.tr("followup.all", default: "All"))
                        Image(systemName: "chevron.right").font(.caption)
                    }.foregroundStyle(paper.meetingAccent).padding(6)
                }.buttonStyle(MeetingButtonStyle(kind: .row))
                Spacer()
                Button {
                    coordinator.createBlankMeetingSession()
                    appState.openKnowledgeHub(section: .pastMeetings)
                } label: {
                    Label(L10n.tr("workspace.newNote", default: "New note"), systemImage: "square.and.pencil")
                }
                .keyboardShortcut("n", modifiers: [.command])
                Button {
                    guard let urls = selectMeetingFiles() else { return }
                    appState.openKnowledgeHub(section: .pastMeetings)
                    coordinator.importRecordingOrSubtitleFiles(urls: urls)
                } label: {
                    Label(L10n.tr("workspace.import", default: "Import file"), systemImage: "square.and.arrow.down")
                }
            }.buttonStyle(MeetingButtonStyle())
            VStack(spacing: 0) {
                if coordinator.pastSessions.isEmpty {
                    VStack(spacing: 14) {
                        Image(systemName: "rectangle.stack").font(.system(size: 26)).foregroundStyle(paper.meetingAccent)
                        Text(L10n.tr("workspace.empty", default: "Your recordings and notes will appear here."))
                            .foregroundStyle(paper.secondary)
                        Button(L10n.tr("compact.demo", default: "Try a 30-second demo")) {
                            PrivateDemoService.launchOfflineDemo(into: coordinator)
                            appState.openKnowledgeHub(section: .pastMeetings)
                        }
                        .buttonStyle(MeetingButtonStyle())
                        .disabled(!coordinator.canStartRecording || coordinator.isPaused)
                    }.frame(minHeight: 216)
                }
                ForEach(Array(coordinator.pastSessions.prefix(5).enumerated()), id: \.element.id) { index, session in
                    if index > 0 { Divider().padding(.leading, 58) }
                    Button {
                        coordinator.selectPastSession(session)
                        appState.openKnowledgeHub(section: .pastMeetings)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: session.endedAt == nil ? "note.text" : "waveform").foregroundStyle(paper.meetingAccent)
                                .frame(width: 34, height: 34).background(paper.meetingAccentSoft, in: RoundedRectangle(cornerRadius: 10))
                            VStack(alignment: .leading, spacing: 4) {
                                Text(session.windowTitle).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                                Text(session.startedAt.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(paper.secondary)
                            }
                            Spacer()
                            if let end = session.endedAt {
                                let seconds = max(0, Int(end.timeIntervalSince(session.startedAt)))
                                Text(String(format: "%02d:%02d", seconds / 60, seconds % 60)).monospacedDigit().foregroundStyle(paper.secondary)
                            }
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(paper.secondary)
                        }.padding(.horizontal, 14).frame(height: 62).contentShape(Rectangle())
                    }.buttonStyle(MeetingButtonStyle(kind: .row)).contextMenu {
                        Button(L10n.tr("record.append", default: "Resume")) { coordinator.resumeListeningInSelectedSession(id: session.id) }
                            .disabled(!coordinator.canStartRecording || coordinator.isPaused)
                    }
                }
            }.frame(maxWidth: .infinity).background(paper.surface, in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(paper.engraveDark, lineWidth: 0.6))
        }
    }

}

private struct MeetingWaveform: View {
    let meter: ListenAudioMeterState
    let active: Bool

    var body: some View {
        let amplitude = active ? min(1, CGFloat(max(meter.micLevel, meter.windowLevel)) * 4) : 1
        Canvas { context, size in
            let peaks: [CGFloat] = [5, 10, 16, 9, 22, 34, 15, 8, 19, 40, 26, 16, 33, 65, 40, 25, 54, 73, 42, 16, 37, 22, 10, 6]
            let count = max(1, Int(size.width / 6))
            let step = size.width / CGFloat(count)
            for i in 0..<count {
                let x = CGFloat(i) / CGFloat(count)
                let fade = min(1, min(x, 1 - x) * 6)
                let height = 3 + peaks[i % peaks.count] * fade * amplitude
                let rect = CGRect(x: CGFloat(i) * step, y: (size.height - height) / 2, width: step * 0.55, height: height)
                context.fill(Path(roundedRect: rect, cornerRadius: 2),
                             with: .color(BrushedReelTokens.dark.meetingAccent.opacity(0.2 + fade * 0.72)))
            }
        }.accessibilityHidden(true)
    }
}
