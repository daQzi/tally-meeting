import AppKit
import Foundation
import TallyMeetingCore
import TallySharedUI

public struct PersistedMeetingState: Codable, Sendable, Equatable {
    public var listenConfig: ListenSettingsConfig = ListenSettingsConfig(micDualTrackEnabled: true)
    public var managedConsent: [String: MeetingCloudConsent] = [:]
    public var stealthEnabled: Bool = true
    public var stealthInScreenShare: Bool {
        get { stealthEnabled }
        set { stealthEnabled = newValue }
    }
    public var appearanceMode: AppAppearanceMode = .system
    public var visualThemePreset: VisualThemePreset = .cloudAzure
    public var appLanguage: AppLanguage = .system
    public var dockPresenceMode: DockPresenceMode = .alwaysInDock
    public var autoDetectMeetingsEnabled: Bool = true
    public var detectionApps = Set(MeetingCallApp.allCases)
    public var detectionNotifications = false
    public var detectionShortcut = false
    public var calendarSyncEnabled: Bool = false
    public var selectedCalendarIDs: [String] = []
    public var launchAtLogin: Bool = false
    public var audioSetupReviewed = false

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        listenConfig = try c.decodeIfPresent(ListenSettingsConfig.self, forKey: .listenConfig) ?? ListenSettingsConfig()
        managedConsent = try c.decodeIfPresent([String: MeetingCloudConsent].self, forKey: .managedConsent) ?? [:]
        stealthEnabled = try c.decodeIfPresent(Bool.self, forKey: .stealthEnabled) ?? true
        appearanceMode = try c.decodeIfPresent(AppAppearanceMode.self, forKey: .appearanceMode) ?? .system
        visualThemePreset = try c.decodeIfPresent(VisualThemePreset.self, forKey: .visualThemePreset) ?? .cloudAzure
        appLanguage = try c.decodeIfPresent(AppLanguage.self, forKey: .appLanguage) ?? .system
        dockPresenceMode = try c.decodeIfPresent(DockPresenceMode.self, forKey: .dockPresenceMode) ?? .alwaysInDock
        autoDetectMeetingsEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoDetectMeetingsEnabled) ?? true
        let excluded = Set(listenConfig.callDetectExcludedBundleIDs.compactMap { MeetingCallApp.resolve(bundleID: $0) })
        detectionApps = try c.decodeIfPresent(Set<MeetingCallApp>.self, forKey: .detectionApps) ?? Set(MeetingCallApp.allCases).subtracting(excluded)
        detectionNotifications = try c.decodeIfPresent(Bool.self, forKey: .detectionNotifications) ?? false
        detectionShortcut = try c.decodeIfPresent(Bool.self, forKey: .detectionShortcut) ?? false
        calendarSyncEnabled = try c.decodeIfPresent(Bool.self, forKey: .calendarSyncEnabled) ?? false
        selectedCalendarIDs = try c.decodeIfPresent([String].self, forKey: .selectedCalendarIDs) ?? []
        audioSetupReviewed = try c.decodeIfPresent(Bool.self, forKey: .audioSetupReviewed) ?? false
        launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? false
    }
}

public enum MeetingMainSection: String, CaseIterable, Identifiable {
    case meetingAndQA
    case knowledgeAndHistory
    case followUps
    case insights
    case settings

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .meetingAndQA: return L10n.tr("nav.workspace", default: "Studio")
        case .knowledgeAndHistory: return L10n.tr("nav.knowledge", default: "历史与知识")
        case .followUps: return followText("title")
        case .insights: return insightText("title")
        case .settings: return L10n.tr("nav.settings", default: "设置")
        }
    }

    public var symbol: String {
        switch self {
        case .meetingAndQA: return "waveform.and.mic"
        case .knowledgeAndHistory: return "books.vertical"
        case .followUps: return "checklist"
        case .insights: return "chart.bar"
        case .settings: return "gearshape"
        }
    }
}

extension ListenSTTEngineKind {
    var settingsTitle: String {
        switch self {
        case .appleNative: L10n.tr("speech.apple", default: "Apple Speech")
        case .localONNX: L10n.tr("speech.local", default: "On device")
        case .openAICompatibleSTT: L10n.tr("speech.whisper", default: "Whisper · Your API key")
        }
    }
}

