import Foundation
import TallyMeetingCore

/// 30 秒本地私密演示生成器（零网络、零权限即可让新用户体验完整“会前议程 + 双轨转写 + 结构化纪要 + MCP/AI 待审阅 Proposal Diff”闭环）
@MainActor
public enum PrivateDemoService {
    public static func launchOfflineDemo(into coordinator: ListenSessionCoordinator) {
        let now = Date()
        let demoID = "tally-demo-\(Int(now.timeIntervalSince1970))"

        let preMemo = """
        ### 会前议程
        - 确认 v0.2 发布窗口与端侧模型默认配置
        - 确认本地录音留存与 MCP 接入边界
        """
        let postMemo = """
        ### 会前议程
        - 确认 v0.2 发布窗口与端侧模型默认配置 → **定在周五 18:00 灰度**
        - 确认本地录音留存与 MCP 接入边界 → **默认留存 30 天，支持单场仅删音频**

        ### 必留风险
        - 蓝牙耳机热切换不能中断录屏双轨流
        """
        let summary = """
        ## 核心结论与拍板
        - **发布时间**：v0.2 确定于本周五 18:00 开启灰度发布，周末观察稳定性后全量推送 [00:08]。
        - **本地录音策略**：默认开启本地双声道 `.m4a` 留存（保留 30 天），支持在单场详情页一键「仅删音频保留纪要」[00:18]。
        - **开放生态**：本地 CLI 与零端口 Stdio MCP 永久免费，外部 Agent 修订一律走待审阅 Diff 提案，不静默覆写原笔记 [00:26]。

        ## 行动项与待办
        - [ ] **林夕**：周五中午前完成 macOS/Windows 蓝牙热切换回归验证 [00:22]。
        - [ ] **我**：更新官网发版说明与 MCP 接入文档，补充 `SKILL.md` 示例 [00:29]。
        """

        let demoEntries: [TranscriptEntry] = [
            TranscriptEntry(elapsedSeconds: 4, speaker: .window, text: "今天主要对齐一下 Tally Meeting 下个版本的发版窗口和核心改动。", isFinal: true, speakerClusterID: "spk-1", speakerName: "林夕"),
            TranscriptEntry(elapsedSeconds: 8, speaker: .mic, text: "我们的三视图协同笔记、模板切换和本地录音留存都已经跑通，建议定在周五下午六点先灰度。", isFinal: true),
            TranscriptEntry(elapsedSeconds: 18, speaker: .window, text: "同意周五六点灰度。本地录音文件默认留存三十天，同时要让用户能随时单独删掉音频但保留完整纪要。", isFinal: true, speakerClusterID: "spk-1", speakerName: "林夕"),
            TranscriptEntry(elapsedSeconds: 22, speaker: .window, text: "另外我周五中午前会把 AirPods 和蓝牙耳机的热切换重连再跑一遍回归测试。", isFinal: true, speakerClusterID: "spk-1", speakerName: "林夕"),
            TranscriptEntry(elapsedSeconds: 26, speaker: .mic, text: "没问题，我这边同步补完本地零端口 MCP 的文档和 Agent Skill，确保任何外部修订都必须经过 Diff 确认才落盘。", isFinal: true)
        ]

        let record = MeetingSessionRecord(
            id: demoID,
            startedAt: now.addingTimeInterval(-30),
            endedAt: now,
            windowTitle: "示例会议：v0.2 发布与本地体验评审",
            appBundleId: "demo.tally.meeting",
            modeId: "meeting",
            summaryMarkdown: summary,
            notepadText: postMemo,
            folderPath: "示例/快速上手",
            templateId: "general-meeting",
            preMeetingMemo: preMemo,
            updatedAt: now
        )

        let proposedRevision = summary + "\n\n## 补充建议（来自本地 MCP Agent）\n- 建议在发版前执行 `tally-meeting-cli --json doctor` 核对本地数据库只读健康状态。"

        coordinator.historyOperation({ store in
            try store.saveMeetingSession(record)
            try store.replaceSessionTranscripts(sessionId: demoID, entries: demoEntries)
            _ = try store.createProposal(meetingId: demoID, kind: "summary", proposedContent: proposedRevision, source: "mcp")
        }) { result in
            switch result {
            case .success:
                coordinator.reloadPastSessions()
                coordinator.loadLines(id: demoID)
                coordinator.exportFeedback = "已创建 30 秒私密演示会议：体验「速记 / 纪要 / 转写」切换、顶部 Diff 审阅与底部提问！"
            case let .failure(error):
                coordinator.errorBanner = "创建演示会议失败：\(error.localizedDescription)"
            }
        }
    }
}
