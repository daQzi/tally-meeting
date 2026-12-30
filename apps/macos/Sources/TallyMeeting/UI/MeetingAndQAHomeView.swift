import AppKit
import SwiftUI
import TallyMeetingCore
import TallySharedCore
import TallySharedUI

/// Flight Deck Workbench Home for Tally Meeting:
/// Dark cockpit stage strip + Dual-Mode control cards (会议总结 / 实时解答) + Recent sessions & quick hub shortcuts.
struct MeetingAndQAHomeView: View {
    @Bindable var appState: MeetingAppState
    let palette: PrismPalette
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
        if appState.usesManagedSTT { return "Tally Cloud" }
        switch appState.persisted.listenConfig.sttEngine {
        case .appleNative: return "Apple 原生"
        case .localONNX: return "本机离线 ONNX"
        case .openAICompatibleSTT: return "云端 Whisper"
        }
    }

    private var aiProviderDisplayName: String {
        appState.usesManagedAI ? "Tally Cloud" : appState.persisted.listenConfig.preferredProvider.displayName
    }

    var body: some View {
        let _ = permissionRefreshNonce
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                cockpitStageHeader

                if appState.hasMissingCorePermissions {
                    inlinePermissionsBanner
                }

                if let suggestion = appState.meetingDetector.pendingMeetingSuggestion {
                    detectedCallBanner(suggestion)
                }

                // Dual Hero Mode Cards: 会议总结 + 实时解答
                HStack(alignment: .top, spacing: 14) {
                    summaryModeCard
                    liveQAModeCard
                }

                // Recent Sessions & Quick Material Strip
                if let coordinator = activeCoordinator {
                    recentSessionsCard(coordinator: coordinator)
                }
            }
            .padding(22)
            .frame(maxWidth: 920, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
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
        let needsSpeech = !appState.usesManagedSTT && config.requiresAppleSpeech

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
                Text("完成一次性授权后即可捕获系统会议声音与双轨分人转写，无需辅助功能权限。")
                    .font(.system(size: 11))
                    .foregroundStyle(paper.secondary)
            }
            Spacer(minLength: 8)
            Button("一键引导授权") {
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
        HStack(spacing: 12) {
            Circle()
                .fill(paper.meetingAccent)
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(banner.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(paper.ink)

                }
                Text(banner.subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(paper.secondary)
            }
            Spacer(minLength: 8)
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
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(paper.meetingAccentSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(paper.meetingAccent.opacity(0.45), lineWidth: 0.8)
        )
    }

    // MARK: - Dark Cockpit Stage Header

    private var cockpitStageHeader: some View {
        let listening = appState.isListenActive
        let stateColor: Color = listening
            ? (appState.isLiveQAActive ? paper.stateOk : paper.stateAlert)
            : paper.stateOk

        return HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text("DUAL-TRACK MEETING STUDIO")
                    .font(.system(size: 10, weight: .medium))
                    .tracking(0.8)
                    .foregroundStyle(BrushedReelTokens.dark.stageSecondary)

                HStack(spacing: 10) {
                    Text(listening ? "\(appState.activeModeLabel)进行中" : "随时开听，安静出纪要")
                        .font(.system(size: 21, weight: .bold))
                        .tracking(-0.3)
                        .foregroundStyle(.white)

                    HStack(spacing: 5) {
                        Circle()
                            .fill(stateColor)
                            .overlay(Circle().strokeBorder(.white, lineWidth: 1.1))
                            .frame(width: 7, height: 7)
                        Text(listening ? "LIVE" : "FREE · READY")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 9)
                    .frame(height: 22)
                    .background(paper.stagePanel, in: Capsule())
                    .overlay(Capsule().strokeBorder(paper.stageHairline, lineWidth: 0.5))
                }

                HStack(spacing: 12) {
                    Label(sttEngineDisplayName, systemImage: "waveform")
                    Text("·").foregroundStyle(BrushedReelTokens.dark.stageTertiary)
                    Label(aiProviderDisplayName, systemImage: "cpu")
                    if appState.isStealthEnabled {
                        Text("·").foregroundStyle(BrushedReelTokens.dark.stageTertiary)
                        Label("共享隐身已开启", systemImage: "eye.slash")
                    }
                }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(BrushedReelTokens.dark.stageSecondary)
            }

            Spacer(minLength: 0)
                .frame(height: 52)
                .overlay { dualTrackInstrument }
                .layoutPriority(-1)

            VStack(alignment: .trailing, spacing: 6) {
                Text(listening ? appState.activeElapsedClockText : "00:00")
                    .font(.system(size: 32, weight: .bold).monospacedDigit())
                    .tracking(-0.8)
                    .foregroundStyle(listening ? .white : Color.white.opacity(0.36))
                    .contentTransition(reduceMotion ? .identity : .numericText())
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: appState.activeElapsedClockText)

                Button {
                    if listening {
                        appState.openActiveListenDrawer()
                    } else {
                        appState.openSettings(initialSection: .voiceAndMeeting)
                    }
                } label: {
                    Text(listening ? "展开实时浮窗" : "配置语音与模型")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .frame(height: 24)
                        .background(paper.stagePanel, in: Capsule())
                        .overlay(Capsule().strokeBorder(paper.stageHairline, lineWidth: 0.6))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 18)
        .background(stageGradient, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(paper.stageHairline, lineWidth: 0.7)
        )
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    /// Keep the motif in the free space between metadata and timer, never behind text.
    private var dualTrackInstrument: some View {
        Canvas { ctx, size in
            guard size.width >= 90 else { return }
            let tracks: [[CGFloat]] = [
                [3, 8, 18, 12, 4, 10, 18, 23, 14, 8, 3, 6, 10, 14, 8, 3],
                [3, 6, 12, 20, 14, 8, 4, 3, 8, 14, 18, 10, 6, 12, 6, 3]
            ]
            let width = min(size.width, 224)
            let start = (size.width - width) / 2
            for (index, bars) in tracks.enumerated() {
                let y = size.height * (index == 0 ? 0.25 : 0.75)
                let step = width / CGFloat(bars.count)
                var rail = Path()
                rail.move(to: CGPoint(x: start, y: y))
                rail.addLine(to: CGPoint(x: start + width, y: y))
                ctx.stroke(rail, with: .color(.white.opacity(0.1)), lineWidth: 0.6)

                for (idx, height) in bars.enumerated() {
                    let x = start + (CGFloat(idx) + 0.5) * step
                    let rect = CGRect(x: x - 1.5, y: y - height / 2, width: 3, height: height)
                    let accent = index == 0 ? (6...7).contains(idx) : (3...4).contains(idx)
                    let tint = accent ? BrushedReelTokens.dark.meetingAccent : Color.white.opacity(0.4)
                    ctx.fill(Path(roundedRect: rect, cornerRadius: 1.5), with: .color(tint))
                }
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    // MARK: - Dual Mode Cards

    private var summaryModeCard: some View {
        let isRunning = appState.isMeetingSummaryActive
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("MEETING SUMMARY")
                        .font(.system(size: 10, weight: .medium))
                        .tracking(0.6)
                        .foregroundStyle(paper.tertiary)
                    Text("会议总结")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(paper.ink)
                }
                Spacer()
                stateBadge(
                    label: isRunning ? "记录中" : "双轨纪要",
                    dotColor: isRunning ? paper.stateAlert : paper.stateInfo,
                    filled: isRunning
                )
            }

            Text("后台安静采集系统声音与麦克风，结束自动产出结构化纪要、待办清单与 Obsidian Markdown。")
                .font(.system(size: 12.5))
                .foregroundStyle(paper.secondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)

            Rectangle().fill(paper.engraveDark).frame(height: 0.5)

            HStack {
                Toggle(
                    L10n.tr("record.mic", default: "同时采集麦克风"),
                    isOn: Binding(
                        get: { appState.persisted.listenConfig.micDualTrackEnabled },
                        set: {
                            appState.persisted.listenConfig.micDualTrackEnabled = $0
                            activeCoordinator?.micEnabled = $0
                            appState.schedulePersist()
                        }
                    )
                )
                .toggleStyle(.switch)
                .disabled(activeCoordinator?.canStartRecording == false || appState.persisted.listenConfig.ambientNoAudioMode)
                .controlSize(.small)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(paper.ink)
                .tint(palette.homeSwitchAccent)
                Spacer()
            }

            Spacer(minLength: 4)

            Button {
                appState.toggleDualLineListen(modeID: "meeting")
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isRunning ? "rectangle.expand.vertical" : "waveform")
                        .font(.system(size: 12, weight: .semibold))
                    Text(appState.meetingActionTitle)
                }
            }
            .buttonStyle(DingPinButtonStyle(.primary, size: .regular, fullWidth: true, palette: palette))
            .disabled(!appState.isListenActive && activeCoordinator?.canStartRecording != true)
            if let coord = activeCoordinator, coord.isPaused {
                Button(L10n.tr("record.end", default: "结束会议")) { coord.stopAndSummarize() }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, minHeight: 214, alignment: .topLeading)
        .background(paper.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(isRunning ? paper.stateAlert.opacity(0.5) : paper.engraveDark, lineWidth: isRunning ? 1 : 0.6)
        )
    }

    private var liveQAModeCard: some View {
        let isRunning = appState.isLiveQAActive
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("STEALTH LIVE Q&A")
                        .font(.system(size: 10, weight: .medium))
                        .tracking(0.6)
                        .foregroundStyle(paper.tertiary)
                    Text("实时解答")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(paper.ink)
                }
                Spacer()
                stateBadge(
                    label: isRunning ? "解答中" : "共享隐身",
                    dotColor: paper.stateOk,
                    filled: isRunning
                )
            }

            Text("关键场合边听边出要点答复，融合会前背景卡与本地知识库；支持悬浮窗一键截屏看图解惑。")
                .font(.system(size: 12.5))
                .foregroundStyle(paper.secondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)

            Rectangle().fill(paper.engraveDark).frame(height: 0.5)

            HStack(spacing: 12) {
                Toggle(
                    "共享屏幕隐身",
                    isOn: Binding(
                        get: { appState.isStealthEnabled },
                        set: { appState.isStealthEnabled = $0 }
                    )
                )
                .toggleStyle(.switch)
                .controlSize(.small)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(paper.ink)
                .tint(palette.homeSwitchAccent)

                Spacer(minLength: 6)

                HStack(spacing: 2) {
                    ForEach(ListenAnswerLength.allCases) { len in
                        let selected = appState.persisted.listenConfig.answerLength == len
                        Button {
                            appState.persisted.listenConfig.answerLength = len
                            appState.schedulePersist()
                        } label: {
                            Text(len.displayName)
                                .font(.system(size: 11, weight: selected ? .semibold : .medium))
                                .foregroundStyle(selected ? paper.meetingAccentInk : paper.secondary)
                                .padding(.horizontal, 8)
                                .frame(height: 22)
                                .background(selected ? paper.meetingAccent : Color.clear, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(paper.well, in: Capsule())
            }

            Spacer(minLength: 4)

            Button {
                appState.toggleDualLineListen(modeID: "interview")
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isRunning ? "sparkles.rectangle.stack" : "sparkles")
                        .font(.system(size: 12, weight: .semibold))
                    Text(isRunning ? "展开实时提词卡" : "开启实时解答")
                }
            }
            .buttonStyle(DingPinButtonStyle(.primary, size: .regular, fullWidth: true, palette: palette))
        }
        .padding(18)
        .frame(maxWidth: .infinity, minHeight: 214, alignment: .topLeading)
        .background(paper.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(isRunning ? paper.meetingAccent.opacity(0.55) : paper.engraveDark, lineWidth: isRunning ? 1 : 0.6)
        )
    }

    // MARK: - Recent Sessions & Hub Shortcuts

    private func recentSessionsCard(coordinator: ListenSessionCoordinator) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("RECENT & KNOWLEDGE")
                        .font(.system(size: 10, weight: .medium))
                        .tracking(0.6)
                        .foregroundStyle(paper.tertiary)
                    Text("最近纪要与资料库")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(paper.ink)
                }

                Spacer()

                HStack(spacing: 6) {
                    quickHubPill("背景卡与热词", symbol: "person.text.rectangle", section: .briefAndDictionary)
                    quickHubPill("本地知识库 (\(coordinator.knowledgeSources.count))", symbol: "books.vertical", section: .knowledgeBase)
                    quickHubPill("速记与导出", symbol: "note.text", section: .notesAndExport)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)

            Rectangle().fill(paper.engraveDark).frame(height: 0.5)

            if coordinator.pastSessions.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 14))
                        .foregroundStyle(paper.tertiary)
                    Text("暂无历史会议记录。点击上方任意模式开启听会，或先跑一次 30 秒本地私密演示。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(paper.secondary)
                    Spacer()
                    Button("体验 30 秒演示") {
                        PrivateDemoService.launchOfflineDemo(into: coordinator)
                        appState.openKnowledgeHub(section: .pastMeetings)
                    }
                    .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                }
                .padding(16)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(coordinator.pastSessions.prefix(5).enumerated()), id: \.element.id) { idx, session in
                        if idx > 0 {
                            Rectangle().fill(paper.engraveDark).frame(height: 0.5).padding(.horizontal, 16)
                        }
                        HStack(spacing: 8) {
                            Button {
                                coordinator.selectPastSession(session)
                                appState.openKnowledgeHub(section: .pastMeetings)
                            } label: {
                                HStack(spacing: 10) {
                                    Circle()
                                        .fill(paper.meetingAccent.opacity(0.85))
                                        .frame(width: 6, height: 6)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(session.windowTitle)
                                            .font(.system(size: 13.5, weight: .semibold))
                                            .foregroundStyle(paper.ink)
                                            .lineLimit(1)
                                        if !session.summaryMarkdown.isEmpty {
                                            Text(session.summaryMarkdown.replacingOccurrences(of: "\n", with: " "))
                                                .font(.system(size: 11.5))
                                                .foregroundStyle(paper.secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                    Spacer(minLength: 10)
                                    Text(formatSessionTime(session.startedAt))
                                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                                        .foregroundStyle(paper.tertiary)
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(paper.tertiary)
                                }
                                .padding(.horizontal, 16)
                                .frame(height: 50)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Button {
                                coordinator.resumeListeningInSelectedSession(id: session.id)
                            } label: {
                                Label(L10n.tr("record.append", default: "续录"), systemImage: "record.circle")
                            }
                            .accessibilityHint(session.windowTitle)
                            .disabled(!coordinator.canStartRecording || coordinator.isPaused)
                            .padding(.trailing, 14)
                        }
                    }
                }

                if coordinator.pastSessions.count > 5 {
                    Rectangle().fill(paper.engraveDark).frame(height: 0.5)
                    Button {
                        appState.openKnowledgeHub(section: .pastMeetings)
                    } label: {
                        HStack {
                            Text("查看全部历史会议（\(coordinator.pastSessions.count)）")
                                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                                .foregroundStyle(paper.meetingAccent)
                            Spacer()
                            Image(systemName: "arrow.right")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(paper.meetingAccent)
                        }
                        .padding(.horizontal, 16)
                        .frame(height: 40)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .background(paper.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(paper.engraveDark, lineWidth: 0.6)
        )
    }

    private func quickHubPill(_ title: String, symbol: String, section: ListenHubSection) -> some View {
        Button {
            appState.openKnowledgeHub(section: section)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 10.5, weight: .medium))
                Text(title)
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
            }
            .foregroundStyle(paper.ink)
            .padding(.horizontal, 9)
            .frame(height: 26)
            .background(paper.well, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func stateBadge(label: String, dotColor: Color, filled: Bool) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(filled ? .white : dotColor)
                .frame(width: 6, height: 6)
            Text(label)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(filled ? .white : paper.secondary)
        }
        .padding(.horizontal, 9)
        .frame(height: 24)
        .background(filled ? dotColor : paper.well, in: Capsule())
    }

    private func formatSessionTime(_ date: Date) -> String {
        let comps = Calendar.current.dateComponents([.month, .day, .hour, .minute], from: date)
        return String(format: "%02d-%02d %02d:%02d", comps.month ?? 1, comps.day ?? 1, comps.hour ?? 0, comps.minute ?? 0)
    }
}
