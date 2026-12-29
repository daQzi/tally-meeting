import Foundation
import TallyMeetingCore
import Testing

struct MeetingInsightsTests {
    struct Fixture: Decodable {
        struct Query: Decodable {
            let query: String
            let project, series, from, through: String?
            let expected: [String]
        }
        struct Meeting: Decodable {
            struct Line: Decodable { let text, track: String; let ms: Int }
            let id, title, project, series, day: String
            let deleted: Bool
            let lines: [Line]
        }
        let meetings: [Meeting]
        let queries: [Query]
    }

    private func date(_ day: String) throws -> Date {
        try #require(ISO8601DateFormatter().date(from: day + "T08:00:00Z"))
    }

    private func load(_ store: LocalKnowledgeFTSStore) throws -> Fixture {
        let root = (0..<5).reduce(URL(fileURLWithPath: #filePath)) { url, _ in url.deletingLastPathComponent() }
        let data = try Data(contentsOf: root.appendingPathComponent("tests/fixtures/meeting-insights.json"))
        let fixture = try JSONDecoder().decode(Fixture.self, from: data)
        for m in fixture.meetings {
            try store.saveMeetingSession(.init(id: m.id, startedAt: try date(m.day), endedAt: nil, windowTitle: m.title,
                appBundleId: "test", modeId: "meeting", summaryMarkdown: "摘要-" + m.id, notepadText: "记录-" + m.id,
                folderPath: m.project, calendarSeriesId: m.series))
            for line in m.lines {
                let speaker = try #require(TranscriptSpeaker(rawValue: line.track))
                try store.appendTranscriptLine(sessionId: m.id, entry: .init(elapsedSeconds: Double(line.ms) / 1000,
                    speaker: speaker, text: line.text, isFinal: true))
            }
            if m.deleted { _ = try store.softDeleteMeetingSession(id: m.id) }
        }
        return fixture
    }

    @Test("Shared cross-meeting retrieval: 20 queries, short Chinese terms, dates, scope and deletion")
    func replay() throws {
        let db = try LocalKnowledgeFTSStore(inMemory: true)
        let fixture = try load(db)
        #expect(fixture.queries.count == 20)
        let zone = try #require(TimeZone(identifier: "Asia/Shanghai"))
        for q in fixture.queries {
            let scope = InsightScope(project: q.project ?? "", series: q.series ?? "", from: try q.from.map(date),
                                     through: try q.through.map(date), timeZone: zone)
            let hits = try db.searchInsights(query: q.query, scope: scope)
            #expect(Set(hits.map(\.sessionID)) == Set(q.expected), "Unexpected meetings for \(q.query)")
            #expect(hits.allSatisfy { $0.hit != nil && $0.hit?.content == $0.text })
            if !hits.isEmpty { #expect(try db.validateInsights(hits, scope: scope)) }
        }
        let invalid = InsightScope(from: try date("2027-01-08"), through: try date("2027-01-05"))
        #expect(throws: InsightError.self) { try db.searchInsights(query: "退款", scope: invalid) }
    }

    @Test("Only explicitly selected evidence is sent; stale or unsupported citations are rejected")
    func evidence() throws {
        let db = try LocalKnowledgeFTSStore(inMemory: true)
        _ = try load(db)
        let scope = InsightScope(project: "星河")
        let hit = try #require(try db.searchInsights(query: "退款接口", scope: scope).first)
        let prompt = InsightAnswer.prompt(question: "何时上线?", selected: [hit])
        #expect(prompt.userPrompt.contains(hit.text))
        #expect(!prompt.userPrompt.contains("记录-s01"))
        #expect(try InsightAnswer.validated("结论 [1]。", count: 1) == [1])
        for invalid in ["没有标注", "只有一条证据 [2]", "[1]", "无出处的内容\n带有出处 [1]", "INSUFFICIENT_EVIDENCE"] {
            #expect(throws: InsightError.self) { try InsightAnswer.validated(invalid, count: 1) }
        }
        #expect(try !db.validateInsights([hit], scope: .init(project: "其他")))
        _ = try db.softDeleteMeetingSession(id: hit.sessionID)
        #expect(try !db.validateInsights([hit], scope: scope))
        #expect(try db.searchInsights(query: "%_", scope: scope).isEmpty)
        #expect(try db.searchInsights(query: "记录-s02", scope: .init()).first?.kind == "memo")
        let summary = try #require(try db.searchInsights(query: "摘要-s02", scope: .init()).first)
        #expect(summary.kind == "summary")
        try db.updateSessionFields(id: "s02", summaryMarkdown: "different")
        #expect(try !db.validateInsights([summary], scope: .init()))
    }

    @Test("Calendar week includes only mine and confirmed tasks; export never overwrites existing work")
    func weekly() throws {
        let db = try LocalKnowledgeFTSStore(inMemory: true)
        _ = try load(db)
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        let day = try date("2027-03-14") // Sunday of the daylight saving transition
        let created = try date("2027-03-09")
        for (name, due) in [("current", ""), ("waiting", ""), ("planned", "2027-03-15"), ("future", "2027-03-22")] {
            var item = MeetingFollowUp(sessionID: "s01", kind: .task, title: name, dueDay: due, createdAt: created)
            item.isBlocked = name == "waiting"
            try db.saveFollowUp(item)
        }
        try db.saveFollowUp(.init(sessionID: "s01", kind: .task, title: "other", mine: false, createdAt: created))
        try db.saveFollowUp(.init(sessionID: "s01", kind: .task, title: "pending", status: .candidate, createdAt: created))
        let report = try db.weeklyReport(containing: day, project: "星河", timeZone: zone)
        #expect(MeetingFollowUp.day(report.monday, zone: zone) == "2027-03-08")
        #expect(MeetingFollowUp.day(report.sunday, zone: zone) == "2027-03-14")
        #expect(report.blocked.map(\.title) == ["waiting"])
        #expect(report.inProgress.map(\.title) == ["current"])
        #expect(report.nextWeek.map(\.title) == ["planned"])
        #expect(!report.markdown.contains("other"))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        defer { try? FileManager.default.removeItem(at: url) }
        try InsightReport.export(report.markdown, to: url)
        #expect(throws: (any Error).self) { try InsightReport.export("replacement", to: url) }
        #expect(try String(contentsOf: url, encoding: .utf8) == report.markdown)
    }

    @Test("Completed date is not moved when editing; reopening removes it from completed")
    func edit() throws {
        let db = try LocalKnowledgeFTSStore(inMemory: true)
        try db.saveFollowUp(.init(sessionID: "", kind: .task, title: "task", status: .done))
        let finished = try #require(try db.weeklyReport(containing: Date()).completed.first)
        var edited = finished
        edited.title = "updated"
        try db.saveFollowUp(edited)
        var saved = try #require(try db.followUps().first)
        #expect(saved.completedAt != nil && saved.completedAt == finished.completedAt)
        saved.status = .open
        try db.saveFollowUp(saved)
        #expect(try db.weeklyReport(containing: Date()).completed.isEmpty)
        #expect(try db.weeklyReport(containing: Date()).inProgress.first?.title == "updated")
    }
}