public enum MeetingSettingsSection: String, CaseIterable, Identifiable {
    case aiModel, voiceAndMeeting, generalAndAccount, reminders, general, advanced, updates

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .aiModel: return L10n.tr("compact.ai", default: "AI & notes")
        case .voiceAndMeeting: return L10n.tr("compact.audio", default: "Recording & transcription")
        case .generalAndAccount: return L10n.tr("compact.account", default: "Account & plan")
        case .reminders: return L10n.tr("compact.reminders", default: "Reminders & shortcuts")
        case .general: return L10n.tr("compact.general", default: "General & privacy")
        case .advanced: return L10n.tr("compact.advanced", default: "Advanced")
        case .updates: return L10n.tr("compact.about", default: "About & updates")
        }
    }

    public var symbol: String {
        switch self {
        case .aiModel: return "sparkles"
        case .voiceAndMeeting: return "waveform"
        case .generalAndAccount: return "person.crop.circle"
        case .reminders: return "bell"
        case .general: return "slider.horizontal.3"
        case .advanced: return "gearshape.2"
        case .updates: return "arrow.triangle.2.circlepath"
        }
    }
}

/// Dedicated state coordinator for standalone `Tally Meeting` (free tier, shared Tally Cloud login, zero host quota usage).
@Observable
@MainActor
public final class MeetingAppState {
    public static let standaloneListenID = UUID(uuidString: "00000000-0000-0000-0000-000000000051")!

    public var persisted: PersistedMeetingState
    #if TALLY_OFFICIAL
    public let cloudAccount: CloudAccountManager
    let store = MeetingStore()
    var requiresLogin: Bool { !cloudAccount.isFeatureEnabled || !cloudAccount.isAuthenticated }
    #else
    var requiresLogin: Bool { false }
    #endif
    public let permissionManager = MeetingPermissionManager()
    public let localONNXManager = LocalONNXModelManager()
    public let calendarService = CalendarMeetingService()
    public let meetingDetector = MeetingCallDetector()
    public let loginItemManager = LoginItemManager()

    public private(set) var standaloneListenCoordinator: ListenSessionCoordinator?
    public let listenHubStore = ListenHubStore()
    public var selectedMainSection: MeetingMainSection = .meetingAndQA
    public var selectedSettingsSection: MeetingSettingsSection = .general
    let updater = MeetingUpdater()
    var onMinimizeToCapsule: (() -> Void)?
    public var requestedHubSection: ListenHubSection?
    public var languageRevision: Int = 0
    public private(set) var loginItemStatus: LoginItemStatus = .disabled
    public var isShowingPermissionGuide: Bool = false
    var verifiedAudioSource: MeetingAudioSource?
    private var hasCheckedStartupPermissions: Bool = false

    private let secretStore: KeychainSecretStore
    private let knowledgeStore: LocalKnowledgeFTSStore
    private let reasoningRouter = ReasoningRouter()
    private let ocrService = OCREyedropperService()
    private let storageURL: URL
    private var persistTask: Task<Void, Never>?
    private var listenDrawerPanel: ListenDrawerPanel?
    public var onShowMainWindow: ((MeetingMainSection, MeetingSettingsSection?) -> Void)?
    public var onAppearanceChanged: (() -> Void)?

    public var isStealthEnabled: Bool {
        get { persisted.stealthEnabled }
        set {
            persisted.stealthEnabled = newValue
            persisted.listenConfig.stealthShareHidden = newValue
            listenDrawerPanel?.setStealthEnabled(newValue)
            schedulePersist()
        }
    }

    public var launchAtLogin: Bool {
        loginItemStatus == .enabled || loginItemStatus == .requiresApproval || loginItemStatus == .launchAgentFallback
    }

    public var isListenActive: Bool {
        standaloneListenCoordinator?.isListening == true
    }

    #if TALLY_OFFICIAL
    private var membership: MeetingCloudTransport.Entitlement?
    private var activeMembership: MeetingCloudTransport.Entitlement? {
        guard let owner = managedAccountID, owner == catalogOwner else { return nil }
        return membership
    }
    var meetingTrialAvailable: Bool { activeMembership?.trial_available == true }
    var meetingExpires: String { String(activeMembership?.expires_at?.prefix(10) ?? "") }
    public var hasMeetingCloudProAccess: Bool { activeMembership?.ai == true || activeMembership?.stt == true }

