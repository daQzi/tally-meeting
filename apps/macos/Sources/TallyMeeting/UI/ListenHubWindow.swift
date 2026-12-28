import AppKit
import SwiftUI
import TallyMeetingCore
import TallySharedUI
import UniformTypeIdentifiers

public enum ListenHubSection: String, CaseIterable, Identifiable {
    case pastMeetings
    case briefAndDictionary
    case knowledgeBase
    case notesAndExport

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .pastMeetings: return "历史纪要"
        case .briefAndDictionary: return "背景卡与热词"
        case .knowledgeBase: return "本地知识库"
        case .notesAndExport: return "速记与导出"
        }
    }

    public var symbol: String {
        switch self {
        case .pastMeetings: return "clock.arrow.circlepath"
        case .briefAndDictionary: return "person.text.rectangle"
        case .knowledgeBase: return "books.vertical"
        case .notesAndExport: return "note.text"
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
            // Compact Flight Deck sub-header with capsule section tabs
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("KNOWLEDGE & ARCHIVE")
                        .font(.system(size: 10, weight: .medium))
                        .tracking(0.6)
                        .foregroundStyle(paper.tertiary)
                    Text("历史与知识")
                        .font(.system(size: 18, weight: .bold))
                        .tracking(-0.2)
                        .foregroundStyle(paper.ink)
                }

                Spacer(minLength: 8)

                HStack(spacing: 3) {
                    ForEach(ListenHubSection.allCases) { sec in
                        let selected = hubSection == sec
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
            .padding(.vertical, 14)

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
            if let requested = appState.requestedHubSection {
                hubSection = requested
                appState.requestedHubSection = nil
            }
        }
        .onChange(of: appState.requestedHubSection) { _, next in
            if let next {
                hubSection = next
                appState.requestedHubSection = nil
            }
        }
    }
}

/// 嵌入式听窗资料与历史面板（Flight Deck 发丝卡片规范，无系统 grouped Form）。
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
            case .notesAndExport:
                HubNotesAndExportView(coordinator: coordinator, palette: palette, paper: paper)
            case .briefAndDictionary:
                HubBriefAndConfigView(coordinator: coordinator, palette: palette, paper: paper, onOpenSettings: onOpenSettings)
            case .knowledgeBase:
                HubKnowledgeBaseView(coordinator: coordinator, palette: palette, paper: paper)
            case .pastMeetings:
                HubPastMeetingsView(coordinator: coordinator, palette: palette, paper: paper)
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
            Button("关闭", action: onDismiss)
                .buttonStyle(DingPinButtonStyle(.subtle, size: .compact, palette: palette))
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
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

