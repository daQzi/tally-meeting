import Foundation
import TallyMeetingCore
import Testing

@Suite("Phase 1 Workspace Templates, Soft-Delete, Proposals & RFC 6902 Transcript Patch")
struct WorkspaceAndProposalTests {
    @Test("UnifiedDiffBuilder produces clean line-level added/removed/context diff")
    func unifiedDiffBuilder() {
        let oldText = "第一行\n旧结论：周五发布\n第三行"
        let newText = "第一行\n新结论：周四灰度，周五全量\n第三行\n补充：张伟负责监控"
        let lines = UnifiedDiffBuilder.diffLines(oldText: oldText, newText: newText)
        #expect(lines.contains { $0.kind == .removed && $0.text == "旧结论：周五发布" })
        #expect(lines.contains { $0.kind == .added && $0.text == "新结论：周四灰度，周五全量" })
        #expect(lines.contains { $0.kind == .added && $0.text == "补充：张伟负责监控" })
        let unified = UnifiedDiffBuilder.unifiedText(oldText: oldText, newText: newText)
        #expect(unified.contains("--- current"))
        #expect(unified.contains("+++ proposed"))
        #expect(UnifiedDiffBuilder.unifiedText(oldText: oldText, newText: oldText).isEmpty)
    }

    @Test("ListenSessionSummary injects named template sections and separates pre/post meeting memos")
    @MainActor
    func templateAndMemoFusion() async throws {
        let tdr = try #require(SummaryTemplate.builtInTemplates.first { $0.id == "tech-design-review" })
        let builder = ListenSessionSummary(modeID: "meeting", template: tdr)
        let entry = TranscriptEntry(elapsedSeconds: 42, speaker: .window, text: "建议网关限流阈值设在 5000 QPS", isFinal: true)
        let prompt = try await builder.makePrompt(
            entries: [entry],
            notepad: "### 必留风险\n**必须验证降级开关**",
            preMeetingMemo: "会前议程：确认限流阈值",
            dictionaryTerms: ["QPS", "Tally"],
            characterBudget: 2_000
        ) { _, _, _ in "" }

        #expect(prompt.systemInstructions.contains("问题背景与目标"))
        #expect(prompt.systemInstructions.contains("风险、灰度与回滚"))
        #expect(prompt.userPrompt.contains("会前议程与准备"))
        #expect(prompt.userPrompt.contains("我的会中速记"))
        #expect(prompt.userPrompt.contains("必须验证降级开关"))
    }

    @Test("TranscriptPatchEngine applies safe RFC 6902 replace ops and rejects unsafe mutations")
    func transcriptPatchEngine() {
        let entries = [
            TranscriptEntry(elapsedSeconds: 5, speaker: .window, text: "我们接入了太利会议的艾皮艾", isFinal: true, dbRowID: 101),
            TranscriptEntry(elapsedSeconds: 12, speaker: .mic, text: "好，明天发版", isFinal: true, dbRowID: 102)
        ]
        let raw = """
        ```json
        {
          "patch": [
            {"op": "replace", "path": "/lines/0/text", "value": "我们接入了 Tally Meeting 的 API"},
            {"op": "remove", "path": "/lines/1/text"},
            {"op": "replace", "path": "/lines/99/text", "value": "越界"},
            {"op": "replace", "path": "/lines/1/text", "value": "\(String(repeating: "超长幻觉", count: 40))"}
          ]
        }
        ```
        """
        let result = TranscriptPatchEngine.parseAndApply(rawLLMOutput: raw, to: entries)
        #expect(result.operations.count == 1)
        #expect(result.operations[0].rowID == 101)
        #expect(result.updatedEntries[0].text == "我们接入了 Tally Meeting 的 API")
        #expect(result.updatedEntries[1].text == "好，明天发版")
    }