    // Keep the signed-in user's preference revocable offline, without permitting cloud access.
    private var managedPreferenceID: String? {
        guard !requiresLogin,
              let id = cloudAccount.user?.id, !id.isEmpty, cloudAccount.config.cloudURL == MeetingCloudTransport.cloud,
              MeetingCloudEndpoint.origin(cloudAccount.config.cloudURL) != nil else { return nil }
        return cloudAccount.config.cloudURL + "#" + id
    }
    var managedAccountID: String? { cloudAccount.isOfflineGraceMode ? nil : managedPreferenceID }
    private var catalogOwner: String?
    private(set) var lastManagedCharge: Int?
    private var catalogSnapshot: MeetingCloudCatalog?
    private var catalogGeneration = 0
    var managedCatalog: MeetingCloudCatalog? { catalogOwner == managedAccountID ? catalogSnapshot : nil }
    var managedConsent: MeetingCloudConsent {
        guard let id = managedPreferenceID else { return .init() }
        return persisted.managedConsent[id] ?? .init()
    }
    // A changed service provider suspends delivery until the user reviews the recipient.
    // Keep the preference so a stale grant cannot activate an unrelated personal endpoint.
    var validCloudConsent: MeetingCloudConsent {
        guard let catalog = managedCatalog else { return .init() }
        return managedConsent.validated(for: catalog)
    }
    var speechAccess: MeetingSpeechAccess {
        MeetingSpeechAccess(entitled: activeMembership?.stt, catalog: managedCatalog)
    }
    var prefersManagedAI: Bool {
        guard let owner = managedPreferenceID else { return false }
        return persisted.managedConsent[owner]?.ai == true
    }

    var prefersManagedSpeech: Bool {
        guard let owner = managedPreferenceID else { return false }
        return persisted.managedConsent[owner]?.stt == true
    }
    var canUseManagedSTT: Bool { speechAccess.available(.realtime) }
    var usesManagedSTT: Bool { speechAccess.permits(.realtime, consent: validCloudConsent) }

    func enableManagedSpeech(for owner: String) {
        guard owner == managedAccountID, speechAccess.canEnable else { return }
        setManagedConsent(.init(ai: managedConsent.ai, stt: true))
    }

    func cloudOption(speech: Bool) -> MeetingCloudOption {
        let entitled = speech ? activeMembership?.stt : activeMembership?.ai
        return MeetingCloudOption(speech: speech, entitled: entitled, catalog: managedCatalog)
    }

    var canUseManagedAI: Bool {
        activeMembership?.ai == true && (managedCatalog?.available("tally-fast") == true || managedCatalog?.available("tally-pro") == true)
    }
    var usesManagedAI: Bool { validCloudConsent.ai && canUseManagedAI }

    func setManagedConsent(_ value: MeetingCloudConsent) {
        guard let id = managedPreferenceID else { return }
        let previous = managedConsent
        guard !value.stt || previous.stt || speechAccess.canEnable,
              !value.ai || previous.ai || canUseManagedAI else { return }
        var grant = value
        if value.ai { grant.aiProviders = previous.ai ? previous.aiProviders : managedCatalog?.providers(speech: false) }
        if value.stt { grant.sttProviders = previous.stt ? previous.sttProviders : managedCatalog?.providers(speech: true) }
        persisted.managedConsent[id] = grant
        if previous.ai && !value.ai { standaloneListenCoordinator?.revokeManagedAI() }
        if previous.stt && !value.stt { standaloneListenCoordinator?.revokeManagedSpeech() }
        persistNow()
    }

