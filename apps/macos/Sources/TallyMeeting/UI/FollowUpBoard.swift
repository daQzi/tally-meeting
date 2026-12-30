import SwiftUI
import TallyMeetingCore
import TallySharedUI

/// The same action list is used in the personal inbox and inside a single meeting.
struct FollowUpBoard: View {
    let coordinator: ListenSessionCoordinator
    let session: MeetingSessionRecord?
    let paper: BrushedReelTokens.Palette
    let openHistory: () -> Void
    @State private var items: [MeetingFollowUp] = []
    @State private var meetings: [MeetingSessionRecord] = []
    @State private var scope: MeetingFollowUp.Scope = .all
    @State private var meetingID = ""
    @State private var project = ""
    @State private var draft: MeetingFollowUp?
    @State private var message = ""
    @State private var trash = false
    @State private var removing: MeetingSessionRecord?
    @State private var keepTasks = false
    @State private var brief = MeetingBrief.empty
    @State private var polished = ""
    @State private var confirming = false
    @State private var polishing = false
    @State private var transforming = false
    @State private var work: Task<Void, Never>?
    @State private var refreshID = UUID()

    private var live: [MeetingSessionRecord] { meetings.filter { $0.deletedAt == nil } }
    private var selected: [MeetingFollowUp] {
        let id = session?.id ?? meetingID
        let allowed = Set(live.filter { project.isEmpty || $0.folderPath == project }.map(\.id))
        return items.filter { (id.isEmpty || $0.sessionID == id) && (project.isEmpty || allowed.contains($0.sessionID)) }
    }
    private var candidates: [MeetingFollowUp] { selected.filter { $0.status == .candidate } }
    private var visible: [MeetingFollowUp] {
        selected.filter { $0.matches(scope) }.sorted { lhs, rhs in
            if lhs.dueDay == rhs.dueDay { return lhs.createdAt > rhs.createdAt }
            if lhs.dueDay.isEmpty { return false }
            return rhs.dueDay.isEmpty || lhs.dueDay < rhs.dueDay
        }
    }
    private var displayBrief: String {
        (brief.decisions + brief.pending).map { "\($0.title) · \($0.owner) · \($0.dueDay)" }.joined(separator: "\n")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                if session != nil {
                    Text(followText("title")).font(.system(size: 18, weight: .bold))
                } else if !trash {
                    projectFilters
                }
                Spacer(minLength: 0)
                if session == nil {
                    Button { trash.toggle() } label: {
                        Label(followText("trash"), systemImage: "trash")
                            .foregroundStyle(trash ? paper.meetingAccent : paper.secondary)
                    }
                    .accessibilityAddTraits(trash ? .isSelected : [])
                }
                if !trash {
                    Button { newItem(.task) } label: { Label(followText("add"), systemImage: "plus") }
                    if session != nil { Button(followText("decision")) { newItem(.decision) } }
                }
            }
            .buttonStyle(MeetingButtonStyle())
            if !message.isEmpty { Text(message).foregroundStyle(paper.stateCaution).textSelection(.enabled) }
            if trash {
                deletedMeetings
            } else {
                if let session { meetingTools(session) }
                filters
                if visible.isEmpty {
                    if session == nil {
                        MeetingEmptyState(symbol: "checklist", message: followText("empty"))
                    } else {
                        Text(followText("empty")).font(.body).foregroundStyle(paper.secondary).padding(.vertical, 16)
                    }
                }
                LazyVStack(spacing: 0) {
                    ForEach(visible) { item in row(item); Divider() }
                }
            }
        }
        .padding(.bottom, 12).frame(maxWidth: 920, alignment: .leading).frame(maxWidth: .infinity)
        .font(.system(size: 12.5)).foregroundStyle(paper.ink).buttonStyle(.borderless)
        .task(id: session?.calendarSeriesId) { refresh() }
        .onDisappear { work?.cancel() }
        .onChange(of: coordinator.selectedRecord?.deletedAt) { _, _ in refresh() }
        .sheet(item: $draft) { item in
            FollowUpEditor(coordinator: coordinator, item: item, paper: paper) { refresh() }
        }
        .alert(followText(polishing ? "polish" : "extract"), isPresented: $confirming) {
            Button(followText("cancel"), role: .cancel) {}
            Button(followText("accept")) { if let session { runAI(session) } }
        } message: {
            Text((session?.windowTitle ?? "") + "\n" + followText(polishing ? "scopeBrief" : "scope"))
        }
        .sheet(item: $removing) { item in
            VStack(alignment: .leading, spacing: 16) {
                Text(followText("delete")).font(.headline)
                Text(item.windowTitle).lineLimit(3)
                Toggle(followText("keep"), isOn: $keepTasks)
                HStack { Spacer()
                    Button(followText("cancel")) { removing = nil }
                    Button(followText("delete"), role: .destructive) { delete(item) }
                }
            }.padding(22).frame(width: 400)
        }
    }

    private var projectFilters: some View {
        let all = followText("all")
        let folders = Set(live.map(\.folderPath).filter { !$0.isEmpty }).sorted()
        let records = live.filter { project.isEmpty || $0.folderPath == project }
        return HStack(spacing: 10) {
            Text(followText("project")).foregroundStyle(paper.secondary)
            MeetingChoice(title: followText("project"), selection: $project,
                          options: [("", all)] + folders.map { ($0, $0) }, width: nil)
                .frame(maxWidth: 160)
                .onChange(of: project) { _, _ in meetingID = "" }
            Text(followText("meeting")).foregroundStyle(paper.secondary)
            MeetingChoice(title: followText("meeting"), selection: $meetingID,
                          options: [("", all)] + records.map { ($0.id, label($0)) }, width: nil)
                .frame(maxWidth: 240)
        }
    }

    private var filters: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(MeetingFollowUp.Scope.allCases) { filter in
                    Button { scope = filter } label: {
                        Text(followText(filter.rawValue)).font(.system(size: 13, weight: .medium))
                            .padding(.horizontal, 10).frame(minHeight: 32)
                            .foregroundStyle(filter == scope ? paper.meetingAccent : paper.secondary)
                            .background(filter == scope ? paper.meetingAccentSoft : Color.clear, in: RoundedRectangle(cornerRadius: 9))
                    }
                    .buttonStyle(MeetingButtonStyle(kind: .row))
                    .accessibilityAddTraits(filter == scope ? .isSelected : [])
                }
            }
        }
    }

    private func label(_ meeting: MeetingSessionRecord) -> String {
        [meeting.folderPath, meeting.windowTitle, meeting.startedAt.formatted(date: .numeric, time: .shortened)]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    @ViewBuilder private func row(_ item: MeetingFollowUp) -> some View {
        let candidate = item.status == .candidate
        let decision = item.kind == .decision
        let replaced = decision && items.contains { $0.supersedes == item.id && $0.status == .open }
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            if !candidate && !decision {
                let open = item.status == .open
                Button { change(item, to: open ? .done : .open) } label: {
                    Image(systemName: open ? "circle" : (item.status == .done ? "checkmark.circle.fill" : "xmark.circle"))
                        .font(.system(size: 16)).foregroundStyle(paper.meetingAccent)
                }.help(followText(open ? "complete" : "reopen"))
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(item.title).font(.system(size: 13, weight: .medium))
                    .strikethrough(item.status == .done || replaced).textSelection(.enabled)
                let info = [decision ? followText(replaced ? "superseded" : "decisions") : item.owner,
                            item.isBlocked && item.status == .open ? insightText("blocked") : "",
                            item.dueDay.isEmpty ? item.dateHint : item.dueDay,
                            session == nil ? live.first { $0.id == item.sessionID }.map(label) ?? "" : ""]
                Text(info.filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 11.5)).monospacedDigit().foregroundStyle(paper.secondary)
                if candidate, let related = (brief.pending + brief.decisions).first(where: {
                    $0.kind == item.kind && MeetingFollowUp.normalize($0.title) == MeetingFollowUp.normalize(item.title)
                }) { Text(followText("related") + ": " + related.title).foregroundStyle(paper.stateCaution) }
                sourceButtons(item)
            }
            Spacer(minLength: 2)
            if candidate {
                Button(followText("accept")) { change(item, to: .open) }
                Button(followText("ignore")) { change(item, to: .ignored) }
            }
            Button { draft = item } label: { Image(systemName: "pencil") }.help(followText("edit"))
            if item.status == .open && !decision {
                Button { change(item, to: .cancelled) } label: { Image(systemName: "xmark") }.help(followText("cancel"))
            }
        }.padding(.vertical, 9)
    }

    @ViewBuilder private func sourceButtons(_ item: MeetingFollowUp) -> some View {
        ForEach(item.sources) { source in
            Button { locate(source, item: item) } label: {
                Label("\(Int(source.start))s · \(source.quote)", systemImage: "text.quote")
                    .font(.system(size: 11.5)).lineLimit(2).multilineTextAlignment(.leading).foregroundStyle(paper.meetingAccent)
            }.buttonStyle(.plain).help(followText("source"))
        }
    }

    @ViewBuilder private func meetingTools(_ record: MeetingSessionRecord) -> some View {
        HStack(spacing: 12) {
            Menu {
                Button(followText("newSeries")) { changeSeries("manual:" + UUID().uuidString, record) }
                ForEach(live.filter { $0.id != record.id }) { other in
                    Button(label(other)) { changeSeries(other.calendarSeriesId, record, linkTo: other.id) }
                }
                if !record.calendarSeriesId.isEmpty { Button(followText("unlink")) { changeSeries("", record) } }
            } label: { Label(followText("series"), systemImage: record.calendarSeriesId.isEmpty ? "link.badge.plus" : "link") }
            .fixedSize()
            if !record.calendarSeriesId.isEmpty {
                Button(followText("next")) {
                    _ = coordinator.createBlankMeetingSession(title: record.windowTitle, folderPath: record.folderPath,
                                                               templateId: record.templateId, seriesID: record.calendarSeriesId)
                    coordinator.requestedNoteSubtab = "followUps"
                }
            }
            Spacer()
            Button(followText("marked")) { mutate { _ = try $0.importMarkedLines(sessionID: record.id) } }
            if transforming {
                ProgressView().controlSize(.small)
                Button(followText("cancel")) { work?.cancel() }
            } else {
                Button(followText("extract")) { polishing = false; confirming = true }
            }
        }
        if !candidates.isEmpty {
            HStack {
                Text(followText("candidates") + " (\(candidates.count))").font(.headline)
                Spacer()
                Button(followText("acceptAll")) {
                    let ids = Set(candidates.map(\.id))
                    mutate { try $0.acceptFollowUps(sessionID: record.id, itemIDs: ids) }
                }
            }
            ForEach(candidates) { candidate in row(candidate); Divider() }
        }
        if !record.calendarSeriesId.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(followText("brief")).font(.headline)
                    Spacer()
                    Button(followText("polish")) { polishing = true; confirming = true }
                        .disabled(transforming || displayBrief.isEmpty)
                }
                if displayBrief.isEmpty { Text(followText("empty")).foregroundStyle(paper.secondary) }
                if !brief.decisions.isEmpty { Text(followText("last")).font(.subheadline.bold()) }
                ForEach(brief.decisions) { decision in briefRow(decision, question: false) }
                if !brief.pending.isEmpty {
                    Text(followText("pending") + " · " + followText("questions")).font(.subheadline.bold())
                }
                ForEach(brief.pending) { item in briefRow(item, question: true) }
                if !polished.isEmpty {
                    Text(polished).textSelection(.enabled)
                    Button(followText("agenda")) { addToAgenda(polished) }
                }
            }.padding(14).background(paper.well, in: RoundedRectangle(cornerRadius: 14))
        }
    }

    private func briefRow(_ item: MeetingFollowUp, question: Bool) -> some View {
        let line = [item.title, item.owner, item.dueDay, question ? followText("followQuestion") : ""].filter { !$0.isEmpty }.joined(separator: " · ")
        return HStack(alignment: .firstTextBaseline) {
            if question {
                Button { change(item, to: .done) } label: { Image(systemName: "circle") }.help(followText("complete"))
            }
            VStack(alignment: .leading, spacing: 4) { Text(line); sourceButtons(item) }
            Spacer()
            Button { addToAgenda(line) } label: { Image(systemName: "text.badge.plus") }.help(followText("agenda"))
        }
    }

    private func addToAgenda(_ line: String) {
        guard let current = coordinator.selectedRecord, session?.id == current.id else { return }
        let text = current.notepadText
        coordinator.updateSelectedSessionMemo(text + (text.isEmpty ? "" : "\n") + "- " + line, showFeedback: true)
    }

    private var deletedMeetings: some View {
        ForEach(meetings.filter { $0.deletedAt != nil }) { meeting in
            HStack {
                Text(label(meeting)).lineLimit(2)
                Spacer()
                Button(followText("restore")) { mutate { _ = try $0.restoreMeetingSession(id: meeting.id) } }
                Button(followText("delete"), role: .destructive) { keepTasks = false; removing = meeting }
            }
        }
    }

    private func delete(_ meeting: MeetingSessionRecord) {
        let keep = keepTasks
        removing = nil
        guard coordinator.canModifyRecording(id: meeting.id) else {
            message = L10n.tr("record.endFirst", default: "请先结束当前会议")
            return
        }
        coordinator.dismissUndoDeleteToast()
        mutate { store in
            guard let deleted = try store.listMeetingSessions(limit: Int.max, includeDeleted: true)
                .first(where: { $0.id == meeting.id && $0.deletedAt != nil }) else { return }
            try RecordingSegments.remove(path: deleted.audioFilePath, sessionID: deleted.id,
                                         directory: SessionAudioRecorder.recordingsDirectoryURL())
            try store.deleteMeetingSession(id: meeting.id, keepConfirmedTasks: keep)
        }
    }

    private func refresh() {
        let selected = session
        let token = UUID()
        refreshID = token
        coordinator.historyOperation({ store in
            let sessions = try store.listMeetingSessions(limit: Int.max, includeDeleted: true)
            let all = try store.followUps()
            let previous = try store.followUpBrief(seriesID: selected?.calendarSeriesId ?? "", before: selected?.startedAt ?? Date(), excluding: selected?.id)
            return (sessions, all, previous)
        }) { result in
            guard refreshID == token else { return }
            do {
                (meetings, items, brief) = try result.get()
                polished = ""
            } catch { message = error.localizedDescription }
        }
    }

    private func mutate(_ action: @escaping @Sendable (LocalKnowledgeFTSStore) throws -> Void) {
        message = ""
        coordinator.historyOperation(action) { result in
            if case .failure(let error) = result { message = error.localizedDescription }
            refresh()
            if trash { coordinator.reloadPastSessions() }
        }
    }

    private func newItem(_ kind: MeetingFollowUp.Kind) {
        let selected = session ?? live.first { $0.id == meetingID }
        scope = kind == .decision ? .decisions : .all
        if selected == nil { project = "" }
        draft = MeetingFollowUp(sessionID: selected?.id ?? "", kind: kind, title: "", createdAt: selected?.startedAt ?? Date())
    }

    private func change(_ item: MeetingFollowUp, to status: MeetingFollowUp.Status) {
        if item.status == .candidate && status == .open {
            scope = item.kind == .decision ? .decisions : (item.mine ? .all : .watching)
        }
        mutate { store in
            var updated = item
            updated.status = status
            try store.saveFollowUp(updated)
        }
    }

    private func changeSeries(_ desired: String, _ record: MeetingSessionRecord, linkTo: String? = nil) {
        coordinator.historyOperation({ store in
            if let linkTo { return try store.linkMeeting(record.id, to: linkTo) }
            try store.updateSessionFields(id: record.id, calendarSeriesId: desired)
            return desired
        }) { result in
            let series: String
            do { series = try result.get() } catch { message = error.localizedDescription; return }
            if coordinator.currentSessionID == record.id { coordinator.activeCalendarSeriesID = series }
            if var latest = coordinator.selectedRecord, latest.id == record.id {
                latest.calendarSeriesId = series
                coordinator.selectedRecord = latest
                coordinator.syncPastSessionsCache(latest)
            }
            coordinator.reloadPastSessions()
            refresh()
        }
    }

    private func locate(_ source: MeetingEvidence, item: MeetingFollowUp) {
        coordinator.historyOperation({ try $0.resolveEvidence(source) }) { result in
            do {
                guard let hit = try result.get() else {
                    message = followText("missing")
                    draft = item
                    return
                }
                coordinator.openHit(hit)
                openHistory()
            } catch { message = error.localizedDescription }
        }
    }

    private func runAI(_ selected: MeetingSessionRecord) {
        guard !transforming else { return }
        let store = coordinator.knowledgeStore
        let (config, key) = coordinator.resolvedLLMConfigAndKey()
        let summary = displayBrief
        let polish = polishing
        message = ""
        transforming = true
        work = Task { @MainActor in
            defer { transforming = false; coordinator.onAICallCompleted?() }
            do {
                let (entries, zone) = try await Task.detached {
                    let lines = polish ? [] : try store.fetchTranscriptLines(sessionId: selected.id, limit: Int.max)
                    return (lines, try store.meetingTimeZone(selected.id))
                }.value
                guard !entries.isEmpty || polish else { throw ReasoningRouterError.emptyResponse }
                var proposed: [MeetingFollowUp] = []
                var offset = 0
                repeat {
                    try Task.checkCancellation()
                    if config.useTallyCloudManagedAI && coordinator.managedTokenProvider?(config.openAIModel) != key { throw CancellationError() }
                    let chunk = Array(entries.dropFirst(offset).prefix(80))
                    let prompt = polish ? FusedCopilotPrompt(
                        systemInstructions: "整理为简短的例会简报，保留原文语言和已确认的事实与日期，列出建议追问，不添加任务。",
                        userPrompt: summary, citedSourceTitles: []
                    ) : MeetingCandidateParser.prompt(entries: chunk, meetingDate: selected.startedAt, timeZone: zone)
                    var raw = ""
                    for try await delta in coordinator.reasoningRouter.streamAnswer(prompt: prompt, config: config, apiKey: key) {
                        try Task.checkCancellation()
                        raw.append(delta)
                    }
                    try Task.checkCancellation()
                    if polish { polished = raw; return }
                    let output = raw
                    let batch = try await Task.detached {
                        let parsed = try MeetingCandidateParser.parse(output, entries: chunk, meetingDate: selected.startedAt, timeZone: zone)
                        return try parsed.map { candidate -> MeetingFollowUp in
                            let lines = candidate.sourceIndices.map { chunk[$0] }
                            let evidence = try store.evidence(sessionID: selected.id, entries: lines)
                            return MeetingFollowUp(sessionID: selected.id, kind: candidate.isDecision ? .decision : .task,
                                                   title: candidate.title, sources: evidence, owner: candidate.owner,
                                                   mine: candidate.mine, dueDay: candidate.dueDay, timeZoneID: zone.identifier,
                                                   dateHint: candidate.dateHint, status: .candidate,
                                                   createdAt: selected.startedAt.addingTimeInterval(evidence.first?.start ?? 0))
                        }
                    }.value
                    proposed += batch
                    offset += chunk.count
                } while offset < entries.count
                try Task.checkCancellation()
                let candidates = proposed
                let count = try await Task.detached { try store.proposeFollowUps(candidates) }.value
                message = followText("candidates") + ": +\(count)"
                refresh()
            } catch {
                if !Task.isCancelled { message = error.localizedDescription }
            }
        }
    }
}
