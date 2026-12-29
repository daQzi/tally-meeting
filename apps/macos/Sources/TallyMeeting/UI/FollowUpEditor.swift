import SwiftUI
import TallyMeetingCore
import TallySharedCore
import TallySharedUI

func followText(_ key: String) -> String {
    L10n.tr("followup." + key, default: key.capitalized)
}

struct FollowUpEditor: View {
    let coordinator: ListenSessionCoordinator
    @State var item: MeetingFollowUp
    let paper: BrushedReelTokens.Palette
    let saved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var error = ""
    @State private var lines: [TranscriptEntry] = []
    @State private var decisions: [MeetingFollowUp] = []
    @State private var busy = false
    @State private var offset = 0
    @State private var showLines = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(followText(item.kind == .decision ? "decisions" : "task")).font(.headline)
            TextField(followText("item"), text: $item.title, axis: .vertical).lineLimit(2...5)
            if item.kind == .task {
                HStack {
                    TextField(followText("owner"), text: $item.owner)
                    Toggle(followText("mine"), isOn: $item.mine)
                    if item.status == .open { Toggle(insightText("blocked"), isOn: $item.isBlocked) }
                }
                HStack {
                    Toggle(followText("due"), isOn: Binding(get: { !item.dueDay.isEmpty }, set: { enabled in
                        item.dueDay = enabled ? MeetingFollowUp.day(Date(), zone: item.timeZone) : ""
                    }))
                    if !item.dueDay.isEmpty {
                        DatePicker("", selection: Binding(get: { item.dueDate ?? Date() }, set: {
                            item.dueDay = MeetingFollowUp.day($0, zone: item.timeZone)
                        }), displayedComponents: .date).labelsHidden().environment(\.timeZone, item.timeZone)
                    }
                    if !item.dateHint.isEmpty { Text(item.dateHint).foregroundStyle(paper.secondary) }
                }
            } else if !decisions.isEmpty {
                Picker(followText("supersede"), selection: $item.supersedes) {
                    Text("–").tag(String?.none)
                    ForEach(decisions) { old in Text(old.title).tag(Optional(old.id)) }
                }
            }
            if !item.sessionID.isEmpty {
                HStack {
                    Text(followText("source")).font(.subheadline)
                    Spacer()
                    Button(followText("relink")) { showLines.toggle() }
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(item.sources) { source in
                            HStack {
                                Text("\(Int(source.start))s · \(source.quote)").lineLimit(3)
                                Spacer()
                                Button { item.sources.removeAll { $0.rowID == source.rowID } } label: {
                                    Image(systemName: "minus.circle")
                                }.buttonStyle(.plain).help(followText("unlink"))
                            }
                        }
                        if showLines {
                            Divider()
                            ForEach(Array(lines.prefix(100))) { line in
                                Button {
                                    let sid = item.sessionID
                                    coordinator.historyOperation({ try $0.evidence(sessionID: sid, entries: [line]) }) { result in
                                        do {
                                            if let source = try result.get().first, !item.sources.contains(where: { $0.id == source.id }) {
                                                item.sources.append(source)
                                            }
                                        } catch { self.error = error.localizedDescription }
                                    }
                                } label: {
                                    Label("\(line.formattedElapsedTime) · \(line.resolvedSpeakerLabel)  \(line.text)", systemImage: "plus.circle")
                                        .multilineTextAlignment(.leading)
                                }.buttonStyle(.plain)
                            }
                            HStack {
                                Button { offset -= 100 } label: { Image(systemName: "chevron.left") }.disabled(offset == 0)
                                Button { offset += 100 } label: { Image(systemName: "chevron.right") }.disabled(lines.count <= 100)
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: showLines ? 180 : 68)
            }
            if !error.isEmpty { Text(error).foregroundStyle(paper.stateAlert) }
            HStack {
                Spacer()
                Button(followText("cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(followText(item.status == .candidate ? "accept" : "save")) { save() }
                    .keyboardShortcut(.defaultAction).disabled(busy || item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .font(.system(size: 12.5)).foregroundStyle(paper.ink).padding(20).frame(width: 520).background(paper.surface)
        .task(id: offset) { loadPage() }
    }

    private func loadPage() {
        let id = item.sessionID
        guard !id.isEmpty else { return }
        let page = offset
        coordinator.historyOperation({ store in
            let lines = try store.fetchTranscriptLines(sessionId: id, limit: 101, offset: page)
            let sessions = try store.listMeetingSessions(limit: Int.max)
            let series = sessions.first { $0.id == id }?.calendarSeriesId ?? ""
            let allowed = Set(sessions.filter { $0.id == id || (!series.isEmpty && $0.calendarSeriesId == series) }.map(\.id))
            let all = try store.followUps().filter { $0.kind == .decision && $0.status == .open }
            let replaced = Set(all.compactMap(\.supersedes))
            return (lines, all.filter { allowed.contains($0.sessionID) && !replaced.contains($0.id) })
        }) { result in
            guard page == offset else { return }
            do {
                let (rows, prior) = try result.get()
                lines = rows
                decisions = prior.filter { $0.id != item.id && $0.createdAt <= item.createdAt }
            } catch { self.error = error.localizedDescription }
        }
    }

    private func save() {
        busy = true
        var next = item
        if next.status == .candidate { next.status = .open }
        let value = next
        coordinator.historyOperation({ try $0.saveFollowUp(value) }) { result in
            busy = false
            do { try result.get(); dismiss(); saved() } catch { self.error = error.localizedDescription }
        }
    }
}