    func refreshManagedCatalog(claimTrial: Bool = false) async {
        catalogGeneration &+= 1
        let generation = catalogGeneration
        if catalogOwner != managedAccountID {
            lastManagedCharge = nil
            if let owner = catalogOwner, persisted.managedConsent[owner]?.ai == true {
                standaloneListenCoordinator?.revokeManagedAI()
            }
            standaloneListenCoordinator?.revokeManagedSpeech()
            catalogSnapshot = nil
            membership = nil
            catalogOwner = managedAccountID
        }
        guard let owner = managedAccountID else { return }
        do {
            let token = cloudAccount.currentAccessTokenSnapshot()
            let plan = try await MeetingCloudTransport.membership(token: token, claimTrial: claimTrial)
            guard generation == catalogGeneration, owner == managedAccountID else { return }
            if membership?.ai == true && !plan.ai { standaloneListenCoordinator?.revokeManagedAI() }
            if membership?.stt == true && !plan.stt { standaloneListenCoordinator?.revokeManagedSpeech() }
            membership = plan
            let catalog = try await MeetingCloudTransport.fetchCatalog(token: token)
            guard generation == catalogGeneration, owner == managedAccountID else { return }
            let old = managedConsent
            let current = old.validated(for: catalog)
            catalogSnapshot = catalog
            if old.ai && (!current.ai || !canUseManagedAI) { standaloneListenCoordinator?.revokeManagedAI() }
            if old.stt && !usesManagedSTT { standaloneListenCoordinator?.revokeManagedSpeech() }
        } catch {
            guard generation == catalogGeneration, !Task.isCancelled else { return }
            catalogSnapshot = nil
            if managedConsent.ai { standaloneListenCoordinator?.revokeManagedAI() }
            if managedConsent.stt { standaloneListenCoordinator?.revokeManagedSpeech() }
        }
    }

    private func managedToken(for model: String) -> String? {
        if model.hasPrefix("tally-stt-") {
            guard let route = MeetingSpeechAccess.Route(rawValue: model),
                  speechAccess.permits(route, consent: validCloudConsent) else { return nil }
        } else {
            guard activeMembership?.ai == true, validCloudConsent.ai, managedCatalog?.available(model) == true else { return nil }
        }
        let token = cloudAccount.currentAccessTokenSnapshot()
        return token.isEmpty ? nil : token
    }
    #else
    var prefersManagedSpeech: Bool { false }
    var usesManagedSTT: Bool { false }
    var usesManagedAI: Bool { false }
    #endif

    func selectPersonalSpeechEngine(_ engine: ListenSTTEngineKind) {
        persisted.listenConfig.sttEngine = engine
        #if TALLY_OFFICIAL
        if let owner = managedPreferenceID, prefersManagedSpeech {
            persisted.managedConsent[owner]?.stt = false
            standaloneListenCoordinator?.revokeManagedSpeech()
            persistNow()
            return
        }
        #endif
        schedulePersist()
    }

    public var isMeetingSummaryActive: Bool {
        isListenActive && standaloneListenCoordinator?.activeMode.id != "interview"
    }

    public var isLiveQAActive: Bool {
        isListenActive && standaloneListenCoordinator?.activeMode.id == "interview"
    }

    public var activeElapsedClockText: String {
        standaloneListenCoordinator?.elapsedClockText ?? "00:00"
    }

    public var activeModeLabel: String {
        if isLiveQAActive { return "实时解答" }
        if isMeetingSummaryActive { return "会议总结" }
        return "待命"
    }

