import AppKit
import ImageIO
import TallyMeetingCore
import TallySharedCore
import TallySharedUI
import UniformTypeIdentifiers
import Foundation

/// Isolated observable audio meter state so high-frequency waveform updates only redraw the compact pulse bars,
/// never invalidating the full floating drawer timeline.
@MainActor
@Observable
public final class ListenAudioMeterState {
    public var windowLevel: Float = 0
    public var micLevel: Float = 0
    public init() {}
}

@MainActor
@Observable
public final class ListenSessionCoordinator {
    public let pinID: UUID
    public let isStandalone: Bool
    public var windowTitle: String
    public var appName: String
    public var bundleID: String

    public var isListening: Bool = false
    public var isStarting: Bool = false
    public private(set) var isFinishing = false
    private var summarizeWhenFinished = false
    public var micEnabled: Bool
    public var autoAnswerEnabled: Bool
    public var activeEngineBadge: String = "Apple 端侧"
    public var activeMode: ListenModePreset
    public var statusBanner: String = "点击“开始”零打扰监听本窗口声音与画面上下文"
    public var errorBanner: String?
    @ObservationIgnored public let audioMeter = ListenAudioMeterState()
    public var windowLevel: Float { audioMeter.windowLevel }
    public var micLevel: Float { audioMeter.micLevel }
    public var elapsedClockText: String = "00:00"

    public var entries: [TranscriptEntry] = []
    // 浮窗只渲染最近的 400 条，较早的对话仍供整场总结和导出使用。
    internal var earlierEntries: [TranscriptEntry] = []
    public var activeWindowPartial: TranscriptEntry?
    public var activeMicPartial: TranscriptEntry?
    // 本地预览只用于浮窗显示，不进入自动接话、总结或历史记录。
    private var localPreviews: [TranscriptSpeaker: TranscriptEntry] = [:]
    public var displayedWindowPartial: TranscriptEntry? { activeWindowPartial ?? localPreviews[.window] }
    public var displayedMicPartial: TranscriptEntry? { activeMicPartial ?? localPreviews[.mic] }
    public var cards: [CopilotAnswerCard] = []
    public var isStreamingAnswer: Bool = false
    public var latestScreenOCR: String = ""
    public var capturedScreenSnippets: [String] = []
    public var capturedScreenImages: [Data] = []
    public var isCapturingScreenContext: Bool = false
    public var customQuestionText: String = ""
    public var knowledgeSources: [KnowledgeSourceRecord] = []
    public var exportFeedback: String?
    public var onAICallCompleted: (@MainActor () -> Void)?
    public var onListeningStateChanged: (@MainActor (Bool) -> Void)?
    var prefersManagedAI: @MainActor () -> Bool = { false }
    var prefersManagedSpeech: @MainActor () -> Bool = { false }
    var fileSpeechPrice: @MainActor () -> Int? = { nil }
    var managedTokenProvider: (@MainActor @Sendable (String) -> String?)?
    #if TALLY_OFFICIAL
    var onManagedUsage: TallyRealtimeSTTClient.Usage?
    var managedImport = false

    func revokeManagedSpeech() {
        speechService.revokeManagedSpeech()
        if managedImport { sessionTransformTask?.cancel() }
    }

    func revokeManagedAI() {
        answerTask?.cancel()
        historyChatTask?.cancel()
        speculativePrefetchTask?.cancel()
        if !managedImport { sessionTransformTask?.cancel() }
    }
    #else
    var managedImport = false
    #endif
    #if TALLY_OFFICIAL
    public var onTeleprompterEvent: (@MainActor (LiveQATeleprompterEvent) -> Void)?
    #endif
    var canBeginListening: (@MainActor () -> Bool)?
    var onFinalBotUtterance: (@MainActor (TranscriptEntry) -> Void)?
    var onBotAudioDrained: (@MainActor () -> Void)?
    var onUtterance: (@MainActor (TranscriptEntry) -> Void)?
    var onSummary: (@MainActor (String) -> Void)?
    var summarizeWorkspace = false
    internal var nextSessionIsNew = false
    internal var originalStartDate: Date?
    internal var savedSummary = ""
    public var isPaused: Bool { pausedAt != nil && !nextSessionIsNew && !isFinishing && !isListening && !isStarting }
    public var canStartRecording: Bool { !isClosed && !isStarting && !isListening && !isFinishing && !isStreamingAnswer && !isTransformingSession }
    public var recordingActionTitle: String {
        if isListening { return L10n.tr("record.pause", default: "暂停录音") }
        if isStarting { return L10n.tr("record.starting", default: "正在准备录音…") }
        if isFinishing { return L10n.tr("record.finishing", default: "正在保存…") }
        if isTransformingSession || isStreamingAnswer { return L10n.tr("record.working", default: "正在处理…") }
        return isPaused ? L10n.tr("record.resume", default: "继续录音") : L10n.tr("record.new", default: "开始新会议")
    }
    var onResumeFromHistory: (() -> Void)?
    private var cancelledStart = false
    private var liveStart = Date.distantFuture
    var liveEntries: [TranscriptEntry] { isListening ? entries.filter { $0.timestamp >= liveStart } : [] }
    var screenEnabled = false {
        didSet {
            guard !screenEnabled, oldValue else { return }
            resetScreenRead()
            latestVisualSpeakerName = nil
            clearCapturedScreenSnippets()
            answerTask?.cancel()
            isStreamingAnswer = false
        }
    }
    public var onStealthChanged: (@MainActor () -> Void)?

    // 资料、背景与历史管理状态（主要在独立 ListenHubWindow 中管理）
    public var answerLength: ListenAnswerLength
    public var seminarStrictMode: Bool
    public var preBriefNotes: String
    public var userNotepadText: String = ""
    public var customDictionaryTerms: [String]
    public var customActionButtons: [CustomListenActionButton]
    public var pastSessions: [MeetingSessionRecord] = []
    public var pastSearchQuery: String = ""
    public var pastSearchHits: [PastMeetingHit] = []
    public var selectedPastSessionID: String?
    public var selectedPastSessionTranscripts: [TranscriptEntry] = []
    public var isPushingWebhook: Bool = false

    // Phase 1: 单会议三视图、模板、文件夹、软删除撤销、提案审阅与历史多轮 Chat 状态
    public var activeTemplateID: String = "auto"
    public var activeFolderPath: String = ""
    public var activeCalendarSeriesID: String = ""
    public var preMeetingMemoSnapshot: String = ""
    public var activeAudioFilePath: String = ""
    public var availableFolders: [String] = []
    public var selectedFolderFilter: String? = nil
    public var pendingUndoDeletedSession: (id: String, title: String)? = nil
    public var pendingProposals: [MeetingProposalRecord] = []
    public var lastProposalUndoBackup: (sessionId: String, kind: String, previousContent: String)? = nil
    public var historyChatMessages: [MeetingChatMessage] = []
    public var historyChatSentHistory: [String] = []
    public var isHistoryChatStreaming: Bool = false
    // A cancelled task may finish after its replacement has already started.
    internal var activeTransformCount = 0
    public var isTransformingSession: Bool { activeTransformCount > 0 }
    private(set) var pendingHistoryWrites = 0
    public var lastTranscriptPatchBackup: (sessionId: String, entries: [TranscriptEntry], count: Int, replacement: [TranscriptEntry]?)? = nil
    public var requestedNoteSubtab: String? = nil

    internal var undoDeleteDismissTask: Task<Void, Never>?
    internal var historyChatTask: Task<Void, Never>?
    internal var sessionTransformTask: Task<Void, Never>?

    private var frameSnapshotProvider: (@MainActor () -> MeetingFrameSnapshot?)?
    private let ocrService: OCREyedropperService
    @ObservationIgnored private var isClosed = false
    @ObservationIgnored private var ocrGeneration: UInt64 = 0
    @ObservationIgnored private var lastScreenRead: (sequence: UInt64, luma: [UInt8]?, text: String, at: Date)?
    internal let knowledgeStore: LocalKnowledgeFTSStore
    // 同一气泡先写入、后合并；避免两条音轨几乎同时返回时，旧内容最后落盘。
    internal let transcriptWrites = DispatchQueue(label: "app.tally.listen.transcripts", qos: .utility)
    internal let reasoningRouter: ReasoningRouter
    internal let keychainStore: KeychainSecretStore
    internal let permissionManager: MeetingPermissionManager
    internal let configProvider: @MainActor () -> ListenSettingsConfig
    internal let updateListenConfig: @MainActor ((inout ListenSettingsConfig) -> Void) -> Void

    private let echoGuard = MicEchoGuard()
    private let autoGate = AutoAnswerGate()
    internal let audioCapture = ListenAudioCaptureService()
    private let sessionRecorder = SessionAudioRecorder()
    private let speechService: SpeechTranscriptionService
    internal let speakerTracker = RemoteSpeakerTracker()
    private let visualSpeakerService: ActiveSpeakerVisualService

    private var latestVisualSpeakerName: String?
    private var latestVisualSpeakerDetectedAt: Date = .distantPast
    private var isDetectingVisualSpeaker: Bool = false

    internal var sessionStartDate: Date?
    internal var pausedAt: Date?
    internal var accumulatedElapsedBeforePause: TimeInterval = 0
    internal var currentSessionID: String = UUID().uuidString
    private var tickerTask: Task<Void, Never>?
    private var answerTask: Task<Void, Never>?
    private var speculativePrefetchTask: Task<Void, Never>?
    private var pendingCommitTask: Task<Void, Never>?
    private var backgroundPartialSpeakerTask: Task<Void, Never>?
    private var lastPartialSpeakerResolveAt: Date = .distantPast
    private var cachedSpeculativePrefetch: (query: String, hits: [KnowledgeChunkMatch], fetchedAt: Date)?
    private var tickCounter: Int = 0
    private var lastWindowLevelAt: Date = .distantPast
    private var lastMicLevelAt: Date = .distantPast
    private var lastCommittedBubbleUpdatedAt: Date = .distantPast

    public init(
        pinID: UUID,
        isStandalone: Bool = false,
        windowTitle: String,
        appName: String,
        bundleID: String,
        frameSnapshotProvider: (@MainActor () -> MeetingFrameSnapshot?)? = nil,
        ocrService: OCREyedropperService,
        knowledgeStore: LocalKnowledgeFTSStore,
        reasoningRouter: ReasoningRouter,
        keychainStore: KeychainSecretStore,
        permissionManager: MeetingPermissionManager,
        configProvider: @escaping @MainActor () -> ListenSettingsConfig,
        updateListenConfig: @escaping @MainActor ((inout ListenSettingsConfig) -> Void) -> Void
    ) {
        self.pinID = pinID
        self.isStandalone = isStandalone
        self.windowTitle = windowTitle
        self.appName = appName
        self.bundleID = bundleID
        self.frameSnapshotProvider = frameSnapshotProvider
        self.ocrService = ocrService
        self.knowledgeStore = knowledgeStore
        self.reasoningRouter = reasoningRouter
        self.keychainStore = keychainStore
        self.permissionManager = permissionManager
        self.configProvider = configProvider
        self.updateListenConfig = updateListenConfig

        let cfg = configProvider()
        self.micEnabled = isStandalone && cfg.micDualTrackEnabled
        self.autoAnswerEnabled = isStandalone && cfg.autoAnswerEnabled
        self.activeMode = cfg.resolvedMode(id: cfg.defaultModeId)
        self.answerLength = cfg.answerLength
        self.seminarStrictMode = cfg.seminarStrictMode
        self.preBriefNotes = cfg.preBriefNotes
        self.customDictionaryTerms = cfg.customDictionaryTerms
        self.customActionButtons = cfg.customActionButtons
        self.activeTemplateID = cfg.defaultSummaryTemplateId
        self.activeEngineBadge = cfg.sttEngine.shortLabel
        self.speechService = SpeechTranscriptionService(echoGuard: echoGuard)
        self.visualSpeakerService = ActiveSpeakerVisualService(ocrService: ocrService)
        if isStandalone {
            self.statusBanner = "点击「开始」录制本场会议系统声音与麦克风，结束后一键生成结构化会议总结"
        }
        reloadKnowledgeSources()
        reloadPastSessions()
    }

