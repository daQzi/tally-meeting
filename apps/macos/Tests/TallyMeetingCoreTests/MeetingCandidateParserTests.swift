import Foundation
import TallyMeetingCore
import Testing

struct MeetingCandidateParserTests {
    @Test("Team pronouns do not imply ownership and ambiguous dates stay unassigned")
    func uncertainOwnerAndDate() throws {
        let zone = try #require(TimeZone(identifier: "Asia/Shanghai"))
        let meeting = try #require(ISO8601DateFormatter().date(from: "2027-01-04T00:00:00Z"))
        let entries: [TranscriptEntry] = [
            .init(elapsedSeconds: 1, speaker: .mic, text: "我们周五前沟通", isFinal: true),
            .init(elapsedSeconds: 2, speaker: .mic, text: "检查日程 2027-02-29", isFinal: true),
            .init(elapsedSeconds: 3, speaker: .window, text: "下周左右跟进", isFinal: true)
        ]
        let response = """
        ```json
        {"items":[
          {"kind":"task","title":"沟通","owner":"我","dateHint":"周五前","sourceIndices":[0]},
          {"kind":"task","title":"检查日程","dateHint":"2027-02-29","sourceIndices":[1]},
          {"kind":"task","title":"跟进","dateHint":"下周左右","sourceIndices":[2]}
        ]}
        ```
        """
        let items = try MeetingCandidateParser.parse(response, entries: entries, meetingDate: meeting, timeZone: zone)
        #expect(!items.contains(where: { $0.mine }))
        #expect(items.map(\.dueDay) == ["2027-01-08", "", ""])
        #expect(items.last?.dateHint == "下周左右")
    }

    @Test("Ground suggestions in final lines, resolve dates in meeting time zone")
    func verifyEvidence() throws {
        let zone = try #require(TimeZone(identifier: "Asia/Shanghai"))
        let meeting = try #require(ISO8601DateFormatter().date(from: "2027-01-03T16:30:00Z"))
        let rows: [TranscriptEntry] = [
            .init(elapsedSeconds: 1, speaker: .mic, text: "我周五前补齐退款接口测试", isFinal: true),
            .init(elapsedSeconds: 3, speaker: .window, text: "我明天补充清单", isFinal: true),
            .init(elapsedSeconds: 4, speaker: .window, text: "建议下周上线", isFinal: true),
            .init(elapsedSeconds: 7, speaker: .window, text: "决定分批上线", isFinal: true),
            .init(elapsedSeconds: 8, speaker: .mic, text: "unconfirmed", isFinal: false)
        ]
        let prompt = MeetingCandidateParser.prompt(entries: rows, meetingDate: meeting, timeZone: zone)
        #expect(!prompt.userPrompt.contains("unconfirmed"))
        let text = """
        {"items":[
          {"kind":"task","title":"补齐测试","owner":"我","dateHint":"周五","sourceIndices":[0]},
          {"kind":"task","title":"补充清单","owner":"我","dateHint":"明天","sourceIndices":[1]},
          {"kind":"decision","title":"下周上线","sourceIndices":[2]},
          {"kind":"decision","title":"分批上线","sourceIndices":[3]},
          {"kind":"task","title":"无来源","owner":"某人","sourceIndices":[100]},
          {"kind":"task","title":"临时内容","sourceIndices":[4]},
          {"kind":"task","title":"核对","owner":"张三","dateHint":"后天","sourceIndices":[0,1]}
        ]}
        """
        let items = try MeetingCandidateParser.parse(text, entries: rows, meetingDate: meeting, timeZone: zone)
        #expect(items.map(\.title) == ["补齐测试", "补充清单", "分批上线", "核对"])
        #expect(items.map(\.mine) == [true, false, false, false])
        #expect(items.map(\.dueDay) == ["2027-01-08", "2027-01-05", "", ""])
        #expect(items.last?.owner == "")
        #expect(items.last?.sourceIndices == [0, 1])
    }
}
