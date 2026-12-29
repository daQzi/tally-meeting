import Foundation
import SQLite3
import Testing
import TallyMeetingCore

struct MeetingFollowUpTests {
    struct Fixture: Decodable {
        struct Session: Decodable {
            struct Line: Decodable { let text: String; let track: String; let ms: Int }
            let id: String
            let title: String
            let series: String
            let day: String
            let lines: [Line]
        }
        let meetings: [Session]
    }

    private func load(_ store: LocalKnowledgeFTSStore) throws {
        let root = (0..<5).reduce(URL(fileURLWithPath: #filePath)) { path, _ in path.deletingLastPathComponent() }
        let url = root.appendingPathComponent("tests/fixtures/meeting-followups.json")
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
        for meeting in fixture.meetings {
            let date = try #require(ISO8601DateFormatter().date(from: meeting.day + "T08:00:00Z"))
            try store.saveMeetingSession(MeetingSessionRecord(id: meeting.id, startedAt: date, endedAt: nil,
                windowTitle: meeting.title, appBundleId: "test", modeId: "meeting", summaryMarkdown: "",
                notepadText: "memo", folderPath: meeting.series, calendarSeriesId: meeting.series))
            for line in meeting.lines {
                let speaker = try #require(TranscriptSpeaker(rawValue: line.track))
                try store.appendTranscriptLine(sessionId: meeting.id, entry: .init(elapsedSeconds: Double(line.ms) / 1_000,
                                                                                 speaker: speaker, text: line.text, isFinal: true))
            }
        }
    }

    @Test("Shared replay: decisions, manual changes and confirmed tasks survive repeat extraction and restart")
    func replay() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("fixture.sqlite")
        do {
            let db = try LocalKnowledgeFTSStore(databaseURL: url)
            try load(db)
            let lines = try db.fetchTranscriptLines(sessionId: "A")
            let sources = try db.evidence(sessionID: "A", entries: lines)
            let items = sources.enumerated().map { index, source in
                MeetingFollowUp(sessionID: "A", kind: index == 1 ? .decision : .task, title: source.quote,
                                sources: [source], mine: index != 2, status: .candidate)
            }
            #expect(try db.proposeFollowUps(items) == 4)
            #expect(try db.followUpBrief(seriesID: "refund").pending.isEmpty)
            try db.acceptFollowUps(sessionID: "A", itemIDs: Set(items.map(\.id)))
            var saved = try db.followUps()
            var first = try #require(saved.first(where: { $0.id == items[0].id }))
            first.title = "退款测试"
            first.dueDay = "2027-01-08"
            first.timeZoneID = "Asia/Shanghai"
            try db.saveFollowUp(first)
            var done = try #require(saved.first { $0.id == items[3].id })
            done.status = .done
            try db.saveFollowUp(done)
            #expect(try db.proposeFollowUps(items) == 0)
            saved = try db.followUps()
            #expect(saved.count == 4)
            #expect(saved.filter { $0.matches(.watching) }.count == 1)
            let b = try db.fetchTranscriptLines(sessionId: "B")
            var replacement = MeetingFollowUp(sessionID: "B", kind: .decision, title: b[1].text,
                                               sources: try db.evidence(sessionID: "B", entries: b))
            replacement.supersedes = items[1].id
            try db.saveFollowUp(replacement)
            let wrong = MeetingFollowUp(sessionID: "C", kind: .task, title: "无关")
            try db.saveFollowUp(wrong)
            let brief = try db.followUpBrief(seriesID: "refund")
            #expect(brief.decisions.map(\.id) == [replacement.id])
            #expect(brief.pending.count == 2)
            #expect(!brief.pending.contains { $0.id == wrong.id })
            #expect(try db.resolveEvidence(sources[0])?.elapsedSeconds == 1.2)
            try db.softDeleteMeetingSession(id: "B")
            #expect(try db.followUpBrief(seriesID: "refund").decisions.map(\.id) == [items[1].id])
            #expect(try db.restoreMeetingSession(id: "B"))
        }
        let reopened = try LocalKnowledgeFTSStore(databaseURL: url)
        let saved = try reopened.followUps(sessionID: "A")
        let task = try #require(saved.first { $0.title == "退款测试" })
        let night = try #require(ISO8601DateFormatter().date(from: "2027-01-07T18:00:00Z"))
        #expect(task.matches(.today, now: night))
        #expect(task.matches(.overdue, now: night.addingTimeInterval(86400)))
        #expect(task.matches(.upcoming, now: night.addingTimeInterval(-86400)))
        #expect(saved.filter { $0.matches(.done) }.count == 1)
        #expect(try reopened.followUpBrief(seriesID: "refund").decisions.first?.sessionID == "B")
    }

    @Test("Re-transcription requires unique evidence. Soft deletion hides context and permanent deletion detaches only confirmed tasks")
    func relinkAndDelete() throws {
        let db = try LocalKnowledgeFTSStore(inMemory: true)
        try load(db)
        let lines = try db.fetchTranscriptLines(sessionId: "A")
        let evidence = try db.evidence(sessionID: "A", entries: Array(lines.prefix(2)))
        let action = MeetingFollowUp(sessionID: "A", kind: .task, title: "Follow up", sources: evidence)
        try db.saveFollowUp(action)
        try db.saveFollowUp(.init(sessionID: "A", kind: .decision, title: "Decided", sources: [evidence[1]]))
        try db.replaceSessionTranscripts(sessionId: "A", entries: [
            .init(elapsedSeconds: 1.3, speaker: .window, text: lines[0].text, isFinal: true),
            .init(elapsedSeconds: 1.6, speaker: .mic, text: lines[0].text + "。", isFinal: true)
        ])
        let match = try #require(try db.resolveEvidence(evidence[0]))
        #expect(match.elapsedSeconds == 1.6)
        #expect(try db.transcriptOffset(for: match) == 1)
        #expect(try db.resolveEvidence(evidence[1]) == nil)
        try db.appendTranscriptLine(sessionId: "A", entry: .init(elapsedSeconds: 1, speaker: .mic, text: lines[0].text, isFinal: true))
        #expect(try db.resolveEvidence(evidence[0]) == nil)
        try db.softDeleteMeetingSession(id: "A")
        #expect(try db.followUps().isEmpty)
        #expect(try db.searchTranscripts(query: "退款接口").isEmpty)
        #expect(try db.searchAcrossPastMeetings(query: "退款接口").isEmpty)
        #expect(try db.fetchTranscriptLines(sessionId: "A").isEmpty)
        #expect(try db.restoreMeetingSession(id: "A"))
        #expect(try db.followUps().count == 2)
        try db.softDeleteMeetingSession(id: "A")
        try db.deleteMeetingSession(id: "A", keepConfirmedTasks: true)
        let kept = try db.followUps()
        #expect(kept.map(\.title) == ["Follow up"])
        #expect(kept[0].sessionID.isEmpty && kept[0].sources.isEmpty)
        #expect(try db.searchTranscripts(query: "退款接口").isEmpty)
    }

    @Test("Two migrations preserve old notes and lines, take one restorable backup and import a marker once")
    func migrate() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: temp) }
        let path = temp.appendingPathComponent("legacy.sqlite")
        var raw: OpaquePointer?
        try #require(sqlite3_open(path.path, &raw) == SQLITE_OK)
        let code = sqlite3_exec(raw, """
            CREATE TABLE meeting_sessions(id TEXT PRIMARY KEY, started_at REAL, ended_at REAL, window_title TEXT,
                app_bundle_id TEXT, mode_id TEXT, summary_md TEXT, notepad_text TEXT);
            INSERT INTO meeting_sessions VALUES ('M',1,4,'Old','test','meeting','A','Memo');
            CREATE TABLE meeting_transcripts(id INTEGER PRIMARY KEY AUTOINCREMENT, session_id TEXT,
                speaker TEXT,timestamp_sec REAL,content TEXT,is_todo INTEGER DEFAULT 0);
            INSERT INTO meeting_transcripts VALUES (1,'M','mic',1,'One',1);
            INSERT INTO meeting_transcripts VALUES (2,'M','mic',3,'Two',0);
            """, nil, nil, nil)
        sqlite3_close(raw)
        try #require(code == SQLITE_OK)
        do {
            let db = try LocalKnowledgeFTSStore(databaseURL: path)
            #expect(try db.listMeetingSessions().map(\.notepadText) == ["Memo"])
            #expect(try db.fetchTranscriptLines(sessionId: "M").map(\.text) == ["One", "Two"])
            #expect(try db.importMarkedLines(sessionID: "M") == 1)
            var task = try #require(try db.followUps().first)
            #expect(task.status == .candidate)
            task.status = .ignored
            try db.saveFollowUp(task)
            #expect(try db.importMarkedLines(sessionID: "M") == 0)
        }
        let second = try LocalKnowledgeFTSStore(databaseURL: path)
        #expect(try second.importMarkedLines(sessionID: "M") == 0)
        #expect(try second.followUps().isEmpty)
        let backups = try FileManager.default.contentsOfDirectory(at: temp, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.contains("before-followups") }
        try #require(backups.count == 1)
        let restored = try LocalKnowledgeFTSStore(databaseURL: backups[0])
        #expect(try restored.listMeetingSessions().map(\.notepadText) == ["Memo"])
        #expect(try restored.fetchTranscriptLines(sessionId: "M").count == 2)
    }

    @Test("A decision ages out after three meetings but open tasks persist")
    func olderTasks() throws {
        let db = try LocalKnowledgeFTSStore(inMemory: true)
        try load(db)
        try db.saveFollowUp(.init(sessionID: "A", kind: .task, title: "Old task"))
        try db.saveFollowUp(.init(sessionID: "A", kind: .decision, title: "Old decision"))
        for index in 1...3 {
            try db.saveMeetingSession(.init(id: "next-\(index)", startedAt: .distantFuture.addingTimeInterval(-Double(index)),
                endedAt: nil, windowTitle: "Next", appBundleId: "test", modeId: "meeting", summaryMarkdown: "", calendarSeriesId: "refund"))
        }
        let brief = try db.followUpBrief(seriesID: "refund")
        #expect(brief.decisions.isEmpty)
        #expect(brief.pending.map(\.title) == ["Old task"])
    }

    @Test("Manual series stay separate from same-title events, survive unlinking and reject missing target")
    func manualLink() throws {
        let db = try LocalKnowledgeFTSStore(inMemory: true)
        try load(db)
        for id in ["A", "B", "C"] { try db.updateSessionFields(id: id, calendarSeriesId: "") }
        let series = try db.linkMeeting("B", to: "A")
        #expect(try db.listRecurringSeriesHistory(seriesId: series).map(\.id) == ["B", "A"])
        try db.updateSessionFields(id: "B", calendarSeriesId: "")
        try db.softDeleteMeetingSession(id: "C")
        #expect(throws: LocalKnowledgeStoreError.self) { try db.linkMeeting("A", to: "C") }
        #expect(try db.listRecurringSeriesHistory(seriesId: series).map(\.id) == ["A"])
    }

    @Test("Numerical meaning survives evidence comparison")
    func changedQuantity() throws {
        let db = try LocalKnowledgeFTSStore(inMemory: true)
        try load(db)
        try db.replaceSessionTranscripts(sessionId: "B", entries: [
            .init(elapsedSeconds: 1.2, speaker: .mic, text: "费用 1.5%", isFinal: true)
        ])
        let lines = try db.fetchTranscriptLines(sessionId: "B")
        let source = try #require(try db.evidence(sessionID: "B", entries: lines).first)
        try db.replaceSessionTranscripts(sessionId: "B", entries: [
            .init(elapsedSeconds: 1.2, speaker: .mic, text: "费用 15%", isFinal: true)
        ])
        #expect(try db.resolveEvidence(source) == nil)
    }
}
