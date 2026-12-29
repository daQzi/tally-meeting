import AppKit
import SwiftUI
import TallyMeetingCore
import TallySharedCore
import TallySharedUI
import UniformTypeIdentifiers

public enum ListenHubSection: String, CaseIterable, Identifiable {
    case pastMeetings
    case briefAndDictionary
    case knowledgeBase
    case notesAndExport

    public var id: String { rawValue }

    /// 顶部胶囊页签只展示统一后的三大板块（原「速记与导出」已融合进「会议与笔记」三视图，保留 enum 枚举值兼容旧跳转）
    public static var visibleTabs: [ListenHubSection] {
        [.pastMeetings, .briefAndDictionary, .knowledgeBase]
    }

    public var title: String {
        switch self {
        case .pastMeetings, .notesAndExport: return "会议与笔记"
        case .briefAndDictionary: return "背景卡与热词"
        case .knowledgeBase: return "本地知识库"
        }
    }

    public var symbol: String {
        switch self {
        case .pastMeetings, .notesAndExport: return "note.text"
        case .briefAndDictionary: return "person.text.rectangle"
        case .knowledgeBase: return "books.vertical"
        }
    }
}

enum SingleMeetingSubtab: String, CaseIterable, Identifiable {
    case memo
    case summary
    case transcript
    case followUps

    var id: String { rawValue }

    var title: String {
        switch self {
        case .memo: return "速记 Memo"
        case .summary: return "纪要 Summary"
        case .transcript: return "转写 Transcript"
        case .followUps: return followText("task")
        }
    }

    var symbol: String {
        switch self {
        case .memo: return "square.and.pencil"
        case .summary: return "sparkles.rectangle.stack"
        case .transcript: return "text.quote"
        case .followUps: return "checklist"
        }
    }
}

/// Top-level Flight Deck host for the 「历史与知识」 tab in the main window.
struct MeetingKnowledgeHubView: View {
    @Bindable var appState: MeetingAppState
    let palette: PrismPalette
    @Environment(\.colorScheme) private var colorScheme
    @State private var hubSection: ListenHubSection = .pastMeetings

    private var paper: BrushedReelTokens.Palette {
        ThemeManager.shared.effectiveIsDark(systemScheme: colorScheme)
            ? BrushedReelTokens.dark
            : BrushedReelTokens.light
    }

    private var activeCoordinator: ListenSessionCoordinator? {
        appState.resolveListenHubCoordinator()
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("MEETINGS & KNOWLEDGE")
                        .font(.system(size: 10, weight: .medium))
                        .tracking(0.6)
                        .foregroundStyle(paper.tertiary)
                    Text("会议与知识")
                        .font(.system(size: 18, weight: .bold))
                        .tracking(-0.2)
                        .foregroundStyle(paper.ink)
                }

                Spacer(minLength: 8)

                HStack(spacing: 3) {
                    ForEach(ListenHubSection.visibleTabs) { sec in
                        let normalizedCurrent: ListenHubSection = (hubSection == .notesAndExport) ? .pastMeetings : hubSection
                        let selected = normalizedCurrent == sec
                        Button {
                            hubSection = sec
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: sec.symbol)
                                    .font(.system(size: 11, weight: .medium))
                                Text(sec.title)
                                    .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                            }
                            .foregroundStyle(selected ? paper.meetingAccentInk : paper.secondary)
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .background(selected ? paper.meetingAccent : Color.clear, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(3)
                .background(paper.well, in: Capsule())
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 12)

            Rectangle().fill(paper.engraveDark).frame(height: 0.5)

            if let coordinator = activeCoordinator {
                ListenHubEmbeddedContentView(
                    coordinator: coordinator,
                    section: hubSection,
                    onOpenSettings: { appState.openSettings(initialSection: .aiModel) }
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(paper.plateTop)
        .onAppear {
            applyRequestedSection()
        }
        .onChange(of: appState.requestedHubSection) { _, _ in
            applyRequestedSection()
        }
    }

    private func applyRequestedSection() {
        guard let requested = appState.requestedHubSection else { return }
        if requested == .notesAndExport {
            hubSection = .pastMeetings
            activeCoordinator?.requestedNoteSubtab = "memo"
        } else {
            hubSection = requested
        }
        appState.requestedHubSection = nil
    }
}

/// 嵌入式听窗资料与单会议三视图面板（Flight Deck 发丝卡片规范，无系统 grouped Form）。
struct ListenHubEmbeddedContentView: View {
    @Environment(\.colorScheme) private var systemColorScheme
    @Bindable var coordinator: ListenSessionCoordinator
    let section: ListenHubSection
    var onOpenSettings: () -> Void

    private var palette: PrismPalette {
        ThemeManager.shared.resolvedPalette(for: systemColorScheme)
    }

    private var paper: BrushedReelTokens.Palette {
        ThemeManager.shared.effectiveIsDark(systemScheme: systemColorScheme)
            ? BrushedReelTokens.dark
            : BrushedReelTokens.light
    }

    var body: some View {
        VStack(spacing: 0) {
            if let feedback = coordinator.exportFeedback {
                bannerRow(feedback, tint: paper.stateOk, isError: false) {
                    coordinator.exportFeedback = nil
                }
            } else if let err = coordinator.errorBanner {
                bannerRow(err, tint: paper.stateCaution, isError: true) {
                    coordinator.errorBanner = nil
                }
            }

            switch section {
            case .pastMeetings, .notesAndExport:
                HubPastMeetingsView(coordinator: coordinator, palette: palette, paper: paper)
            case .briefAndDictionary:
                HubBriefAndConfigView(coordinator: coordinator, palette: palette, paper: paper, onOpenSettings: onOpenSettings)
            case .knowledgeBase:
                HubKnowledgeBaseView(coordinator: coordinator, palette: palette, paper: paper)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func bannerRow(_ text: String, tint: Color, isError: Bool, onDismiss: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Circle().fill(tint).frame(width: 6.5, height: 6.5)
            Text(text)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isError ? tint : paper.ink)
            Spacer()
            if coordinator.lastTranscriptPatchBackup != nil, text.contains("术语纠错") {
                Button("撤销纠错") {
                    coordinator.undoLastTranscriptTermCorrection()
                }
                .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
            }
            if coordinator.lastProposalUndoBackup != nil, text.contains("已应用") {
                Button("撤销修订") {
                    coordinator.undoLastAppliedProposal()
                }
                .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
            }
            Button("关闭", action: onDismiss)
                .buttonStyle(DingPinButtonStyle(.subtle, size: .compact, palette: palette))
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 7)
        .background(tint.opacity(0.10))
        .overlay(alignment: .bottom) {
            Rectangle().fill(tint.opacity(0.25)).frame(height: 0.5)
        }
    }
}

private struct HubCard<Content: View>: View {
    let eyebrow: String?
    let title: String
    let subtitle: String?
    let paper: BrushedReelTokens.Palette
    @ViewBuilder let content: () -> Content

    init(
        eyebrow: String? = nil,
        title: String,
        subtitle: String? = nil,
        paper: BrushedReelTokens.Palette,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.eyebrow = eyebrow
        self.title = title
        self.subtitle = subtitle
        self.paper = paper
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                if let eyebrow, !eyebrow.isEmpty {
                    Text(eyebrow)
                        .font(.system(size: 10, weight: .medium))
                        .tracking(0.6)
                        .foregroundStyle(paper.tertiary)
                }
                Text(title)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(paper.ink)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(paper.secondary)
                }
            }

            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(paper.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(paper.engraveDark, lineWidth: 0.6)
        )
    }
}

// MARK: - Unified Meetings & Notes Workspace (Left Collapsible List + Center 3-View Canvas + 3-State Chat + Undo Toast)

private struct HubPastMeetingsView: View {
    @Bindable var coordinator: ListenSessionCoordinator
    let palette: PrismPalette
    let paper: BrushedReelTokens.Palette

