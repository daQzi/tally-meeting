import TallyMeetingCore
import Testing

@Suite("Meeting command palette")
struct MeetingPaletteSelectionTests {
    @Test func commandsNeedExplicitSelection() {
        let items: [MeetingPaletteSelection.Item] = [.command("record"), .command("stealth")]
        var selection = MeetingPaletteSelection()
        for query in ["", " ", "record"] {
            #expect(selection.active(query: query, items: items) == nil)
        }
        selection.move(forward: true, query: "record", items: items)
        #expect(selection.active(query: "record", items: items) == .command("record"))
        #expect(selection.active(query: "rec", items: items) == nil)
        #expect(selection.active(query: "record", items: [.command("stealth")]) == nil)
    }

    @Test func arrowsWrapAndKeepIdentity() {
        let items: [MeetingPaletteSelection.Item] = [.meeting("a"), .meeting("b"), .command("a")]
        var selection = MeetingPaletteSelection()
        #expect(selection.active(query: "memo", items: items) == .meeting("a"))
        selection.move(forward: false, query: "memo", items: items)
        #expect(selection.active(query: "memo", items: items) == .command("a"))
        selection.move(forward: true, query: "memo", items: items)
        #expect(selection.active(query: "memo", items: items) == .meeting("a"))
        selection.move(forward: true, query: "memo", items: items)
        #expect(selection.active(query: "memo", items: [.meeting("b"), .meeting("a")]) == .meeting("b"))
        selection.move(forward: false, query: "other", items: [])
        #expect(selection.active(query: "other", items: []) == nil)
    }
}