    public init() {
        let appDir = LocalEncryptedSecretStore.defaultDirectoryURL(appFolderName: MeetingEdition.storage)
        try? FileManager.default.createDirectory(at: appDir, withIntermediateDirectories: true)
        self.storageURL = appDir.appendingPathComponent("meeting-state.json")

        let vault = LocalEncryptedSecretStore(
            directoryURL: appDir,
            hkdfSalt: MeetingEdition.bundleID + ".vault.v1"
        )
        self.secretStore = KeychainSecretStore(service: MeetingEdition.bundleID + ".secrets", localStore: vault)

        #if TALLY_OFFICIAL
        self.cloudAccount = MeetingCloudSession.makeAccount(secretStore: secretStore)
        #endif

        let kbURL = appDir.appendingPathComponent("knowledge.sqlite")
        if let store = try? LocalKnowledgeFTSStore(databaseURL: kbURL) {
            self.knowledgeStore = store
        } else {
            self.knowledgeStore = try! LocalKnowledgeFTSStore(inMemory: true)
        }

        var loaded = Self.loadPersisted(from: storageURL) ?? PersistedMeetingState()
        // Hydrate stored API keys from isolated TallyMeeting secret store
        let activePreset = loaded.listenConfig.aiProviderPresetID
        let savedOpenAI = secretStore.readActiveOpenAISecret(presetID: activePreset)
        if !savedOpenAI.isEmpty && loaded.listenConfig.resolvedOpenAIAPIKey(for: activePreset).isEmpty {
            loaded.listenConfig.setOpenAIAPIKey(savedOpenAI, for: activePreset)
        }
        let savedSTT = secretStore.readSecret(account: KeychainSecretStore.defaultSTTAccount)
        if !savedSTT.isEmpty && loaded.listenConfig.sttAPIKey.isEmpty {
            loaded.listenConfig.sttAPIKey = savedSTT
        }
        self.persisted = loaded

        ThemeManager.shared.appearanceMode = loaded.appearanceMode
        ThemeManager.shared.preset = loaded.visualThemePreset
        L10n.setOverrideLanguage(loaded.appLanguage)
        self.loginItemStatus = loginItemManager.status

        #if TALLY_OFFICIAL
        MeetingCloudTransport.onCharge = { [weak self] token, credits in
            guard let self, let owner = self.managedAccountID, owner == self.catalogOwner,
                  self.cloudAccount.currentAccessTokenSnapshot() == token else { return }
            self.lastManagedCharge = credits
        }
        cloudAccount.onCloudSessionCleared = { [weak self] in
            guard let self else { return }
            if let owner = self.catalogOwner, self.persisted.managedConsent[owner]?.ai == true {
                self.standaloneListenCoordinator?.revokeManagedAI()
            }
            self.standaloneListenCoordinator?.revokeManagedSpeech()
            self.catalogOwner = nil
            self.membership = nil
            self.lastManagedCharge = nil
            self.catalogSnapshot = nil
            self.catalogGeneration &+= 1
        }
        cloudAccount.startBackgroundLifecycle()
        #endif
        refreshCalendarConfig()
    }

    public func setAppearanceMode(_ mode: AppAppearanceMode) {
        persisted.appearanceMode = mode
        ThemeManager.shared.appearanceMode = mode
        onAppearanceChanged?()
        schedulePersist()
    }

    public func setAppLanguage(_ lang: AppLanguage) {
        persisted.appLanguage = lang
        L10n.setOverrideLanguage(lang)
        languageRevision += 1
        schedulePersist()
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        persisted.launchAtLogin = enabled
        try? loginItemManager.setEnabled(enabled)
        loginItemStatus = loginItemManager.status
        schedulePersist()
    }

    public func openLoginItemsSettings() {
        loginItemManager.openLoginItemsSettings()
    }

    public func openKnowledgeHub(section: ListenHubSection) {
        requestedHubSection = section
        selectedMainSection = .knowledgeAndHistory
    }

    public var hasMissingCorePermissions: Bool {
        let config = persisted.listenConfig
        if config.requiresSystemAudio && !permissionManager.hasScreenRecordingAccess() { return true }
        if config.requiresMicrophone && !permissionManager.hasMicrophoneAccess() { return true }
        if !prefersManagedSpeech && config.requiresAppleSpeech && !permissionManager.hasSpeechRecognitionAccess() { return true }
        return false
    }

    public func runStartupPermissionCheckIfNeeded() {
        guard !requiresLogin else {
            isShowingPermissionGuide = false
            hasCheckedStartupPermissions = false
            return
        }
        guard NSApp.isActive, !hasCheckedStartupPermissions else { return }
        hasCheckedStartupPermissions = true
        guard !persisted.listenConfig.ambientNoAudioMode, !isListenActive else { return }
        if !persisted.audioSetupReviewed || UserDefaults.standard.bool(forKey: MeetingPermissionGuideSheet.resumeKey) {
            openPermissionGuide()
        }
    }

    func finishPermissionGuide() {
        guard !requiresLogin else { return }
        persisted.audioSetupReviewed = true
        schedulePersist()
    }

    func selectAudioSource(_ source: MeetingAudioSource) {
        guard standaloneListenCoordinator?.canStartRecording != false else { return }
        if persisted.listenConfig.audioSource != source { verifiedAudioSource = nil }
        persisted.listenConfig.audioSource = source
        standaloneListenCoordinator?.micEnabled = persisted.listenConfig.requiresMicrophone
        schedulePersist()
    }