private struct HubNotesAndExportView: View {
    @Bindable var coordinator: ListenSessionCoordinator
    let palette: PrismPalette
    let paper: BrushedReelTokens.Palette
    @State private var quickTagDraft: String = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HubCard(
                    eyebrow: "NOTEPAD",
                    title: "本场随手速记",
                    subtitle: "随时写下会议关键决策与思路，AI 生成回答、跟进邮件及导出 Obsidian 笔记时自动合并。",
                    paper: paper
                ) {
                    TextEditor(text: $coordinator.userNotepadText)
                        .font(.system(size: 13))
                        .scrollContentBackground(.hidden)
                        .padding(10)
                        .frame(minHeight: 170)
                        .background(paper.plateTop, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(paper.engraveDark, lineWidth: 0.75)
                        )

                    HStack(spacing: 8) {
                        TextField("在时间轴插入一条【标记】备注并回车…", text: $quickTagDraft)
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

                        Button("记录到时间轴") {
                            coordinator.addManualNote(quickTagDraft)
                            quickTagDraft = ""
                        }
                        .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                        .disabled(quickTagDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                HubCard(
                    eyebrow: "EXPORT & SHARE",
                    title: "会议成果归档与分享",
                    subtitle: "一键导出带 Frontmatter 的 Obsidian 笔记、复制 Markdown 或推送至飞书 / 企微 / Slack Webhook。",
                    paper: paper
                ) {
                    HStack(spacing: 8) {
                        Button {
                            coordinator.saveObsidianMarkdownToDisk()
                        } label: {
                            Label("存为 Obsidian Markdown", systemImage: "square.and.arrow.down")
                        }
                        .buttonStyle(DingPinButtonStyle(.primary, size: .regular, palette: palette))

                        Button {
                            coordinator.copyMarkdownNoteToPasteboard()
                        } label: {
                            Label("复制全文 Markdown", systemImage: "doc.on.doc")
                        }
                        .buttonStyle(DingPinButtonStyle(.secondary, size: .regular, palette: palette))

                        Button {
                            coordinator.triggerQuickAction(.draftFollowUpEmail)
                        } label: {
                            Label("生成跟进邮件", systemImage: "envelope.badge")
                        }
                        .buttonStyle(DingPinButtonStyle(.secondary, size: .regular, palette: palette))

                        Button {
                            coordinator.pushSummaryToWebhook()
                        } label: {
                            if coordinator.isPushingWebhook {
                                ProgressView().controlSize(.small)
                            } else {
                                Label("推送 Webhook", systemImage: "paperplane")
                            }
                        }
                        .buttonStyle(DingPinButtonStyle(.secondary, size: .regular, palette: palette))
                        .disabled(coordinator.isPushingWebhook)
                    }
                }
            }
            .padding(22)
            .frame(maxWidth: 920, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }
}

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
                    subtitle: "添加项目代号、类名、人名或专业缩写，同步注入语音识别提示以提升准确度。",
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

private struct HubPastMeetingsView: View {
    @Bindable var coordinator: ListenSessionCoordinator
    let palette: PrismPalette
    let paper: BrushedReelTokens.Palette

    var body: some View {
        VStack(spacing: 0) {
            // Search strip
            HStack(spacing: 8) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(paper.secondary)
                    TextField("搜索所有历史会议的原话（例如：网关延迟 / 报价 / Redis）…", text: Binding(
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
                .frame(height: 34)
                .background(paper.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(paper.engraveDark, lineWidth: 0.75)
                )

                Button("刷新") {
                    coordinator.retryHistory()
                }
                .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 12)

            Rectangle().fill(paper.engraveDark).frame(height: 0.5)

            if let error = coordinator.saveError {
                HStack(spacing: 6) {
                    Circle().fill(paper.stateCaution).frame(width: 6, height: 6)
                    Text(error).font(.system(size: 12)).foregroundStyle(paper.stateCaution).textSelection(.enabled)
                    Spacer()
                }
                .padding(.horizontal, 22)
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
                .padding(.horizontal, 22)
                .padding(.vertical, 6)
            }
            if coordinator.loadingLines || coordinator.loadingSessions {
                ProgressView().controlSize(.small).padding(.vertical, 6)
            }

            if !coordinator.pastSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                searchResultsList
            } else {
                splitSessionBrowser
            }
        }
        .onAppear {
            coordinator.reloadPastSessions()
        }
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
                                Text(formatDate(hit.startedAt))
                                    .font(.system(size: 11).monospacedDigit())
                                    .foregroundStyle(paper.tertiary)
                                Button("查看原文") { coordinator.openHit(hit) }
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

    private var splitSessionBrowser: some View {
        HStack(spacing: 0) {
            // Left session list
            ScrollView {
                LazyVStack(spacing: 4) {
                    if coordinator.pastSessions.isEmpty {
                        Text("暂无历史会议")
                            .font(.system(size: 12))
                            .foregroundStyle(paper.secondary)
                            .padding(.top, 28)
                    } else {
                        ForEach(coordinator.pastSessions) { sess in
                            let selected = coordinator.selectedPastSessionID == sess.id
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(sess.windowTitle)
                                        .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                                        .foregroundStyle(paper.ink)
                                        .lineLimit(1)
                                    Text(formatDate(sess.startedAt))
                                        .font(.system(size: 10.5).monospacedDigit())
                                        .foregroundStyle(paper.tertiary)
                                }
                                Spacer(minLength: 4)
                                Button {
                                    coordinator.deletePastSession(id: sess.id)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 11))
                                        .foregroundStyle(paper.tertiary)
                                }
                                .buttonStyle(.plain)
                                .help("删除该场历史会议与转写数据")
                            }
                            .padding(.horizontal, 12)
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

                        if coordinator.moreSessions {
                            Button("加载更多会议") { coordinator.reloadPastSessions(more: true) }
                                .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, fullWidth: true, palette: palette))
                                .disabled(coordinator.loadingSessions)
                                .padding(.top, 6)
                        }
                    }
                }
                .padding(12)
            }
            .frame(width: 248)
            .background(palette.homeSidebar)