    @State private var sidebarCollapsed: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                topSearchAndActionBar
                Rectangle().fill(paper.engraveDark).frame(height: 0.5)

                if let error = coordinator.saveError {
                    HStack(spacing: 6) {
                        Circle().fill(paper.stateCaution).frame(width: 6, height: 6)
                        Text(error).font(.system(size: 12)).foregroundStyle(paper.stateCaution).textSelection(.enabled)
                        Spacer()
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 6)
                }
                if let error = coordinator.historyError {
                    HStack(spacing: 8) {
                        Circle().fill(paper.stateAlert).frame(width: 6, height: 6)
                        Text(error).font(.system(size: 12)).foregroundStyle(paper.stateAlert).textSelection(.enabled)
                        Spacer()
                        Button("重试") { coordinator.retryHistory() }
                            .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 6)
                }

                if !coordinator.pastSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    searchResultsList
                } else {
                    splitSessionWorkspace
                }
            }

            // 软删除底部撤销 Toast（6 秒内点击一键恢复）
            if let deleted = coordinator.pendingUndoDeletedSession {
                HStack(spacing: 12) {
                    Image(systemName: "trash.slash")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                    Text("已删除「\(deleted.title)」")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Button("撤销") {
                        coordinator.undoDeletePastSession()
                    }
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(BrushedReelTokens.dark.meetingAccent)
                    .buttonStyle(.plain)

                    Button {
                        coordinator.dismissUndoDeleteToast()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white.opacity(0.65))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
                .frame(height: 38)
                .background(BrushedReelTokens.dark.stageBg, in: Capsule())
                .overlay(Capsule().strokeBorder(BrushedReelTokens.dark.stageHairline, lineWidth: 0.75))
                .padding(.bottom, 16)
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? .none : .spring(response: 0.28, dampingFraction: 0.88), value: coordinator.pendingUndoDeletedSession?.id)
        .onAppear {
            coordinator.reloadPastSessions()
        }
    }

    private var topSearchAndActionBar: some View {
        HStack(spacing: 8) {
            Button {
                withAnimation(reduceMotion ? .none : .easeInOut(duration: 0.18)) {
                    sidebarCollapsed.toggle()
                }
            } label: {
                Image(systemName: "sidebar.left")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(sidebarCollapsed ? paper.secondary : paper.meetingAccent)
                    .frame(width: 30, height: 30)
                    .background(paper.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(paper.engraveDark, lineWidth: 0.65)
                    )
            }
            .buttonStyle(.plain)
            .keyboardShortcut("\\", modifiers: [.command])
            .help("折叠 / 展开左侧会议列表（⌘\\）")

            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(paper.secondary)
                TextField("搜索所有历史会议的原话与纪要（例如：网关延迟 / 报价 / Redis）…", text: Binding(
                    get: { coordinator.pastSearchQuery },
                    set: { coordinator.searchPastMeetings($0) }
                ))
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                if !coordinator.pastSearchQuery.isEmpty {
                    Button {
                        coordinator.searchPastMeetings("")
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(paper.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(paper.surface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(paper.engraveDark, lineWidth: 0.7)
            )

            Button {
                _ = coordinator.createBlankMeetingSession()
            } label: {
                Label("新建笔记", systemImage: "square.and.pencil")
            }
            .buttonStyle(DingPinButtonStyle(.primary, size: .compact, palette: palette))
            .keyboardShortcut("n", modifiers: [.command])
            .help("新建空白会议笔记（⌘N），会前可先写议程")

            Button {
                let panel = NSOpenPanel()
                panel.canChooseFiles = true
                panel.canChooseDirectories = false
                panel.allowsMultipleSelection = false
                var types: [UTType] = [.audio, .mpeg4Movie, .wav, .mp3]
                for ext in ["m4a", "flac", "aac", "srt", "vtt"] {
                    if let t = UTType(filenameExtension: ext) { types.append(t) }
                }
                panel.allowedContentTypes = types
                panel.prompt = "导入并转写"
                if panel.runModal() == .OK {
                    coordinator.importRecordingOrSubtitleFiles(urls: panel.urls)
                }
            } label: {
                Label("导入音视频/字幕", systemImage: "waveform.badge.plus")
            }
            .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
            .help("导入本地 .m4a / .mp3 / .wav / .mp4 / .srt / .vtt 生成会议笔记")

            Button("刷新") {
                coordinator.retryHistory()
            }
            .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
    }

    private var searchResultsList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if coordinator.pastSearchHits.isEmpty {
                    Text("未找到匹配的过往发言记录。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(paper.secondary)
                        .padding(22)
                } else {
                    ForEach(Array(coordinator.pastSearchHits.enumerated()), id: \.element.id) { idx, hit in
                        if idx > 0 {
                            Rectangle().fill(paper.engraveDark).frame(height: 0.5).padding(.horizontal, 22)
                        }
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 8) {
                                Text(hit.windowTitle)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(paper.ink)
                                speakerChip(hit.speaker, isMine: hit.speaker == "我")
                                Spacer()
                                Text(formatShortDate(hit.startedAt))
                                    .font(.system(size: 11).monospacedDigit())
                                    .foregroundStyle(paper.tertiary)
                                Button("定位原文") { coordinator.openHit(hit) }
                                    .buttonStyle(DingPinButtonStyle(.subtle, size: .compact, palette: palette))
                            }
                            Text(hit.content)
                                .font(.system(size: 12.5))
                                .foregroundStyle(paper.secondary)
                                .textSelection(.enabled)
                        }
                        .padding(.horizontal, 22)
                        .padding(.vertical, 12)
                    }
                }
            }
        }
    }

    private var splitSessionWorkspace: some View {
        HStack(spacing: 0) {
            if !sidebarCollapsed {
                leftSessionSidebar
                Rectangle().fill(paper.engraveDark).frame(width: 0.6)
            }

            SingleMeetingWorkspaceDetailView(
                coordinator: coordinator,
                palette: palette,
                paper: paper,
                isPopoutWindow: false
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var leftSessionSidebar: some View {
        VStack(spacing: 0) {
            // 文件夹筛选胶囊条
            if !coordinator.availableFolders.isEmpty || coordinator.selectedFolderFilter != nil {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        folderFilterChip(label: "全部", value: nil)
                        ForEach(coordinator.availableFolders, id: \.self) { folder in
                            folderFilterChip(label: folder, value: folder)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
                Rectangle().fill(paper.engraveDark).frame(height: 0.5)
            }

            ScrollView {
                LazyVStack(spacing: 4) {
                    if coordinator.pastSessions.isEmpty && !coordinator.loadingSessions {
                        VStack(spacing: 8) {
                            Text("暂无会议记录")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(paper.secondary)
                            Button("新建空白笔记") {
                                _ = coordinator.createBlankMeetingSession()
                            }
                            .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                        }
                        .padding(.top, 32)
                    } else {
                        ForEach(coordinator.pastSessions) { sess in
                            sessionListRow(sess)
                        }

                        if coordinator.moreSessions {
                            Button("加载更多会议") { coordinator.reloadPastSessions(more: true) }
                                .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, fullWidth: true, palette: palette))
                                .disabled(coordinator.loadingSessions)
                                .padding(.top, 6)
                        }
                    }
                }
                .padding(10)
            }
        }
        .frame(width: 248)
        .background(palette.homeSidebar)
    }

    private func folderFilterChip(label: String, value: String?) -> some View {
        let active = coordinator.selectedFolderFilter == value
        return Button {
            coordinator.setFolderFilter(value)
        } label: {
            Text(label)
                .font(.system(size: 11, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? paper.meetingAccentInk : paper.secondary)
                .padding(.horizontal, 9)
                .frame(height: 22)
                .background(active ? paper.meetingAccent : paper.well, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func sessionListRow(_ sess: MeetingSessionRecord) -> some View {
        let selected = coordinator.selectedPastSessionID == sess.id
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(sess.windowTitle)
                    .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                    .foregroundStyle(paper.ink)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    Text(formatShortDate(sess.startedAt))
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(paper.tertiary)
                    if !sess.folderPath.isEmpty {
                        Text(sess.folderPath)
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(paper.meetingAccent)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(paper.meetingAccentSoft, in: Capsule())
                            .lineLimit(1)
                    }
                    if !sess.audioFilePath.isEmpty {
                        Image(systemName: "waveform")
                            .font(.system(size: 9))
                            .foregroundStyle(paper.tertiary)
                    }
                }
            }
            Spacer(minLength: 4)
            Button {
                coordinator.deletePastSession(id: sess.id)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 11))
                    .foregroundStyle(paper.tertiary)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .help("删除此会议（支持底部 Toast 撤销恢复）")
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(
            selected ? paper.surface : Color.clear,
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay {
            if selected {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(paper.meetingAccent.opacity(0.65), lineWidth: 0.9)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            coordinator.selectPastSession(sess)
        }
    }

    private func speakerChip(_ label: String, isMine: Bool) -> some View {
        let tint = isMine ? paper.stateInfo : paper.meetingAccent
        return Text(label)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(tint.opacity(0.14), in: Capsule())
    }

    private func formatShortDate(_ date: Date) -> String {
        let comps = Calendar.current.dateComponents([.month, .day, .hour, .minute], from: date)
        return String(format: "%02d-%02d %02d:%02d", comps.month ?? 1, comps.day ?? 1, comps.hour ?? 0, comps.minute ?? 0)
    }
}

// MARK: - Single Meeting Three-View Canvas (Memo / Summary / Transcript + Metadata Ribbon + 3-State Chat)

struct SingleMeetingWorkspaceDetailView: View {
    @Bindable var coordinator: ListenSessionCoordinator
    let palette: PrismPalette
    let paper: BrushedReelTokens.Palette
    let isPopoutWindow: Bool

    @State private var activeSubtab: SingleMeetingSubtab = .summary
    @State private var followUpDraft: MeetingFollowUp?
    @State private var titleDraft: String = ""
    @State private var memoDraft: String = ""
    @State private var summaryDraft: String = ""
    @State private var isEditingSummary: Bool = false
    @State private var isEditingTranscript: Bool = false
    @State private var editingRowID: Int64? = nil
    @State private var editingRowDraft: String = ""
    @State private var renamingRowID: Int64? = nil
    @State private var renamingSpeakerDraft: String = ""
    @State private var showFolderPopover: Bool = false
    @State private var folderInputDraft: String = ""
    @State private var showCustomTemplateSheet: Bool = false
    @State private var chatMode: MeetingChatDockMode = .floatingClosed
    @State private var isDodgingChatForTyping: Bool = false
    @State private var typingDodgeResetTask: Task<Void, Never>?
    @State private var quickTagDraft: String = ""
    @State private var audioPlayback = SessionAudioPlaybackController()
    @State private var pendingAudioDeletion: String?
    @Namespace private var tabPillNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func recordingControls(_ session: MeetingSessionRecord) -> some View {
        HStack(spacing: 8) {
            if audioPlayback.failed {
                Text(L10n.tr("record.playFailed", default: "无法播放录音"))
                    .foregroundStyle(paper.stateAlert)
                Button(L10n.tr("record.retry", default: "重试")) {
                    audioPlayback.load(filePath: session.audioFilePath)
                }
            } else if audioPlayback.loadedURL != nil {
                DualTrackAudioPlayerBar(playback: audioPlayback, palette: palette, paper: paper) {
                    coordinator.retranscribeSelectedSessionAudio()
                }
                .disabled(!coordinator.canModifyRecording(id: session.id))
            }
            if coordinator.isTransformingSession {
                ProgressView().controlSize(.small)
                    .accessibilityLabel(L10n.tr("record.working", default: "正在处理…"))
            }
            Button {
                audioPlayback.unload()
                coordinator.resumeListeningInSelectedSession(id: session.id)
            } label: {
                Label(L10n.tr("record.append", default: "续录"), systemImage: "record.circle")
            }
            .disabled(!coordinator.canStartRecording || coordinator.isPaused)
        }
        .confirmationDialog(L10n.tr("record.confirmDelete", default: "确定删除本场全部录音并保留文字记录？"), isPresented: Binding(
            get: { pendingAudioDeletion == session.id }, set: { if !$0 { pendingAudioDeletion = nil } }
        ), titleVisibility: .visible) {
            Button(L10n.tr("record.delete", default: "删除录音"), role: .destructive) {
                guard coordinator.selectedRecord?.id == session.id else { return }
                audioPlayback.unload()
                coordinator.deleteSelectedSessionAudioOnly()
            }
            Button(L10n.tr("record.cancel", default: "取消"), role: .cancel) {}
        }
        .onChange(of: coordinator.isTransformingSession) { _, busy in
            if !busy, !coordinator.isListening, let current = coordinator.selectedRecord {
                audioPlayback.load(filePath: current.audioFilePath)
            }
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            ZStack(alignment: .bottom) {
                if let session = coordinator.selectedRecord {
                    VStack(spacing: 0) {
                        meetingCanvasHeader(session: session)
                        Rectangle().fill(paper.engraveDark).frame(height: 0.5)

                        ScrollViewReader { proxy in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 14) {
                                ProposalDiffBannerView(
                                    proposals: coordinator.pendingProposals,
                                    currentSummary: session.summaryMarkdown,
                                    currentMemo: session.notepadText,
                                    palette: palette,
                                    paper: paper,
                                    onApply: { coordinator.resolvePendingProposal(id: $0, apply: true) },
                                    onDecline: { coordinator.resolvePendingProposal(id: $0, apply: false) }
                                )

                                recordingControls(session)

                                switch activeSubtab {
                                case .memo:
                                    memoTabView(session: session)
                                case .summary:
                                    summaryTabView(session: session)
                                case .transcript:
                                    transcriptTabView(session: session)
                                case .followUps:
                                    FollowUpBoard(coordinator: coordinator, session: session, paper: paper) {}
                                        .id(session.id)
                                }
                            }
                            .padding(.horizontal, 22)
                            .padding(.top, 16)
                            .padding(.bottom, chatMode == .rightPanelOpen ? 24 : 84)
                            .frame(maxWidth: 920, alignment: .leading)
                            .frame(maxWidth: .infinity, alignment: .center)
                        }
                        .task(id: coordinator.highlightedLine) {
                            guard let target = coordinator.highlightedLine else { return }
                            activeSubtab = .transcript
                            await Task.yield()
                            proxy.scrollTo(target, anchor: .center)
                        }
                        }
                    }

                    if chatMode != .rightPanelOpen {
                        MeetingChatFloatingDockView(
                            coordinator: coordinator,
                            mode: $chatMode,
                            isDodgingForTyping: isDodgingChatForTyping,
                            palette: palette,
                            paper: paper,
                            onPointerNearDock: {
                                typingDodgeResetTask?.cancel()
                                isDodgingChatForTyping = false
                            }
                        )
                        .padding(.horizontal, 18)
                        .padding(.bottom, 14)
                    }
                } else {
                    emptyCanvasPlaceholder
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if chatMode == .rightPanelOpen && coordinator.selectedRecord != nil {
                Rectangle().fill(paper.engraveDark).frame(width: 0.6)
                MeetingChatRightSidebarView(
                    coordinator: coordinator,
                    mode: $chatMode,
                    palette: palette,
                    paper: paper
                )
            }
        }
        .onChange(of: coordinator.selectedRecord?.id) { _, _ in
            syncDraftsFromSelectedSession()
            audioPlayback.load(filePath: coordinator.selectedRecord?.audioFilePath ?? "")
            if chatMode == .floatingOpen {
                chatMode = .floatingClosed
            }
        }
        .onChange(of: coordinator.selectedRecord?.audioFilePath) { _, nextPath in
            audioPlayback.load(filePath: nextPath ?? "")
        }
        .onChange(of: coordinator.selectedRecord?.summaryMarkdown) { _, next in
            if let next, !isEditingSummary {
                summaryDraft = next
            }
        }
        .onChange(of: coordinator.selectedRecord?.notepadText) { _, next in
            if let next, next != memoDraft {
                memoDraft = next
            }
        }
        .onChange(of: coordinator.requestedNoteSubtab) { _, req in
            applyRequestedSubtab(req)
        }
        .onAppear {
            syncDraftsFromSelectedSession()
            audioPlayback.load(filePath: coordinator.selectedRecord?.audioFilePath ?? "")
            applyRequestedSubtab(coordinator.requestedNoteSubtab)
        }
        .onDisappear {
            audioPlayback.unload()
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                let ext = url.pathExtension.lowercased()
                let supported: Set<String> = ["m4a", "mp3", "wav", "mp4", "flac", "aac", "ogg", "webm", "srt", "vtt"]
                guard supported.contains(ext) else { return }
                Task { @MainActor in
                    coordinator.importRecordingOrSubtitleFiles(urls: [url])
                }
            }
            return true
        }
        .sheet(item: $followUpDraft) { draft in
            FollowUpEditor(coordinator: coordinator, item: draft, paper: paper) {
                activeSubtab = .followUps
            }
        }
        .sheet(isPresented: $showCustomTemplateSheet) {
            CustomSummaryTemplateEditorSheet(
                palette: palette,
                paper: paper,
                autoFormatInstruction: coordinator.currentConfig.autoSummaryFormatInstruction,
                onSaveTemplate: { tpl in
                    coordinator.saveCustomSummaryTemplate(tpl)
                    coordinator.updateSelectedSessionTemplate(tpl.id)
                },
                onSaveAutoFormat: { instruction in
                    coordinator.saveAutoSummaryFormatInstruction(instruction)
                }
            )
        }
    }

    private func applyRequestedSubtab(_ req: String?) {
        guard let req else { return }
        switch req {
        case "memo": activeSubtab = .memo
        case "transcript": activeSubtab = .transcript
        case "summary": activeSubtab = .summary
        case "followUps": activeSubtab = .followUps
        default: break
        }
        coordinator.requestedNoteSubtab = nil
    }

    private func syncDraftsFromSelectedSession() {
        guard let session = coordinator.selectedRecord else { return }
        titleDraft = session.windowTitle
        memoDraft = session.notepadText
        summaryDraft = session.summaryMarkdown
        isEditingSummary = false
        isEditingTranscript = false
        editingRowID = nil
        renamingRowID = nil
        if let requested = coordinator.requestedNoteSubtab, let tab = SingleMeetingSubtab(rawValue: requested) {
            activeSubtab = tab
        } else if coordinator.highlightedLine != nil {
            activeSubtab = .transcript
        } else if session.summaryMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            activeSubtab = .memo
        } else if coordinator.requestedNoteSubtab == nil {
            activeSubtab = .summary
        }
    }

    // MARK: - Header + Metadata Ribbon + Spring 3-Tab Switcher

    private func meetingCanvasHeader(session: MeetingSessionRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                TextField("会议标题", text: $titleDraft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 19, weight: .bold))
                    .tracking(-0.3)
                    .foregroundStyle(paper.ink)
                    .onSubmit {
                        coordinator.updateSelectedSessionTitle(titleDraft)
                    }

                Spacer(minLength: 8)

                if coordinator.isTransformingSession {
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.small)
                        Text("处理中…")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(paper.secondary)
                    }
                }

                if !isPopoutWindow {
                    Button {
                        MeetingNotePopoutManager.shared.openPopout(for: session.id, coordinator: coordinator)
                    } label: {
                        Image(systemName: "rectangle.on.rectangle")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(paper.secondary)
                            .frame(width: 28, height: 28)
                            .background(paper.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(paper.engraveDark, lineWidth: 0.6)
                            )
                    }
                    .buttonStyle(.plain)
                    .help("独立小窗弹出此会议笔记（可贴靠会议软件旁）")
                }

                Menu {
                    Button {
                        coordinator.saveSelectedSessionObsidianMarkdown()
                    } label: {
                        Label("存为 Obsidian Markdown", systemImage: "square.and.arrow.down")
                    }
                    Button {
                        coordinator.copySelectedSessionMarkdown()
                    } label: {
                        Label("复制全文 Markdown", systemImage: "doc.on.doc")
                    }
                } label: {
                    Label("导出", systemImage: "square.and.arrow.up")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                Menu {
                    Button {
                        coordinator.sendHistoryChatMessage("请根据本场会议纪要、待办与速记起草一封专业简洁的会后跟进邮件。")
                        if chatMode == .floatingClosed { chatMode = .floatingOpen }
                    } label: {
                        Label("起草会后跟进邮件", systemImage: "envelope.badge")
                    }
                    Divider()
                    if !session.audioFilePath.isEmpty {
                        Button(role: .destructive) {
                            pendingAudioDeletion = session.id
                        } label: {
                            Label(L10n.tr("record.delete", default: "删除录音"), systemImage: "speaker.slash")
                        }
                        .disabled(!coordinator.canModifyRecording(id: session.id))
                    }
                    Button(role: .destructive) {
                        coordinator.deletePastSession(id: session.id)
                    } label: {
                        Label("删除本场会议", systemImage: "trash")
                    }
                    .disabled(!coordinator.canModifyRecording(id: session.id))
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "ellipsis.circle")
                            .font(.system(size: 11, weight: .semibold))
                        Text(L10n.tr("record.more", default: "更多"))
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(paper.ink)
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(paper.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(paper.engraveDark, lineWidth: 0.6)
                    )
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }

            // 元数据胶囊条（时间 · 文件夹 · 模板 · 条目数）
            HStack(spacing: 8) {
                Label(formatFullDate(session.startedAt), systemImage: "calendar")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(paper.secondary)

                Text("·").foregroundStyle(paper.tertiary)

                Button {
                    folderInputDraft = session.folderPath
                    showFolderPopover = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "folder")
                            .font(.system(size: 10.5))
                        Text(session.folderPath.isEmpty ? "归档到文件夹" : session.folderPath)
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(session.folderPath.isEmpty ? paper.secondary : paper.meetingAccent)
                    .padding(.horizontal, 8)
                    .frame(height: 22)
                    .background(session.folderPath.isEmpty ? paper.well : paper.meetingAccentSoft, in: Capsule())
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showFolderPopover) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("设置会议文件夹")
                            .font(.system(size: 12.5, weight: .semibold))
                        TextField("例如：项目/架构评审 或 客户/星河", text: $folderInputDraft)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 240)
                            .onSubmit {
                                coordinator.updateSelectedSessionFolder(folderInputDraft)
                                showFolderPopover = false
                            }
                        if !coordinator.availableFolders.isEmpty {
                            WrapFolderButtons(folders: coordinator.availableFolders, paper: paper) { picked in
                                coordinator.updateSelectedSessionFolder(picked)
                                showFolderPopover = false
                            }
                        }
                        HStack {
                            Button("移出文件夹") {
                                coordinator.updateSelectedSessionFolder("")
                                showFolderPopover = false
                            }
                            Spacer()
                            Button("保存") {
                                coordinator.updateSelectedSessionFolder(folderInputDraft)
                                showFolderPopover = false
                            }
                            .keyboardShortcut(.defaultAction)
                        }
                    }
                    .padding(14)
                }

                Text("·").foregroundStyle(paper.tertiary)

                Text("\(coordinator.selectedPastSessionTranscripts.count) 条转写")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(paper.tertiary)

                Spacer()

                // 三视图弹簧分段滑块
                HStack(spacing: 2) {
                    ForEach(SingleMeetingSubtab.allCases) { tab in
                        let selected = activeSubtab == tab
                        Button {
                            withAnimation(reduceMotion ? .none : .spring(response: 0.28, dampingFraction: 0.82)) {
                                activeSubtab = tab
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: tab.symbol)
                                    .font(.system(size: 10.5, weight: .medium))
                                Text(tab.title)
                                    .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                            }
                            .foregroundStyle(selected ? paper.ink : paper.secondary)
                            .padding(.horizontal, 10)
                            .frame(height: 26)
                            .background {
                                if selected {
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(paper.surface)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                .strokeBorder(paper.engraveDark, lineWidth: 0.6)
                                        )
                                        .matchedGeometryEffect(id: "meeting-subtab-pill", in: tabPillNamespace)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(paper.well, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 12)
        .background(paper.plateTop)
    }

    // MARK: - Subtab 1: 速记 Memo (会前议程 + 会中协作笔记 + 空笔记快捷模板芯片)

    private func memoTabView(session: MeetingSessionRecord) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HubCard(
                eyebrow: "MEMO · HUMAN + AI COLLABORATION",
                title: "本场速记与议程（支持 **加粗** 与 ### 必留重点）",
                subtitle: "会前写议程、会中记关键词；AI 生成纪要时会自动以你的速记为骨架融合转写细节，不覆盖原意。",
                paper: paper
            ) {
                TextEditor(text: $memoDraft)
                    .font(.system(size: 13.5))
                    .scrollContentBackground(.hidden)
                    .padding(12)
                    .frame(minHeight: 240)
                    .background(paper.plateTop, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(paper.engraveDark, lineWidth: 0.75)
                    )
                    .onChange(of: memoDraft) { _, updated in
                        notifyMemoTypedForChatDodge()
                        coordinator.updateSelectedSessionMemo(updated, showFeedback: false)
                    }

                HStack(spacing: 8) {
                    Text("\(memoDraft.count) 字 · 自动持久化")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(paper.tertiary)
                    Spacer()
                    Button("保存速记") {
                        coordinator.updateSelectedSessionMemo(memoDraft, showFeedback: true)
                    }
                    .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                    .keyboardShortcut("s", modifiers: [.command])

                    Button("结合转写生成纪要") {
                        coordinator.updateSelectedSessionMemo(memoDraft, showFeedback: false)
                        activeSubtab = .summary
                        coordinator.regenerateSummaryForSelectedSession(templateID: session.templateId)
                    }
                    .buttonStyle(DingPinButtonStyle(.primary, size: .compact, palette: palette))
                    .disabled(coordinator.isTransformingSession)
                }
            }

            // 空纪要时的快捷模板芯片浮层（一键选用模板出纪要）
            if session.summaryMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                HubCard(
                    eyebrow: "QUICK TEMPLATES",
                    title: "选用模板一键生成结构化纪要",
                    paper: paper
                ) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8)], spacing: 8) {
                        ForEach(coordinator.allSummaryTemplates.prefix(6)) { tpl in
                            Button {
                                coordinator.updateSelectedSessionMemo(memoDraft, showFeedback: false)
                                activeSubtab = .summary
                                coordinator.regenerateSummaryForSelectedSession(templateID: tpl.id)
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(tpl.name)
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundStyle(paper.ink)
                                    Text(tpl.summary.isEmpty ? "自定义章节结构" : tpl.summary)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(paper.secondary)
                                        .lineLimit(2)
                                }
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(paper.plateTop, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(paper.engraveDark, lineWidth: 0.65)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            if coordinator.isListening && session.id == coordinator.currentSessionID {
                HubCard(eyebrow: "TIMELINE MARKER", title: "在实时时间轴插入标记", paper: paper) {
                    HStack(spacing: 8) {
                        TextField("输入关键节点标记并回车…", text: $quickTagDraft)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5))
                            .padding(.horizontal, 10)
                            .frame(height: 34)
                            .background(paper.plateTop, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(paper.engraveDark, lineWidth: 0.75)
                            )
                            .onSubmit {
                                coordinator.addManualNote(quickTagDraft)
                                quickTagDraft = ""
                            }
                        Button("记录") {
                            coordinator.addManualNote(quickTagDraft)
                            quickTagDraft = ""
                        }
                        .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                        .disabled(quickTagDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
    }

    // MARK: - Subtab 2: 纪要 Summary (模板切换 + 重新生成 + 更精简/更详细 + 可编辑 Markdown)

    private func summaryTabView(session: MeetingSessionRecord) -> some View {
        let currentTemplate = coordinator.currentConfig.resolvedSummaryTemplate(id: session.templateId)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Menu {
                    ForEach(coordinator.allSummaryTemplates) { tpl in
                        Button {
                            coordinator.updateSelectedSessionTemplate(tpl.id)
                        } label: {
                            HStack {
                                Text(tpl.name)
                                if tpl.id == currentTemplate.id {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                    Divider()
                    Button {
                        showCustomTemplateSheet = true
                    } label: {
                        Label("新建自定义模板 / 配置自动排版…", systemImage: "slider.horizontal.3")
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "doc.text")
                            .font(.system(size: 11))
                            .foregroundStyle(paper.meetingAccent)
                        Text("模板：\(currentTemplate.name)")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(paper.ink)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(paper.tertiary)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(paper.surface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(paper.engraveDark, lineWidth: 0.65)
                    )
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                Button {
                    coordinator.regenerateSummaryForSelectedSession(templateID: currentTemplate.id)
                } label: {
                    Label(session.summaryMarkdown.isEmpty ? "生成纪要" : "按模板重新生成", systemImage: "arrow.clockwise")
                }
                .buttonStyle(DingPinButtonStyle(.primary, size: .compact, palette: palette))
                .disabled(coordinator.isTransformingSession)

                if !session.summaryMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button("更精简") {
                        coordinator.adjustSelectedSessionSummary(.shorter)
                    }
                    .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                    .disabled(coordinator.isTransformingSession)

                    Button("更详细") {
                        coordinator.adjustSelectedSessionSummary(.longer)
                    }
                    .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                    .disabled(coordinator.isTransformingSession)
                }

                Spacer()

                Button(isEditingSummary ? "完成预览" : "编辑纪要") {
                    if isEditingSummary {
                        coordinator.updateSelectedSessionSummary(summaryDraft, showFeedback: true)
                    } else {
                        summaryDraft = session.summaryMarkdown
                    }
                    isEditingSummary.toggle()
                }
                .buttonStyle(DingPinButtonStyle(.subtle, size: .compact, palette: palette))
            }

            HubCard(
                eyebrow: "STRUCTURED SUMMARY",
                title: currentTemplate.name,
                subtitle: currentTemplate.summary.isEmpty ? nil : currentTemplate.summary,
                paper: paper
            ) {
                if isEditingSummary {
                    TextEditor(text: $summaryDraft)
                        .font(.system(size: 13, design: .monospaced))
                        .scrollContentBackground(.hidden)
                        .padding(10)
                        .frame(minHeight: 300)
                        .background(paper.plateTop, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(paper.meetingAccent.opacity(0.6), lineWidth: 0.9)
                        )
                    HStack {
                        Spacer()
                        Button("取消") {
                            summaryDraft = session.summaryMarkdown
                            isEditingSummary = false
                        }
                        .buttonStyle(DingPinButtonStyle(.subtle, size: .compact, palette: palette))
                        Button("保存修改") {
                            coordinator.updateSelectedSessionSummary(summaryDraft, showFeedback: true)
                            isEditingSummary = false
                        }
                        .buttonStyle(DingPinButtonStyle(.primary, size: .compact, palette: palette))
                        .keyboardShortcut("s", modifiers: [.command])
                    }
                } else if session.summaryMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("这场会议尚未生成结构化纪要。")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(paper.secondary)
                        Text("上方可任选场景模板（标准会议 / 1:1 / 技术方案 TDR / 需求规划 / 面试复盘），自动融合你的速记与完整转写。")
                            .font(.system(size: 12))
                            .foregroundStyle(paper.tertiary)
                    }
                    .padding(.vertical, 12)
                } else {
                    MarkdownRichTextView(markdown: session.summaryMarkdown, ivoryInk: paper.ink, fontSize: 13)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    // MARK: - Subtab 3: 转写 Transcript (可编辑模式 + 局部改人 + RFC 6902 保结构术语纠错)

    private func transcriptTabView(session: MeetingSessionRecord) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Button {
                    isEditingTranscript.toggle()
                    if !isEditingTranscript {
                        editingRowID = nil
                        renamingRowID = nil
                    }
                } label: {
                    Label(isEditingTranscript ? "退出编辑" : "编辑转写", systemImage: isEditingTranscript ? "checkmark" : "pencil")
                }
                .buttonStyle(DingPinButtonStyle(isEditingTranscript ? .primary : .secondary, size: .compact, palette: palette))

                Button {
                    coordinator.runTranscriptTermCorrectionForSelectedSession()
                } label: {
                    Label("AI 术语纠错", systemImage: "wand.and.stars")
                }
                .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                .disabled(coordinator.isTransformingSession || coordinator.selectedPastSessionTranscripts.isEmpty)
                .help("基于 RFC 6902 保结构补丁与个人专有名词词典校对错别字，100% 保留说话人与时间戳")

                if let backup = coordinator.lastTranscriptPatchBackup, backup.sessionId == session.id {
                    Button("撤销纠错 (\(backup.count))") {
                        coordinator.undoLastTranscriptTermCorrection()
                    }
                    .buttonStyle(DingPinButtonStyle(.subtle, size: .compact, palette: palette))
                }

                Spacer()

                if coordinator.lineOffset > 0 {
                    Button("上一页") { coordinator.pageLines(back: true) }
                        .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                }
                if coordinator.moreLines {
                    Button("下一页") { coordinator.pageLines(back: false) }
                        .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                }
            }

            HubCard(
                eyebrow: "DUAL-TRACK TRANSCRIPT",
                title: "双轨对话原话",
                subtitle: isEditingTranscript ? "点击任意条目修改文本、重分配发言人或删除误识片段，修改实时同步本地全文检索。" : nil,
                paper: paper
            ) {
                if coordinator.loadingLines {
                    ProgressView().controlSize(.small).padding(.vertical, 8)
                } else if coordinator.selectedPastSessionTranscripts.isEmpty {
                    Text("该场会议暂无入库语音转写条目。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(paper.secondary)
                } else {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(coordinator.selectedPastSessionTranscripts.enumerated()), id: \.element.id) { idx, row in
                            if idx > 0 {
                                Rectangle().fill(paper.engraveDark).frame(height: 0.5)
                            }
                            transcriptRowView(row).id(row.id)
                        }
                    }
                }
            }
        }
    }

    private func transcriptRowView(_ row: TranscriptEntry) -> some View {
        let isEditingThis = isEditingTranscript && row.dbRowID != nil && editingRowID == row.dbRowID
        let isRenamingThis = row.dbRowID != nil && renamingRowID == row.dbRowID

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                Menu {
                    Button(followText("add")) { startFollowUp(row, kind: .task) }
                    Button(followText("decision")) { startFollowUp(row, kind: .decision) }
                } label: { Image(systemName: "plus.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help(followText("add"))
                Button {
                    if audioPlayback.loadedURL != nil {
                        audioPlayback.seek(to: row.elapsedSeconds, autoPlay: true)
                    }
                } label: {
                    HStack(spacing: 3) {
                        if audioPlayback.loadedURL != nil {
                            Image(systemName: "play.fill")
                                .font(.system(size: 7.5))
                                .foregroundStyle(paper.meetingAccent)
                        }
                        Text(row.formattedElapsedTime)
                            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(audioPlayback.loadedURL != nil ? paper.meetingAccent : paper.tertiary)
                    }
                    .frame(width: 52, alignment: .leading)
                }
                .buttonStyle(.plain)
                .help(audioPlayback.loadedURL != nil ? "点击跳转到 \(row.formattedElapsedTime) 播放原声" : "该条转写时间戳")

                Menu {
                    Button("设为「我」（麦克风）") {
                        if let rid = row.dbRowID {
                            coordinator.reassignPersistedTranscriptSpeaker(rowID: rid, speaker: .mic, displayName: nil)
                        }
                    }
                    Button("设为「对方」（仅此条）") {
                        if let rid = row.dbRowID {
                            coordinator.reassignPersistedTranscriptSpeaker(rowID: rid, speaker: .window, displayName: nil)
                        }
                    }
                    Button("设为「标记」") {
                        if let rid = row.dbRowID {
                            coordinator.reassignPersistedTranscriptSpeaker(rowID: rid, speaker: .note, displayName: nil)
                        }
                    }
                    Divider()
                    Button("自定义发言人姓名…") {
                        if let rid = row.dbRowID {
                            renamingRowID = rid
                            renamingSpeakerDraft = row.speakerName ?? ""
                        }
                    }
                } label: {
                    speakerChip(row.resolvedSpeakerLabel, isMine: row.speaker == .mic)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                if isEditingThis, let rid = row.dbRowID {
                    VStack(alignment: .leading, spacing: 6) {
                        TextField("编辑转写文本", text: $editingRowDraft, axis: .vertical)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5))
                            .padding(8)
                            .background(paper.plateTop, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(paper.meetingAccent, lineWidth: 0.9)
                            )
                        HStack(spacing: 6) {
                            Button("保存") {
                                coordinator.updatePersistedTranscriptLine(rowID: rid, newText: editingRowDraft)
                                editingRowID = nil
                            }
                            .buttonStyle(DingPinButtonStyle(.primary, size: .compact, palette: palette))
                            Button("取消") {
                                editingRowID = nil
                            }
                            .buttonStyle(DingPinButtonStyle(.subtle, size: .compact, palette: palette))
                        }
                    }
                } else {
                    Text(row.text)
                        .font(.system(size: 12.5))
                        .foregroundStyle(paper.ink)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                if isEditingTranscript, let rid = row.dbRowID, !isEditingThis {
                    HStack(spacing: 4) {
                        Button {
                            editingRowID = rid
                            editingRowDraft = row.text
                        } label: {
                            Image(systemName: "pencil")
                                .font(.system(size: 10.5))
                                .foregroundStyle(paper.secondary)
                                .frame(width: 22, height: 22)
                        }
                        .buttonStyle(.plain)
                        .help("修改该句文本")

                        Button {
                            coordinator.deletePersistedTranscriptLine(rowID: rid)
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 10.5))
                                .foregroundStyle(paper.stateAlert.opacity(0.85))
                                .frame(width: 22, height: 22)
                        }
                        .buttonStyle(.plain)
                        .help("删除该句转写")
                    }
                }
            }

            if isRenamingThis, let rid = row.dbRowID {
                HStack(spacing: 8) {
                    Spacer().frame(width: 44)
                    TextField("输入发言人姓名（如：张伟）", text: $renamingSpeakerDraft)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .padding(.horizontal, 8)
                        .frame(width: 170, height: 26)
                        .background(paper.plateTop, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(paper.engraveDark, lineWidth: 0.7)
                        )
                    Button("仅此条") {
                        coordinator.reassignPersistedTranscriptSpeaker(
                            rowID: rid,
                            speaker: .window,
                            displayName: renamingSpeakerDraft,
                            applyToAllMatchingCluster: false
                        )
                        renamingRowID = nil
                    }
                    .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))

                    if row.speakerClusterID != nil {
                        Button("应用到同声纹全部") {
                            coordinator.reassignPersistedTranscriptSpeaker(
                                rowID: rid,
                                speaker: .window,
                                displayName: renamingSpeakerDraft,
                                applyToAllMatchingCluster: true
                            )
                            renamingRowID = nil
                        }
                        .buttonStyle(DingPinButtonStyle(.primary, size: .compact, palette: palette))
                    }

                    Button("取消") { renamingRowID = nil }
                        .buttonStyle(DingPinButtonStyle(.subtle, size: .compact, palette: palette))
                }
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 6)
        .background(
            row.id == coordinator.highlightedLine
                ? paper.stateCaution.opacity(0.18)
                : Color.clear,
            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
        )
    }

    private func startFollowUp(_ row: TranscriptEntry, kind: MeetingFollowUp.Kind) {
        guard let session = coordinator.selectedRecord else { return }
        coordinator.historyOperation({ store in
            try MeetingFollowUp(sessionID: session.id, kind: kind, title: row.text,
                                sources: store.evidence(sessionID: session.id, entries: [row]),
                                mine: row.speaker != .window, timeZoneID: store.meetingTimeZone(session.id).identifier,
                                createdAt: session.startedAt.addingTimeInterval(row.elapsedSeconds))
        }) { result in
            guard session.id == coordinator.selectedRecord?.id else { return }
            do { followUpDraft = try result.get() } catch { coordinator.historyError = error.localizedDescription }
        }
    }

    private var emptyCanvasPlaceholder: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("选择或新建一场会议")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(paper.ink)
            Text("在左侧点击任意历史会议，或按 ⌘N 新建空白笔记；你可以在同一画布内自由切换「速记 / 纪要 / 转写」、选用模板重生成、一键术语纠错，或在底部直接向 AI 追问。")
                .font(.system(size: 12.5))
                .foregroundStyle(paper.secondary)
                .frame(maxWidth: 460, alignment: .leading)
            Button("新建空白笔记 (⌘N)") {
                _ = coordinator.createBlankMeetingSession()
            }
            .buttonStyle(DingPinButtonStyle(.primary, size: .regular, palette: palette))
            .padding(.top, 4)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func notifyMemoTypedForChatDodge() {
        guard chatMode == .floatingClosed else { return }
        isDodgingChatForTyping = true
        typingDodgeResetTask?.cancel()
        typingDodgeResetTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1200))
            guard !Task.isCancelled else { return }
            isDodgingChatForTyping = false
        }
    }

    private func speakerChip(_ label: String, isMine: Bool) -> some View {
        let tint = isMine ? paper.stateInfo : paper.meetingAccent
        return Text(label)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(tint.opacity(0.14), in: Capsule())
    }

    private func formatFullDate(_ date: Date) -> String {
        let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return String(
            format: "%04d-%02d-%02d %02d:%02d",
            comps.year ?? 2026,
            comps.month ?? 1,
            comps.day ?? 1,
            comps.hour ?? 0,
            comps.minute ?? 0
        )
    }
}