    public func updateWindowMetadata(title: String, appName: String) {
        self.windowTitle = title
        self.appName = appName
    }

    public func setFrameSnapshotProvider(_ provider: (@MainActor () -> MeetingFrameSnapshot?)?) {
        resetScreenRead()
        self.frameSnapshotProvider = provider
    }

    public func applyCalendarMeetingContext(_ meeting: CalendarMeetingItem, preBrief: String) {
        guard canStartRecording, !isPaused else { return }
        if nextSessionIsNew { clearCurrentSession() }
        activeCalendarSeriesID = meeting.seriesID
        if !meeting.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            windowTitle = meeting.title
        }
        let cleaned = preBrief.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleaned.isEmpty {
            if preBriefNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                preBriefNotes = cleaned
            } else if !preBriefNotes.contains(cleaned) {
                preBriefNotes = String("\(cleaned)\n\n---\n\(preBriefNotes)".prefix(8000))
            }
            updateListenConfig { [notes = preBriefNotes] cfg in
                cfg.preBriefNotes = notes
            }
        }
        statusBanner = "已同步日程《\(meeting.title)》议程与参会人"
    }

    public func selectMode(_ mode: ListenModePreset) {
        activeMode = mode
        updateLocalPreview()
        statusBanner = mode.id == "study"
            ? "课程伴学 · 按 Esc 收起后继续听，结束时点「总结」生成课程笔记"
            : "已切换为【\(mode.name)】模式"
    }

    // MARK: - Listen Lifecycle

    public func toggleListening() {
        if isListening || isStarting {
            stopListening()
        } else {
            Task { await startListening() }
        }
    }

    public func startListening() async {
        guard canStartRecording else { return }
        guard canBeginListening?() != false else { return }
        if nextSessionIsNew {
            clearCurrentSession()
            userNotepadText = ""
            nextSessionIsNew = false
        }
        if accumulatedElapsedBeforePause == 0 && entries.isEmpty && earlierEntries.isEmpty {
            preMeetingMemoSnapshot = userNotepadText
        }
        resetScreenRead()
        cancelledStart = false
        liveStart = Date()
        lastCommittedBubbleUpdatedAt = .distantPast
        isStarting = true
        errorBanner = nil
        exportFeedback = nil

        let config = configProvider()
        customDictionaryTerms = config.customDictionaryTerms
        if config.ambientNoAudioMode && isStandalone {
            if sessionStartDate == nil {
                sessionStartDate = Date()
            }
            tickCounter = 0
            autoGate.reset()
            let sessionRecord = MeetingSessionRecord(
                id: currentSessionID,
                startedAt: originalStartDate ?? sessionStartDate ?? Date(),
                endedAt: nil,
                windowTitle: windowTitle,
                appBundleId: bundleID,
                modeId: activeMode.id,
                summaryMarkdown: savedSummary,
                notepadText: userNotepadText, folderPath: activeFolderPath, templateId: activeTemplateID,
                calendarSeriesId: activeCalendarSeriesID, preMeetingMemo: preMeetingMemoSnapshot, audioFilePath: activeAudioFilePath
            )
            originalStartDate = sessionRecord.startedAt
            pausedAt = nil
            if onFinalBotUtterance == nil { saveHistory { try $0.saveMeetingSession(sessionRecord) } }
            micEnabled = false
            activeEngineBadge = "无声副驾"
            isListening = true
            isStarting = false
            statusBanner = "无声 AI 副驾已就绪（零采集声卡与麦克风，仅融合屏幕与本地资料问答）"
            onListeningStateChanged?(true)
            startTickerLoop()
            return
        }

        statusBanner = "正在初始化音轨与语音引擎..."
        let effectiveSTTConfig = config
        let sttKey = resolvedSTTAPIKey()
        let managed = managedTokenProvider?("tally-stt-realtime")
        let preferManaged = prefersManagedSpeech()
        if isStandalone { micEnabled = config.requiresMicrophone }
        let effectiveMic = micEnabled
        if (effectiveMic && !permissionManager.hasMicrophoneAccess())
            || (!preferManaged && config.requiresAppleSpeech && !permissionManager.hasSpeechRecognitionAccess()) {
            isStarting = false
            errorBanner = L10n.tr("record.permission", default: "Review recording permissions")
            return
        }

        do {
            if sessionStartDate == nil {
                sessionStartDate = Date()
            }
            tickCounter = 0
            autoGate.reset()

            let sessionRecord = MeetingSessionRecord(
                id: currentSessionID,
                startedAt: originalStartDate ?? sessionStartDate ?? Date(),
                endedAt: nil,
                windowTitle: windowTitle,
                appBundleId: bundleID,
                modeId: activeMode.id,
                summaryMarkdown: savedSummary,
                notepadText: userNotepadText, folderPath: activeFolderPath, templateId: activeTemplateID,
                calendarSeriesId: activeCalendarSeriesID, preMeetingMemo: preMeetingMemoSnapshot, audioFilePath: activeAudioFilePath
            )
            originalStartDate = sessionRecord.startedAt
            if onFinalBotUtterance == nil { saveHistory { try $0.saveMeetingSession(sessionRecord) } }

            wireSpeechCallbacks()
            let savedProfiles = (try? knowledgeStore.listSpeakerProfiles()) ?? []
            speakerTracker.loadKnownProfiles(savedProfiles)
            AutoArchiveAndHooksService.dispatchHook(
                event: .beforeListeningStarted,
                sessionID: currentSessionID,
                title: windowTitle
            )
            if config.retainLocalAudioRecording {
                SessionAudioRecorder.pruneExpiredRecordings(retentionDays: config.localAudioRetentionDays)
                let isResuming = !activeAudioFilePath.isEmpty
                do {
                    let url = try sessionRecorder.start(
                    sessionID: currentSessionID,
                    micEnabled: effectiveMic,
                    appendSuffixIfExists: isResuming
                    )
                    activeAudioFilePath = url.path
                    let sid = currentSessionID
                    let path = url.path
                    saveHistory { try $0.updateSessionFields(id: sid, audioFilePath: path) }
                } catch {
                    errorBanner = L10n.tr("record.failed", default: "无法保存录音，请重试。") + " " + error.localizedDescription
                }
            }
            if LocalONNXModelManager.isSpeakerModelInstalled() {
                if let embedder = await LocalONNXModelManager.loadSpeakerEmbedder() {
                    speakerTracker.setCustomEmbeddingExtractor { samples, sampleRate in
                        embedder.extractEmbedding(samples: samples, sampleRate: sampleRate)
                    }
                } else {
                    errorBanner = "CAM++ 声纹模型加载失败，已使用原生轻量声纹区分。"
                }
            }
            guard !isClosed, !cancelledStart else { throw CancellationError() }
            try await speechService.start(
                config: effectiveSTTConfig,
                apiKey: sttKey,
                managedToken: managed == managedTokenProvider?("tally-stt-realtime") ? managed : nil,
                preferManagedSpeech: preferManaged,
                enableMicrophone: effectiveMic,
                contextualStrings: customDictionaryTerms
            )

            guard !isClosed, !cancelledStart else { throw CancellationError() }
            let speech = speechService
            let diarizer = speakerTracker
            let recorder = sessionRecorder
            let recordLocalAudio = config.retainLocalAudioRecording
            audioCapture.onWindowPCM = { chunk in
                if recordLocalAudio { recorder.append(samples: chunk.monoSamples, isMic: false) }
                diarizer.ingestWindowAudioSamples(chunk.monoSamples, rms: chunk.rms)
                speech.appendAudioChunk(chunk, speaker: .window)
            }
            audioCapture.onMicPCM = { chunk in
                if recordLocalAudio { recorder.append(samples: chunk.monoSamples, isMic: true) }
                speech.appendAudioChunk(chunk, speaker: .mic)
            }
            audioCapture.onStatusError = { [weak self] msg in
                Task { @MainActor [weak self] in
                    self?.errorBanner = msg
                }
            }

            let targetPID: pid_t? = nil
            let displayID: CGDirectDisplayID? = nil
            guard !isClosed, !cancelledStart else { throw CancellationError() }
            if config.requiresSystemAudio {
                try await audioCapture.startWindowAudioCapture(bundleID: bundleID, pid: targetPID, displayID: displayID, standalone: isStandalone)
                guard !isClosed, !cancelledStart else { throw CancellationError() }
            }
            if effectiveMic {
                try audioCapture.startMicrophoneCapture(preferredDeviceUID: config.preferredMicDeviceUID)
            }

            pausedAt = nil
            isListening = true
            isStarting = false
            onListeningStateChanged?(true)
            if config.audioSource == .microphone {
                statusBanner = L10n.tr("audio.mic", default: "Microphone")
            } else if activeMode.id == "study" {
                statusBanner = effectiveMic ? "课程伴学 · 麦克风已开启，按 Esc 收起后继续听" : "课程伴学 · 按 Esc 收起后继续听，结束时点「总结」生成课程笔记"
            } else if isStandalone {
                statusBanner = effectiveMic
                    ? "正在独立听会（系统声音 + 我）"
                    : "正在独立听会（系统声音）"
            } else {
                statusBanner = effectiveMic
                    ? "正在双轨听会（对方 + 我）"
                    : "正在监听对方会议声音"
            }
            startTickerLoop()
        } catch {
            speakerTracker.setCustomEmbeddingExtractor(nil)
            await audioCapture.stopAll()
            sessionRecorder.stop()
            sessionStartDate = nil
            await speechService.stop()
            isStarting = false
            if cancelledStart { statusBanner = "已取消启动"; return }
            let nsErr = error as NSError
            let desc = error.localizedDescription
            let isScreenCaptureTCC = (nsErr.domain == "com.apple.ScreenCaptureKit.SCStreamErrorDomain" && nsErr.code == -3801)
                || desc.localizedCaseInsensitiveContains("TCC")
                || desc.contains("捕捉")
                || desc.localizedCaseInsensitiveContains("declined")
            if isScreenCaptureTCC {
                errorBanner = "未获得「录屏与系统录音」权限，请点右侧「去授权」开启 Tally Meeting，重启应用后即可捕获会议声音。"
                statusBanner = "等待授权录屏与系统录音权限"
            } else {
                errorBanner = "启动听会失败：\(desc)"
                statusBanner = "启动失败"
            }
        }
    }

    /// Permanent removal, including while a permission prompt or local model load is in flight.
    func closeSession() {
        isClosed = true
        summarizeWorkspace = false
        summarizeWhenFinished = false
        answerTask?.cancel()
        speculativePrefetchTask?.cancel()
        stopListening()
    }

    func endWorkspaceSession() {
        nextSessionIsNew = true
        stopListening()
    }

    public func stopListening() {
        if isStarting { cancelledStart = true; return }
        guard isListening, !isFinishing else { return }
        isFinishing = true
        tickerTask?.cancel()
        tickerTask = nil
        answerTask?.cancel()
        answerTask = nil
        isStreamingAnswer = false

        let stoppedAt = Date()
        pausedAt = stoppedAt
        speechService.setLocalPreviewHandler(nil)
        localPreviews.removeAll()
        audioCapture.onWindowPCM = nil
        audioCapture.onMicPCM = nil
        audioCapture.onStatusError = nil
        isListening = false
        audioMeter.windowLevel = 0
        audioMeter.micLevel = 0
        backgroundPartialSpeakerTask?.cancel()
        backgroundPartialSpeakerTask = nil
        statusBanner = "正在保存最后一句…"
        if summarizeWorkspace { summarizeWhenFinished = true }
        onListeningStateChanged?(false)

        Task { @MainActor in
            await audioCapture.stopAll()
            if let recordedURL = sessionRecorder.stop(), FileManager.default.fileExists(atPath: recordedURL.path) {
                activeAudioFilePath = recordedURL.path
            }
            await speechService.stop()
            if managedTokenProvider?("tally-stt-realtime") != nil { onAICallCompleted?() }
            await pendingCommitTask?.value
            pendingCommitTask = nil
            // 尾句回调沿用本轮开始前的时间偏移与声纹；不把等待推理的时间算进录音。
            if let started = sessionStartDate {
                accumulatedElapsedBeforePause += stoppedAt.timeIntervalSince(started)
                sessionStartDate = nil
            }
            speakerTracker.setCustomEmbeddingExtractor(nil)
            activeWindowPartial = nil
            activeMicPartial = nil
            isFinishing = false
            statusBanner = nextSessionIsNew ? L10n.tr("record.ended", default: "会议已结束") : L10n.tr("record.paused", default: "已暂停")
            if onFinalBotUtterance != nil {
                onBotAudioDrained?()
                onBotAudioDrained = nil
                return
            }
            saveEndedSession(at: stoppedAt)
            if summarizeWhenFinished && !isClosed {
                summarizeWhenFinished = false
                summarizeMeeting()
            }
        }
    }

    private func saveEndedSession(at stoppedAt: Date) {
        let summary = savedSummary
        let endedRecord = MeetingSessionRecord(
            id: currentSessionID,
            startedAt: originalStartDate ?? stoppedAt.addingTimeInterval(-accumulatedElapsedBeforePause),
            endedAt: stoppedAt,
            windowTitle: windowTitle,
            appBundleId: bundleID,
            modeId: activeMode.id,
            summaryMarkdown: summary,
            notepadText: userNotepadText,
            folderPath: activeFolderPath,
            templateId: activeTemplateID,
            calendarSeriesId: activeCalendarSeriesID,
            preMeetingMemo: preMeetingMemoSnapshot,
            audioFilePath: activeAudioFilePath,
            updatedAt: stoppedAt
        )
        saveHistory { try $0.saveMeetingSession(endedRecord) }
        persistNamedSpeakerProfiles()
        AutoArchiveAndHooksService.dispatchHook(
            event: .afterListeningStopped,
            sessionID: currentSessionID,
            title: windowTitle
        )
        reloadPastSessions()
    }

    private func persistNamedSpeakerProfiles() {
        let named = speakerTracker.exportNamedProfileEmbeddings()
        guard !named.isEmpty else { return }
        saveHistory { store in
            let existing = (try? store.listSpeakerProfiles()) ?? []
            for item in named {
                if var matched = existing.first(where: { !$0.isSelf && $0.displayName.caseInsensitiveCompare(item.name) == .orderedSame }) {
                    matched.embedding = item.embedding
                    matched.sampleCount += 1
                    matched.updatedAt = Date()
                    try store.upsertSpeakerProfile(matched)
                } else {
                    try store.upsertSpeakerProfile(SpeakerProfileRecord(
                        displayName: item.name,
                        embedding: item.embedding,
                        sampleCount: 1
                    ))
                }
            }
        }
    }

    public func clearCurrentSession() {
        guard canStartRecording else { return }
        nextSessionIsNew = false
        savedSummary = ""
        originalStartDate = nil
        activeFolderPath = ""
        activeTemplateID = configProvider().defaultSummaryTemplateId
        activeCalendarSeriesID = ""
        if isStandalone { windowTitle = appName }
        userNotepadText = ""
        answerTask?.cancel()
        pendingCommitTask?.cancel()
        pendingCommitTask = nil
        backgroundPartialSpeakerTask?.cancel()
        backgroundPartialSpeakerTask = nil
        lastPartialSpeakerResolveAt = .distantPast
        isStreamingAnswer = false
        speechService.resetLocalSession()
        localPreviews.removeAll()
        earlierEntries.removeAll()
        entries.removeAll()
        activeWindowPartial = nil
        activeMicPartial = nil
        cards.removeAll()
        accumulatedElapsedBeforePause = 0
        pausedAt = nil
        sessionStartDate = isListening ? Date() : nil
        elapsedClockText = "00:00"
        currentSessionID = UUID().uuidString
        preMeetingMemoSnapshot = ""
        activeAudioFilePath = ""
        knowledgeStore.clearTrackedTranscriptRowIDs()
        resetScreenRead()
        autoGate.reset()
        speakerTracker.reset()
        capturedScreenSnippets.removeAll()
        capturedScreenImages.removeAll()
        latestVisualSpeakerName = nil
        latestVisualSpeakerDetectedAt = .distantPast
        exportFeedback = "已开启全新会话画布"
    }

    /// 连续截屏入上下文：抓取当前画面真图与 OCR 文字并追加到上下文队列（最多保留 4 屏，提问时连同原图交给 AI）
    public func captureScreenContextFrame() {
        guard isStandalone || screenEnabled else { errorBanner = "请先开启屏幕画面采集"; return }
        let generation = ocrGeneration
        guard !isCapturingScreenContext else { return }
        isCapturingScreenContext = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isCapturingScreenContext = false }

            guard self.permissionManager.hasScreenRecordingAccess() else {
                self.errorBanner = "未获得屏幕录制权限，请在「系统设置 → 隐私与安全性 → 屏幕录制」允许 Tally 后重试。"
                return
            }

            var extracted = ""
            var capturedJPEG: Data?

            if let buf = self.frameSnapshotProvider?()?.frame {
                let encoded = await Task.detached(priority: .utility) {
                    MeetingJPEGCodec.encodeJPEG(from: buf.buffer, maxWidth: 960, quality: 0.68)
                }.value
                capturedJPEG = encoded
                extracted = await self.ocrService.extractText(from: buf, visionROI: nil)
            } else if self.isStandalone, let cgImage = await self.audioCapture.captureOnDemandDisplayScreenshot(
                preferredBundleID: self.isStandalone ? "" : self.bundleID,
                preferredWindowTitle: self.isStandalone ? "" : self.windowTitle
            ) {
                capturedJPEG = await Task.detached(priority: .utility) {
                    Self.encodeCGImageAsJPEG(cgImage, maxWidth: 960, quality: 0.68)
                }.value
                extracted = await self.ocrService.extractText(from: cgImage, visionROI: nil)
            }

            let cleaned = extracted.trimmingCharacters(in: .whitespacesAndNewlines)
            guard generation == self.ocrGeneration else { return }
            guard !cleaned.isEmpty || capturedJPEG != nil else {
                self.errorBanner = "无法获取当前屏幕画面（请检查是否已授权屏幕录制权限）。"
                return
            }

            if !cleaned.isEmpty {
                self.latestScreenOCR = cleaned
                if !self.capturedScreenSnippets.contains(cleaned) {
                    self.capturedScreenSnippets.append(cleaned)
                    if self.capturedScreenSnippets.count > 4 {
                        self.capturedScreenSnippets.removeFirst(self.capturedScreenSnippets.count - 4)
                    }
                }
            }
            if let capturedJPEG {
                self.capturedScreenImages.append(capturedJPEG)
                if self.capturedScreenImages.count > 4 {
                    self.capturedScreenImages.removeFirst(self.capturedScreenImages.count - 4)
                }
            }
            let totalCount = max(self.capturedScreenSnippets.count, self.capturedScreenImages.count)
            self.exportFeedback = "已抓拍第 \(totalCount) 屏画面（提问时将连同原图交给 AI 分析）"
        }
    }

    public func clearCapturedScreenSnippets() {
        capturedScreenSnippets.removeAll()
        capturedScreenImages.removeAll()
        exportFeedback = "已清空追加的连续截屏上下文"
    }

    /// 一键生成会议纪要或课程笔记并持久化至历史记录
    public func summarizeMeeting() {
        if isFinishing {
            summarizeWhenFinished = true
            return
        }
        guard !entries.isEmpty || activeWindowPartial != nil || activeMicPartial != nil
            || !userNotepadText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            errorBanner = "还没有可总结的转写或速记，请先监听一段内容。"
            return
        }
        let summary = ListenSessionSummary(modeID: activeMode.id)
        autoGate.markManualTrigger(promptText: summary.instruction)
        launchCopilotResponse(
            questionSummary: summary.title,
            llmInstruction: summary.instruction,
            triggerReason: .manualAction,
            persistSummaryOnFinish: true
        )
    }

    /// 停止录音，等最后一段转写提交后再生成总结。
    public func stopAndSummarize() {
        guard isListening || isPaused else { return }
        endWorkspaceSession()
        statusBanner = L10n.tr("record.ended", default: "会议已结束")
        summarizeMeeting()
    }

    func resolvedSTTAPIKey() -> String {
        let cfg = configProvider()
        let configured = cfg.resolvedSTTAPIKey()
        if !configured.isEmpty {
            return configured
        }
        let dedicated = keychainStore.readSecret(account: KeychainSecretStore.defaultSTTAccount)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !dedicated.isEmpty {
            return dedicated
        }
        return keychainStore.readActiveOpenAISecret(presetID: cfg.aiProviderPresetID)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func speakerColorIndex(for clusterID: String?) -> Int {
        speakerTracker.colorIndex(for: clusterID)
    }

    /// 一键改名：更新声纹聚类、整场已有气泡、实时草稿与 SQLite 持久化记录
    public func renameRemoteSpeaker(clusterID: String?, entryID: UUID, newName: String) {
        let clean = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }

        let targetCluster = clusterID
            ?? entries.first(where: { $0.id == entryID })?.speakerClusterID
            ?? "spk-1"

        speakerTracker.renameCluster(clusterID: targetCluster, to: clean)

        for idx in earlierEntries.indices where earlierEntries[idx].speakerClusterID == targetCluster {
            earlierEntries[idx].speakerName = clean
        }
        for idx in entries.indices where entries[idx].speaker == .window {
            if entries[idx].id == entryID || entries[idx].speakerClusterID == targetCluster {
                entries[idx].speakerClusterID = targetCluster
                entries[idx].speakerName = clean
            }
        }
        if var partial = activeWindowPartial,
           partial.speakerClusterID == targetCluster || partial.speakerClusterID == nil {
            partial.speakerClusterID = targetCluster
            partial.speakerName = clean
            activeWindowPartial = partial
        }

        let sid = currentSessionID
        saveHistory { try $0.updateSpeakerNameInSession(sessionId: sid, clusterID: targetCluster, newName: clean) }
        persistNamedSpeakerProfiles()
        exportFeedback = "已将说话人「\(clean)」应用于本场同声纹全部记录，并记住跨会议声纹"
    }

    public func toggleAutoAnswer() {
        autoAnswerEnabled.toggle()
        let next = autoAnswerEnabled
        updateListenConfig { $0.autoAnswerEnabled = next }
        statusBanner = next ? "已开启停顿自动接话" : "已切换为静默手动模式"
    }

    public func setSilenceTailMs(_ ms: Int) {
        let clamped = max(1000, min(8000, ms))
        updateListenConfig { $0.silenceTailMs = clamped }
        statusBanner = String(format: "自动接话停顿触发已设为 %.1f 秒", Double(clamped) / 1000.0)
    }

    public func setAutoAnswerCooldownSeconds(_ secs: Double) {
        let clamped = max(5.0, min(60.0, secs))
        updateListenConfig { $0.autoAnswerCooldownSeconds = clamped }
        statusBanner = "自动接话最小冷却间隔已设为 \(Int(clamped)) 秒"
    }

    public var currentConfig: ListenSettingsConfig {
        configProvider()
    }

    public func disableMicrophoneImmediately() {
        micEnabled = false
        if isStandalone && configProvider().audioSource != .microphone { updateListenConfig { $0.micDualTrackEnabled = false } }
        sessionRecorder.setMicEnabled(false)
        audioCapture.stopMicrophoneCapture()
        Task { @MainActor in
            await speechService.setMicrophoneEnabled(false)
        }
        if isListening {
            statusBanner = configProvider().audioSource == .microphone ? L10n.tr("record.paused", default: "Paused") : "已关闭麦克风（仅监听对方声音）"
        }
    }

    @discardableResult
    public func setMicrophoneEnabled(_ enabled: Bool) async -> Bool {
        guard !configProvider().ambientNoAudioMode else { return false }
        if !enabled {
            disableMicrophoneImmediately()
            return false
        }

        let granted = await permissionManager.requestMicrophoneAccess()
        guard granted else {
            micEnabled = false
            errorBanner = "请先在「系统设置 -> 隐私与安全性 -> 麦克风」允许 Tally 才能启用我方混音。"
            return false
        }
        micEnabled = true
        if isStandalone { updateListenConfig { $0.micDualTrackEnabled = true } }
        sessionRecorder.setMicEnabled(true)
        await speechService.setMicrophoneEnabled(true)
        if isListening {
            do {
                let micUID = configProvider().preferredMicDeviceUID
                try audioCapture.startMicrophoneCapture(preferredDeviceUID: micUID)
                statusBanner = configProvider().audioSource == .microphone ? L10n.tr("audio.mic", default: "Microphone") : isStandalone
                    ? "正在独立听会（系统声音 + 我）"
                    : "正在双轨听会（对方 + 我）"
            } catch {
                micEnabled = false
                errorBanner = "启动麦克风失败：\(error.localizedDescription)"
                return false
            }
        }
        return true
    }

    public func toggleMicrophone() {
        let next = !micEnabled
        if !next {
            disableMicrophoneImmediately()
            return
        }

        Task { @MainActor in
            _ = await setMicrophoneEnabled(true)
        }
    }

    public func setSTTEngine(_ engine: ListenSTTEngineKind) {
        updateListenConfig { $0.sttEngine = engine }
        activeEngineBadge = engine.shortLabel
        statusBanner = "语音引擎已切换为【\(engine.shortLabel)】（下次开听或重连生效）"
    }

    public func setSpeechLocaleIdentifier(_ locale: String) {
        updateListenConfig { $0.speechLocaleIdentifier = locale }
        statusBanner = "识别语言已切换为 \(locale)"
    }

    public func setPreferredProvider(_ provider: ReasoningProviderKind) {
        updateListenConfig { $0.preferredProvider = provider }
        statusBanner = "AI 回答模型已切换为【\(provider.rawValue)】"
    }

    public var isStealthShareHidden: Bool {
        configProvider().stealthShareHidden
    }

    public var allAvailableModes: [ListenModePreset] {
        configProvider().allModes
    }

    public func toggleStealthShareHidden() {
        let next = !configProvider().stealthShareHidden
        updateListenConfig { $0.stealthShareHidden = next }
        statusBanner = next ? "已开启屏幕共享隐身（与偏好设置同步，截图暂不可见）" : "已关闭屏幕共享隐身（与偏好设置同步，当前支持自由截屏）"
        onStealthChanged?()
    }

    // MARK: - Actions & Copilot

    public func triggerQuickAction(_ action: ListenQuickActionKind, focusEntry: TranscriptEntry? = nil) {
        let displaySummary: String
        let question: String
        var forceMermaid = false
        var useDeepBrainCLI = false

        switch action {
        case .answerNow:
            if let focusEntry {
                displaySummary = focusEntry.text
                question = "请结合上下文深入解释或替我拟定回复这句话：\(focusEntry.text)"
            } else if let latestWin = entries.last(where: { $0.speaker == .window }) {
                displaySummary = latestWin.text
                question = "请立刻针对对方最新发言提供高质量接话/回答建议：\(latestWin.text)"
            } else if let liveWin = activeWindowPartial, !liveWin.text.isEmpty {
                displaySummary = liveWin.text
                question = "请立刻针对对方刚说的话提供高质量接话/回答建议：\(liveWin.text)"
            } else {
                displaySummary = "怎么回答 / 下一步建议"
                question = "请结合当前窗口画面与资料，给出我下一步最适合发言或采取的建议。"
            }
        case .suggestFollowUp:
            displaySummary = "分析漏洞并推荐专业反问"
            question = "请审视对方刚表达的方案或需求，指出其中潜在前提假设、性能/合规风险或模糊地带，并推荐 2 个高质量、礼貌且切中要害的专业反问。"
        case .catchUpMissed:
            displaySummary = "刚才漏了啥？总结近期重点"
            question = "我刚才走了 30 秒神，请帮我迅速提炼过去 2 分钟左右的核心结论、各方分歧、最新决定和需要我关注的待办。"
        case .drawArchitecture:
            displaySummary = "画系统架构 / 时序图"
            question = "请结合最近讨论与当前屏幕内容，先用 1 句话总结核心流转逻辑，并生成一张清晰的 Mermaid 流程图或时序图（优先 flowchart LR/TD 或 sequenceDiagram）。"
            forceMermaid = true
        case .askCodebase:
            if let focusEntry {
                displaySummary = "核对代码库：\(focusEntry.text)"
                question = "请查阅当前绑定的本地代码库，给出相关文件路径、核心符号与精确解释：\(focusEntry.text)"
            } else if let latestWin = entries.last(where: { $0.speaker == .window }) {
                displaySummary = "核对代码库：\(latestWin.text)"
                question = "请只读查阅本地绑定代码库，核实当前讨论涉及的真实实现、文件名和行号依据：\(latestWin.text)"
            } else if !latestScreenOCR.isEmpty {
                displaySummary = "核对屏幕报错与代码实现"
                question = "请只读查阅本地绑定代码库，排查当前屏幕出现的符号/报错涉及哪几个文件与调用路径。"
            } else {
                displaySummary = "概览本地绑定代码库"
                question = "请只读概览本地绑定代码库的模块划分与关键入口文件。"
            }
            useDeepBrainCLI = true
        case .explainScreen:
            displaySummary = "帮我解释当前屏幕画面"
            question = "请重点读取当前窗口屏幕画面与报错/关键数字，解释现状并给出具体排查或操作建议。"
        case .extractTodos:
            displaySummary = "提炼本场待办清单"
            question = "请从对话、画面与我的随手速记中提取所有明确的待办事项（To-Do）、责任对象与时间要求，以 Markdown 清单输出。"
        case .draftFollowUpEmail:
            displaySummary = "起草会后跟进邮件"
            question = "请根据本场讨论核心结论、待办清单与我的随手速记，按专业得体的中文商务/研发口吻起草一封可直接发送的会后跟进邮件（含邮件主题、致意、确认事项与下一步时间线）。"
        }

        autoGate.markManualTrigger(promptText: question)
        launchCopilotResponse(
            questionSummary: displaySummary,
            llmInstruction: question,
            triggerReason: .manualAction,
            forceMermaidDiagram: forceMermaid,
            useDeepBrainCLI: useDeepBrainCLI
        )
    }

    public func triggerCustomAction(_ button: CustomListenActionButton) {
        let instruction = button.instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !instruction.isEmpty else { return }
        let prompt = "请严格按用户自定义的【\(button.label)】指令执行：\(instruction)"
        autoGate.markManualTrigger(promptText: prompt)
        launchCopilotResponse(
            questionSummary: button.label,
            llmInstruction: prompt,
            triggerReason: .manualAction,
            forceMermaidDiagram: false,
            useDeepBrainCLI: button.useDeepBrainCLI
        )
    }

    public func setAnswerLength(_ length: ListenAnswerLength) {
        answerLength = length
        updateListenConfig { $0.answerLength = length }
        statusBanner = "回答长度已切换为【\(length.displayName)】"
    }

    public func toggleSeminarStrictMode() {
        seminarStrictMode.toggle()
        let next = seminarStrictMode
        updateListenConfig { $0.seminarStrictMode = next }
        statusBanner = next ? "已开启严格资料模式：仅依据绑定资料与画面作答" : "已关闭严格资料模式"
    }

    public func savePreBriefNotes(_ notes: String) {
        let capped = String(notes.prefix(8000))
        preBriefNotes = capped
        updateListenConfig { $0.preBriefNotes = capped }
        exportFeedback = "已保存会前背景卡（\(capped.count) / 8000 字）"
    }

    public func addDictionaryTerms(rawInput: String) {
        let separators = CharacterSet(charactersIn: ",，、;\n")
        let additions = rawInput
            .components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !additions.isEmpty else { return }
        var updated = customDictionaryTerms
        for term in additions where !updated.contains(term) {
            updated.append(term)
        }
        customDictionaryTerms = Array(updated.prefix(80))
        let snapshot = customDictionaryTerms
        updateListenConfig { $0.customDictionaryTerms = snapshot }
        speechService.updateContextualStrings(snapshot)
        exportFeedback = "已向语音词典添加 \(additions.count) 个专有名词"
    }

    public func removeDictionaryTerm(_ term: String) {
        customDictionaryTerms.removeAll { $0 == term }
        let snapshot = customDictionaryTerms
        updateListenConfig { $0.customDictionaryTerms = snapshot }
        speechService.updateContextualStrings(snapshot)
    }

    public func addCustomActionButton(label: String, instruction: String, useDeepBrainCLI: Bool) {
        let cleanLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanInstruction = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanLabel.isEmpty, !cleanInstruction.isEmpty else { return }
        let item = CustomListenActionButton(label: cleanLabel, instruction: cleanInstruction, useDeepBrainCLI: useDeepBrainCLI)
        customActionButtons.append(item)
        let snapshot = customActionButtons
        updateListenConfig { $0.customActionButtons = snapshot }
        exportFeedback = "已新增自定义按钮【\(cleanLabel)】"
    }

    public func removeCustomActionButton(id: UUID) {
        customActionButtons.removeAll { $0.id == id }
        let snapshot = customActionButtons
        updateListenConfig { $0.customActionButtons = snapshot }
    }

    public internal(set) var historyError: String?
    public internal(set) var saveError: String?
    public internal(set) var moreSessions = false
    public internal(set) var moreLines = false
    public internal(set) var lineOffset = 0
    public internal(set) var highlightedLine: UUID?
    public internal(set) var loadingLines = false
    public internal(set) var loadingSessions = false
    public internal(set) var selectedRecord: MeetingSessionRecord?
    internal var searchTask: Task<Void, Never>?
    internal var listGeneration = 0
    internal var lineGeneration = 0

    // Queue reads behind pending writes, including the last utterance at stop.
    internal func historyOperation<T: Sendable>(
        _ work: @escaping @Sendable (LocalKnowledgeFTSStore) throws -> T,
        completion: @escaping @MainActor (Result<T, Error>) -> Void
    ) {
        let store = knowledgeStore
        transcriptWrites.async {
            let result = Result { try work(store) }
            Task { @MainActor in completion(result) }
        }
    }

    internal func saveHistory(_ work: @escaping @Sendable (LocalKnowledgeFTSStore) throws -> Void) {
        pendingHistoryWrites += 1
        historyOperation(work) { [weak self] result in
            self?.pendingHistoryWrites -= 1
            if case let .failure(error) = result {
                self?.saveError = "保存失败，请先导出当前记录：\(error.localizedDescription)"
                self?.exportFeedback = self?.saveError
            }
        }
    }

    public func reloadPastSessions(more: Bool = false) {
        if more && (loadingSessions || !moreSessions) { return }
        loadingSessions = true
        historyError = nil
        listGeneration += 1
        let generation = listGeneration
        let cursor = more ? pastSessions.last : nil
        let folderFilter = selectedFolderFilter
        historyOperation({ store in
            let records = try store.listMeetingSessions(limit: 31, after: cursor, folderPath: folderFilter)
            let folders = try store.listFolders()
            return (records, folders)
        }) { [weak self] result in
            guard let self, generation == self.listGeneration else { return }
            self.loadingSessions = false
            do {
                let (records, folders) = try result.get()
                self.availableFolders = folders
                self.moreSessions = records.count > 30
                self.pastSessions = (more ? self.pastSessions : []) + Array(records.prefix(30))
                if let currentSelected = self.selectedPastSessionID,
                   let fresh = self.pastSessions.first(where: { $0.id == currentSelected }) {
                    self.selectedRecord = fresh
                }
            } catch { self.historyError = error.localizedDescription }
        }
    }

    public func setFolderFilter(_ folder: String?) {
        let clean = folder?.trimmingCharacters(in: .whitespacesAndNewlines)
        selectedFolderFilter = (clean?.isEmpty == false) ? clean : nil
        reloadPastSessions(more: false)
    }

    public func searchPastMeetings(_ query: String) {
        searchTask?.cancel()
        pastSearchQuery = query
        pastSearchHits = []
        historyError = nil
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        searchTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(220)) } catch { return }
            self?.historyOperation({ try $0.searchAcrossPastMeetings(query: trimmed, limit: 12) }) { [weak self] result in
                guard let self, self.pastSearchQuery == query else { return }
                do { self.pastSearchHits = try result.get() }
                catch { self.historyError = error.localizedDescription }
            }
        }
    }

    /// 软删除历史会议并展示 6 秒底部撤销 Toast（防止误删不可恢复）
    public func deletePastSession(id: String) {
        guard !isTransformingSession, id != currentSessionID || (canStartRecording && !isPaused) else {
            historyError = L10n.tr("record.endFirst", default: "请先结束当前会议")
            return
        }
        let deletedTitle = pastSessions.first(where: { $0.id == id })?.windowTitle
            ?? (selectedRecord?.id == id ? selectedRecord?.windowTitle : nil)
            ?? "未命名会议"
        historyOperation({ try $0.softDeleteMeetingSession(id: id) }) { [weak self] result in
            guard let self else { return }
            if case let .failure(error) = result { self.historyError = error.localizedDescription; return }
            if self.selectedPastSessionID == id {
                self.lineGeneration += 1
                self.loadingLines = false
                self.selectedPastSessionID = nil
                self.selectedRecord = nil
                self.selectedPastSessionTranscripts = []
                self.pendingProposals = []
                self.historyChatMessages = []
            }
            self.pendingUndoDeletedSession = (id: id, title: deletedTitle)
            self.undoDeleteDismissTask?.cancel()
            self.undoDeleteDismissTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(6))
                guard !Task.isCancelled, let self else { return }
                if self.pendingUndoDeletedSession?.id == id {
                    self.pendingUndoDeletedSession = nil
                }
            }
            self.reloadPastSessions()
            self.searchPastMeetings(self.pastSearchQuery)
        }
    }

    public func undoDeletePastSession() {
        guard let pending = pendingUndoDeletedSession else { return }
        undoDeleteDismissTask?.cancel()
        undoDeleteDismissTask = nil
        pendingUndoDeletedSession = nil
        historyOperation({ try $0.restoreMeetingSession(id: pending.id) }) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success:
                self.exportFeedback = "已撤销删除「\(pending.title)」"
                self.reloadPastSessions()
                self.loadLines(id: pending.id)
            case let .failure(error):
                self.historyError = error.localizedDescription
            }
        }
    }

    public func dismissUndoDeleteToast() {
        undoDeleteDismissTask?.cancel()
        undoDeleteDismissTask = nil
        pendingUndoDeletedSession = nil
    }

    public func selectPastSession(_ session: MeetingSessionRecord) {
        loadLines(id: session.id)
    }

    public func openHit(_ hit: PastMeetingHit) {
        searchPastMeetings("")
        requestedNoteSubtab = "transcript"
        loadLines(id: hit.sessionId, hit: hit)
    }

    public func pageLines(back: Bool) {
        guard let id = selectedPastSessionID, !loadingLines else { return }
        loadLines(id: id, offset: back ? max(0, lineOffset - 250) : lineOffset + 250)
    }

    public func retryHistory() {
        reloadPastSessions()
        if !pastSearchQuery.isEmpty { searchPastMeetings(pastSearchQuery) }
        else if let id = selectedPastSessionID { loadLines(id: id, offset: lineOffset) }
    }

    internal func loadLines(id: String, offset: Int = 0, hit: PastMeetingHit? = nil, requestedTab: String? = nil) {
        historyError = nil
        lineGeneration += 1
        let generation = lineGeneration
        loadingLines = true
        let switchedSession = selectedPastSessionID != id
        if switchedSession {
            selectedRecord = nil
            selectedPastSessionTranscripts = []
            pendingProposals = []
            historyChatTask?.cancel()
            historyChatTask = nil
            isHistoryChatStreaming = false
            historyChatMessages = []
            lineOffset = 0
        }
        selectedPastSessionID = id
        historyOperation({ store in
            guard let session = try store.listMeetingSessions(limit: 1, id: id).first else {
                throw LocalKnowledgeStoreError.stepFailed("会议已删除，请刷新")
            }
            let target = try hit.map { try store.transcriptOffset(for: $0) }
            let start = target.map { max(0, $0 - 4) } ?? offset
            let rows = try store.fetchTranscriptLines(sessionId: id, limit: 251, offset: start)
            let proposals = (try? store.listProposals(meetingId: id, status: "pending", limit: 10)) ?? []
            return (session, start, rows, target.map { $0 - start }, proposals)
        }) { [weak self] result in
            guard let self, self.lineGeneration == generation else { return }
            self.loadingLines = false
            do {
                let (session, start, rows, index, proposals) = try result.get()
                self.selectedRecord = session
                self.lineOffset = start
                self.moreLines = rows.count > 250
                self.selectedPastSessionTranscripts = Array(rows.prefix(250))
                self.highlightedLine = index.flatMap { rows.indices.contains($0) ? rows[$0].id : nil }
                if let requestedTab { self.requestedNoteSubtab = requestedTab }
                self.pendingProposals = proposals
            } catch { self.historyError = error.localizedDescription }
        }
    }

    public func pushSummaryToWebhook() {
        let md = renderFullMarkdownNote()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(md, forType: .string)
        exportFeedback = "已复制 Markdown 纪要到剪贴板"
    }

    public func submitCustomQuestion() {
        let trimmed = customQuestionText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        customQuestionText = ""

        switch trimmed {
        case "/图", "/draw", "/架构":
            triggerQuickAction(.drawArchitecture)
            return
        case "/代码", "/code":
            triggerQuickAction(.askCodebase)
            return
        case "/总结":
            summarizeMeeting()
            return
        case "/漏", "/recap":
            triggerQuickAction(.catchUpMissed)
            return
        case "/反问", "/followup":
            triggerQuickAction(.suggestFollowUp)
            return
        case "/待办", "/todo", "/todos":
            triggerQuickAction(.extractTodos)
            return
        case "/邮件", "/email":
            triggerQuickAction(.draftFollowUpEmail)
            return
        case "/画面", "/看图":
            triggerQuickAction(.explainScreen)
            return
        default:
            break
        }

        autoGate.markManualTrigger(promptText: trimmed)
        launchCopilotResponse(questionSummary: trimmed, triggerReason: .manualAction)
    }

    public func toggleTodo(for entryID: UUID) {
        guard let idx = entries.firstIndex(where: { $0.id == entryID }) else { return }
        entries[idx].isTodo.toggle()
        let marked = entries[idx]
        let session = currentSessionID
        saveHistory { try $0.markTranscriptTodo(sessionID: session, entry: marked) }
        exportFeedback = entries[idx].isTodo ? "已将该句标为待办（导出笔记时自动列入任务清单）" : "已取消待办标记"
    }

    public func addManualNote(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let elapsed = accumulatedElapsedBeforePause + (sessionStartDate.map { (pausedAt ?? Date()).timeIntervalSince($0) } ?? 0)
        commitEntry(TranscriptEntry(elapsedSeconds: elapsed, speaker: .note, text: trimmed, isFinal: true, isTodo: false))
    }

    // MARK: - Knowledge Base

    public func reloadKnowledgeSources() {
        historyOperation({ try $0.listKnowledgeSources() }) { [weak self] result in
            if case let .success(items) = result {
                self?.knowledgeSources = items
            }
        }
    }

    public func importKnowledgeFiles(urls: [URL]) {
        guard !urls.isEmpty else { return }
        exportFeedback = "正在后台解析并建立 \(urls.count) 份资料索引…"
        let store = knowledgeStore
        Task.detached(priority: .userInitiated) {
            var addedCount = 0
            var lastErr: String?
            for url in urls {
                let scoped = url.startAccessingSecurityScopedResource()
                defer {
                    if scoped { url.stopAccessingSecurityScopedResource() }
                }
                do {
                    _ = try LocalKnowledgeIndexer.importFile(at: url, into: store)
                    addedCount += 1
                } catch {
                    lastErr = error.localizedDescription
                }
            }
            let updatedSources = (try? store.listKnowledgeSources()) ?? []
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.knowledgeSources = updatedSources
                if let lastErr {
                    self.errorBanner = lastErr
                }
                if addedCount > 0 {
                    self.exportFeedback = "已成功建立 \(addedCount) 份资料的本地 FTS5 索引"
                } else if lastErr == nil {
                    self.exportFeedback = nil
                }
            }
        }
    }

    public func importPastedKnowledge(title: String, content: String) {
        let displayTitle = title.isEmpty ? "随手备忘" : title
        historyOperation({ store in
            _ = try LocalKnowledgeIndexer.importPastedNote(title: title, content: content, into: store)
            return try store.listKnowledgeSources()
        }) { [weak self] result in
            guard let self else { return }
            switch result {
            case let .success(sources):
                self.knowledgeSources = sources
                self.exportFeedback = "已将「\(displayTitle)」加入本地知识库"
            case let .failure(error):
                self.errorBanner = error.localizedDescription
            }
        }
    }

    public func deleteKnowledgeSource(id: String) {
        historyOperation({ store in
            try store.deleteKnowledgeSource(id: id)
            return try store.listKnowledgeSources()
        }) { [weak self] result in
            if case let .success(sources) = result {
                self?.knowledgeSources = sources
            }
        }
    }

    // MARK: - Obsidian Export

    public func renderFullMarkdownNote() -> String {
        let record = MeetingSessionRecord(
            id: currentSessionID,
            startedAt: sessionStartDate ?? Date(),
            endedAt: isListening ? nil : Date(),
            windowTitle: windowTitle,
            appBundleId: bundleID,
            modeId: activeMode.id,
            summaryMarkdown: cards.last?.markdownAnswer ?? ""
        )
        return ObsidianNoteExporter.renderMarkdown(
            session: record,
            modeName: activeMode.name,
            transcripts: earlierEntries + entries,
            answers: cards,
            summaryMarkdown: cards.last?.markdownAnswer ?? "",
            notepadText: userNotepadText
        )
    }

    public func copyMarkdownNoteToPasteboard() {
        let md = renderFullMarkdownNote()
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(md, forType: .string)
        exportFeedback = "已复制完整 Obsidian Markdown 速记到剪贴板"
    }

    @discardableResult
    public func saveObsidianMarkdownToDisk() -> URL? {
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
            let record = MeetingSessionRecord(
                id: currentSessionID,
                startedAt: sessionStartDate ?? Date(),
                endedAt: Date(),
                windowTitle: windowTitle,
                appBundleId: bundleID,
                modeId: activeMode.id,
                summaryMarkdown: ""
            )
            let fileURL = dirURL.appendingPathComponent(ObsidianNoteExporter.suggestedFilename(for: record))
            try renderFullMarkdownNote().write(to: fileURL, atomically: true, encoding: .utf8)
            exportFeedback = "已保存到 \(fileURL.lastPathComponent)"
            NSWorkspace.shared.activateFileViewerSelecting([fileURL])
            return fileURL
        } catch {
            errorBanner = "保存 Markdown 文件失败：\(error.localizedDescription)"
            return nil
        }
    }

    // MARK: - Private Internals

    private func scheduleSpeculativeKnowledgePrefetch(for partialText: String) {
        let cfg = configProvider()
        guard cfg.interviewSpeculativePrefetch else { return }
        let cleaned = partialText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count >= 8 else { return }

        speculativePrefetchTask?.cancel()
        let store = knowledgeStore
        speculativePrefetchTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled, let self else { return }
            let hits = await Task.detached(priority: .utility) {
                (try? store.searchKnowledge(query: cleaned, limit: 4)) ?? []
            }.value
            guard !Task.isCancelled else { return }
            self.cachedSpeculativePrefetch = (query: cleaned, hits: hits, fetchedAt: Date())
        }
    }

    /// 消费最近 8 秒内的面试增量 RAG 预检索缓存，节省触发首字延迟
    public func consumeSpeculativePrefetch(for query: String) -> [KnowledgeChunkMatch]? {
        guard let cached = cachedSpeculativePrefetch else { return nil }
        guard Date().timeIntervalSince(cached.fetchedAt) <= 8.0 else {
            cachedSpeculativePrefetch = nil
            return nil
        }
        let loweredQuery = query.lowercased()
        let cachedHead = String(cached.query.prefix(12)).lowercased()
        guard !cachedHead.isEmpty,
              loweredQuery.contains(cachedHead) || cached.query.lowercased().contains(String(loweredQuery.prefix(12)))
        else {
            return nil
        }
        cachedSpeculativePrefetch = nil
        return cached.hits
    }

    private func activeVisualSpeakerHint() -> String? {
        guard Date().timeIntervalSince(latestVisualSpeakerDetectedAt) <= 4.0 else { return nil }
        return latestVisualSpeakerName
    }

    private func updateLocalPreview() {
        localPreviews.removeAll()
        guard activeMode.id == "meeting" else {
            speechService.setLocalPreviewHandler(nil)
            return
        }
        speechService.setLocalPreviewHandler { [weak self] speaker, preview in
            guard let self, self.isListening else { return }
            self.localPreviews[speaker] = preview
        }
    }

    private func wireSpeechCallbacks() {
        updateLocalPreview()
        #if TALLY_OFFICIAL
        speechService.onManagedUsage = onManagedUsage
        #endif
        speechService.onTranscriptCommitted = { [weak self] entry in
            guard let self else { return }
            let elapsedOffset = self.accumulatedElapsedBeforePause
            let visualHint = entry.speaker == .window ? self.activeVisualSpeakerHint() : nil
            let previousCommit = self.pendingCommitTask
            let tracker = self.speakerTracker
            self.pendingCommitTask = Task { @MainActor [weak self] in
                await previousCommit?.value
                guard let self, !Task.isCancelled else { return }
                let resolved: RemoteSpeakerTracker.ResolvedSpeaker?
                if entry.speaker == .window {
                    resolved = await tracker.resolveCurrentSpeakerOffMain(visualNameHint: visualHint)
                    guard !Task.isCancelled else { return }
                } else {
                    resolved = nil
                }
                let selfLabel = self.configProvider().selfSpeakerDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
                let adjusted = TranscriptEntry(
                    id: entry.id,
                    timestamp: entry.timestamp,
                    elapsedSeconds: elapsedOffset + entry.elapsedSeconds,
                    speaker: entry.speaker,
                    text: entry.text,
                    isFinal: true,
                    isTodo: entry.isTodo,
                    speakerClusterID: resolved?.clusterID,
                    speakerName: entry.speaker == .mic ? (selfLabel.isEmpty ? nil : selfLabel) : resolved?.displayName
                )
                if entry.speaker == .window {
                    self.autoGate.ingestWindowSpeech(entry.text, isFinal: true)
                    self.activeWindowPartial = nil
                } else if entry.speaker == .mic {
                    self.activeMicPartial = nil
                }
                if let bot = self.onFinalBotUtterance {
                    self.entries = [adjusted]
                    bot(adjusted)
                } else {
                    self.commitEntry(adjusted)
                    if self.isListening { self.onUtterance?(adjusted) }
                }
            }
        }

        speechService.onPartialChanged = { [weak self] speaker, partial in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let visualHint = (speaker == .window && partial != nil) ? self.activeVisualSpeakerHint() : nil
                // 高频草稿不直接阻塞主线程跑 FFT/ONNX，先立即读取当前缓存发言人，再低频后台刷新聚类
                let resolved = (speaker == .window && partial != nil)
                    ? self.speakerTracker.peekCurrentSpeaker(visualNameHint: visualHint)
                    : nil
                let adjusted = partial.map {
                    TranscriptEntry(
                        id: $0.id,
                        timestamp: $0.timestamp,
                        elapsedSeconds: self.accumulatedElapsedBeforePause + $0.elapsedSeconds,
                        speaker: $0.speaker,
                        text: $0.text,
                        isFinal: false,
                        isTodo: false,
                        speakerClusterID: resolved?.clusterID,
                        speakerName: resolved?.displayName
                    )
                }
                if speaker == .window {
                    self.activeWindowPartial = adjusted
                    if let text = partial?.text {
                        self.autoGate.ingestWindowSpeech(text, isFinal: false)
                        if self.isStandalone { self.scheduleSpeculativeKnowledgePrefetch(for: text) }
                        let now = Date()
                        if self.backgroundPartialSpeakerTask == nil,
                           now.timeIntervalSince(self.lastPartialSpeakerResolveAt) >= 1.5 {
                            self.lastPartialSpeakerResolveAt = now
                            let tracker = self.speakerTracker
                            self.backgroundPartialSpeakerTask = Task { @MainActor [weak self] in
                                defer { self?.backgroundPartialSpeakerTask = nil }
                                let fresh = await tracker.resolveCurrentSpeakerOffMain(visualNameHint: visualHint)
                                guard let self, !Task.isCancelled, var current = self.activeWindowPartial else { return }
                                if current.speakerClusterID != fresh.clusterID || current.speakerName != fresh.displayName {
                                    current.speakerClusterID = fresh.clusterID
                                    current.speakerName = fresh.displayName
                                    self.activeWindowPartial = current
                                }
                            }
                        }
                    }
                } else if speaker == .mic {
                    self.activeMicPartial = adjusted
                }
            }
        }

        speechService.onAudioLevel = { [weak self] speaker, rms in
            Task { @MainActor [weak self] in
                guard let self, self.isListening else { return }
                let scaled = min(1.0, max(0, rms * 10.0))
                let now = Date()
                if speaker == .window {
                    self.lastWindowLevelAt = now
                    if abs(self.audioMeter.windowLevel - scaled) >= 0.015 || (scaled == 0 && self.audioMeter.windowLevel != 0) {
                        self.audioMeter.windowLevel = scaled
                    }
                } else if speaker == .mic {
                    self.lastMicLevelAt = now
                    if abs(self.audioMeter.micLevel - scaled) >= 0.015 || (scaled == 0 && self.audioMeter.micLevel != 0) {
                        self.audioMeter.micLevel = scaled
                    }
                }
            }
        }

        speechService.onEngineStatusChanged = { [weak self] badge in
            Task { @MainActor [weak self] in
                self?.activeEngineBadge = badge
            }
        }

        speechService.onErrorMessage = { [weak self] msg in
            Task { @MainActor [weak self] in
                self?.statusBanner = msg
            }
        }
    }

    private func commitEntry(_ entry: TranscriptEntry) {
        let now = Date()

        if let lastIndex = entries.indices.last,
           let mergedText = AdaptiveSpeechSegmenter.mergedConsecutiveBubbleText(
               last: entries[lastIndex],
               lastUpdatedAt: lastCommittedBubbleUpdatedAt,
               incoming: entry,
               now: now,
               latestCardCreatedAt: cards.last?.createdAt
           ) {
            entries[lastIndex].text = mergedText
            lastCommittedBubbleUpdatedAt = now
            let updatedEntry = entries[lastIndex]
            let sid = currentSessionID
            saveHistory { try $0.updateTranscriptLineText(sessionId: sid, entry: updatedEntry) }
            return
        }

        entries.append(entry)
        lastCommittedBubbleUpdatedAt = now
        if entries.count > 400 {
            earlierEntries.append(contentsOf: entries.prefix(entries.count - 400))
            entries.removeFirst(entries.count - 400)
        }
        let sid = currentSessionID
        saveHistory { try $0.appendTranscriptLine(sessionId: sid, entry: entry) }
    }

    private func startTickerLoop() {
        tickerTask?.cancel()
        tickerTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled, self.isListening {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, self.isListening else { break }

                if let started = self.sessionStartDate {
                    let secs = max(0, Int(self.accumulatedElapsedBeforePause + Date().timeIntervalSince(started)))
                    self.elapsedClockText = secs < 3600
                        ? String(format: "%02d:%02d", secs / 60, secs % 60)
                        : String(format: "%02d:%02d:%02d", secs / 3600, secs / 60 % 60, secs % 60)
                }

                // 静音尾巴自动接话判定
                let cfg = self.configProvider()
                // 视频停止播放后可能不再收到任何 PCM，不能用旧音量反复刷新最后发声时间。
                let now = Date()
                if now.timeIntervalSince(self.lastWindowLevelAt) > 0.5 && self.audioMeter.windowLevel != 0 {
                    self.audioMeter.windowLevel = 0
                }
                if now.timeIntervalSince(self.lastMicLevelAt) > 0.5 && self.audioMeter.micLevel != 0 {
                    self.audioMeter.micLevel = 0
                }

                guard self.isStandalone || self.onUtterance == nil else { continue }
                let effectiveSilenceTail = Double(cfg.silenceTailMs) / 1000.0
                let tailDecision = self.autoGate.evaluateSilenceTail(
                    at: Date(),
                    silenceTailDuration: effectiveSilenceTail,
                    cooldownSeconds: cfg.autoAnswerCooldownSeconds,
                    autoAnswerEnabled: self.autoAnswerEnabled,
                    isStreaming: self.isStreamingAnswer,
                    customKeywords: self.activeMode.customKeywords
                )
                if case let .trigger(reason, promptText) = tailDecision {
                    self.launchCopilotResponse(questionSummary: promptText, triggerReason: reason)
                }

                // 每 2.5 秒低频刷一次屏幕 Vision OCR 上下文；对方活跃发声时每 1 秒做一次说话人姓名牌探测
                guard self.screenEnabled, self.autoAnswerEnabled else { continue }
                self.tickCounter += 1
                if self.tickCounter % 5 == 0 {
                    await self.refreshScreenOCRAndCheckError(cfg: cfg)
                } else if self.tickCounter % 2 == 0, self.windowLevel > 0.04, !self.isDetectingVisualSpeaker {
                    await self.probeVisualActiveSpeaker()
                }
            }
        }
    }

    private func probeVisualActiveSpeaker() async {
        guard screenEnabled else { return }
        let generation = ocrGeneration
        isDetectingVisualSpeaker = true
        defer { isDetectingVisualSpeaker = false }
        let buffer = frameSnapshotProvider?()?.frame
        if let detected = await visualSpeakerService.detectActiveSpeakerName(
            from: buffer,
            cachedFullFrameOCR: latestScreenOCR
        ) {
            guard !Task.isCancelled, screenEnabled, generation == ocrGeneration else { return }
            latestVisualSpeakerName = detected
            latestVisualSpeakerDetectedAt = Date()
            let resolved = await speakerTracker.resolveCurrentSpeakerOffMain(visualNameHint: detected)
            guard !Task.isCancelled, screenEnabled, generation == ocrGeneration else { return }
            if var partial = activeWindowPartial,
               partial.speakerClusterID == nil || partial.speakerClusterID == resolved.clusterID {
                partial.speakerClusterID = resolved.clusterID
                partial.speakerName = resolved.displayName
                activeWindowPartial = partial
            }
        }
    }

    private func resetScreenRead() {
        ocrGeneration &+= 1
        lastScreenRead = nil
        latestScreenOCR = ""
    }

    private func refreshScreenOCRAndCheckError(cfg: ListenSettingsConfig) async {
        guard let snapshot = frameSnapshotProvider?() else { return }
        let text: String
        if let cached = lastScreenRead, cached.sequence == snapshot.sequence {
            text = cached.text
        } else {
            let generation = ocrGeneration
            let luma = await Task.detached(priority: .utility) {
                MeetingJPEGCodec.extractDownsampledLuma(from: snapshot.frame.buffer, gridSize: 128)
            }.value
            guard !Task.isCancelled, generation == ocrGeneration else { return }
            // Some sources deliver duplicate frames. Periodically check for small text between samples.
            if let cached = lastScreenRead, luma != nil, cached.luma == luma,
               Date().timeIntervalSince(cached.at) < 10 {
                text = cached.text
            } else {
                text = await ocrService.extractText(from: snapshot.frame, visionROI: nil)
                guard !Task.isCancelled, generation == ocrGeneration else { return }
                lastScreenRead = (snapshot.sequence, luma, text, Date())
            }
        }
        guard !text.isEmpty else { return }
        if latestScreenOCR != text { latestScreenOCR = text }

        let decision = autoGate.evaluateScreenOCR(
            text,
            at: Date(),
            cooldownSeconds: cfg.autoAnswerCooldownSeconds,
            autoAnswerEnabled: autoAnswerEnabled,
            isStreaming: isStreamingAnswer
        )
        if case let .trigger(reason, promptText) = decision {
            launchCopilotResponse(questionSummary: promptText, triggerReason: reason)
        }
    }

    private func launchCopilotResponse(
        questionSummary: String,
        llmInstruction: String? = nil,
        triggerReason: AutoAnswerTriggerReason,
        forceMermaidDiagram: Bool = false,
        useDeepBrainCLI: Bool = false,
        persistSummaryOnFinish: Bool = false
    ) {
        answerTask?.cancel()
        errorBanner = nil

        let cfg = configProvider()
        let mode = activeMode
        let effectiveQuestion = llmInstruction ?? questionSummary
        // 关键修复：同时合并“已落盘历史对话 + 实时尚未定稿的对方/我草稿”，确保大模型绝不错过刚说完的话！
        let merged = UtteranceCommitTracker.mergedTranscriptsForContext(
            committed: persistSummaryOnFinish ? earlierEntries + entries : entries,
            activeWindowPartial: activeWindowPartial,
            activeMicPartial: activeMicPartial
        )
        let recent = Array(merged.suffix(30))
        let (effectiveCfg, apiKey) = resolvedLLMConfigAndKey()
        let length = answerLength
        let strictMode = seminarStrictMode
        let brief = preBriefNotes
        let notepad = userNotepadText
        let terms = customDictionaryTerms
        let explicitlyWantsScreen = effectiveQuestion.contains("画面")
            || effectiveQuestion.contains("屏幕")
            || effectiveQuestion.contains("截图")
            || effectiveQuestion.contains("报错")
            || effectiveQuestion.contains("解析")
            || effectiveQuestion.contains("解惑")
        // Screen-recording permission may only have been granted for capturing system audio.
        // Do not read the screen or attach cached OCR for a managed text-only question.
        var includeScreen = !effectiveCfg.useTallyCloudManagedAI
        if effectiveCfg.useTallyCloudManagedAI && !useDeepBrainCLI {
            guard !apiKey.isEmpty else {
                errorBanner = L10n.tr("managed.unavailable", default: "Cloud service unavailable")
                return
            }
            if triggerReason == .screenError { return }
            if triggerReason == .manualAction && !persistSummaryOnFinish
                && (explicitlyWantsScreen || !capturedScreenImages.isEmpty || !capturedScreenSnippets.isEmpty) {
                let prompt = NSAlert()
                prompt.messageText = L10n.tr("managed.vision", default: "Visual Q&A")
                prompt.informativeText = L10n.tr("managed.screenConsent", default: "Send screen content to Tally Cloud for this question?")
                prompt.addButton(withTitle: L10n.tr("managed.sendScreen", default: "Send once"))
                prompt.addButton(withTitle: L10n.tr("common.cancel", default: "Cancel"))
                prompt.buttons.first?.keyEquivalent = ""
                prompt.buttons.last?.keyEquivalent = "\r"
                guard prompt.runModal() == .alertFirstButtonReturn, !isClosed,
                      managedTokenProvider?(effectiveCfg.openAIModel) == apiKey else { return }
                includeScreen = true
            }
        }
        let ocrCaptureBuffer = persistSummaryOnFinish || !includeScreen || !screenEnabled ? nil : frameSnapshotProvider?()?.frame
        let shouldGrabStandaloneOCR = includeScreen && isStandalone && !persistSummaryOnFinish && ocrCaptureBuffer == nil && (
            explicitlyWantsScreen
            || (capturedScreenSnippets.isEmpty && capturedScreenImages.isEmpty && latestScreenOCR.isEmpty && permissionManager.hasScreenRecordingAccess())
        )
        let shouldAttachImage = !capturedScreenImages.isEmpty || explicitlyWantsScreen
        let initialAttachedJPEG = persistSummaryOnFinish || !includeScreen ? nil : capturedScreenImages.last

        let cardID = UUID()
        let providerDisplay = useDeepBrainCLI
            ? "深脑代码库 (\(cfg.deepBrainCLICommand))"
            : (effectiveCfg.useTallyCloudManagedAI ? "Tally Cloud" : cfg.preferredProvider.displayName)
        let placeholder = CopilotAnswerCard(
            id: cardID,
            triggerReason: triggerReason,
            questionSummary: questionSummary,
            markdownAnswer: "",
            mermaidBlock: nil,
            citedSources: [],
            contextSummary: "",
            providerLabel: providerDisplay,
            isStreaming: true,
            snapshotJPEGData: initialAttachedJPEG
        )
        cards.append(placeholder)
        if cards.count > 30 {
            cards.removeFirst(cards.count - 30)
        }
        isStreamingAnswer = true

        answerTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.cards.last?.id == cardID { self.isStreamingAnswer = false }
                if let idx = self.cards.firstIndex(where: { $0.id == cardID }) {
                    self.cards[idx].isStreaming = false
                }
            }

            var resolvedImageJPEG = initialAttachedJPEG

            // 先补充抓取一帧最新画面文字与真图，确保“看图解惑/刚切换界面/独立听会看屏”准确命中
            if let ocrCaptureBuffer {
                if resolvedImageJPEG == nil && shouldAttachImage {
                    resolvedImageJPEG = await Task.detached(priority: .utility) {
                        MeetingJPEGCodec.encodeJPEG(from: ocrCaptureBuffer.buffer, maxWidth: 960, quality: 0.65)
                    }.value
                }
                guard self.screenEnabled, !Task.isCancelled else { return }
                let freshOCR = await self.ocrService.extractText(from: ocrCaptureBuffer, visionROI: nil)
                guard self.screenEnabled, !Task.isCancelled else { return }
                if !freshOCR.isEmpty {
                    self.latestScreenOCR = freshOCR
                }
            } else if shouldGrabStandaloneOCR, let cgImage = await self.audioCapture.captureOnDemandDisplayScreenshot(
                preferredBundleID: self.isStandalone ? "" : self.bundleID,
                preferredWindowTitle: self.isStandalone ? "" : self.windowTitle
            ) {
                if resolvedImageJPEG == nil && shouldAttachImage {
                    resolvedImageJPEG = await Task.detached(priority: .utility) {
                        Self.encodeCGImageAsJPEG(cgImage, maxWidth: 960, quality: 0.65)
                    }.value
                }
                let freshOCR = await self.ocrService.extractText(from: cgImage, visionROI: nil)
                if !freshOCR.isEmpty {
                    self.latestScreenOCR = freshOCR
                }
            }

            if let candidateJPEG = resolvedImageJPEG {
                let isSensitive = cfg.skipSensitiveWindowsInVision && SensitivePrivacyGuard.isSensitiveWindow(
                    bundleID: self.bundleID,
                    appName: self.appName,
                    windowTitle: self.windowTitle,
                    ocrExcerpt: self.latestScreenOCR
                )
                if isSensitive {
                    resolvedImageJPEG = nil
                    if let idx = self.cards.firstIndex(where: { $0.id == cardID }) {
                        self.cards[idx].snapshotJPEGData = nil
                    }
                } else if let idx = self.cards.firstIndex(where: { $0.id == cardID }) {
                    self.cards[idx].snapshotJPEGData = candidateJPEG
                }
            }

            do {
                try Task.checkCancellation()
                let fused: FusedCopilotPrompt
                if persistSummaryOnFinish {
                    // 听课时用户可能在另一窗口工作，整场总结只用本场声音、手记和术语。
                    let budget: Int
                    switch effectiveCfg.preferredProvider {
                    case .appleIntelligence: budget = 1_600
                    case .ollama: budget = 2_400
                    case .openAICompatible, .localCLIAgent: budget = 6_000
                    }
                    let summary = ListenSessionSummary(
                        modeID: mode.id,
                        template: cfg.resolvedSummaryTemplate(id: self.activeTemplateID),
                        autoFormatDirective: cfg.autoSummaryFormatInstruction
                    )
                    fused = try await summary.makePrompt(
                        entries: merged,
                        notepad: notepad,
                        preMeetingMemo: self.preMeetingMemoSnapshot,
                        dictionaryTerms: terms,
                        characterBudget: budget
                    ) { prompt, part, count in
                        if let idx = self.cards.firstIndex(where: { $0.id == cardID }) {
                            self.cards[idx].contextSummary = "正在整理第 \(part)/\(count) 段"
                        }
                        var note = ""
                        for try await delta in self.reasoningRouter.streamAnswer(prompt: prompt, config: effectiveCfg, apiKey: apiKey) {
                            try Task.checkCancellation()
                            note += delta
                        }
                        try Task.checkCancellation()
                        self.onAICallCompleted?()
                        return note
                    }
                    if let idx = self.cards.firstIndex(where: { $0.id == cardID }) {
                        self.cards[idx].contextSummary = "整场总结 · \(merged.count) 条对话"
                    }
                } else {
                    let combinedScreenOCR: String = {
                        guard includeScreen else { return "" }
                        let live = self.latestScreenOCR.trimmingCharacters(in: .whitespacesAndNewlines)
                        if self.capturedScreenSnippets.isEmpty {
                            return live
                        }
                        var parts = self.capturedScreenSnippets.enumerated().map { idx, snippet in
                            "[截屏 #\(idx + 1)]\n\(snippet)"
                        }
                        if !live.isEmpty, !self.capturedScreenSnippets.contains(live) {
                            parts.append("[当前实时屏幕]\n\(live)")
                        }
                        return parts.joined(separator: "\n\n")
                    }()

                    let recentSnippet = recent.suffix(3).map(\.text).joined(separator: " ")
                    let searchQuery = effectiveQuestion + " " + recentSnippet + " " + String(combinedScreenOCR.prefix(240))
                    let prefetchedHits = self.consumeSpeculativePrefetch(for: searchQuery)
                    let store = self.knowledgeStore
                    let crossEnabled = cfg.crossMeetingMemoryEnabled
                    let sid = self.currentSessionID
                    let (hits, pastHits): ([KnowledgeChunkMatch], [PastMeetingHit]) = await Task.detached(priority: .userInitiated) {
                        let kb = prefetchedHits ?? ((try? store.searchKnowledge(query: searchQuery, limit: 4)) ?? [])
                        let past: [PastMeetingHit] = crossEnabled
                            ? ((try? store.searchAcrossPastMeetings(
                                query: searchQuery,
                                excludingSessionId: sid,
                                limit: 3
                            )) ?? [])
                            : []
                        return (kb, past)
                    }.value
                    try Task.checkCancellation()

                    let previousOpening: String? = cfg.repetitionGuardEnabled
                        ? self.cards.last(where: { !$0.isStreaming && !$0.markdownAnswer.isEmpty })?.markdownAnswer
                        : nil
                    fused = ContextFusionBuilder.buildPrompt(
                        mode: mode,
                        windowTitle: self.windowTitle,
                        appName: self.appName,
                        recentTranscripts: recent,
                        screenOCRText: combinedScreenOCR,
                        knowledgeMatches: hits,
                        triggerQuestion: effectiveQuestion,
                        answerLength: length,
                        seminarStrictMode: strictMode,
                        preBriefNotes: brief,
                        userNotepad: notepad,
                        customDictionaryTerms: terms,
                        pastMeetingHits: pastHits,
                        forceMermaidDiagram: forceMermaidDiagram,
                        activeSkills: cfg.skills,
                        previousAnswerOpening: previousOpening,
                        autoDetectMeetingType: cfg.autoDetectMeetingType,
                        includeSpeakerLabelsInNotes: cfg.includeSpeakerLabelsInNotes,
                        renderMermaidDiagrams: cfg.renderMermaidDiagrams
                    )

                    let badgeSummary = ContextFusionBuilder.summarizeContextBadges(
                        transcriptCount: recent.count,
                        hasScreenOCR: !combinedScreenOCR.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                        kbCount: hits.count,
                        pastCount: pastHits.count,
                        hasBrief: !brief.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )

                    if let idx = self.cards.firstIndex(where: { $0.id == cardID }) {
                        self.cards[idx].citedSources = fused.citedSourceTitles
                        self.cards[idx].contextSummary = badgeSummary
                    }
                }

                var accumulated = ""
                let isFastLaneMode = !persistSummaryOnFinish && !useDeepBrainCLI && (
                    mode.id.lowercased().contains("interview")
                    || mode.name.contains("面试")
                    || mode.name.contains("实时解答")
                    || effectiveCfg.preferredAgentLane == "fast"
                )
                try Task.checkCancellation()
                if effectiveCfg.useTallyCloudManagedAI && !useDeepBrainCLI {
                    let model = resolvedImageJPEG == nil ? effectiveCfg.openAIModel : "tally-vision"
                    guard self.managedTokenProvider?(model) == apiKey else {
                        throw ReasoningRouterError.providerUnavailable(L10n.tr("managed.unavailable", default: "Cloud service unavailable"))
                    }
                }
                let stream: AsyncThrowingStream<String, Error>
                if useDeepBrainCLI {
                    stream = self.reasoningRouter.streamDeepBrainCodebase(prompt: fused, config: effectiveCfg)
                } else if isFastLaneMode {
                    stream = self.reasoningRouter.streamFastAgentTurn(
                        prompt: fused,
                        config: effectiveCfg,
                        apiKey: apiKey,
                        attachedImageJPEG: resolvedImageJPEG
                    )
                } else {
                    stream = self.reasoningRouter.streamAnswer(
                        prompt: fused,
                        config: effectiveCfg,
                        apiKey: apiKey,
                        attachedImageJPEG: resolvedImageJPEG
                    )
                }

                var lastTeleprompterEmitAt = Date.distantPast
                var lastCardFlushAt: CFAbsoluteTime = 0
                let cardFlushInterval: CFAbsoluteTime = 0.055
                let shouldEmitTeleprompter = effectiveCfg.syncLiveQAToMobile
                let teleprompterMode = (mode.id == "interview" || mode.name.contains("实时解答")) ? "live_qa" : "summary"
                let shouldExtractMermaid = effectiveCfg.renderMermaidDiagrams || forceMermaidDiagram

                for try await delta in stream {
                    try Task.checkCancellation()
                    accumulated.append(delta)
                    let nowMono = CFAbsoluteTimeGetCurrent()
                    let shouldFlushUI = lastCardFlushAt == 0 || (nowMono - lastCardFlushAt) >= cardFlushInterval
                    guard shouldFlushUI else { continue }
                    lastCardFlushAt = nowMono

                    let parsed = (shouldExtractMermaid && accumulated.contains("```mermaid"))
                        ? ContextFusionBuilder.extractMermaidBlock(from: accumulated)
                        : (cleanMarkdown: accumulated, mermaidCode: nil)
                    if let idx = self.cards.firstIndex(where: { $0.id == cardID }) {
                        self.cards[idx].markdownAnswer = parsed.cleanMarkdown
                        self.cards[idx].mermaidBlock = parsed.mermaidCode
                    }
                    #if TALLY_OFFICIAL
                    if shouldEmitTeleprompter, Date().timeIntervalSince(lastTeleprompterEmitAt) >= 0.18 {
                        lastTeleprompterEmitAt = Date()
                        self.onTeleprompterEvent?(LiveQATeleprompterEvent(
                            mode: teleprompterMode,
                            active: self.isListening,
                            question: questionSummary,
                            answerMarkdown: parsed.cleanMarkdown,
                            isStreaming: true,
                            citedSources: fused.citedSourceTitles,
                            elapsedSeconds: Int(self.accumulatedElapsedBeforePause)
                        ))
                    }
                    #endif
                }
                try Task.checkCancellation()
                if persistSummaryOnFinish && accumulated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    throw ListenSessionSummary.SummaryError.empty
                }
                if let idx = self.cards.firstIndex(where: { $0.id == cardID }) {
                    let parsed = effectiveCfg.renderMermaidDiagrams || forceMermaidDiagram
                        ? ContextFusionBuilder.extractMermaidBlock(from: accumulated)
                        : (cleanMarkdown: accumulated, mermaidCode: nil)
                    self.cards[idx].markdownAnswer = parsed.cleanMarkdown
                    self.cards[idx].mermaidBlock = parsed.mermaidCode
                    self.cards[idx].isStreaming = false
                    self.onAICallCompleted?()
                    #if TALLY_OFFICIAL
                    if shouldEmitTeleprompter {
                        self.onTeleprompterEvent?(LiveQATeleprompterEvent(
                            mode: teleprompterMode,
                            active: self.isListening,
                            question: questionSummary,
                            answerMarkdown: parsed.cleanMarkdown,
                            isStreaming: false,
                            citedSources: fused.citedSourceTitles,
                            elapsedSeconds: Int(self.accumulatedElapsedBeforePause)
                        ))
                    }
                    #endif

                    if persistSummaryOnFinish {
                        self.savedSummary = parsed.cleanMarkdown
                        let summaryRecord = MeetingSessionRecord(
                            id: self.currentSessionID,
                            startedAt: self.originalStartDate ?? (self.sessionStartDate ?? self.pausedAt ?? Date()).addingTimeInterval(-self.accumulatedElapsedBeforePause),
                            endedAt: self.isListening ? nil : (self.pausedAt ?? Date()),
                            windowTitle: self.windowTitle,
                            appBundleId: self.bundleID,
                            modeId: self.activeMode.id,
                            summaryMarkdown: parsed.cleanMarkdown,
                            notepadText: self.userNotepadText,
                            folderPath: self.activeFolderPath,
                            templateId: self.activeTemplateID,
                            calendarSeriesId: self.activeCalendarSeriesID,
                            preMeetingMemo: self.preMeetingMemoSnapshot,
                            audioFilePath: self.activeAudioFilePath,
                            updatedAt: Date()
                        )
                        self.saveHistory { try $0.saveMeetingSession(summaryRecord) }
                        self.onSummary?(parsed.cleanMarkdown)
                        var exportedPath: String?
                        if effectiveCfg.autoExportMarkdownOnSummary {
                            let dirURL: URL = {
                                let custom = effectiveCfg.obsidianExportDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
                                if !custom.isEmpty {
                                    return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath, isDirectory: true)
                                }
                                let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
                                    ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Documents", isDirectory: true)
                                return docs.appendingPathComponent(MeetingEdition.notesFolder, isDirectory: true)
                            }()
                            if let saved = try? AutoArchiveAndHooksService.exportCollisionSafeMarkdown(
                                session: summaryRecord,
                                modeName: self.activeMode.name,
                                transcripts: merged,
                                directory: dirURL,
                                pattern: effectiveCfg.autoExportFilenamePattern
                            ) {
                                exportedPath = saved.path
                                self.exportFeedback = "纪要已自动归档至 \(saved.lastPathComponent)"
                            }
                        }
                        AutoArchiveAndHooksService.dispatchHook(
                            event: .afterSummaryReady,
                            sessionID: self.currentSessionID,
                            title: self.windowTitle,
                            exportPath: exportedPath
                        )
                        self.autoGenerateTitleIfGeneric(
                            sessionId: self.currentSessionID,
                            currentTitle: self.windowTitle,
                            summaryMarkdown: parsed.cleanMarkdown,
                            notepad: self.userNotepadText,
                            entries: merged
                        )
                        self.reloadPastSessions()
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                if let idx = self.cards.firstIndex(where: { $0.id == cardID }) {
                    if self.cards[idx].markdownAnswer.isEmpty {
                        self.cards[idx].markdownAnswer = "生成失败：\(error.localizedDescription)"
                    }
                }
                self.errorBanner = error.localizedDescription
            }
        }
    }

    private nonisolated static func encodeCGImageAsJPEG(
        _ cgImage: CGImage,
        maxWidth: CGFloat,
        quality: CGFloat
    ) -> Data? {
        let srcW = CGFloat(cgImage.width)
        let srcH = CGFloat(cgImage.height)
        guard srcW > 0, srcH > 0 else { return nil }
        let finalImage: CGImage
        if srcW > maxWidth {
            let scale = maxWidth / srcW
            let targetW = max(1, Int((srcW * scale).rounded()))
            let targetH = max(1, Int((srcH * scale).rounded()))
            guard let colorSpace = cgImage.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB),
                  let ctx = CGContext(
                      data: nil,
                      width: targetW,
                      height: targetH,
                      bitsPerComponent: 8,
                      bytesPerRow: 0,
                      space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else {
                return nil
            }
            ctx.interpolationQuality = .high
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
            guard let scaled = ctx.makeImage() else { return nil }
            finalImage = scaled
        } else {
            finalImage = cgImage
        }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(dest, finalImage, options as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }
}
