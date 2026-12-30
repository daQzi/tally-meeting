import AppKit
import SwiftUI
import TallyMeetingCore
import TallySharedCore
import TallySharedUI
import UniformTypeIdentifiers

func insightText(_ key: String) -> String {
    L10n.tr("insights." + key, default: key.capitalized)
}

struct MeetingInsightsView: View {
    @Bindable var appState: MeetingAppState
    let coordinator: ListenSessionCoordinator
    let palette: PrismPalette
    let paper: BrushedReelTokens.Palette

    private enum Tab: String, CaseIterable { case ask, decisions, weekReport }
    @State private var tab: Tab = .ask
    @State private var project = ""
    @State private var series = ""
    @State private var restrictDates = false
    @State private var from = Calendar.current.date(byAdding: .day, value: -30, to: Date()) ?? Date()
    @State private var through = Date()
    @State private var week = Date()
    @State private var keywords = ""
    @State private var question = ""
    @State private var sessions: [MeetingSessionRecord] = []
    @State private var hits: [InsightHit] = []
    @State private var selection: Set<String> = []
    @State private var timeline: [MeetingFollowUp] = []
    @State private var decisions: [String: MeetingFollowUp] = [:]
    @State private var superseded: Set<String> = []
    @State private var report: InsightReport?
    @State private var answer = ""
    @State private var citations: [Int] = []
    @State private var feedback = ""
    @State private var searchToken = UUID()
    @State private var asking = false
    @State private var searching = false
    @State private var sending = false
    @State private var request: Task<Void, Never>?
    @State private var requestToken = UUID()
    @State private var selectedProvider = ""
    @State private var edit: MeetingFollowUp?

    private var selected: [InsightHit] { hits.filter { selection.contains($0.id) } }
    private var invalidRange: Bool {
        restrictDates && tab != .weekReport && Calendar.current.startOfDay(for: from) > Calendar.current.startOfDay(for: through)
    }
    private var scope: InsightScope {
        InsightScope(project: project, series: series, from: restrictDates ? from : nil, through: restrictDates ? through : nil)
    }
    private var seriesLabels: [MeetingSessionRecord] {
        var seen = Set<String>()
        return sessions.filter { record in
            !record.calendarSeriesId.isEmpty && (project.isEmpty || record.folderPath == project) && seen.insert(record.calendarSeriesId).inserted
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            MeetingSegments(title: insightText("title"), values: Tab.allCases, selection: $tab,
                            label: { insightText($0.rawValue) })
            filters
                .buttonStyle(MeetingButtonStyle()).controlSize(.large)
                .padding(16).background(paper.surface, in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(paper.engraveDark, lineWidth: 0.6))
            if invalidRange { Text(insightText("range")).foregroundStyle(paper.stateCaution) }
            if !feedback.isEmpty { Text(feedback).textSelection(.enabled).foregroundStyle(paper.secondary) }
            if tab == .ask { questionBar.buttonStyle(MeetingButtonStyle()).controlSize(.large) }
            if searching { ProgressView().controlSize(.small) }
            if !invalidRange {
                switch tab {
                case .ask: evidenceView
                case .decisions: decisionView
                case .weekReport: weeklyView
                }
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 12.5)).foregroundStyle(paper.ink)
        .padding(.horizontal, 28).padding(.bottom, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).background(paper.plateTop)
        .onAppear { reload() }
        .onDisappear { cancel(); searchToken = UUID() }
        .onChange(of: tab) { _, _ in reload() }
        .onChange(of: scope) { _, _ in reload() }
        .onChange(of: week) { _, _ in reload() }
        .onChange(of: keywords) { _, _ in if tab != .weekReport { reload() } }
        .onChange(of: question) { _, _ in cancel() }
        .onChange(of: selection) { _, _ in cancel() }
        #if TALLY_OFFICIAL
        .onChange(of: appState.managedAccountID) { _, _ in cancel() }
        .onChange(of: appState.managedConsent.ai) { _, _ in cancel() }
        #endif
        .sheet(item: $edit) { item in FollowUpEditor(coordinator: coordinator, item: item, paper: paper) { reload() } }
        .sheet(isPresented: $asking) { reviewSelection }
    }