private struct WrapFolderButtons: View {
    let folders: [String]
    let paper: BrushedReelTokens.Palette
    var onPick: (String) -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 6)], alignment: .leading, spacing: 6) {
            ForEach(folders.prefix(12), id: \.self) { folder in
                Button(folder) { onPick(folder) }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(paper.ink)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(paper.well, in: Capsule())
                    .buttonStyle(.plain)
            }
        }
        .frame(width: 240)
    }
}

private struct CustomSummaryTemplateEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    let palette: PrismPalette
    let paper: BrushedReelTokens.Palette
    let autoFormatInstruction: String
    var onSaveTemplate: (SummaryTemplate) -> Void
    var onSaveAutoFormat: (String) -> Void

    @State private var name: String = ""
    @State private var summary: String = ""
    @State private var sectionsRaw: String = "核心结论 | 本场已拍板的事项\n行动项 | 责任人与截止日期\n待确认 | 遗留风险与问题"
    @State private var autoDirectiveDraft: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("自定义纪要模板与自动排版")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(paper.ink)

            VStack(alignment: .leading, spacing: 6) {
                Text("新建结构化模板")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(paper.secondary)
                TextField("模板名称（如：客户周报评审）", text: $name)
                    .textFieldStyle(.roundedBorder)
                TextField("简要说明（选填）", text: $summary)
                    .textFieldStyle(.roundedBorder)
                Text("章节清单（每行一条，格式：`章节标题 | 说明`）")
                    .font(.system(size: 11))
                    .foregroundStyle(paper.tertiary)
                TextEditor(text: $sectionsRaw)
                    .font(.system(size: 12, design: .monospaced))
                    .frame(height: 110)
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(paper.engraveDark, lineWidth: 0.7))
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                Text("自定义「自动（智能排版）」风格指令（选填）")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(paper.secondary)
                TextEditor(text: $autoDirectiveDraft)
                    .font(.system(size: 12))
                    .frame(height: 68)
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(paper.engraveDark, lineWidth: 0.7))
            }

            HStack {
                Button("取消") { dismiss() }
                    .buttonStyle(DingPinButtonStyle(.subtle, size: .regular, palette: palette))
                Spacer()
                Button("仅保存自动排版") {
                    onSaveAutoFormat(autoDirectiveDraft)
                    dismiss()
                }
                .buttonStyle(DingPinButtonStyle(.secondary, size: .regular, palette: palette))
                Button("保存新模板") {
                    let parsedSections = sectionsRaw
                        .components(separatedBy: .newlines)
                        .compactMap { line -> SummaryTemplateSection? in
                            let clean = line.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !clean.isEmpty else { return nil }
                            let parts = clean.split(separator: "|", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                            return SummaryTemplateSection(
                                title: parts[0],
                                description: parts.count > 1 ? parts[1] : ""
                            )
                        }
                    if !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        onSaveTemplate(SummaryTemplate(name: name, summary: summary, sections: parsedSections, isBuiltIn: false))
                    }
                    if autoDirectiveDraft != autoFormatInstruction {
                        onSaveAutoFormat(autoDirectiveDraft)
                    }
                    dismiss()
                }
                .buttonStyle(DingPinButtonStyle(.primary, size: .regular, palette: palette))
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear {
            autoDirectiveDraft = autoFormatInstruction
        }
    }
}

