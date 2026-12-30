import AppKit
import SwiftUI
import TallyMeetingCore
import TallySharedCore
import TallySharedUI

struct MeetingAndQAHomeView: View {
    @Bindable var appState: MeetingAppState
    let palette: PrismPalette
    var library = false
    @Environment(\.colorScheme) private var colorScheme
    @State private var permissionRefreshNonce = 0
    @State private var showsAudioSources = false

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
                VStack(alignment: .leading, spacing: 14) {
                    if !library {
                        stage(coordinator)
                        if appState.hasMissingCorePermissions { inlinePermissionsBanner }
                        if let call = appState.meetingDetector.pendingMeetingSuggestion { detectedCallBanner(call) }
                        if let error = coordinator.errorBanner {
                            Text(error).font(.caption).foregroundStyle(paper.stateAlert)
                        }
                    }
                    if library || (!coordinator.isListening && !coordinator.isPaused) {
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
                    if library { destinations }
                }
                .padding(14).frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
        }
        .background(paper.plateTop)
        .onAppear {
            permissionRefreshNonce &+= 1
            activeCoordinator?.reloadPastSessions()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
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
        if config.requiresSystemAudio && !screenOK { missing.append("录屏与系统录音") }
        if config.requiresMicrophone && !micOK { missing.append("麦克风") }
        if needsSpeech && !speechOK { missing.append("语音识别") }

        return HStack(spacing: 12) {
            Circle()
                .fill(paper.stateCaution)
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text("尚有 \(missing.count) 项听会所需权限未开启：\(missing.joined(separator: " · "))")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(paper.ink)
                Text(L10n.tr("audio.guide", default: "Select the audio inputs you need. You can also continue without recording."))
                    .font(.system(size: 11))
                    .foregroundStyle(paper.secondary)
            }
            Spacer(minLength: 8)
            Button(L10n.tr("record.permission", default: "Review recording permissions")) {
                appState.openPermissionGuide()
            }
            .buttonStyle(DingPinButtonStyle(.primary, size: .compact, palette: palette))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(paper.chipButter.opacity(colorScheme == .dark ? 0.55 : 0.75), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(paper.stateCaution.opacity(0.45), lineWidth: 0.8)
        )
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
        return VStack(spacing: 12) {
            HStack {
                Image(systemName: "waveform").foregroundStyle(BrushedReelTokens.dark.meetingAccent)
                Text(inSession ? L10n.tr(coordinator.isPaused ? "record.paused" : "record.listening", default: "Recording") : MeetingEdition.appName)
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                Button { appState.openSettings(initialSection: .voiceAndMeeting) } label: {
                    HStack(spacing: 5) {
                        Text(sttEngineDisplayName).lineLimit(1).truncationMode(.tail)
                        Image(systemName: "chevron.right")
                    }.font(.system(size: 12)).foregroundStyle(.white.opacity(0.8))
                }.buttonStyle(.plain)
            }
            HStack(spacing: 12) {
                waveform
                Text(clock.count == 5 ? "00:" + clock : clock)
                    .font(.system(size: 40, weight: .medium).monospacedDigit()).fixedSize()
                waveform.scaleEffect(x: -1, y: 1)
            }.frame(height: 74)
            if !appState.persisted.listenConfig.ambientNoAudioMode {
                Button { showsAudioSources = true } label: {
                    HStack {
                        if appState.persisted.listenConfig.audioSource != .system {
                            Label(L10n.tr("audio.mic", default: "Microphone"), systemImage: "mic")
                        }
                        if appState.persisted.listenConfig.audioSource == .both { Text("+") }
                        if appState.persisted.listenConfig.audioSource != .microphone {
                            Label(L10n.tr("audio.system", default: "System audio"), systemImage: "speaker.wave.2")
                        }
                        Image(systemName: "chevron.down")
                    }.font(.system(size: 12)).foregroundStyle(.white.opacity(0.85))
                }
                .buttonStyle(.plain)
                .disabled(!coordinator.canStartRecording || inSession)
                .popover(isPresented: $showsAudioSources, arrowEdge: .bottom) {
                    MeetingAudioSourcePicker(appState: appState)
                        .disabled(!coordinator.canStartRecording || coordinator.isPaused)
                        .padding(12)
                        .onChange(of: appState.persisted.listenConfig.audioSource) { showsAudioSources = false }
                }
            }
            HStack(spacing: 10) {
                Button {
                    if inSession { coordinator.toggleListening() }
                    else { appState.toggleDualLineListen(modeID: "meeting", showDrawer: false) }
                } label: {
                    HStack {
                        Image(systemName: coordinator.isListening ? "pause.fill" : coordinator.isPaused ? "play.fill" : "circle.fill")
                            .foregroundStyle(inSession ? BrushedReelTokens.light.ink : paper.stateAlert)
                        Text(!inSession && coordinator.canStartRecording ? L10n.tr("compact.start", default: "Record") : coordinator.recordingActionTitle)
                    }
                    .frame(maxWidth: .infinity, minHeight: 42)
                    .foregroundStyle(BrushedReelTokens.light.ink)
                    .background(.white, in: RoundedRectangle(cornerRadius: 10))
                }.disabled(!coordinator.canStartRecording && !coordinator.isListening)
                Button {
                    if inSession { coordinator.stopAndSummarize() }
                    else { appState.toggleDualLineListen(modeID: "interview") }
                } label: {
                    Label(inSession ? L10n.tr("record.end", default: "End") : L10n.tr("compact.qa", default: "Live Q&A"),
                          systemImage: inSession ? "stop.fill" : "bubble.left.and.bubble.right")
                        .frame(maxWidth: .infinity, minHeight: 42)
                        .background(inSession ? paper.stateAlert : Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.15)))
                }.disabled(!inSession && !coordinator.canStartRecording)
            }.buttonStyle(.plain).font(.system(size: 14, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
        }
        .foregroundStyle(.white).padding(16)
        .background(stageGradient, in: RoundedRectangle(cornerRadius: 18))
    }

