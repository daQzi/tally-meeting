import AppKit
import AVFoundation
import TallySharedCore
import Foundation
import TallyMeetingCore
import TallySharedUI

/// Phase 1 单会议三视图工作区、结构化模板重生成、RFC 6902 术语纠错、历史多轮 Chat 与 Proposal 审阅扩展。
@MainActor
extension ListenSessionCoordinator {
    public var allSummaryTemplates: [SummaryTemplate] {
        configProvider().allSummaryTemplates
    }

    internal func resolvedLLMConfigAndKey() -> (config: ListenSettingsConfig, apiKey: String) {
        var cfg = configProvider()
        let apiKey: String
        cfg.useTallyCloudManagedAI = false
        #if TALLY_OFFICIAL
        if prefersManagedAI() {
            // No service, quota or grant must never silently redirect meeting text to a personal provider.
            let token = managedTokenProvider?("tally-pro") ?? managedTokenProvider?("tally-fast") ?? ""
            cfg.preferredProvider = .openAICompatible
            cfg.openAIBaseURL = MeetingCloudTransport.cloud + "/v1/products/tally/ai/v1"
            cfg.openAIModel = managedTokenProvider?("tally-pro") == nil ? "tally-fast" : "tally-pro"
            cfg.fastModelName = managedTokenProvider?("tally-fast") == nil ? cfg.openAIModel : "tally-fast"
            cfg.useTallyCloudManagedAI = true
            cfg.fallbackProviderEnabled = false
            return (cfg, token)
        }
        #endif
        let configuredKey = cfg.resolvedOpenAIAPIKey()
        apiKey = configuredKey.isEmpty
            ? keychainStore.readActiveOpenAISecret(presetID: cfg.aiProviderPresetID)
            : configuredKey
        return (cfg, apiKey)
    }

    // MARK: - Blank Session Creation & Metadata Edits

    /// 新建空白会议笔记（供 `⌘N`、会前写议程、或后续导入音视频/字幕使用）
    @discardableResult
    public func createBlankMeetingSession(
        title: String = "未命名会议",
        folderPath: String? = nil,
        templateId: String? = nil,
        seriesID: String = ""
    ) -> MeetingSessionRecord {
        let now = Date()
        let resolvedFolder = (folderPath ?? selectedFolderFilter ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTemplate = templateId ?? configProvider().defaultSummaryTemplateId
        let record = MeetingSessionRecord(
            id: UUID().uuidString,
            startedAt: now,
            endedAt: nil,
            windowTitle: title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "未命名会议" : title,
            appBundleId: bundleID,
            modeId: activeMode.id,
            summaryMarkdown: "",
            notepadText: "",
            folderPath: resolvedFolder,
            templateId: resolvedTemplate,
            calendarSeriesId: seriesID,
            updatedAt: now
        )
        saveHistory { try $0.saveMeetingSession(record) }
        pastSessions.insert(record, at: 0)
        selectedPastSessionID = record.id
        selectedRecord = record
        selectedPastSessionTranscripts = []
        highlightedLine = nil
        pendingProposals = []
        historyChatMessages = []
        requestedNoteSubtab = "memo"
        exportFeedback = "已新建空白会议笔记"
        reloadPastSessions()
        return record
    }

    public func updateSelectedSessionTitle(_ rawTitle: String) {
        guard var record = selectedRecord else { return }
        let clean = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean != record.windowTitle else { return }
        record.windowTitle = clean
        record.updatedAt = Date()
        selectedRecord = record
        syncPastSessionsCache(record)
        let id = record.id
        saveHistory { try $0.updateSessionFields(id: id, title: clean) }
    }

    public func updateSelectedSessionFolder(_ rawFolder: String) {
        guard var record = selectedRecord else { return }
        let clean = rawFolder
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard clean != record.folderPath else { return }
        record.folderPath = clean
        record.updatedAt = Date()
        selectedRecord = record
        syncPastSessionsCache(record)
        let id = record.id
        let seriesId = record.calendarSeriesId
        let tpl = record.templateId
        saveHistory { store in
            try store.updateSessionFields(id: id, folderPath: clean)
            if !seriesId.isEmpty {
                try store.upsertSeriesBinding(seriesId: seriesId, templateId: tpl, folderPath: clean)
            }
        }
        reloadPastSessions()
        exportFeedback = clean.isEmpty ? "已移出文件夹" : "已归档到「\(clean)」"
    }

    public func updateSelectedSessionTemplate(_ templateID: String) {
        guard var record = selectedRecord else { return }
        let clean = templateID.isEmpty ? "auto" : templateID
        record.templateId = clean
        record.updatedAt = Date()
        selectedRecord = record
        syncPastSessionsCache(record)
        let id = record.id
        let seriesId = record.calendarSeriesId
        let folder = record.folderPath
        saveHistory { store in
            try store.updateSessionFields(id: id, templateId: clean)
            if !seriesId.isEmpty {
                try store.upsertSeriesBinding(seriesId: seriesId, templateId: clean, folderPath: folder)
            }
        }
    }

    public func updateSelectedSessionMemo(_ text: String, showFeedback: Bool = false) {
        guard var record = selectedRecord else { return }
        guard text != record.notepadText else {
            if showFeedback { exportFeedback = "速记已是最新" }
            return
        }
        record.notepadText = text
        record.updatedAt = Date()
        selectedRecord = record
        syncPastSessionsCache(record)
        if record.id == currentSessionID {
            userNotepadText = text
        }
        let id = record.id
        saveHistory { try $0.updateSessionFields(id: id, notepadText: text) }
        if showFeedback {
            exportFeedback = "已保存本场速记"
        }
    }

    public func updateSelectedSessionSummary(_ markdown: String, showFeedback: Bool = false) {
        guard var record = selectedRecord else { return }
        guard markdown != record.summaryMarkdown else {
            if showFeedback { exportFeedback = "纪要已是最新" }
            return
        }
        record.summaryMarkdown = markdown
        record.updatedAt = Date()
        selectedRecord = record
        syncPastSessionsCache(record)
        let id = record.id
        saveHistory { try $0.updateSessionFields(id: id, summaryMarkdown: markdown) }
        if showFeedback {
            exportFeedback = "已保存纪要修改"
        }
    }

    internal func syncPastSessionsCache(_ updated: MeetingSessionRecord) {
        if let idx = pastSessions.firstIndex(where: { $0.id == updated.id }) {
            pastSessions[idx] = updated
        }
    }

    // MARK: - Custom Summary Templates

    public func saveCustomSummaryTemplate(_ template: SummaryTemplate) {
        var clean = template
        clean.isBuiltIn = false
        clean.name = clean.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.name.isEmpty else { return }
        updateListenConfig { cfg in
            if let idx = cfg.customSummaryTemplates.firstIndex(where: { $0.id == clean.id }) {
                cfg.customSummaryTemplates[idx] = clean
            } else {
                cfg.customSummaryTemplates.append(clean)
            }
        }
        exportFeedback = "已保存自定义模板「\(clean.name)」"
    }

    public func deleteCustomSummaryTemplate(id: String) {
        updateListenConfig { cfg in
            cfg.customSummaryTemplates.removeAll { $0.id == id }
            if cfg.defaultSummaryTemplateId == id {
                cfg.defaultSummaryTemplateId = "auto"
            }
        }
        exportFeedback = "已删除自定义模板"
    }

    public func saveAutoSummaryFormatInstruction(_ instruction: String) {
        let trimmed = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        updateListenConfig { $0.autoSummaryFormatInstruction = trimmed }
        exportFeedback = trimmed.isEmpty ? "已恢复默认自动排版格式" : "已保存自动排版格式指令"
    }

    // MARK: - Summary Regeneration, Shorter/Longer Adjustment & Auto-Title

    public func regenerateSummaryForSelectedSession(templateID: String? = nil) {
        guard let record = selectedRecord else { return }
        let targetTemplateID = templateID ?? record.templateId
        updateSelectedSessionTemplate(targetTemplateID)
        let template = configProvider().resolvedSummaryTemplate(id: targetTemplateID)
        let sessionId = record.id
        let (effectiveCfg, apiKey) = resolvedLLMConfigAndKey()
        let terms = customDictionaryTerms
        let modeID = record.modeId
        let notepad = record.notepadText
        let preMemo = record.preMeetingMemo

        sessionTransformTask?.cancel()
        activeTransformCount += 1
        errorBanner = nil
        exportFeedback = "正在按「\(template.name)」生成会议纪要…"

        sessionTransformTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.activeTransformCount -= 1 }

            let allEntries: [TranscriptEntry] = await withCheckedContinuation { cont in
                self.historyOperation({ try $0.fetchTranscriptLines(sessionId: sessionId, limit: 4000, offset: 0) }) { res in
                    cont.resume(returning: (try? res.get()) ?? [])
                }
            }
            guard !Task.isCancelled else { return }
            guard !allEntries.isEmpty || !notepad.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                self.errorBanner = "该会议暂无转写或速记内容，无法生成纪要。"
                return
            }