// MARK: - Pre-Meeting Brief & Dictionary

private struct HubBriefAndConfigView: View {
    @Bindable var coordinator: ListenSessionCoordinator
    let palette: PrismPalette
    let paper: BrushedReelTokens.Palette
    var onOpenSettings: () -> Void

    @State private var briefDraft: String = ""
    @State private var dictInput: String = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HubCard(
                    eyebrow: "ACTIVE ENGINE",
                    title: "当前推理与语音配置",
                    paper: paper
                ) {
                    HStack(spacing: 12) {
                        HStack(spacing: 6) {
                            Circle().fill(paper.stateOk).frame(width: 7, height: 7)
                            Text("当前引擎：\(coordinator.activeEngineBadge)")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(paper.ink)
                        }
                        Spacer()
                        Button("前往模型与语音设置…", action: onOpenSettings)
                            .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                    }
                }

                HubCard(
                    eyebrow: "PRE-MEETING BRIEF",
                    title: "会前背景卡（最多 8,000 字）",
                    subtitle: "粘贴面试简历要点、项目架构背景、客户名单或报价红线，AI 每次作答都会优先参考。",
                    paper: paper
                ) {
                    TextEditor(text: $briefDraft)
                        .font(.system(size: 12.5))
                        .scrollContentBackground(.hidden)
                        .padding(10)
                        .frame(minHeight: 130)
                        .background(paper.plateTop, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(paper.engraveDark, lineWidth: 0.75)
                        )
                        .onChange(of: briefDraft) { _, newValue in
                            if newValue.count > 8000 {
                                briefDraft = String(newValue.prefix(8000))
                            }
                        }

                    HStack(spacing: 8) {
                        Text("\(briefDraft.count) / 8000 字")
                            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(paper.tertiary)
                        Spacer()
                        Button("清空") {
                            briefDraft = ""
                            coordinator.savePreBriefNotes("")
                        }
                        .buttonStyle(DingPinButtonStyle(.subtle, size: .compact, palette: palette))
                        Button("保存背景卡") {
                            coordinator.savePreBriefNotes(briefDraft)
                        }
                        .buttonStyle(DingPinButtonStyle(.primary, size: .compact, palette: palette))
                    }
                }