    private var waveform: some View {
        Canvas { context, size in
            let peaks: [CGFloat] = [4, 9, 12, 7, 13, 24, 15, 9, 18, 40, 30, 16, 33, 54, 29, 18, 34, 43, 28, 11, 19, 12, 7, 4]
            let step = size.width / CGFloat(peaks.count)
            for (i, height) in peaks.enumerated() {
                let rect = CGRect(x: CGFloat(i) * step, y: (size.height - height) / 2, width: step * 0.62, height: height)
                context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(BrushedReelTokens.dark.meetingAccent.opacity(0.45 + height / 100)))
            }
        }.accessibilityHidden(true)
    }

    private func recent(_ coordinator: ListenSessionCoordinator) -> some View {
        VStack(spacing: 10) {
            HStack {
                Text(L10n.tr("compact.recent", default: "Recent meetings")).font(.system(size: 14, weight: .semibold))
                Spacer()
                Button { appState.openKnowledgeHub(section: .pastMeetings) } label: {
                    HStack { Text(L10n.tr("followup.all", default: "All")); Image(systemName: "chevron.right") }
                }.buttonStyle(.plain).foregroundStyle(paper.secondary)
            }.frame(height: 26)
            VStack(spacing: 0) {
                if coordinator.pastSessions.isEmpty {
                    Button(L10n.tr("compact.demo", default: "Try a 30-second demo")) {
                        PrivateDemoService.launchOfflineDemo(into: coordinator)
                        appState.openKnowledgeHub(section: .pastMeetings)
                    }.disabled(!coordinator.canStartRecording || coordinator.isPaused).padding(20)
                }
                ForEach(Array(coordinator.pastSessions.prefix(3).enumerated()), id: \.element.id) { index, session in
                    if index > 0 { Divider().padding(.leading, 58) }
                    Button {
                        coordinator.selectPastSession(session)
                        appState.openKnowledgeHub(section: .pastMeetings)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "waveform").foregroundStyle(paper.meetingAccent)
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
                        }.padding(.horizontal, 14).frame(height: 65).contentShape(Rectangle())
                    }.buttonStyle(.plain).contextMenu {
                        Button(L10n.tr("record.append", default: "Resume")) { coordinator.resumeListeningInSelectedSession(id: session.id) }
                            .disabled(!coordinator.canStartRecording || coordinator.isPaused)
                    }
                }
            }.frame(maxWidth: .infinity).background(paper.surface, in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(paper.engraveDark, lineWidth: 0.6))
        }
    }

    private var destinations: some View {
        VStack(spacing: 0) {
            ForEach([MeetingMainSection.followUps, .insights]) { section in
                destination(section.title, section.symbol) { appState.selectedMainSection = section }
                Divider().padding(.leading, 42)
            }
            destination(ListenHubSection.knowledgeBase.title, "books.vertical") { appState.openKnowledgeHub(section: .knowledgeBase) }
            Divider().padding(.leading, 42)
            destination(ListenHubSection.briefAndDictionary.title, "person.text.rectangle") { appState.openKnowledgeHub(section: .briefAndDictionary) }
        }.background(paper.surface, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(paper.engraveDark, lineWidth: 0.6))
    }

    private func destination(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack { Label(title, systemImage: icon); Spacer(); Image(systemName: "chevron.right").foregroundStyle(paper.secondary) }
                .frame(height: 50).padding(.horizontal, 14).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}