    @Test("LocalKnowledgeFTSStore supports soft-delete undo, folder filter, row editing, and proposal apply/decline")
    func storeWorkspaceLifecycle() throws {
        let store = try LocalKnowledgeFTSStore(inMemory: true)
        let session = MeetingSessionRecord(
            id: "sess-p1",
            windowTitle: "架构评审",
            appBundleId: "com.tally.meeting",
            modeId: "meeting",
            summaryMarkdown: "初版纪要",
            notepadText: "初版速记",
            folderPath: "项目/核心网关",
            templateId: "tech-design-review",
            calendarSeriesId: "series-arch"
        )
        try store.saveMeetingSession(session)
        try store.appendTranscriptLine(
            sessionId: "sess-p1",
            entry: TranscriptEntry(elapsedSeconds: 10, speaker: .window, text: "原生错词拉迪斯缓存", isFinal: true)
        )

        let folders = try store.listFolders()
        #expect(folders == ["项目/核心网关"])
        #expect(try store.listMeetingSessions(folderPath: "项目").count == 1)

        // Single-row edit updates FTS5 search
        let rows = try store.fetchTranscriptLines(sessionId: "sess-p1")
        let rowID = try #require(rows.first?.dbRowID)
        try store.updatePersistedTranscriptRow(rowID: rowID, sessionId: "sess-p1", newText: "改用 Redis 集群缓存")
        let hits = try store.searchAcrossPastMeetings(query: "Redis")
        #expect(hits.count == 1)
        #expect(hits[0].content == "改用 Redis 集群缓存")

        // Proposal create -> apply
        let prop = try store.createProposal(
            meetingId: "sess-p1",
            kind: "summary",
            proposedContent: "## 结论\n采用 Redis 集群",
            source: "mcp"
        )
        #expect(prop.status == "pending")
        #expect(prop.diffText.contains("+采用 Redis 集群"))
        let applied = try store.resolveProposal(id: prop.id, apply: true)
        #expect(applied.status == "applied")
        let reloaded = try #require(store.listMeetingSessions(limit: 1, id: "sess-p1").first)
        #expect(reloaded.summaryMarkdown == "## 结论\n采用 Redis 集群")

        // Soft delete hides session from list & search, restore brings it right back
        try store.softDeleteMeetingSession(id: "sess-p1")
        #expect(try store.listMeetingSessions().isEmpty)
        #expect(try store.searchAcrossPastMeetings(query: "Redis").isEmpty)
        #expect(try store.restoreMeetingSession(id: "sess-p1") == true)
        #expect(try store.listMeetingSessions().count == 1)
    }

    @Test("SubtitleParser parses SRT & WebVTT timestamps, voice tags, and speaker prefixes")
    func subtitleParserSRTAndVTT() {
        let vtt = """
        WEBVTT

        00:00:01.500 --> 00:00:04.000
        <v Alice>Hello <b>Tally</b> team

        00:01:05.250 --> 00:01:08.000
        我：周五前完成压测
        """
        let vttCues = SubtitleParser.parse(vtt)
        #expect(vttCues.count == 2)
        #expect(abs(vttCues[0].elapsedSeconds - 1.5) < 1e-6)
        #expect(vttCues[0].speaker == .window)
        #expect(vttCues[0].speakerName == "Alice")
        #expect(vttCues[0].text == "Hello Tally team")
        #expect(abs(vttCues[1].elapsedSeconds - 65.25) < 1e-6)
        #expect(vttCues[1].speaker == .mic)
        #expect(vttCues[1].text == "周五前完成压测")

        let srt = """
        1
        00:00:02,000 --> 00:00:05,000
        张伟：确认网关切流量方案
        """
        let srtCues = SubtitleParser.parse(srt)
        #expect(srtCues.count == 1)
        #expect(srtCues[0].speakerName == "张伟")
        #expect(srtCues[0].text == "确认网关切流量方案")
    }