                HubCard(
                    eyebrow: "CUSTOM DICTIONARY",
                    title: "个人专有名词热词",
                    subtitle: "添加项目代号、类名、人名或专业缩写，同步用于语音识别与会后 AI 术语纠错。",
                    paper: paper
                ) {
                    HStack(spacing: 8) {
                        TextField("输入术语或人名（逗号 / 空格分隔）…", text: $dictInput)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5))
                            .padding(.horizontal, 10)
                            .frame(height: 34)
                            .background(paper.plateTop, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(paper.engraveDark, lineWidth: 0.75)
                            )
                            .onSubmit {
                                coordinator.addDictionaryTerms(rawInput: dictInput)
                                dictInput = ""
                            }

                        Button("添加词条") {
                            coordinator.addDictionaryTerms(rawInput: dictInput)
                            dictInput = ""
                        }
                        .buttonStyle(DingPinButtonStyle(.primary, size: .compact, palette: palette))
                        .disabled(dictInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    if !coordinator.customDictionaryTerms.isEmpty {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 6)], alignment: .leading, spacing: 6) {
                            ForEach(coordinator.customDictionaryTerms, id: \.self) { term in
                                HStack(spacing: 5) {
                                    Text(term)
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundStyle(paper.ink)
                                        .lineLimit(1)
                                    Button {
                                        coordinator.removeDictionaryTerm(term)
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.system(size: 8.5, weight: .bold))
                                            .foregroundStyle(paper.secondary)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(paper.well, in: Capsule())
                                .overlay(Capsule().strokeBorder(paper.engraveDark, lineWidth: 0.5))
                            }
                        }
                    }
                }
            }
            .padding(22)
            .frame(maxWidth: 920, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .onAppear {
            briefDraft = coordinator.preBriefNotes
        }
    }
}