    private var filters: some View {
        let folders = Set(sessions.map(\.folderPath).filter { !$0.isEmpty }).sorted()
        let seriesOptions = seriesLabels.map { record in
            let name = [record.folderPath, record.windowTitle, shortDate(record.startedAt)]
                .filter { !$0.isEmpty }.joined(separator: " · ")
            return (record.calendarSeriesId, name)
        }
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Text(followText("project")).foregroundStyle(paper.secondary)
                MeetingChoice(title: followText("project"), selection: Binding(get: { project }, set: { project = $0; series = "" }),
                              options: [("", followText("all"))] + folders.map { ($0, $0) }, width: nil)
                Text(followText("series")).foregroundStyle(paper.secondary)
                MeetingChoice(title: followText("series"), selection: $series,
                              options: [("", insightText("allSeries"))] + seriesOptions, width: nil)
            }
            if tab == .weekReport {
                weekPicker
            } else {
                HStack(spacing: 10) {
                    TextField(insightText("keywords"), text: $keywords).textFieldStyle(.roundedBorder).onSubmit { reload() }
                    Button { reload() } label: { Label(insightText("search"), systemImage: "magnifyingglass") }
                        .disabled(invalidRange)
                    Toggle(insightText("dates"), isOn: $restrictDates).toggleStyle(.checkbox)
                }
                if restrictDates {
                    HStack(spacing: 16) {
                        DatePicker(insightText("from"), selection: $from, displayedComponents: .date)
                        DatePicker(insightText("through"), selection: $through, displayedComponents: .date)
                        Spacer()
                    }
                }
            }
        }
    }

    private var questionBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                TextField(insightText("question"), text: $question, axis: .vertical).lineLimit(1...3).textFieldStyle(.roundedBorder)
                if sending {
                    ProgressView().controlSize(.small)
                    Button(followText("cancel")) { cancel() }
                } else {
                    Button {
                        selectedProvider = providerLabel(coordinator.resolvedLLMConfigAndKey().config)
                        asking = true
                    } label: { Label(insightText("send"), systemImage: "paperplane") }
                    .buttonStyle(DingPinButtonStyle(.primary, size: .compact, palette: palette))
                    .keyboardShortcut(.return, modifiers: [.command])
                    .disabled(invalidRange || selected.isEmpty || searching || question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            HStack {
                Text(insightText("evidence")).font(.headline)
                Text("\(insightText("selected")) \(selection.count)/12").monospacedDigit().foregroundStyle(paper.secondary)
                Spacer()
                Button(insightText("selectAll")) { selection = Set(hits.map(\.id)) }
                    .disabled(hits.isEmpty || hits.count > 12).help(insightText("limit"))
                Button(insightText("clear")) { selection = [] }.disabled(selection.isEmpty)
            }
        }
    }

    private var evidenceView: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                if !answer.isEmpty {
                    Text(linkedAnswer).textSelection(.enabled).lineSpacing(3).font(.body)
                        .tint(paper.meetingAccent)
                        .environment(\.openURL, OpenURLAction { url in
                            guard url.scheme == "meeting-evidence", let index = Int(url.lastPathComponent),
                                  citations.contains(index), selected.indices.contains(index - 1) else { return .discarded }
                            jump(selected[index - 1])
                            return .handled
                        })
                    ForEach(citations, id: \.self) { index in
                        if selected.indices.contains(index - 1) {
                            let entry = selected[index - 1]
                            Button { jump(entry) } label: {
                                Label("[\(index)] \(header(entry))", systemImage: "arrow.up.right.square")
                            }.buttonStyle(.plain).foregroundStyle(paper.meetingAccent)
                        }
                    }
                    Divider()
                }
                if hits.isEmpty && !searching { MeetingEmptyState(symbol: "doc.text.magnifyingglass", message: insightText("none")) }
                ForEach(hits) { hit in
                    HStack(alignment: .top, spacing: 8) {
                        Toggle("", isOn: Binding(get: { selection.contains(hit.id) }, set: { enabled in
                            if enabled && selection.count < 12 { selection.insert(hit.id) }
                            else { selection.remove(hit.id) }
                        })).labelsHidden().toggleStyle(.checkbox)
                            .disabled(!selection.contains(hit.id) && selection.count >= 12)
                            .accessibilityLabel(header(hit))
                        evidenceText(hit)
                        Spacer()
                        Button { jump(hit) } label: { Image(systemName: "arrow.up.right.square") }
                            .buttonStyle(.plain).help(followText("source"))
                    }
                    Divider()
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // Only turn validated numeric citations into local actions. Never render model-provided URLs as links.
    private var linkedAnswer: AttributedString {
        var rich = AttributedString(answer)
        for match in answer.matches(of: /\[([0-9]+)\]/) {
            guard let n = Int(match.1), citations.contains(n),
                  let start = AttributedString.Index(match.range.lowerBound, within: rich),
                  let end = AttributedString.Index(match.range.upperBound, within: rich) else { continue }
            rich[start..<end].link = URL(string: "meeting-evidence:/\(n)")
        }
        return rich
    }

    private func evidenceText(_ hit: InsightHit) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(header(hit)).font(.system(size: 11.5, weight: .medium)).foregroundStyle(paper.secondary)
            Text(hit.text).textSelection(.enabled).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var reviewSelection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(insightText("preview") + " · " + selectedProvider).font(.headline)
            Text(insightText("confirm")).font(.subheadline).foregroundStyle(paper.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text(question).font(.body.bold()).textSelection(.enabled)
                    ForEach(Array(selected.enumerated()), id: \.element.id) { index, hit in
                        Divider()
                        HStack(alignment: .top) { Text("[\(index + 1)]").monospacedDigit(); evidenceText(hit) }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Spacer()
                Button(followText("cancel")) { asking = false }.keyboardShortcut(.cancelAction)
                Button(insightText("send")) { asking = false; submit() }.disabled(selected.isEmpty || selected.count > 12)
                    .buttonStyle(DingPinButtonStyle(.primary, size: .compact, palette: palette))
            }
        }.padding(20).frame(width: 560, height: 440).background(paper.surface)
    }

    private var decisionView: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                if timeline.isEmpty && !searching { Text(insightText("none")).foregroundStyle(paper.secondary) }
                ForEach(timeline) { item in
                    let old = superseded.contains(item.id)
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Image(systemName: old ? "arrow.turn.down.right" : "checkmark.circle.fill")
                            .foregroundStyle(old ? paper.secondary : paper.meetingAccent)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(shortDate(item.createdAt) + " · " + (old ? followText("superseded") : followText("decisions")))
                                .font(.system(size: 11.5, weight: .medium)).foregroundStyle(paper.secondary)
                            if let previousID = item.supersedes, let previous = decisions[previousID],
                               let previousSession = sessions.first(where: { $0.id == previous.sessionID }),
                               inScope(previousSession) {
                                Text(followText("supersede") + ": " + previous.title).foregroundStyle(paper.secondary)
                            }
                            Text(item.title).font(.body.weight(.medium)).strikethrough(old).textSelection(.enabled)
                            sourceLinks(item)
                        }
                    }
                    Divider()
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func inScope(_ meeting: MeetingSessionRecord) -> Bool {
        guard project.isEmpty || meeting.folderPath == project, series.isEmpty || meeting.calendarSeriesId == series else { return false }
        guard restrictDates else { return true }
        let date = Calendar.current.startOfDay(for: meeting.startedAt)
        return date >= Calendar.current.startOfDay(for: from) && date <= Calendar.current.startOfDay(for: through)
    }

    private var weekPicker: some View {
        HStack {
            Button { shiftWeek(-1) } label: { Image(systemName: "chevron.left") }.help(insightText("previous"))
            DatePicker("", selection: $week, displayedComponents: .date).labelsHidden()
            Button { shiftWeek(1) } label: { Image(systemName: "chevron.right") }.help(insightText("next"))
            Button(insightText("current")) { week = Date() }
            Spacer()
            if let report {
                Text(shortDate(report.monday) + " – " + shortDate(report.sunday)).monospacedDigit()
                Button { copy(report) } label: { Image(systemName: "doc.on.doc") }.help(insightText("copy"))
                Button { export(report) } label: { Label(insightText("export"), systemImage: "square.and.arrow.up") }
            }
        }
    }

    private func shiftWeek(_ amount: Int) {
        if let changed = Calendar.current.date(byAdding: .weekOfYear, value: amount, to: week) { week = changed }
    }

    private var weeklyView: some View {
        ScrollView {
            if let report {
                LazyVStack(alignment: .leading, spacing: 14) {
                    reportSection("completed", report.completed)
                    reportSection("inProgress", report.inProgress)
                    reportSection("blocked", report.blocked)
                    reportSection("nextWeek", report.nextWeek)
                    DisclosureGroup(insightText("preview")) {
                        Text(verbatim: report.markdown).font(.system(size: 12, design: .monospaced))
                            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func reportSection(_ label: String, _ items: [MeetingFollowUp]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(insightText(label) + " · \(items.count)").font(.system(size: 13, weight: .semibold))
                .foregroundStyle(label == "blocked" && !items.isEmpty ? paper.stateCaution : paper.ink)
            if items.isEmpty { Text(insightText("none")).foregroundStyle(paper.secondary) }
            ForEach(items) { item in
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(item.title).textSelection(.enabled)
                        Text([item.owner, item.dueDay, insightText("updatedAt") + " " + shortDate(item.updatedAt)]
                            .filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.system(size: 11.5)).foregroundStyle(paper.secondary)
                        sourceLinks(item)
                    }
                    Spacer()
                    Button { edit = item } label: { Image(systemName: "pencil") }.help(followText("edit"))
                }
            }
            Divider()
        }
    }

    @ViewBuilder private func sourceLinks(_ item: MeetingFollowUp) -> some View {
        if let record = sessions.first(where: { $0.id == item.sessionID }) {
            Button { reveal(record.id, kind: "memo") } label: {
                Label(record.windowTitle, systemImage: "calendar")
            }.buttonStyle(.plain).foregroundStyle(paper.secondary)
        }
        ForEach(item.sources) { source in
            Button {
                coordinator.historyOperation({ try $0.resolveEvidence(source) }) { result in
                    guard let hit = try? result.get() else { feedback = insightText("stale"); return }
                    reveal(hit.sessionId, kind: "transcript", hit: hit)
                }
            } label: {
                Label(timestamp(source.start) + " · " + source.quote, systemImage: "text.quote")
                    .multilineTextAlignment(.leading).lineLimit(3)
            }.buttonStyle(.plain).foregroundStyle(paper.meetingAccent).help(followText("source"))
        }
    }

    private func shortDate(_ date: Date) -> String { date.formatted(date: .numeric, time: .omitted) }
    private func timestamp(_ elapsed: Double) -> String { String(format: "%02d:%02d", Int(elapsed) / 60, Int(elapsed) % 60) }
    private func header(_ hit: InsightHit) -> String {
        let type = hit.kind == "title" ? "heading" : hit.kind
        return [hit.project, hit.title, shortDate(hit.date), insightText(type), hit.hit.map { timestamp($0.elapsedSeconds) } ?? ""]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func providerLabel(_ config: ListenSettingsConfig) -> String {
        #if TALLY_OFFICIAL
        if config.useTallyCloudManagedAI { return "Tally Cloud · " + config.openAIModel }
        #endif
        switch config.preferredProvider {
        case .openAICompatible: return config.preferredProvider.displayName + " · " + config.openAIModel
        case .ollama: return "Ollama · " + config.ollamaModel
        default: return config.preferredProvider.displayName
        }
    }

    private func reload() {
        cancel()
        feedback = ""
        hits = []
        selection = []
        timeline = []
        report = nil
        searchToken = UUID()
        let token = searchToken
        searching = false
        guard !invalidRange else { return }
        searching = true
        let currentTab = tab, period = week, folder = project, group = series, range = scope
        let query = keywords.trimmingCharacters(in: .whitespacesAndNewlines)
        coordinator.historyOperation({ store in
            let meetings = try store.listMeetingSessions(limit: Int.max)
            let results = currentTab == .ask ? try store.searchInsights(query: query, scope: range) : []
            let changes = currentTab == .decisions ? try store.decisionTimeline(query: query, scope: range) : []
            let all = currentTab == .decisions ? try store.followUps().filter { $0.kind == .decision && $0.status == .open } : []
            let weekly = currentTab == .weekReport ? try store.weeklyReport(containing: period, project: folder, series: group) : nil
            return (meetings, results, changes, all, weekly)
        }) { result in
            guard token == searchToken else { return }
            searching = false
            do {
                let (meetings, results, changes, all, weekly) = try result.get()
                sessions = meetings
                hits = results
                timeline = changes
                decisions = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
                superseded = Set(all.compactMap(\.supersedes))
                report = weekly
            } catch { feedback = insightText("failed") }
        }
    }

    private func cancel() {
        request?.cancel()
        requestToken = UUID()
        sending = false
        asking = false
        answer = ""
        citations = []
    }

    private func submit() {
        let sources = selected
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sources.isEmpty, sources.count <= 12, !text.isEmpty, !invalidRange else { return }
        let range = scope
        let store = coordinator.knowledgeStore
        let (config, key) = coordinator.resolvedLLMConfigAndKey()
        guard providerLabel(config) == selectedProvider else { feedback = insightText("stale"); return }
        cancel()
        sending = true
        feedback = ""
        let token = requestToken
        request = Task { @MainActor in
            defer { if token == requestToken { sending = false } }
            do {
                let current = try await Task.detached { try store.validateInsights(sources, scope: range) }.value
                try Task.checkCancellation()
                guard current, requestToken == token,
                      !config.useTallyCloudManagedAI || coordinator.managedTokenProvider?(config.openAIModel) == key else {
                    feedback = insightText("stale")
                    return
                }
                let prompt = InsightAnswer.prompt(question: text, selected: sources)
                var content = ""
                defer { if config.useTallyCloudManagedAI { coordinator.onAICallCompleted?() } }
                for try await delta in coordinator.reasoningRouter.streamAnswer(prompt: prompt, config: config, apiKey: key, requireComplete: true) {
                    try Task.checkCancellation()
                    content.append(delta)
                }
                try Task.checkCancellation()
                let valid = try await Task.detached { try store.validateInsights(sources, scope: range) }.value
                try Task.checkCancellation()
                guard valid, requestToken == token else { feedback = insightText("stale"); return }
                guard let references = try? InsightAnswer.validated(content, count: sources.count), !references.isEmpty else {
                    feedback = insightText("insufficient")
                    return
                }
                citations = references
                answer = content
            } catch {
                if token == requestToken && !Task.isCancelled { feedback = insightText("failed") }
            }
        }
    }

    private func jump(_ source: InsightHit) {
        let queryScope = scope
        let token = searchToken
        coordinator.historyOperation({ try $0.validateInsights([source], scope: queryScope) }) { result in
            guard token == searchToken else { return }
            guard (try? result.get()) == true else { cancel(); feedback = insightText("stale"); return }
            reveal(source.sessionID, kind: source.kind, hit: source.hit)
        }
    }

    private func reveal(_ id: String, kind: String, hit: PastMeetingHit? = nil) {
        if let hit { coordinator.openHit(hit) }
        else { coordinator.loadLines(id: id, requestedTab: kind == "summary" ? "summary" : "memo") }
        appState.requestedHubSection = .pastMeetings
        appState.selectedMainSection = .knowledgeAndHistory
    }

    private func validateReport(_ report: InsightReport, send: @escaping (String) -> Void) {
        let folder = project, group = series, period = week, token = searchToken
        coordinator.historyOperation({ try $0.weeklyReport(containing: period, project: folder, series: group) }) { result in
            guard token == searchToken else { return }
            guard let fresh = try? result.get(), fresh.markdown == report.markdown else {
                reload(); feedback = insightText("stale"); return
            }
            send(fresh.markdown)
        }
    }

    private func copy(_ report: InsightReport) {
        validateReport(report) { markdown in
            NSPasteboard.general.clearContents()
            feedback = insightText(NSPasteboard.general.setString(markdown, forType: .string) ? "copied" : "failed")
        }
    }

    private func export(_ report: InsightReport) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Tally-\(MeetingFollowUp.day(report.monday, zone: .current)).md"
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        validateReport(report) { markdown in
            do {
                try InsightReport.export(markdown, to: url)
                feedback = insightText("exported") + ": " + url.lastPathComponent
            } catch {
                feedback = insightText(FileManager.default.fileExists(atPath: url.path) ? "exists" : "failed")
            }
        }
    }
}
