import SwiftUI
import TallyMeetingCore
import TallySharedUI

/// 全局 `⌘K` 命令面板与会议/原话/知识库一站式快搜浮层（Flight Deck 发丝面板规范）
struct CommandPaletteOverlay: View {
    @Bindable var appState: MeetingAppState
    let palette: PrismPalette
    let paper: BrushedReelTokens.Palette
    @Binding var isPresented: Bool

    @State private var query: String = ""
    @FocusState private var searchFocused: Bool

    private struct QuickCommand: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let symbol: String
        let shortcut: String
        let action: () -> Void
    }

    private var coordinator: ListenSessionCoordinator? {
        appState.resolveListenHubCoordinator()
    }

    private var commands: [QuickCommand] {
        var list: [QuickCommand] = [
            QuickCommand(
                id: "start-summary",
                title: appState.isMeetingSummaryActive ? "展开实时会议总结浮窗" : "开始会议总结",
                subtitle: "双轨采集系统音与麦克风，结束自动产出结构化纪要",
                symbol: "waveform",
                shortcut: "⌘1"
            ) {
                appState.toggleDualLineListen(modeID: "meeting")
            },
            QuickCommand(
                id: "start-liveqa",
                title: appState.isLiveQAActive ? "展开隐身实时解答浮窗" : "开启隐身实时解答",
                subtitle: "关键场合边听边出答复，支持防共享隐身与画面截屏",
                symbol: "sparkles",
                shortcut: "⌘2"
            ) {
                appState.toggleDualLineListen(modeID: "interview")
            },
            QuickCommand(
                id: "new-blank-note",
                title: "新建空白会议笔记",
                subtitle: "会前先写议程与要点，随时开录或导入音视频/字幕",
                symbol: "square.and.pencil",
                shortcut: "⌘N"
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
                symbol: appState.isStealthEnabled ? "eye" : "eye.slash",
                shortcut: ""
            ) {
                appState.isStealthEnabled.toggle()
            },
            QuickCommand(
                id: "private-demo",
                title: "体验 30 秒本地私密演示会议",
                subtitle: "零网络、零麦克风权限立即体验三视图协同笔记、模板重排与 AI 修订 Diff",
                symbol: "play.rectangle",
                shortcut: ""
            ) {
                if let coord = coordinator {
                    PrivateDemoService.launchOfflineDemo(into: coord)
                    appState.openKnowledgeHub(section: .pastMeetings)
                }
            },
            QuickCommand(
                id: "open-settings",
                title: "打开语音、AI 与 CLI/MCP 设置",
                subtitle: "配置本地 ONNX 模型、自带 Key、Tally Pro 托管模型与 MCP 接入",
                symbol: "gearshape",
                shortcut: "⌘,"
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
        return Array(coord.pastSessions.filter {
            $0.windowTitle.lowercased().contains(trimmed)
                || $0.folderPath.lowercased().contains(trimmed)
                || $0.summaryMarkdown.lowercased().contains(trimmed)
                || $0.notepadText.lowercased().contains(trimmed)
        }.prefix(6))
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.36)
                .ignoresSafeArea()
                .onTapGesture { isPresented = false }

            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(paper.meetingAccent)
                    TextField("搜索历史会议、纪要、命令（Esc 关闭）…", text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 14))
                        .foregroundStyle(paper.ink)
                        .focused($searchFocused)
                        .onSubmit {
                            if let firstSession = matchedSessions.first, !query.isEmpty, let coord = coordinator {
                                coord.selectPastSession(firstSession)
                                appState.openKnowledgeHub(section: .pastMeetings)
                                isPresented = false
                            } else if let firstCmd = commands.first {
                                firstCmd.action()
                                isPresented = false
                            }
                        }
                    Text("⌘K")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(paper.tertiary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(paper.well, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
                .padding(.horizontal, 16)
                .frame(height: 48)

                Rectangle().fill(paper.engraveDark).frame(height: 0.5)

                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if !matchedSessions.isEmpty {
                            sectionHeader("MEETINGS")
                            ForEach(matchedSessions) { sess in
                                Button {
                                    coordinator?.selectPastSession(sess)
                                    appState.openKnowledgeHub(section: .pastMeetings)
                                    isPresented = false
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: "note.text")
                                            .font(.system(size: 12.5))
                                            .foregroundStyle(paper.meetingAccent)
                                            .frame(width: 22)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(sess.windowTitle)
                                                .font(.system(size: 13, weight: .semibold))
                                                .foregroundStyle(paper.ink)
                                                .lineLimit(1)
                                            if !sess.folderPath.isEmpty {
                                                Text(sess.folderPath)
                                                    .font(.system(size: 10.5))
                                                    .foregroundStyle(paper.secondary)
                                            }
                                        }
                                        Spacer()
                                        Image(systemName: "arrow.right")
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(paper.tertiary)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .background(paper.plateTop, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        if !commands.isEmpty {
                            sectionHeader("ACTIONS")
                            ForEach(commands) { cmd in
                                Button {
                                    cmd.action()
                                    isPresented = false
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: cmd.symbol)
                                            .font(.system(size: 12.5))
                                            .foregroundStyle(paper.ink)
                                            .frame(width: 22)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(cmd.title)
                                                .font(.system(size: 13, weight: .semibold))
                                                .foregroundStyle(paper.ink)
                                            Text(cmd.subtitle)
                                                .font(.system(size: 11))
                                                .foregroundStyle(paper.secondary)
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                        if !cmd.shortcut.isEmpty {
                                            Text(cmd.shortcut)
                                                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                                .foregroundStyle(paper.tertiary)
                                        }
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .background(paper.plateTop, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(14)
                }
                .frame(maxHeight: 380)
            }
            .frame(width: 560)
            .background(paper.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(paper.engraveDark, lineWidth: 0.9)
            )
            .onExitCommand { isPresented = false }
        }
        .onAppear {
            searchFocused = true
            coordinator?.reloadPastSessions()
        }
    }

    private func sectionHeader(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .tracking(0.6)
            .foregroundStyle(paper.tertiary)
            .padding(.horizontal, 4)
    }
}