    public func openPermissionGuide() {
        guard !requiresLogin else { onShowMainWindow?(.meetingAndQA, nil); return }
        isShowingPermissionGuide = true
    }

    public func relaunchApplication() throws {
        guard standaloneListenCoordinator?.canStartRecording != false else { return }
        UserDefaults.standard.set(true, forKey: MeetingPermissionGuideSheet.resumeKey)
        persistNow()
        try permissionManager.relaunchApp()
        isShowingPermissionGuide = false
        shutdown()
    }

    public func resolveListenHubCoordinator() -> ListenSessionCoordinator? {
        if let existing = standaloneListenCoordinator {
            return existing
        }
        let coord = ListenSessionCoordinator(
            pinID: Self.standaloneListenID,
            isStandalone: true,
            windowTitle: MeetingEdition.appName,
            appName: MeetingEdition.appName,
            bundleID: MeetingEdition.bundleID,
            frameSnapshotProvider: nil,
            ocrService: ocrService,
            knowledgeStore: knowledgeStore,
            reasoningRouter: reasoningRouter,
            keychainStore: secretStore,
            permissionManager: permissionManager,
            configProvider: { [weak self] in
                self?.persisted.listenConfig ?? ListenSettingsConfig()
            },
            updateListenConfig: { [weak self] mutate in
                guard let self else { return }
                mutate(&self.persisted.listenConfig)
                self.schedulePersist()
            }
        )
        #if TALLY_OFFICIAL
        coord.prefersManagedAI = { [weak self] in self?.prefersManagedAI == true }
        coord.prefersManagedSpeech = { [weak self] in self?.prefersManagedSpeech == true }
        coord.fileSpeechPrice = { [weak self] in self?.speechAccess.creditsPerMinute(.file) }
        coord.managedTokenProvider = { [weak self] model in self?.managedToken(for: model) }
        coord.onManagedUsage = { [weak self] remaining, warning in
            guard let self, let owner = self.managedAccountID, self.catalogOwner == owner else { return }
            self.catalogSnapshot?.credits.monthly_remaining = remaining
            self.catalogSnapshot?.credits.daily_warning = warning
        }
        coord.onAICallCompleted = { [weak self] in
            guard self?.managedConsent.ai == true || self?.managedConsent.stt == true else { return }
            Task { await self?.refreshManagedCatalog() }
        }
        #endif
        coord.canBeginListening = { [weak self] in
            guard let self else { return false }
            if self.requiresLogin || (self.updater.required && self.standaloneListenCoordinator?.isPaused != true) {
                self.onShowMainWindow?(.meetingAndQA, nil)
                return false
            }
            if self.hasMissingCorePermissions {
                self.onShowMainWindow?(.meetingAndQA, nil)
                self.openPermissionGuide()
                return false
            }
            return true
        }
        coord.onResumeFromHistory = { [weak self] in self?.openActiveListenDrawer() }
        standaloneListenCoordinator = coord
        listenHubStore.upsert(
            pinID: Self.standaloneListenID,
            isStandalone: true,
            appName: MeetingEdition.appName,
            title: MeetingEdition.appName,
            coordinator: coord
        )
        return coord
    }

    public var meetingActionTitle: String {
        if isListenActive { return L10n.tr("record.expand", default: "展开实时字幕与笔记") }
        return standaloneListenCoordinator?.recordingActionTitle ?? L10n.tr("record.new", default: "开始新会议")
    }

    public func toggleDualLineListen(modeID: String, showDrawer: Bool = true) {
        guard !requiresLogin else { onShowMainWindow?(.meetingAndQA, nil); return }
        guard let coord = resolveListenHubCoordinator() else { return }
        guard coord.canStartRecording else {
            openActiveListenDrawer()
            return
        }
        if coord.isPaused {
            openActiveListenDrawer()
            coord.toggleListening()
            return
        }
        persisted.listenConfig.defaultModeId = modeID
        coord.selectMode(persisted.listenConfig.resolvedMode(id: modeID))
        schedulePersist()
        if showDrawer { openActiveListenDrawer() }
        if !coord.isListening {
            coord.toggleListening()
        }
    }

