import SwiftUI
import TallyMeetingCore
import TallySharedUI

/// 全局 `⌘K` 命令面板与会议/原话/知识库一站式快搜浮层（Flight Deck 发丝面板规范）
struct CommandPaletteOverlay: View {
    @Bindable var appState: MeetingAppState
    let paper: BrushedReelTokens.Palette
    @Binding var isPresented: Bool

    @State private var query: String = ""
    @State private var selection = MeetingPaletteSelection()
    private typealias Item = MeetingPaletteSelection.Item
    @FocusState private var searchFocused: Bool

    private struct QuickCommand: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let symbol: String
        let action: () -> Void
    }

    private var coordinator: ListenSessionCoordinator? {
        appState.resolveListenHubCoordinator()
    }

    private var commands: [QuickCommand] {
        var list: [QuickCommand] = [
            QuickCommand(
                id: "start-summary",
                title: appState.meetingActionTitle,
                subtitle: "双轨采集系统音与麦克风，结束自动产出结构化纪要",
                symbol: "waveform"
            ) {
                appState.toggleDualLineListen(modeID: "meeting")
            },
            QuickCommand(
                id: "start-liveqa",
                title: appState.isLiveQAActive ? "展开隐身实时解答浮窗" : "开启隐身实时解答",
                subtitle: "关键场合边听边出答复，支持防共享隐身与画面截屏",
                symbol: "sparkles"
            ) {
                appState.toggleDualLineListen(modeID: "interview")
            },
            QuickCommand(
                id: "new-blank-note",
                title: "新建空白会议笔记",
                subtitle: "会前先写议程与要点，随时开录或导入音视频/字幕",
                symbol: "square.and.pencil"
            ) {
                if let coord = coordinator {
                    _ = coord.createBlankMeetingSession()
                    appState.openKnowledgeHub(section: .pastMeetings)
                }
            },
            QuickCommand(
                id: "toggle-stealth",
                title: appState.isStealthEnabled ? "关闭共享屏幕隐身" : "开启共享屏幕隐身",
                subtitle: "控制浮窗在会议屏幕共享或录屏中的可见性",
                symbol: appState.isStealthEnabled ? "eye" : "eye.slash"
            ) {
                appState.isStealthEnabled.toggle()
            },
            QuickCommand(
                id: "private-demo",
                title: "体验 30 秒本地私密演示会议",
                subtitle: "零网络、零麦克风权限立即体验三视图协同笔记、模板重排与 AI 修订 Diff",
                symbol: "play.rectangle"
            ) {
                if let coord = coordinator {
                    PrivateDemoService.launchOfflineDemo(into: coord)
                    appState.openKnowledgeHub(section: .pastMeetings)
                }
            },
            QuickCommand(
                id: "open-settings",
                title: "打开语音、AI 与 CLI/MCP 设置",
                subtitle: "配置本地 ONNX 模型、自带 API Key 与 MCP 接入",
                symbol: "gearshape"
            ) {
                appState.openSettings(initialSection: .aiModel)
            }
        ]
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !trimmed.isEmpty {
            list = list.filter {
                $0.title.lowercased().contains(trimmed) || $0.subtitle.lowercased().contains(trimmed)
            }
        }
        return list
    }

    private var matchedSessions: [MeetingSessionRecord] {
        guard let coord = coordinator else { return [] }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.isEmpty { return Array(coord.pastSessions.prefix(5)) }
        return Array(coord.pastSessions.lazy.filter {
            $0.windowTitle.lowercased().contains(trimmed)
                || $0.folderPath.lowercased().contains(trimmed)
                || $0.summaryMarkdown.lowercased().contains(trimmed)
                || $0.notepadText.lowercased().contains(trimmed)
        }.prefix(6))
    }

    var body: some View {
        let meetings = matchedSessions
        let actions = commands
        let items = meetings.map { Item.meeting($0.id) } + actions.map { Item.command($0.id) }
        let active = selection.active(query: query, items: items)

        ZStack {
            Color.black.opacity(0.36)
                .ignoresSafeArea()
                .onTapGesture { isPresented = false }

            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(paper.meetingAccent)
                    TextField(L10n.tr("palette.search", default: "Search meetings, notes and commands"), text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 14))
                        .foregroundStyle(paper.ink)
                        .focused($searchFocused)
                        .onChange(of: query) { _, _ in selection = MeetingPaletteSelection() }
                        .onKeyPress(.downArrow) {
                            selection.move(forward: true, query: query, items: items)
                            return .handled
                        }
                        .onKeyPress(.upArrow) {
                            selection.move(forward: false, query: query, items: items)
                            return .handled
                        }
                        .onSubmit {
                            if let active { activate(active, meetings: meetings, actions: actions) }
                        }
                    if !query.isEmpty {
                        Button {
                            query = ""
                            searchFocused = true
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(paper.secondary)
                                .frame(width: 24, height: 24)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.tr("common.clear", default: "Clear"))
                    }
                    Text("↑ ↓   ↵   Esc")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(paper.secondary)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 16)
                .frame(height: 48)

                Rectangle().fill(paper.engraveDark).frame(height: 0.5)
                if items.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "doc.text.magnifyingglass")
                            .font(.system(size: 24))
                            .accessibilityHidden(true)
                        Text(L10n.tr("palette.empty", default: "No matching meetings or commands"))
                            .font(.system(size: 13, weight: .medium))
                    }
                    .foregroundStyle(paper.secondary)
                    .padding(.vertical, 36)
                } else {
                    ScrollViewReader { scroll in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 6) {
                                if !meetings.isEmpty {
                                    sectionHeader(L10n.tr("palette.meetings", default: "Meetings"))
                                    ForEach(meetings) { session in
                                        resultRow(
                                            id: .meeting(session.id), selected: active == .meeting(session.id),
                                            symbol: "note.text", title: session.windowTitle, detail: session.folderPath
                                        ) {
                                            activate(.meeting(session.id), meetings: meetings, actions: actions)
                                        }
                                    }
                                }
                                if !actions.isEmpty {
                                    sectionHeader(L10n.tr("palette.commands", default: "Commands"))
                                        .padding(.top, meetings.isEmpty ? 0 : 8)
                                    ForEach(actions) { command in
                                        resultRow(
                                            id: .command(command.id), selected: active == .command(command.id),
                                            symbol: command.symbol, title: command.title, detail: command.subtitle
                                        ) {
                                            activate(.command(command.id), meetings: meetings, actions: actions)
                                        }
                                    }
                                }
                            }
                            .padding(14)
                        }
                        .frame(maxHeight: 380)
                        .onChange(of: active) { _, item in
                            if let item { scroll.scrollTo(item) }
                        }
                        .onChange(of: query) { _, _ in
                            if let item = items.first { scroll.scrollTo(item, anchor: .top) }
                        }
                    }
                }
            }
            .frame(maxWidth: 560)
            .background(paper.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(paper.engraveDark, lineWidth: 0.9)
            )
            .padding(14)
            .onExitCommand { isPresented = false }
        }
        .onAppear {
            searchFocused = true
            coordinator?.reloadPastSessions()
        }
    }

    private func activate(_ item: Item, meetings: [MeetingSessionRecord], actions: [QuickCommand]) {
        switch item {
        case .meeting(let id):
            guard let session = meetings.first(where: { $0.id == id }), let coordinator else { return }
            coordinator.selectPastSession(session)
            appState.openKnowledgeHub(section: .pastMeetings)
        case .command(let id):
            guard let action = actions.first(where: { $0.id == id }) else { return }
            action.action()
        }
        isPresented = false
    }

    private func resultRow(
        id: Item, selected: Bool, symbol: String, title: String, detail: String, perform: @escaping () -> Void
    ) -> some View {
        Button(action: perform) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(selected ? paper.meetingAccent : paper.secondary)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(paper.ink)
                        .lineLimit(1)
                    if !detail.isEmpty {
                        Text(detail)
                            .font(.system(size: 11))
                            .foregroundStyle(paper.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer()
                if selected {
                    Image(systemName: "return")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(paper.meetingAccent)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(selected ? paper.meetingAccent.opacity(0.1) : paper.plateTop, in: RoundedRectangle(cornerRadius: 9))
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: 9).strokeBorder(paper.meetingAccent.opacity(0.48), lineWidth: 1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .id(id)
    }

    private func sectionHeader(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(paper.secondary)
            .padding(.horizontal, 4)
    }
}
