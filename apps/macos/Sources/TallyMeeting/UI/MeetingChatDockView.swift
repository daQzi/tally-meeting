import SwiftUI
import TallyMeetingCore
import TallySharedUI

/// 三态会议问答展示模式：底部极简胶囊（可打字自动避让）↔ 底部轻弹浮卡 ↔ 右侧 320pt 停靠侧栏
public enum MeetingChatDockMode: String, Sendable, Equatable {
    case floatingClosed
    case floatingOpen
    case rightPanelOpen

    public var isOpen: Bool { self != .floatingClosed }
}

/// 底部悬浮胶囊与气泡视图（在速记打字时自动平滑下移避让，1.2s 空闲或鼠标靠近时弹回）
struct MeetingChatFloatingDockView: View {
    @Bindable var coordinator: ListenSessionCoordinator
    @Binding var mode: MeetingChatDockMode
    let isDodgingForTyping: Bool
    let palette: PrismPalette
    let paper: BrushedReelTokens.Palette
    var onPointerNearDock: () -> Void

    @State private var draftText: String = ""
    @State private var historyCursor: Int? = nil
    @State private var expandedActivityIDs: Set<UUID> = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let quickSuggestions: [String] = [
        "提炼我的待办与截止时间",
        "总结本场核心拍板结论",
        "起草一封会后跟进邮件",
        "和往期相关会议对比变化"
    ]

    var body: some View {
        VStack(spacing: 8) {
            if mode == .floatingOpen {
                floatingConversationCard
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }

            compactComposerBar
        }
        .frame(maxWidth: 620)
        .offset(y: (mode == .floatingClosed && isDodgingForTyping) ? 46 : 0)
        .opacity((mode == .floatingClosed && isDodgingForTyping) ? 0.14 : 1.0)
        .animation(
            reduceMotion ? .none : .spring(response: 0.34, dampingFraction: 0.88),
            value: isDodgingForTyping
        )
        .animation(
            reduceMotion ? .none : .spring(response: 0.28, dampingFraction: 0.86),
            value: mode
        )
        .onHover { hovering in
            if hovering {
                onPointerNearDock()
            }
        }
    }

    private var compactComposerBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(paper.meetingAccent)

            TextField("向这场会议提问（↑/↓ 回溯历史提问，回车发送）…", text: $draftText)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .foregroundStyle(paper.ink)
                .onSubmit {
                    submitDraft()
                }
                .onKeyPress(.upArrow) {
                    navigateSentHistory(older: true)
                }
                .onKeyPress(.downArrow) {
                    navigateSentHistory(older: false)
                }

            if !coordinator.historyChatMessages.isEmpty || mode == .floatingOpen {
                Button {
                    mode = (mode == .floatingOpen) ? .floatingClosed : .floatingOpen
                } label: {
                    Image(systemName: mode == .floatingOpen ? "chevron.down" : "bubble.left.and.bubble.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(paper.secondary)
                        .frame(width: 26, height: 26)
                        .background(paper.well, in: Circle())
                }
                .buttonStyle(.plain)
                .help(mode == .floatingOpen ? "收起问答浮卡" : "展开历史问答")
            }

            Button {
                mode = .rightPanelOpen
            } label: {
                Image(systemName: "sidebar.right")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(paper.secondary)
                    .frame(width: 26, height: 26)
                    .background(paper.well, in: Circle())
            }
            .buttonStyle(.plain)
            .help("停靠到右侧固定问答栏")

            Button {
                submitDraft()
            } label: {
                Image(systemName: coordinator.isHistoryChatStreaming ? "stop.fill" : "arrow.up")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(paper.meetingAccentInk)
                    .frame(width: 26, height: 26)
                    .background(
                        draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !coordinator.isHistoryChatStreaming
                            ? paper.tertiary.opacity(0.45)
                            : paper.meetingAccent,
                        in: Circle()
                    )
            }
            .buttonStyle(.plain)
            .disabled(draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !coordinator.isHistoryChatStreaming)
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background(paper.surface, in: Capsule())
        .overlay(
            Capsule().strokeBorder(paper.engraveDark, lineWidth: 0.85)
        )
    }