// MARK: - Local Knowledge Base

private struct HubKnowledgeBaseView: View {
    @Bindable var coordinator: ListenSessionCoordinator
    let palette: PrismPalette
    let paper: BrushedReelTokens.Palette
    @State private var pasteTitle: String = ""
    @State private var pasteContent: String = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HubCard(
                    eyebrow: "LOCAL SQLITE FTS5",
                    title: "导入本地资料库",
                    subtitle: "完全在本地建立中英文全文索引，开会或实时解答时自动检索引用，文件不会离开本机。",
                    paper: paper
                ) {
                    HStack {
                        Button {
                            let panel = NSOpenPanel()
                            panel.canChooseFiles = true
                            panel.canChooseDirectories = false
                            panel.allowsMultipleSelection = true
                            var types: [UTType] = [.pdf, .plainText, .sourceCode]
                            if let md = UTType(filenameExtension: "md") {
                                types.append(md)
                            }
                            panel.allowedContentTypes = types
                            panel.prompt = "导入并建立索引"
                            if panel.runModal() == .OK {
                                coordinator.importKnowledgeFiles(urls: panel.urls)
                            }
                        } label: {
                            Label("导入 PDF / Markdown / TXT / 代码文件…", systemImage: "doc.badge.plus")
                        }
                        .buttonStyle(DingPinButtonStyle(.primary, size: .regular, palette: palette))
                        Spacer()
                    }

                    Rectangle().fill(paper.engraveDark).frame(height: 0.5)

                    TextField("或直接粘贴文本标题（如：个人简历 / 产品白皮书）", text: $pasteTitle)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                        .padding(.horizontal, 10)
                        .frame(height: 34)
                        .background(paper.plateTop, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(paper.engraveDark, lineWidth: 0.75)
                        )

                    TextEditor(text: $pasteContent)
                        .font(.system(size: 12.5))
                        .scrollContentBackground(.hidden)
                        .padding(10)
                        .frame(height: 96)
                        .background(paper.plateTop, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(paper.engraveDark, lineWidth: 0.75)
                        )

                    HStack {
                        Spacer()
                        Button("建立文本索引") {
                            coordinator.importPastedKnowledge(title: pasteTitle, content: pasteContent)
                            pasteTitle = ""
                            pasteContent = ""
                        }
                        .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                        .disabled(pasteContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                HubCard(
                    eyebrow: "INDEXED SOURCES",
                    title: "已建立索引的本地资料（\(coordinator.knowledgeSources.count)）",
                    paper: paper
                ) {
                    if coordinator.knowledgeSources.isEmpty {
                        Text("暂无本地资料。导入后在开会 / 实时解答提问时会自动匹配引用出处。")
                            .font(.system(size: 12.5))
                            .foregroundStyle(paper.secondary)
                    } else {
                        VStack(spacing: 0) {
                            ForEach(Array(coordinator.knowledgeSources.enumerated()), id: \.element.id) { idx, src in
                                if idx > 0 {
                                    Rectangle().fill(paper.engraveDark).frame(height: 0.5)
                                }
                                HStack(spacing: 10) {
                                    Image(systemName: src.kind == "pdf" ? "doc.richtext" : "doc.text")
                                        .font(.system(size: 14, weight: .medium))
                                        .foregroundStyle(paper.meetingAccent)
                                        .frame(width: 24)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(src.title)
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(paper.ink)
                                        Text("\(src.chunkCount) 个段落分块 · \(src.filePath)")
                                            .font(.system(size: 11).monospacedDigit())
                                            .foregroundStyle(paper.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Button {
                                        coordinator.deleteKnowledgeSource(id: src.id)
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.system(size: 12))
                                            .foregroundStyle(paper.secondary)
                                            .frame(width: 28, height: 28)
                                    }
                                    .buttonStyle(.plain)
                                    .help("从知识库中删除此文件索引")
                                }
                                .padding(.vertical, 9)
                            }
                        }
                    }
                }
            }
            .padding(22)
            .frame(maxWidth: 920, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }
}