            let budget: Int = switch effectiveCfg.preferredProvider {
            case .appleIntelligence: 1_600
            case .ollama: 2_400
            case .openAICompatible, .localCLIAgent: 6_000
            }

            do {
                let summaryBuilder = ListenSessionSummary(
                    modeID: modeID,
                    template: template,
                    autoFormatDirective: effectiveCfg.autoSummaryFormatInstruction
                )
                let prompt = try await summaryBuilder.makePrompt(
                    entries: allEntries,
                    notepad: notepad,
                    preMeetingMemo: preMemo,
                    dictionaryTerms: terms,
                    characterBudget: budget
                ) { partPrompt, part, total in
                    self.exportFeedback = "正在提炼第 \(part)/\(total) 段要点…"
                    var partialNote = ""
                    for try await delta in self.reasoningRouter.streamAnswer(prompt: partPrompt, config: effectiveCfg, apiKey: apiKey) {
                        try Task.checkCancellation()
                        partialNote += delta
                    }
                    return partialNote
                }

                var resultMarkdown = ""
                for try await delta in self.reasoningRouter.streamAnswer(prompt: prompt, config: effectiveCfg, apiKey: apiKey) {
                    try Task.checkCancellation()
                    resultMarkdown += delta
                    if self.selectedRecord?.id == sessionId {
                        self.selectedRecord?.summaryMarkdown = resultMarkdown
                    }
                }
                let finalMarkdown = resultMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !finalMarkdown.isEmpty else { throw ListenSessionSummary.SummaryError.empty }

                self.updateSelectedSessionSummary(finalMarkdown)
                self.onAICallCompleted?()
                self.exportFeedback = "已按「\(template.name)」更新会议纪要"
                self.autoGenerateTitleIfGeneric(
                    sessionId: sessionId,
                    currentTitle: self.selectedRecord?.windowTitle ?? record.windowTitle,
                    summaryMarkdown: finalMarkdown,
                    notepad: notepad,
                    entries: allEntries
                )
            } catch {
                guard !Task.isCancelled else { return }
                self.errorBanner = "生成纪要失败：\(error.localizedDescription)"
            }
        }
    }

    public func adjustSelectedSessionSummary(_ adjustment: SummaryAdjustmentKind) {
        guard let record = selectedRecord else { return }
        let current = record.summaryMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !current.isEmpty else {
            errorBanner = "请先生成会议纪要后再调整篇幅。"
            return
        }
        let sessionId = record.id
        let (effectiveCfg, apiKey) = resolvedLLMConfigAndKey()

        sessionTransformTask?.cancel()
        activeTransformCount += 1
        errorBanner = nil
        exportFeedback = "正在将纪要调整为「\(adjustment.displayTitle)」…"

        sessionTransformTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.activeTransformCount -= 1 }

            let allEntries = self.selectedPastSessionTranscripts
            let prompt = ListenSessionSummary.makeAdjustSummaryPrompt(
                currentSummary: current,
                adjustment: adjustment,
                notepad: record.notepadText,
                entries: allEntries
            )
            do {
                var result = ""
                for try await delta in self.reasoningRouter.streamAnswer(prompt: prompt, config: effectiveCfg, apiKey: apiKey) {
                    try Task.checkCancellation()
                    result += delta
                    if self.selectedRecord?.id == sessionId {
                        self.selectedRecord?.summaryMarkdown = result
                    }
                }
                let clean = result.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !clean.isEmpty else { throw ListenSessionSummary.SummaryError.empty }
                self.updateSelectedSessionSummary(clean)
                self.onAICallCompleted?()
                self.exportFeedback = "已生成「\(adjustment.displayTitle)」版本纪要"
            } catch {
                guard !Task.isCancelled else { return }
                self.errorBanner = "调整纪要失败：\(error.localizedDescription)"
            }
        }
    }

    public func autoGenerateTitleIfGeneric(
        sessionId: String,
        currentTitle: String,
        summaryMarkdown: String,
        notepad: String,
        entries: [TranscriptEntry]
    ) {
        let genericTitles: Set<String> = ["Tally Meeting", "独立听会", "未命名会议", "未命名日程", ""]
        guard genericTitles.contains(currentTitle.trimmingCharacters(in: .whitespacesAndNewlines)) else { return }
        let (effectiveCfg, apiKey) = resolvedLLMConfigAndKey()
        let prompt = ListenSessionSummary.makeAutoTitlePrompt(
            summaryMarkdown: summaryMarkdown,
            notepad: notepad,
            transcriptSample: entries
        )
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                var raw = ""
                for try await delta in self.reasoningRouter.streamAnswer(prompt: prompt, config: effectiveCfg, apiKey: apiKey) {
                    raw += delta
                }
                let cleaned = raw
                    .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'“”《》【】# ")))
                    .components(separatedBy: .newlines)
                    .first?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard cleaned.count >= 2, cleaned.count <= 40 else { return }
                if self.currentSessionID == sessionId {
                    self.windowTitle = cleaned
                }
                if var rec = self.selectedRecord, rec.id == sessionId {
                    rec.windowTitle = cleaned
                    self.selectedRecord = rec
                    self.syncPastSessionsCache(rec)
                }
                self.saveHistory { try $0.updateSessionFields(id: sessionId, title: cleaned) }
                self.reloadPastSessions()
            } catch {
                // 自动标题属于增强体验，失败静默忽略不影响主纪要。
            }
        }
    }

    // MARK: - Inline Transcript Editing & RFC 6902 Term Correction

    public func updatePersistedTranscriptLine(rowID: Int64, newText: String) {
        guard let sessionId = selectedPastSessionID else { return }
        let clean = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        if let idx = selectedPastSessionTranscripts.firstIndex(where: { $0.dbRowID == rowID }) {
            selectedPastSessionTranscripts[idx].text = clean
        }
        saveHistory { try $0.updatePersistedTranscriptRow(rowID: rowID, sessionId: sessionId, newText: clean) }
        exportFeedback = "已保存该条转写修改"
    }

    public func reassignPersistedTranscriptSpeaker(
        rowID: Int64,
        speaker: TranscriptSpeaker,
        displayName: String?,
        applyToAllMatchingCluster: Bool = false
    ) {
        guard let sessionId = selectedPastSessionID,
              let idx = selectedPastSessionTranscripts.firstIndex(where: { $0.dbRowID == rowID }) else { return }
        let existing = selectedPastSessionTranscripts[idx]
        let cleanName = displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
        if applyToAllMatchingCluster,
           speaker == .window,
           let cid = existing.speakerClusterID,
           let cleanName, !cleanName.isEmpty {
            for i in selectedPastSessionTranscripts.indices where selectedPastSessionTranscripts[i].speakerClusterID == cid {
                selectedPastSessionTranscripts[i].speakerName = cleanName
            }
            saveHistory { try $0.updateSpeakerNameInSession(sessionId: sessionId, clusterID: cid, newName: cleanName) }
            exportFeedback = "已将本场同声纹发言全部重命名为「\(cleanName)」"
            return
        }

        var updated = existing
        updated.speaker = speaker
        updated.speakerName = (cleanName?.isEmpty == false) ? cleanName : nil
        selectedPastSessionTranscripts[idx] = updated
        let token = LocalKnowledgeFTSStore.encodeStoredSpeaker(updated)
        saveHistory { try $0.updatePersistedTranscriptRow(rowID: rowID, sessionId: sessionId, newSpeakerToken: token) }
        exportFeedback = "已更新该条发言人归属"
    }

    public func deletePersistedTranscriptLine(rowID: Int64) {
        guard let sessionId = selectedPastSessionID else { return }
        selectedPastSessionTranscripts.removeAll { $0.dbRowID == rowID }
        saveHistory { try $0.deletePersistedTranscriptRow(rowID: rowID, sessionId: sessionId) }
        exportFeedback = "已删除该条转写"
    }

    /// RFC 6902 保结构术语纠错（仅改错词不改结构与时间戳，并保留完整撤销快照）
    public func runTranscriptTermCorrectionForSelectedSession() {
        guard let sessionId = selectedPastSessionID, !selectedPastSessionTranscripts.isEmpty else {
            errorBanner = "当前会议暂无可校对的转写条目。"
            return
        }
        let snapshot = selectedPastSessionTranscripts
        let (effectiveCfg, apiKey) = resolvedLLMConfigAndKey()
        let terms = customDictionaryTerms

        sessionTransformTask?.cancel()
        activeTransformCount += 1
        errorBanner = nil
        exportFeedback = "正在按个人术语词典执行保结构纠错…"

        sessionTransformTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.activeTransformCount -= 1 }

            // 按 40 条分批执行，兼顾上下文准确度与输出稳定性
            let batchSize = 40
            var working = snapshot
            var totalApplied = 0
            var changedRows: [(rowID: Int64, newText: String)] = []

            do {
                var start = 0
                while start < working.count {
                    try Task.checkCancellation()
                    let end = min(working.count, start + batchSize)
                    let slice = Array(working[start..<end])
                    let prompt = TranscriptPatchEngine.buildPrompt(entries: slice, dictionaryTerms: terms)
                    var raw = ""
                    for try await delta in self.reasoningRouter.streamAnswer(prompt: prompt, config: effectiveCfg, apiKey: apiKey) {
                        try Task.checkCancellation()
                        raw += delta
                    }
                    let result = TranscriptPatchEngine.parseAndApply(rawLLMOutput: raw, to: slice)
                    for op in result.operations {
                        let globalIdx = start + op.index
                        if working.indices.contains(globalIdx) {
                            working[globalIdx].text = op.newText
                            totalApplied += 1
                            if let rowID = op.rowID {
                                changedRows.append((rowID, op.newText))
                            }
                        }
                    }
                    start = end
                }

                guard totalApplied > 0 else {
                    self.exportFeedback = "校对完成：未发现需要修正的术语或明显错别字"
                    return
                }

                self.lastTranscriptPatchBackup = (sessionId: sessionId, entries: snapshot, count: totalApplied, replacement: nil)
                if self.selectedPastSessionID == sessionId {
                    self.selectedPastSessionTranscripts = working
                }
                let finalChanges = changedRows
                self.saveHistory { store in
                    for row in finalChanges {
                        try store.updatePersistedTranscriptRow(rowID: row.rowID, sessionId: sessionId, newText: row.newText)
                    }
                }
                self.onAICallCompleted?()
                self.exportFeedback = "已完成术语纠错：修正 \(totalApplied) 处，支持一键撤销"
            } catch {
                guard !Task.isCancelled else { return }
                self.errorBanner = "术语纠错失败：\(error.localizedDescription)"
            }
        }
    }

    public func undoLastTranscriptTermCorrection() {
        guard let backup = lastTranscriptPatchBackup, !isTransformingSession else { return }
        // Re-transcription assigns new database row IDs. A page-level edit cannot restore it.
        if let replacement = backup.replacement {
            guard canModifyRecording(id: backup.sessionId) else { return }
            activeTransformCount += 1
            historyOperation({ store in
                let current = try store.fetchTranscriptLines(sessionId: backup.sessionId, limit: .max)
                guard current.elementsEqual(replacement, by: { lhs, rhs in
                    lhs.dbRowID == rhs.dbRowID && lhs.text == rhs.text && lhs.elapsedSeconds == rhs.elapsedSeconds
                        && LocalKnowledgeFTSStore.encodeStoredSpeaker(lhs) == LocalKnowledgeFTSStore.encodeStoredSpeaker(rhs)
                }) else { throw LocalKnowledgeStoreError.stepFailed(L10n.tr("insights.stale", default: "转写已变化，请重新检查。")) }
                try store.replaceSessionTranscripts(sessionId: backup.sessionId, entries: backup.entries)
            }) { [weak self] result in
                guard let self else { return }
                self.activeTransformCount -= 1
                if case let .failure(error) = result { self.historyError = error.localizedDescription; return }
                self.lastTranscriptPatchBackup = nil
                if self.selectedPastSessionID == backup.sessionId { self.loadLines(id: backup.sessionId, requestedTab: "transcript") }
            }
            return
        }
        lastTranscriptPatchBackup = nil
        if selectedPastSessionID == backup.sessionId {
            selectedPastSessionTranscripts = backup.entries
        }
        saveHistory { store in
            for entry in backup.entries {
                if let rowID = entry.dbRowID {
                    try store.updatePersistedTranscriptRow(rowID: rowID, sessionId: backup.sessionId, newText: entry.text)
                }
            }
        }
        exportFeedback = "已撤销最近一次术语纠错（恢复 \(backup.count) 处原文）"
    }

    // MARK: - Post-Meeting Contextual Chat & Reviewed Proposals

    public func sendHistoryChatMessage(_ rawQuestion: String) {
        guard let record = selectedRecord else { return }
        let question = rawQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return }

        if historyChatSentHistory.first != question {
            historyChatSentHistory.insert(question, at: 0)
            if historyChatSentHistory.count > 40 {
                historyChatSentHistory.removeLast(historyChatSentHistory.count - 40)
            }
        }

        historyChatMessages.append(MeetingChatMessage(role: .user, text: question))
        let assistantID = UUID()
        historyChatMessages.append(MeetingChatMessage(
            id: assistantID,
            role: .assistant,
            text: "",
            activitySteps: ["读取当前会议《\(record.windowTitle)》上下文"],
            isStreaming: true
        ))

        let sessionId = record.id
        let (effectiveCfg, apiKey) = resolvedLLMConfigAndKey()
        let recentHistory = Array(historyChatMessages.dropLast().suffix(6))
        let currentTranscripts = selectedPastSessionTranscripts
        let store = knowledgeStore

        historyChatTask?.cancel()
        isHistoryChatStreaming = true

        historyChatTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isHistoryChatStreaming = false
                if let idx = self.historyChatMessages.firstIndex(where: { $0.id == assistantID }) {
                    self.historyChatMessages[idx].isStreaming = false
                }
            }

            var steps: [String] = ["读取当前会议《\(record.windowTitle)》（\(currentTranscripts.count) 条转写）"]
            let (kbHits, pastHits, seriesHistory): ([KnowledgeChunkMatch], [PastMeetingHit], [MeetingSessionRecord]) = await Task.detached(priority: .userInitiated) {
                let kb = (try? store.searchKnowledge(query: question, limit: 3)) ?? []
                let past = (try? store.searchAcrossPastMeetings(query: question, excludingSessionId: sessionId, limit: 3)) ?? []
                let series = record.calendarSeriesId.isEmpty
                    ? []
                    : ((try? store.listRecurringSeriesHistory(seriesId: record.calendarSeriesId, excludingSessionId: sessionId, limit: 3)) ?? [])
                return (kb, past, series)
            }.value
            guard !Task.isCancelled else { return }

            if !kbHits.isEmpty {
                steps.append("检索本地知识库命中 \(kbHits.count) 份资料")
            }
            if !pastHits.isEmpty {
                steps.append("关联 \(pastHits.count) 条跨会议历史原话")
            }
            if !seriesHistory.isEmpty {
                steps.append("载入同系列往期会议 \(seriesHistory.count) 场")
            }
            if let idx = self.historyChatMessages.firstIndex(where: { $0.id == assistantID }) {
                self.historyChatMessages[idx].activitySteps = steps
            }

            var contextBlocks: [String] = [
                "【会议标题】\(record.windowTitle)",
                record.folderPath.isEmpty ? "" : "【所属文件夹】\(record.folderPath)",
                record.notepadText.isEmpty ? "" : "【用户速记】\n\(String(record.notepadText.prefix(1600)))",
                record.summaryMarkdown.isEmpty ? "" : "【当前纪要】\n\(String(record.summaryMarkdown.prefix(2600)))"
            ].filter { !$0.isEmpty }

            if !currentTranscripts.isEmpty {
                let excerpt = currentTranscripts.prefix(120)
                    .map { "[\($0.formattedElapsedTime)][\($0.resolvedSpeakerLabel)] \($0.text)" }
                    .joined(separator: "\n")
                contextBlocks.append("【本场转写片段】\n\(String(excerpt.prefix(4200)))")
            }
            if !kbHits.isEmpty {
                let kbText = kbHits.map { "- [\($0.sourceTitle)] \(String($0.content.prefix(240)))" }.joined(separator: "\n")
                contextBlocks.append("【本地知识库命中】\n\(kbText)")
            }
            if !pastHits.isEmpty {
                let pastText = pastHits.map { "- [往期《\($0.windowTitle)》 \($0.speaker)] \($0.content)" }.joined(separator: "\n")
                contextBlocks.append("【其他历史会议命中】\n\(pastText)")
            }
            if !seriesHistory.isEmpty {
                let seriesText = seriesHistory.map { "- 《\($0.windowTitle)》：\(String($0.summaryMarkdown.prefix(240)))" }.joined(separator: "\n")
                contextBlocks.append("【同系列近期会议纪要】\n\(seriesText)")
            }
            if recentHistory.count > 1 {
                let convo = recentHistory.dropLast().map { msg in
                    "\(msg.role == .user ? "用户" : "助手")：\(String(msg.text.prefix(400)))"
                }.joined(separator: "\n")
                contextBlocks.append("【本轮对话上文】\n\(convo)")
            }
            contextBlocks.append("【当前用户问题】\n\(question)")

            let prompt = FusedCopilotPrompt(
                systemInstructions: "你是 Tally Meeting 本地会议知识助手。严格依据提供的会议速记、纪要、转写、往期会议与本地知识库作答，明确区分本场与往期出处，未知事实严禁编造；回答简洁专业，使用简体中文。",
                userPrompt: contextBlocks.joined(separator: "\n\n"),
                citedSourceTitles: kbHits.map(\.sourceTitle)
            )

            do {
                var acc = ""
                for try await delta in self.reasoningRouter.streamAnswer(prompt: prompt, config: effectiveCfg, apiKey: apiKey) {
                    try Task.checkCancellation()
                    acc += delta
                    if let idx = self.historyChatMessages.firstIndex(where: { $0.id == assistantID }) {
                        self.historyChatMessages[idx].text = acc
                    }
                }
                self.onAICallCompleted?()
            } catch {
                guard !Task.isCancelled else { return }
                if let idx = self.historyChatMessages.firstIndex(where: { $0.id == assistantID }) {
                    self.historyChatMessages[idx].text = "回答失败：\(error.localizedDescription)"
                }
            }
        }
    }

    public func stageProposalForSelectedSession(kind: String, proposedContent: String, source: String = "chat") {
        guard let sessionId = selectedPastSessionID else { return }
        let clean = proposedContent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        historyOperation({ store in
            try store.createProposal(meetingId: sessionId, kind: kind, proposedContent: clean, source: source)
        }) { [weak self] result in
            guard let self else { return }
            switch result {
            case let .success(proposal):
                self.pendingProposals.insert(proposal, at: 0)
                self.exportFeedback = "已提交待审阅\(proposal.kindDisplayName)修订，请核对 Diff 后确认应用"
            case let .failure(error):
                self.errorBanner = "提交修订失败：\(error.localizedDescription)"
            }
        }
    }

    public func refreshPendingProposalsForSelectedSession() {
        guard let sessionId = selectedPastSessionID else { return }
        historyOperation({ try $0.listProposals(meetingId: sessionId, status: "pending", limit: 10) }) { [weak self] result in
            if case let .success(items) = result, self?.selectedPastSessionID == sessionId {
                self?.pendingProposals = items
            }
        }
    }

    public func resolvePendingProposal(id: String, apply: Bool) {
        guard let existing = pendingProposals.first(where: { $0.id == id }) else { return }
        if apply, let rec = selectedRecord, rec.id == existing.meetingId {
            let prev = existing.kind == "memo" ? rec.notepadText : rec.summaryMarkdown
            lastProposalUndoBackup = (sessionId: rec.id, kind: existing.kind, previousContent: prev)
        }
        historyOperation({ try $0.resolveProposal(id: id, apply: apply) }) { [weak self] result in
            guard let self else { return }
            switch result {
            case let .success(resolved):
                self.pendingProposals.removeAll { $0.id == id }
                if apply, var rec = self.selectedRecord, rec.id == resolved.meetingId {
                    if resolved.kind == "memo" {
                        rec.notepadText = resolved.proposedContent
                    } else {
                        rec.summaryMarkdown = resolved.proposedContent
                    }
                    rec.updatedAt = Date()
                    self.selectedRecord = rec
                    self.syncPastSessionsCache(rec)
                    self.exportFeedback = "已应用\(resolved.kindDisplayName)修订（支持一键撤销）"
                } else {
                    self.exportFeedback = "已拒绝该修订提案"
                }
            case let .failure(error):
                self.errorBanner = "处理修订失败：\(error.localizedDescription)"
            }
        }
    }

    public func undoLastAppliedProposal() {
        guard let backup = lastProposalUndoBackup else { return }
        lastProposalUndoBackup = nil
        if var rec = selectedRecord, rec.id == backup.sessionId {
            if backup.kind == "memo" {
                rec.notepadText = backup.previousContent
                saveHistory { try $0.updateSessionFields(id: backup.sessionId, notepadText: backup.previousContent) }
            } else {
                rec.summaryMarkdown = backup.previousContent
                saveHistory { try $0.updateSessionFields(id: backup.sessionId, summaryMarkdown: backup.previousContent) }
            }
            selectedRecord = rec
            syncPastSessionsCache(rec)
            exportFeedback = "已撤销最近一次提案修订"
        }
    }

    // MARK: - Selected Session Markdown Export

    public func renderMarkdownForSelectedSession() -> String {
        guard let record = selectedRecord else { return renderFullMarkdownNote() }
        let modeName = configProvider().resolvedMode(id: record.modeId).name
        return ObsidianNoteExporter.renderMarkdown(
            session: record,
            modeName: modeName,
            transcripts: selectedPastSessionTranscripts,
            answers: [],
            summaryMarkdown: record.summaryMarkdown,
            notepadText: record.notepadText
        )
    }

    public func copySelectedSessionMarkdown() {
        let md = renderMarkdownForSelectedSession()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(md, forType: .string)
        exportFeedback = "已复制本场会议完整 Markdown 到剪贴板"
    }

    @discardableResult
    public func saveSelectedSessionObsidianMarkdown() -> URL? {
        guard let record = selectedRecord else { return saveObsidianMarkdownToDisk() }
        let config = configProvider()
        let dirURL: URL
        if !config.obsidianExportDirectory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            dirURL = URL(fileURLWithPath: (config.obsidianExportDirectory as NSString).expandingTildeInPath, isDirectory: true)
        } else {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Documents", isDirectory: true)
            dirURL = docs.appendingPathComponent(MeetingEdition.notesFolder, isDirectory: true)
        }
        do {
            try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
            let fileURL = dirURL.appendingPathComponent(ObsidianNoteExporter.suggestedFilename(for: record))
            try renderMarkdownForSelectedSession().write(to: fileURL, atomically: true, encoding: .utf8)
            exportFeedback = "已保存到 \(fileURL.lastPathComponent)"
            NSWorkspace.shared.activateFileViewerSelecting([fileURL])
            return fileURL
        } catch {
            errorBanner = "保存 Markdown 文件失败：\(error.localizedDescription)"
            return nil
        }
    }

    // MARK: - Phase 2: Import Audio/Video/Subtitles, Re-transcribe, Resume & Delete-Audio-Only

    #if TALLY_OFFICIAL
    private func confirmFileTranscription(_ files: [URL], token: String, replacing: Bool) async throws -> Bool {
        guard let rate = fileSpeechPrice(), rate > 0 else { return false }
        var estimate = 0
        for file in files {
            let asset = AVURLAsset(url: file)
            guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let formats = try await track.load(.formatDescriptions)
            let channels = formats.first.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee.mChannelsPerFrame }
            let seconds = try await asset.load(.duration).seconds
            guard seconds.isFinite && seconds > 0, seconds < 86400 * 365 else { throw CocoaError(.fileReadCorruptFile) }
            estimate += Int(ceil(seconds / 60 * Double(rate))) * (channels == 1 ? 1 : 2)
        }
        try Task.checkCancellation()
        guard managedTokenProvider?("tally-stt-offline") == token, fileSpeechPrice() == rate else { return false }
        let prompt = NSAlert()
        prompt.messageText = replacing ? L10n.tr("managed.retranscribe", default: "Cloud transcription")
                                       : L10n.tr("managed.offline", default: "File transcription")
        prompt.informativeText = (replacing
            ? L10n.tr("managed.retranscribeConfirm", default: "Upload and replace this transcript?")
            : L10n.tr("speech.cloudConsent", default: "Upload audio for transcription?"))
            + "\n\n≈ \(estimate) " + L10n.tr("managed.creditsUnit", default: "credits")
            + " · \(rate) " + L10n.tr("speech.rates", default: "credits/min")
        prompt.addButton(withTitle: prompt.messageText)
        prompt.addButton(withTitle: L10n.tr("managed.later", default: "Not now"))
        prompt.buttons.first?.keyEquivalent = ""
        prompt.buttons.last?.keyEquivalent = "\r"
        return prompt.runModal() == .alertFirstButtonReturn && !Task.isCancelled
            && managedTokenProvider?("tally-stt-offline") == token && fileSpeechPrice() == rate
    }
    #endif

    /// 导入本地音视频（`.m4a`/`.mp3`/`.wav`/`.mp4`/`.flac`/`.aac`）或字幕（`.srt`/`.vtt`）并创建新会议笔记
    public func importRecordingOrSubtitleFiles(urls: [URL]) {
        guard let url = urls.first else { return }
        let ext = url.pathExtension.lowercased()
        let title = url.deletingPathExtension().lastPathComponent
        let now = Date()
        let newSessionID = UUID().uuidString
        let cfg = configProvider()

        if ext == "srt" || ext == "vtt" {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let raw = try String(contentsOf: url, encoding: .utf8)
                let cues = SubtitleParser.parse(raw)
                guard !cues.isEmpty else {
                    errorBanner = "字幕文件中未解析到有效时间轴条目。"
                    return
                }
                let entries = cues.map { $0.toTranscriptEntry() }
                let record = MeetingSessionRecord(
                    id: newSessionID,
                    startedAt: now,
                    endedAt: now,
                    windowTitle: title.isEmpty ? "导入字幕会议" : title,
                    appBundleId: "import.subtitle",
                    modeId: activeMode.id,
                    summaryMarkdown: "",
                    notepadText: "",
                    folderPath: selectedFolderFilter ?? "",
                    templateId: cfg.defaultSummaryTemplateId,
                    updatedAt: now
                )
                historyOperation({ store in
                    try store.saveMeetingSession(record)
                    try store.replaceSessionTranscripts(sessionId: newSessionID, entries: entries)
                }) { [weak self] result in
                    guard let self else { return }
                    switch result {
                    case .success:
                        self.requestedNoteSubtab = "transcript"
                        self.reloadPastSessions()
                        self.loadLines(id: newSessionID)
                        self.exportFeedback = "已导入字幕「\(record.windowTitle)」（\(entries.count) 条），可一键生成结构化纪要"
                    case let .failure(error):
                        self.errorBanner = "导入字幕失败：\(error.localizedDescription)"
                    }
                }
            } catch {
                errorBanner = "读取字幕文件失败：\(error.localizedDescription)"
            }
            return
        }

        // 音视频导入：先复制到本地 recordings/ 并异步离线转写
        let sttKey = !prefersManagedSpeech() && cfg.sttEngine == .openAICompatibleSTT ? resolvedSTTAPIKey() : ""
        sessionTransformTask?.cancel()
        activeTransformCount += 1
        errorBanner = nil
        exportFeedback = "正在导入并解码「\(url.lastPathComponent)」…"

        sessionTransformTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.activeTransformCount -= 1 }

            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }

            let copiedExt = ext.isEmpty ? "m4a" : ext
            let localCopyURL = SessionAudioRecorder.recordingsDirectoryURL()
                .appendingPathComponent("\(newSessionID).\(copiedExt)", isDirectory: false)
            do {
                if FileManager.default.fileExists(atPath: localCopyURL.path) {
                    try? FileManager.default.removeItem(at: localCopyURL)
                }
                try FileManager.default.copyItem(at: url, to: localCopyURL)

                let record = MeetingSessionRecord(
                    id: newSessionID,
                    startedAt: now,
                    endedAt: now,
                    windowTitle: title.isEmpty ? "导入录音" : title,
                    appBundleId: "import.audio",
                    modeId: self.activeMode.id,
                    summaryMarkdown: "",
                    notepadText: "",
                    folderPath: self.selectedFolderFilter ?? "",
                    templateId: cfg.defaultSummaryTemplateId,
                    audioFilePath: localCopyURL.path,
                    updatedAt: now
                )
                self.saveHistory { try $0.saveMeetingSession(record) }
                self.reloadPastSessions()
                self.loadLines(id: newSessionID)

                let managed = self.managedTokenProvider?("tally-stt-offline")
                self.managedImport = managed != nil
                defer { if managed != nil { self.managedImport = false; self.onAICallCompleted?() } }
                #if TALLY_OFFICIAL
                if let managed, try await self.confirmFileTranscription([localCopyURL], token: managed, replacing: false) == false {
                    self.exportFeedback = L10n.tr("managed.later", default: "Not now")
                    return
                }
                #endif
                let entries = try await RecordingImportService.transcribeAudioFile(
                    url: localCopyURL,
                    config: cfg,
                    managedToken: managed,
                    sttAPIKey: sttKey
                ) { [weak self] progressText in
                    Task { @MainActor in
                        self?.exportFeedback = progressText
                    }
                }
                try Task.checkCancellation()
                try await withCheckedThrowingContinuation { continuation in
                    self.historyOperation({ store in
                        try store.replaceSessionTranscripts(sessionId: newSessionID, entries: entries)
                    }) { continuation.resume(with: $0) }
                }
                try Task.checkCancellation()
                self.requestedNoteSubtab = "transcript"
                self.loadLines(id: newSessionID)
                self.exportFeedback = "转写完成（\(entries.count) 条），可切换模板生成纪要"
            } catch {
                guard !Task.isCancelled else { return }
                self.errorBanner = "导入音视频失败：\(error.localizedDescription)"
            }
        }
    }

    /// 对当前历史会话留存的本地音频重新高精度转写（先自动保留撤销快照）
    public func retranscribeSelectedSessionAudio(overrideONNXModelID: String? = nil) {
        guard let record = selectedRecord, canModifyRecording(id: record.id) else { return }
        let path = record.audioFilePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else {
            errorBanner = "该场会议没有留存本地音频文件，无法重新转写。"
            return
        }
        #if TALLY_OFFICIAL
        let managed = overrideONNXModelID == nil ? managedTokenProvider?("tally-stt-offline") : nil
        #else
        let managed: String? = nil
        #endif
        let sessionId = record.id
        let cfg = configProvider()
        let sttKey = !prefersManagedSpeech() && cfg.sttEngine == .openAICompatibleSTT ? resolvedSTTAPIKey() : ""

        sessionTransformTask?.cancel()
        activeTransformCount += 1
        errorBanner = nil
        exportFeedback = "正在使用高精度模型重新转写本地录音…"

        sessionTransformTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.activeTransformCount -= 1 }
            do {
                let files = try RecordingSegments.files(path: path, directory: SessionAudioRecorder.recordingsDirectoryURL())
                self.managedImport = managed != nil
                defer { if managed != nil { self.managedImport = false; self.onAICallCompleted?() } }
                #if TALLY_OFFICIAL
                if let managed {
                    guard try await self.confirmFileTranscription(files, token: managed, replacing: true),
                          self.selectedRecord?.id == record.id else {
                        self.exportFeedback = L10n.tr("managed.later", default: "Not now")
                        return
                    }
                }
                #endif
                var combined: [TranscriptEntry] = []
                var offset: TimeInterval = 0
                for file in files {
                    try Task.checkCancellation()
                    if let managed, self.managedTokenProvider?("tally-stt-offline") != managed { throw CancellationError() }
                    let lines = try await RecordingImportService.transcribeAudioFile(
                        url: file, config: cfg, managedToken: managed, sttAPIKey: sttKey, overrideONNXModelID: overrideONNXModelID
                    ) { [weak self] progressText in
                        Task { @MainActor in self?.exportFeedback = progressText }
                    }
                    combined += lines.map {
                        TranscriptEntry(timestamp: $0.timestamp, elapsedSeconds: offset + $0.elapsedSeconds,
                                        speaker: $0.speaker, text: $0.text, isFinal: $0.isFinal, isTodo: $0.isTodo,
                                        speakerClusterID: $0.speakerClusterID, speakerName: $0.speakerName)
                    }
                    if file != files.last { offset += try AVAudioPlayer(contentsOf: file).duration }
                }
                try Task.checkCancellation()
                guard !combined.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
                let fresh = combined
                let (previous, replacement): ([TranscriptEntry], [TranscriptEntry]) = try await withCheckedThrowingContinuation { continuation in
                    self.historyOperation({ store in
                        let before = try store.fetchTranscriptLines(sessionId: sessionId, limit: .max)
                        try store.replaceSessionTranscripts(sessionId: sessionId, entries: fresh)
                        return (before, try store.fetchTranscriptLines(sessionId: sessionId, limit: .max))
                    }) { continuation.resume(with: $0) }
                }
                self.lastTranscriptPatchBackup = (sessionId: sessionId, entries: previous, count: fresh.count, replacement: replacement)
                if self.selectedPastSessionID == sessionId {
                    self.loadLines(id: sessionId, requestedTab: "transcript")
                    self.exportFeedback = "已重新转写完成（共 \(fresh.count) 条），可点击「按模板重新生成」刷新纪要"
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.errorBanner = "重转写失败：\(error.localizedDescription)"
            }
        }
    }

    public func canModifyRecording(id: String) -> Bool {
        !isTransformingSession && (id != currentSessionID || (canStartRecording && !isPaused))
    }

    public func deleteSelectedSessionAudioOnly() {
        guard let record = selectedRecord, canModifyRecording(id: record.id), !record.audioFilePath.isEmpty else { return }
        let sid = record.id
        activeTransformCount += 1
        historyError = nil
        exportFeedback = L10n.tr("record.working", default: "正在处理…")
        historyOperation({ store in
            try RecordingSegments.remove(path: record.audioFilePath, sessionID: sid, directory: SessionAudioRecorder.recordingsDirectoryURL())
            try store.updateSessionFields(id: sid, audioFilePath: "")
        }) { [weak self] result in
            guard let self else { return }
            self.activeTransformCount -= 1
            if case let .failure(error) = result {
                self.exportFeedback = nil
                self.historyError = L10n.tr("record.deleteFailed", default: "删除失败，请重试") + " " + error.localizedDescription
                return
            }
            if self.currentSessionID == sid { self.activeAudioFilePath = "" }
            if self.selectedRecord?.id == sid { self.selectedRecord?.audioFilePath = "" }
            self.reloadPastSessions()
            self.exportFeedback = L10n.tr("record.deleted", default: "录音已删除，文字记录已保留")
        }
    }

    public func resumeListeningInSelectedSession(id: String? = nil) {
        guard canStartRecording, !isPaused, let sid = id ?? selectedRecord?.id else { return }
        activeTransformCount += 1
        historyError = nil
        statusBanner = L10n.tr("record.starting", default: "正在准备录音…")
        historyOperation({ store in
            guard let record = try store.listMeetingSessions(limit: 1, id: sid).first else {
                throw CocoaError(.fileReadNoSuchFile)
            }
            let lines = try store.fetchTranscriptLines(sessionId: sid, limit: .max)
            let files = try RecordingSegments.files(path: record.audioFilePath, directory: SessionAudioRecorder.recordingsDirectoryURL())
            let duration = files.reduce(0.0) { $0 + ((try? AVAudioPlayer(contentsOf: $1).duration) ?? 0) }
            return (record, lines, duration)
        }) { [weak self] result in
            guard let self else { return }
            self.activeTransformCount -= 1
            guard self.canStartRecording else { return }
            do {
                let (record, lines, duration) = try result.get()
                self.clearCurrentSession()
                self.currentSessionID = sid
                self.originalStartDate = record.startedAt
                self.savedSummary = record.summaryMarkdown
                self.windowTitle = record.windowTitle
                self.userNotepadText = record.notepadText
                self.preMeetingMemoSnapshot = record.preMeetingMemo
                self.activeFolderPath = record.folderPath
                self.activeTemplateID = record.templateId
                self.activeMode = self.configProvider().resolvedMode(id: record.modeId)
                self.activeCalendarSeriesID = record.calendarSeriesId
                self.activeAudioFilePath = record.audioFilePath
                self.accumulatedElapsedBeforePause = max(duration, lines.last?.elapsedSeconds ?? 0)
                self.entries = Array(lines.suffix(400))
                self.earlierEntries = Array(lines.dropLast(400))
                self.pausedAt = record.endedAt ?? Date()
                self.onResumeFromHistory?()
                Task { await self.startListening() }
            } catch {
                self.errorBanner = error.localizedDescription
                self.historyError = error.localizedDescription
                self.statusBanner = L10n.tr("record.failed", default: "录音失败，请重试")
            }
        }
    }
}