    private var floatingConversationCard: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("MEETING CHAT")
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.6)
                    .foregroundStyle(paper.tertiary)
                Spacer()
                Button("停靠右侧") {
                    mode = .rightPanelOpen
                }
                .buttonStyle(DingPinButtonStyle(.subtle, size: .compact, palette: palette))
                Button {
                    mode = .floatingClosed
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(paper.secondary)
                        .frame(width: 22, height: 22)
                        .background(paper.well, in: Circle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)

            Rectangle().fill(paper.engraveDark).frame(height: 0.5)

            MeetingChatThreadContent(
                coordinator: coordinator,
                palette: palette,
                paper: paper,
                quickSuggestions: quickSuggestions,
                expandedActivityIDs: $expandedActivityIDs,
                onPickSuggestion: { suggestion in
                    coordinator.sendHistoryChatMessage(suggestion)
                }
            )
            .frame(maxHeight: 280)
        }
        .background(paper.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(paper.engraveDark, lineWidth: 0.8)
        )
    }

    private func submitDraft() {
        let q = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        draftText = ""
        historyCursor = nil
        if mode == .floatingClosed {
            mode = .floatingOpen
        }
        coordinator.sendHistoryChatMessage(q)
    }

    private func navigateSentHistory(older: Bool) -> KeyPress.Result {
        let hist = coordinator.historyChatSentHistory
        guard !hist.isEmpty else { return .ignored }
        if older {
            let next = historyCursor.map { min(hist.count - 1, $0 + 1) } ?? 0
            historyCursor = next
            draftText = hist[next]
            return .handled
        } else if let current = historyCursor {
            if current == 0 {
                historyCursor = nil
                draftText = ""
            } else {
                historyCursor = current - 1
                draftText = hist[current - 1]
            }
            return .handled
        }
        return .ignored
    }
}

/// 右侧固定停靠问答栏（320pt 宽，可一键切回底部胶囊或关闭）
struct MeetingChatRightSidebarView: View {
    @Bindable var coordinator: ListenSessionCoordinator
    @Binding var mode: MeetingChatDockMode
    let palette: PrismPalette
    let paper: BrushedReelTokens.Palette

    @State private var draftText: String = ""
    @State private var historyCursor: Int? = nil
    @State private var expandedActivityIDs: Set<UUID> = []