            Rectangle().fill(paper.engraveDark).frame(width: 0.6)

            // Right session transcript & summary detail
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if let session = coordinator.selectedRecord {
                        HStack(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("SESSION RECORD")
                                    .font(.system(size: 10, weight: .medium))
                                    .tracking(0.6)
                                    .foregroundStyle(paper.tertiary)
                                Text(session.windowTitle)
                                    .font(.system(size: 17, weight: .bold))
                                    .foregroundStyle(paper.ink)
                            }
                            Spacer()
                            Text(formatDate(session.startedAt))
                                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                                .foregroundStyle(paper.tertiary)
                        }

                        if !session.notepadText.isEmpty {
                            HubCard(eyebrow: "NOTEPAD", title: "随手速记", paper: paper) {
                                Text(session.notepadText)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(paper.ink)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }

                        if !session.summaryMarkdown.isEmpty {
                            HubCard(eyebrow: "AI SUMMARY", title: "最后一次 AI 结论", paper: paper) {
                                MarkdownRichTextView(markdown: session.summaryMarkdown, ivoryInk: paper.ink, fontSize: 12.5)
                            }
                        }

                        HubCard(eyebrow: "TRANSCRIPT", title: "双轨对话原话", paper: paper) {
                            if coordinator.lineOffset > 0 {
                                Button("上一页") { coordinator.pageLines(back: true) }
                                    .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                            }

                            if coordinator.selectedPastSessionTranscripts.isEmpty && coordinator.historyError == nil && !coordinator.loadingLines {
                                Text("该场会议暂无入库语音转写条目。")
                                    .font(.system(size: 12))
                                    .foregroundStyle(paper.secondary)
                            } else {
                                LazyVStack(alignment: .leading, spacing: 0) {
                                    ForEach(Array(coordinator.selectedPastSessionTranscripts.enumerated()), id: \.element.id) { idx, row in
                                        if idx > 0 {
                                            Rectangle().fill(paper.engraveDark).frame(height: 0.5)
                                        }
                                        HStack(alignment: .top, spacing: 8) {
                                            Text(row.formattedElapsedTime)
                                                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                                                .foregroundStyle(paper.tertiary)
                                                .frame(width: 44, alignment: .leading)
                                            speakerChip(row.resolvedSpeakerLabel, isMine: row.speaker == .mic)
                                            Text(row.text)
                                                .font(.system(size: 12.5))
                                                .foregroundStyle(paper.ink)
                                                .textSelection(.enabled)
                                                .frame(maxWidth: .infinity, alignment: .leading)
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
                                }

                                if coordinator.moreLines {
                                    Button("下一页") { coordinator.pageLines(back: false) }
                                        .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                                }
                            }
                        }
                    } else if !coordinator.loadingLines && coordinator.historyError == nil {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("选择一场历史会议")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(paper.ink)
                            Text("点击左侧任意一场历史会议即可查阅完整对方 / 我方对话记录、速记与 AI 纪要。")
                                .font(.system(size: 12.5))
                                .foregroundStyle(paper.secondary)
                        }
                        .padding(.top, 24)
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .id(coordinator.selectedPastSessionTranscripts.first?.id)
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

    private func formatDate(_ date: Date) -> String {
        let comps = Calendar.current.dateComponents([.month, .day, .hour, .minute], from: date)
        return String(format: "%02d-%02d %02d:%02d", comps.month ?? 1, comps.day ?? 1, comps.hour ?? 0, comps.minute ?? 0)
    }
}