    @Test("MeetingCLIAndMCPCore runs read-only doctor, meetings pagination, proposals & zero-port Stdio MCP round-trip")
    func cliAndStdioMCPRoundTrip() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("tally-cli-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let dbURL = tmpDir.appendingPathComponent("knowledge.sqlite")

        let store = try LocalKnowledgeFTSStore(databaseURL: dbURL)
        try store.saveMeetingSession(MeetingSessionRecord(
            id: "m-100",
            windowTitle: "网关架构同步",
            appBundleId: "com.tally.meeting",
            modeId: "meeting",
            summaryMarkdown: "初步结论：采用限流策略",
            notepadText: "重点核对 P99 延迟",
            folderPath: "工程/核心系统"
        ))
        for i in 0..<5 {
            try store.appendTranscriptLine(
                sessionId: "m-100",
                entry: TranscriptEntry(elapsedSeconds: Double(i * 10), speaker: .window, text: "第 \(i) 条讨论限流阈值", isFinal: true)
            )
        }

        // 1. CLI doctor --json
        let docRes = MeetingCLIAndMCPCore.runCLI(arguments: ["--json", "doctor"], databaseURL: dbURL)
        #expect(docRes.exitCode == 0)
        #expect(docRes.stdout.contains("\"ready\":true"))

        // 2. CLI meetings list & transcript pagination
        let listRes = MeetingCLIAndMCPCore.runCLI(arguments: ["--json", "meetings", "list", "--folder", "工程"], databaseURL: dbURL)
        #expect(listRes.exitCode == 0)
        #expect(listRes.stdout.contains("网关架构同步"))

        let trRes = MeetingCLIAndMCPCore.runCLI(arguments: ["--json", "meetings", "transcript", "m-100", "--offset", "0", "--limit", "2"], databaseURL: dbURL)
        #expect(trRes.exitCode == 0)
        #expect(trRes.stdout.contains("\"has_more\":true"))
        #expect(trRes.stdout.contains("\"next_offset\":2"))

        // 3. Stdio MCP JSON-RPC initialize + tools/list + propose_summary_edit + scoped isolation
        let mcp = MeetingCLIAndMCPCore.StdioMCPHandler(databaseURL: dbURL)
        let initResp = try #require(mcp.handleRequestLine(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#))
        #expect(initResp.contains("\"tally-meeting\""))

        let toolsResp = try #require(mcp.handleRequestLine(#"{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}"#))
        #expect(toolsResp.contains("propose_summary_edit"))

        let proposeResp = try #require(mcp.handleRequestLine(###"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"propose_summary_edit","arguments":{"meeting_id":"m-100","content":"## 最终结论\n限流阈值定为 5000 QPS"}}}"###))
        #expect(proposeResp.contains("\"isError\":false"))
        #expect(try store.listProposals(meetingId: "m-100", status: "pending").count == 1)

        // Scoped single-meeting MCP blocks access to other meeting IDs
        let scopedMCP = MeetingCLIAndMCPCore.StdioMCPHandler(databaseURL: dbURL, scopedMeetingID: "m-100")
        let blocked = try #require(scopedMCP.handleRequestLine(#"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"get_meeting","arguments":{"meeting_id":"other-meeting"}}}"#))
        #expect(blocked.contains("\"isError\":true"))
        #expect(blocked.contains("scoped"))
    }

    @Test("VoiceprintMatcher enforces bidirectional unique match & margin threshold, and AutoArchive prevents filename collision")
    func voiceprintMarginAndCollisionSafeArchive() throws {
        // 1. Bidirectional unique voiceprint matcher rejects ambiguous close candidates
        let ambiguous = [
            VoiceprintMatcher.CandidateScore(speakerKey: "spk-1", profileID: "alice", score: 0.78),
            VoiceprintMatcher.CandidateScore(speakerKey: "spk-1", profileID: "bob", score: 0.75) // margin 0.03 < 0.08
        ]
        #expect(VoiceprintMatcher.pickUniqueAssignments(scores: ambiguous).isEmpty)

        let clear = [
            VoiceprintMatcher.CandidateScore(speakerKey: "spk-1", profileID: "alice", score: 0.82),
            VoiceprintMatcher.CandidateScore(speakerKey: "spk-1", profileID: "bob", score: 0.60),
            VoiceprintMatcher.CandidateScore(speakerKey: "spk-2", profileID: "bob", score: 0.85),
            VoiceprintMatcher.CandidateScore(speakerKey: "spk-2", profileID: "alice", score: 0.55)
        ]
        let assigned = VoiceprintMatcher.pickUniqueAssignments(scores: clear)
        #expect(assigned.count == 2)
        #expect(assigned.contains { $0.speakerKey == "spk-1" && $0.profileID == "alice" })
        #expect(assigned.contains { $0.speakerKey == "spk-2" && $0.profileID == "bob" })

        // 2. Collision-safe Markdown archive overwrites same session_id, never unrelated files
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tally-archive-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = Date()
        let sessA = MeetingSessionRecord(id: "aaaa1111", startedAt: now, windowTitle: "产品周会", appBundleId: "com.tally", modeId: "meeting", summaryMarkdown: "A")
        let sessB = MeetingSessionRecord(id: "bbbb2222", startedAt: now, windowTitle: "产品周会", appBundleId: "com.tally", modeId: "meeting", summaryMarkdown: "B")

        let urlA1 = try AutoArchiveAndHooksService.exportCollisionSafeMarkdown(session: sessA, modeName: "会议总结", transcripts: [], directory: dir)
        let urlA2 = try AutoArchiveAndHooksService.exportCollisionSafeMarkdown(session: sessA, modeName: "会议总结", transcripts: [], directory: dir)
        #expect(urlA1 == urlA2) // Same session_id cleanly updates its own file

        let urlB = try AutoArchiveAndHooksService.exportCollisionSafeMarkdown(session: sessB, modeName: "会议总结", transcripts: [], directory: dir)
        #expect(urlB != urlA1) // Different session_id gets suffix instead of clobbering A
        #expect(urlB.lastPathComponent.contains("bbbb22"))
    }
}