    private let quickSuggestions: [String] = [
        "提炼本场行动项清单",
        "总结关键拍板与分歧",
        "起草会后跟进邮件",
        "基于本场转写重写一份精炼纪要"
    ]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("MEETING CHAT")
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(0.6)
                        .foregroundStyle(paper.tertiary)
                    Text("本场追问与修订")
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(paper.ink)
                }
                Spacer()
                Button {
                    mode = .floatingOpen
                } label: {
                    Image(systemName: "pip.enter")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(paper.secondary)
                        .frame(width: 24, height: 24)
                        .background(paper.well, in: Circle())
                }
                .buttonStyle(.plain)
                .help("切换为底部悬浮问答")

                Button {
                    mode = .floatingClosed
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(paper.secondary)
                        .frame(width: 24, height: 24)
                        .background(paper.well, in: Circle())
                }
                .buttonStyle(.plain)
                .help("关闭问答面板")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)

            Rectangle().fill(paper.engraveDark).frame(height: 0.5)

            MeetingChatThreadContent(
                coordinator: coordinator,
                palette: palette,
                paper: paper,
                quickSuggestions: quickSuggestions,
                expandedActivityIDs: $expandedActivityIDs,
                onPickSuggestion: { suggestion in
                    coordinator.sendHistoryChatMessage(suggestion)
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Rectangle().fill(paper.engraveDark).frame(height: 0.5)

            HStack(spacing: 8) {
                TextField("继续追问（↑/↓ 回溯）…", text: $draftText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .foregroundStyle(paper.ink)
                    .onSubmit { submitDraft() }
                    .onKeyPress(.upArrow) { navigateSentHistory(older: true) }
                    .onKeyPress(.downArrow) { navigateSentHistory(older: false) }

                Button {
                    submitDraft()
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(paper.meetingAccentInk)
                        .frame(width: 26, height: 26)
                        .background(
                            draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? paper.tertiary.opacity(0.45)
                                : paper.meetingAccent,
                            in: Circle()
                        )
                }
                .buttonStyle(.plain)
                .disabled(draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(paper.surface)
        }
        .frame(width: 320)
        .background(paper.plateTop)
    }

    private func submitDraft() {
        let q = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        draftText = ""
        historyCursor = nil
        coordinator.sendHistoryChatMessage(q)
    }

    private func navigateSentHistory(older: Bool) -> KeyPress.Result {
        let hist = coordinator.historyChatSentHistory
        guard !hist.isEmpty else { return .ignored }
        if older {
            let next = historyCursor.map { min(hist.count - 1, $0 + 1) } ?? 0
            historyCursor = next
            draftText = hist[next]
            return .handled
        } else if let current = historyCursor {
            if current == 0 {
                historyCursor = nil
                draftText = ""
            } else {
                historyCursor = current - 1
                draftText = hist[current - 1]
            }
            return .handled
        }
        return .ignored
    }
}

private struct MeetingChatThreadContent: View {
    @Bindable var coordinator: ListenSessionCoordinator
    let palette: PrismPalette
    let paper: BrushedReelTokens.Palette
    let quickSuggestions: [String]
    @Binding var expandedActivityIDs: Set<UUID>
    var onPickSuggestion: (String) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if coordinator.historyChatMessages.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("围绕当前会议、本地知识库与往期会议上下文自由提问：")
                                .font(.system(size: 12))
                                .foregroundStyle(paper.secondary)
                            ForEach(quickSuggestions, id: \.self) { suggestion in
                                Button {
                                    onPickSuggestion(suggestion)
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: "arrow.turn.down.right")
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(paper.meetingAccent)
                                        Text(suggestion)
                                            .font(.system(size: 12, weight: .medium))
                                            .foregroundStyle(paper.ink)
                                        Spacer()
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .background(paper.surface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                                            .strokeBorder(paper.engraveDark, lineWidth: 0.6)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(12)
                    } else {
                        ForEach(coordinator.historyChatMessages) { msg in
                            messageRow(msg)
                                .id(msg.id)
                        }
                    }
                }
                .padding(12)
            }
            .onChange(of: coordinator.historyChatMessages.count) { _, _ in
                if let last = coordinator.historyChatMessages.last {
                    proxy.scrollTo(last.id, anchor: .bottom)
                }
            }
        }
    }

    private func messageRow(_ msg: MeetingChatMessage) -> some View {
        VStack(alignment: msg.role == .user ? .trailing : .leading, spacing: 6) {
            if msg.role == .user {
                Text(msg.text)
                    .font(.system(size: 12.5))
                    .foregroundStyle(paper.meetingAccentInk)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .background(paper.meetingAccent, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .frame(maxWidth: .infinity, alignment: .trailing)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    // 单行折叠式 Activity 轨迹胶囊
                    if !msg.activitySteps.isEmpty {
                        let expanded = expandedActivityIDs.contains(msg.id)
                        VStack(alignment: .leading, spacing: 4) {
                            Button {
                                if expanded {
                                    expandedActivityIDs.remove(msg.id)
                                } else {
                                    expandedActivityIDs.insert(msg.id)
                                }
                            } label: {
                                HStack(spacing: 5) {
                                    if msg.isStreaming {
                                        ProgressView().controlSize(.mini)
                                    } else {
                                        Image(systemName: "checkmark.circle.fill")
                                            .font(.system(size: 10))
                                            .foregroundStyle(paper.stateOk)
                                    }
                                    Text("Activity · \(msg.activitySteps.count) 步上下文检索")
                                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                                        .foregroundStyle(paper.secondary)
                                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                                        .font(.system(size: 8.5, weight: .bold))
                                        .foregroundStyle(paper.tertiary)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(paper.well, in: Capsule())
                            }
                            .buttonStyle(.plain)

                            if expanded {
                                VStack(alignment: .leading, spacing: 3) {
                                    ForEach(Array(msg.activitySteps.enumerated()), id: \.offset) { idx, step in
                                        Text("\(idx + 1). \(step)")
                                            .font(.system(size: 11))
                                            .foregroundStyle(paper.secondary)
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(paper.plateTop, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(paper.engraveDark, lineWidth: 0.5)
                                )
                            }
                        }
                    }

                    if !msg.text.isEmpty {
                        MarkdownRichTextView(markdown: msg.text, ivoryInk: paper.ink, fontSize: 12.5)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(paper.surface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .strokeBorder(paper.engraveDark, lineWidth: 0.6)
                            )
                    } else if msg.isStreaming {
                        Text("正在检索并生成回答…")
                            .font(.system(size: 12))
                            .foregroundStyle(paper.tertiary)
                    }

                    if !msg.isStreaming && !msg.text.isEmpty {
                        HStack(spacing: 6) {
                            Button("提交为纪要修订") {
                                coordinator.stageProposalForSelectedSession(
                                    kind: "summary",
                                    proposedContent: msg.text,
                                    source: "chat"
                                )
                            }
                            .buttonStyle(DingPinButtonStyle(.subtle, size: .compact, palette: palette))

                            Button("复制") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(msg.text, forType: .string)
                                coordinator.exportFeedback = "已复制 AI 回答"
                            }
                            .buttonStyle(DingPinButtonStyle(.subtle, size: .compact, palette: palette))
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}