    func showCapsule() {
        openActiveListenDrawer(minimized: true)
        listenDrawerPanel?.onReturnToWindow = { [weak self] in
            guard let self else { return }
            self.listenDrawerPanel?.orderOut(nil)
            self.onShowMainWindow?(.meetingAndQA, nil)
        }
    }

    public func openActiveListenDrawer(minimized: Bool = false) {
        guard !requiresLogin else { onShowMainWindow?(.meetingAndQA, nil); return }
        guard let coord = resolveListenHubCoordinator() else { return }
        if let existing = listenDrawerPanel {
            existing.onReturnToWindow = nil
            existing.setStealthEnabled(persisted.stealthEnabled)
            existing.setMinimized(minimized)
            existing.orderFrontRegardless()
            return
        }
        let panel = ListenDrawerPanel(
            hubStore: listenHubStore,
            fallbackCoordinator: coord,
            placement: .topCenter,
            stealthEnabled: persisted.stealthEnabled,
            onOpenHub: { [weak self] section in
                self?.requestedHubSection = section
                self?.onShowMainWindow?(.knowledgeAndHistory, nil)
            },
            onOpenSettings: { [weak self] in
                self?.openSettings(initialSection: .aiModel)
            },
            onOpenPermissionSettings: { [weak self] kind in
                switch kind {
                case "mic": self?.permissionManager.openMicrophonePreferences()
                case "speech": self?.permissionManager.openSpeechRecognitionPreferences()
                case "calendar": self?.permissionManager.openCalendarPreferences()
                default: self?.permissionManager.openScreenRecordingPreferences()
                }
            }
        )
        panel.onCloseRequested = { [weak panel] in
            panel?.orderOut(nil)
        }
        listenDrawerPanel = panel
        panel.setMinimized(minimized)
        panel.orderFrontRegardless()
    }

    public func openSettings(initialSection: MeetingSettingsSection = .general) {
        selectedSettingsSection = initialSection
        onShowMainWindow?(.settings, initialSection)
    }

    public func refreshCalendarConfig() {
        calendarService.configure(
            enabled: persisted.autoDetectMeetingsEnabled && persisted.calendarSyncEnabled && permissionManager.hasCalendarAccess(),
            selectedCalendarIdentifiers: persisted.selectedCalendarIDs,
            preAlertMinutes: 5
        )
        meetingDetector.configure(
            enabled: persisted.autoDetectMeetingsEnabled,
            allowed: persisted.detectionApps,
            calendarService: calendarService,
            notifications: persisted.detectionNotifications,
            hotkey: persisted.detectionShortcut,
            recording: { [weak self] in
                guard let self, self.isListenActive else { return nil }
                return self.standaloneListenCoordinator?.currentSessionID
            },
            canPresent: { [weak self] in
                guard let self, !self.requiresLogin else { return false }
                guard let coord = self.standaloneListenCoordinator else { return true }
                return coord.isListening || (coord.canStartRecording && !coord.isPaused)
            },
            start: { [weak self] in self?.startDetectedMeeting() },
            show: { [weak self] in self?.onShowMainWindow?(.meetingAndQA, nil) }
        )
    }

    func startDetectedMeeting() {
        guard !requiresLogin else { onShowMainWindow?(.meetingAndQA, nil); return }
        guard let coord = resolveListenHubCoordinator() else { return }
        guard coord.canStartRecording, !coord.isPaused else {
            openActiveListenDrawer()
            return
        }
        if let banner = meetingDetector.pendingMeetingSuggestion, !banner.ending {
            if let item = banner.meetingItem {
                coord.applyCalendarMeetingContext(item, preBrief: calendarService.buildPreBriefMarkdown(for: item))
            }
            meetingDetector.dismissCurrentSuggestion()
        }
        toggleDualLineListen(modeID: "meeting")
    }

    public func isAppleIntelligenceReady() -> Bool {
        reasoningRouter.isAppleIntelligenceAvailable()
    }

    public func testListenConnection() async -> (ok: Bool, message: String) {
        let cfg = persisted.listenConfig
        #if TALLY_OFFICIAL
        let model = managedCatalog?.available("tally-fast") == true ? "tally-fast" : "tally-pro"
        if let token = managedToken(for: model) {
            var managed = cfg
            managed.preferredProvider = .openAICompatible
            managed.openAIBaseURL = cloudAccount.managedAIBaseURL
            managed.openAIModel = model
            managed.useTallyCloudManagedAI = true
            managed.fallbackProviderEnabled = false
            let result = await reasoningRouter.testConnection(config: managed, apiKey: token)
            await refreshManagedCatalog()
            return result
        }
        if prefersManagedAI { return (false, L10n.tr("managed.unavailable", default: "Cloud service unavailable")) }
        #endif
        let key = cfg.resolvedOpenAIAPIKey(for: cfg.aiProviderPresetID)
        return await reasoningRouter.testConnection(config: cfg, apiKey: key)
    }

    public func resolvedCLIBinaryPath() -> String {
        let bundled = Bundle.main.bundleURL
            .appendingPathComponent("Contents/MacOS/tally-meeting-cli", isDirectory: false)
        if FileManager.default.isExecutableFile(atPath: bundled.path) {
            return bundled.path
        }
        if let sibling = Bundle.main.executableURL?
            .deletingLastPathComponent()
            .appendingPathComponent("tally-meeting-cli", isDirectory: false),
           FileManager.default.isExecutableFile(atPath: sibling.path) {
            return sibling.path
        }
        return "/Applications/\(MeetingEdition.appName).app/Contents/MacOS/tally-meeting-cli"
    }

    @discardableResult
    public func copyStdioMCPConfigJSON() -> String {
        let cliPath = resolvedCLIBinaryPath()
        let payload: [String: Any] = [
            "mcpServers": [
                "tally-meeting": [
                    "command": cliPath,
                    "args": ["mcp"]
                ]
            ]
        ]
        let jsonString: String
        if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]),
           let str = String(data: data, encoding: .utf8) {
            jsonString = str
        } else {
            jsonString = #"{"mcpServers":{"tally-meeting":{"command":"\#(cliPath)","args":["mcp"]}}}"#
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(jsonString, forType: .string)
        return jsonString
    }

    public func openHooksConfigInFinder() {
        let url = AutoArchiveAndHooksService.defaultHooksConfigURL()
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: url.path) {
            let template = """
            {
              "version": 0,
              "on": {
                "beforeListeningStarted": [],
                "afterListeningStopped": [],
                "afterSummaryReady": []
              }
            }
            """
            try? template.write(to: url, atomically: true, encoding: .utf8)
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    public func chooseAutoExportDirectory() {
        let panel = NSOpenPanel()
        panel.title = "选择会议纪要自动归档目录"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if !persisted.listenConfig.obsidianExportDirectory.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: persisted.listenConfig.obsidianExportDirectory, isDirectory: true)
        }
        if panel.runModal() == .OK, let url = panel.url {
            persisted.listenConfig.obsidianExportDirectory = url.path
            schedulePersist()
        }
    }

    public func schedulePersist() {
        persistTask?.cancel()
        persistTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            self?.persistNow()
        }
    }

    public func scheduleQuickPersist() {
        persistTask?.cancel()
        persistTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            self?.persistNow()
        }
    }

    public func persistNow() {
        persistTask?.cancel()
        persistTask = nil
        let cfg = persisted.listenConfig
        let activeKey = cfg.resolvedOpenAIAPIKey(for: cfg.aiProviderPresetID)
        if !activeKey.isEmpty {
            _ = secretStore.saveOpenAISecret(activeKey, presetID: cfg.aiProviderPresetID)
        }
        if !cfg.sttAPIKey.isEmpty {
            _ = secretStore.saveSecret(cfg.sttAPIKey, account: KeychainSecretStore.defaultSTTAccount)
        }
        var sanitized = persisted
        sanitized.listenConfig.openAIAPIKeysByPreset = [:]
        sanitized.listenConfig.sttAPIKey = ""
        if let data = try? JSONEncoder().encode(sanitized) {
            try? data.write(to: storageURL, options: [.atomic])
        }
    }

    public func shutdown() {
        persistNow()
        meetingDetector.stop()
        calendarService.stop()
        #if TALLY_OFFICIAL
        cloudAccount.stopBackgroundLifecycle()
        #endif
        standaloneListenCoordinator?.stopListening()
    }

    private static func loadPersisted(from url: URL) -> PersistedMeetingState? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(PersistedMeetingState.self, from: data)
    }
}
