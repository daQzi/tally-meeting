import AppKit
import SwiftUI
import TallyMeetingCore
import TallySharedCore
import TallySharedUI

struct MeetingSettingsView: View {
    @Bindable var appState: MeetingAppState
    let palette: PrismPalette
    @Environment(\.colorScheme) private var colorScheme

    @State private var isTestingAI = false
    @State private var usageExpanded = false
    #if TALLY_OFFICIAL
    @State private var speechConfirmationOwner: String?
    @State private var aiConfirmationOwner: String?
    @State private var requestedProviders: [String] = []
    @State private var isCheckingSpeech = false
    #endif
    @State private var connectionResult: (ok: Bool, message: String)?
    @State private var inputDevices: [AudioDeviceInfo] = []
    @State private var modernSTTStatus: SpeechTranscriptionService.ModernSTTAssetStatus?
    @State private var isDownloadingSTTAsset = false
    @State private var sttAssetFeedback: (ok: Bool, message: String)?
    @State private var onnxTestResult: (ok: Bool, message: String)?
    @State private var showMoreONNXModels = false
    @State private var showONNXMirrorInput = false
    @State private var newDictionaryTermInput = ""
    @State private var permissionRefreshNonce = 0
    @State private var redeemCodeInput = ""
    @State private var isRedeemingCode = false
    @State private var redeemFeedback: (ok: Bool, message: String)?
    @State private var mcpCopiedFeedback = false

    private var paper: BrushedReelTokens.Palette {
        ThemeManager.shared.effectiveIsDark(systemScheme: colorScheme)
            ? BrushedReelTokens.dark
            : BrushedReelTokens.light
    }

    private var activePresetID: String {
        appState.persisted.listenConfig.aiProviderPresetID
    }

    var body: some View {
        VStack(spacing: 0) {
            if appState.selectedSettingsSection != .root {
                Button { appState.selectedSettingsSection = .root } label: {
                    Label(appState.selectedSettingsSection.title, systemImage: "chevron.left")
                        .font(.system(size: 14, weight: .semibold))
                }.buttonStyle(.plain).frame(maxWidth: .infinity, alignment: .leading).padding(14)
                Divider()
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch appState.selectedSettingsSection {
                    case .root: settingsIndex
                    case .general: generalSection
                    case .advanced: advancedSection
                    case .reminders: detectionSettings
                    case .updates: MeetingUpdateView(appState: appState, palette: palette)
                    case .aiModel:
                        aiModelSection
                    case .voiceAndMeeting:
                        voiceAndMeetingSection
                    case .generalAndAccount:
                        generalAndAccountSection
                    }
                }
                .padding(14)
                .frame(maxWidth: 860, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .id(appState.selectedSettingsSection)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(paper.plateTop)
        #if TALLY_OFFICIAL
        .alert(L10n.tr("speech.enableCloud", default: "Enable Tally Cloud"), isPresented: Binding(
            get: { speechConfirmationOwner != nil },
            set: { if !$0 { speechConfirmationOwner = nil } }
        ), presenting: speechConfirmationOwner) { owner in
            Button(L10n.tr("speech.enableCloud", default: "Enable Tally Cloud")) {
                guard requestedProviders == appState.managedCatalog?.providers(speech: true) else { return }
                appState.enableManagedSpeech(for: owner)
            }
            Button(L10n.tr("managed.later", default: "Not now"), role: .cancel) {}
        } message: { _ in
            Text(speechConsentText)
        }
        .alert(L10n.tr("managed.ai", default: "Managed AI"), isPresented: Binding(
            get: { aiConfirmationOwner != nil },
            set: { if !$0 { aiConfirmationOwner = nil } }
        ), presenting: aiConfirmationOwner) { owner in
            Button(L10n.tr("speech.enableCloud", default: "Enable Tally Cloud")) {
                guard owner == appState.managedAccountID, requestedProviders == appState.managedCatalog?.providers(speech: false) else { return }
                appState.setManagedConsent(.init(ai: true, stt: appState.managedConsent.stt))
            }
            Button(L10n.tr("managed.later", default: "Not now"), role: .cancel) {}
        } message: { _ in
            Text(([L10n.tr("managed.aiConsent", default: "Send text to Tally Cloud for AI processing.")] + requestedProviders).joined(separator: "\n"))
        }
        #endif
        .onAppear {
            permissionRefreshNonce &+= 1
            inputDevices = AudioDeviceCatalog.listInputDevices()
            appState.localONNXManager.refreshInventory()
            let loc = appState.persisted.listenConfig.speechLocaleIdentifier
            Task { @MainActor in
                modernSTTStatus = await SpeechTranscriptionService.inspectModernAnalyzerStatus(localeIdentifier: loc)
            }
        }
        .onDisappear {
            appState.persistNow()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            permissionRefreshNonce &+= 1
        }
    }

    // MARK: - Flight Deck 14pt Group Shell (mirrors Tally Remote SettingsWindow.settingsGroup)

    private var settingsIndex: some View {
        VStack(spacing: 15) {
            #if TALLY_OFFICIAL
            indexGroup([.generalAndAccount])
            #endif
            indexGroup([.voiceAndMeeting, .aiModel, .reminders])
            indexGroup([.general, .advanced])
            indexGroup([.updates])
        }
    }

    private func indexGroup(_ sections: [MeetingSettingsSection]) -> some View {
        VStack(spacing: 0) {
            ForEach(sections) { section in
                if section != sections.first { Divider().padding(.leading, 44) }
                HStack(spacing: 8) {
                    Button { appState.selectedSettingsSection = section } label: {
                        HStack(spacing: 10) {
                            Image(systemName: section.symbol).frame(width: 20).foregroundStyle(paper.secondary)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(section.title).font(.system(size: 13, weight: .medium))
                                if section == .updates { Text(MeetingUpdater.versionLabel).font(.caption).foregroundStyle(paper.secondary) }
                            }
                            Spacer(minLength: 0)
                            Text(indexDetail(section)).font(.caption).foregroundStyle(paper.secondary).lineLimit(1)
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(paper.secondary)
                        }.frame(minHeight: section == .updates ? 62 : 54).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    if section == .updates && MeetingUpdater.enabled {
                        Button(appState.updater.actionTitle) {
                            appState.selectedSettingsSection = .updates
                            if !appState.updater.hasUpdate { appState.updater.check() }
                        }.buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                    }
                }.padding(.horizontal, 14)
            }
        }.background(paper.surface, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(paper.engraveDark, lineWidth: 0.6))
    }

    private func indexDetail(_ section: MeetingSettingsSection) -> String {
        switch section {
        case .voiceAndMeeting: return appState.usesManagedSTT ? "Tally Cloud" : appState.persisted.listenConfig.sttEngine.settingsTitle
        case .aiModel:
            if appState.usesManagedAI { return "Tally Cloud" }
            switch appState.persisted.listenConfig.preferredProvider {
            case .openAICompatible: return "API Key"
            case .appleIntelligence: return "Apple Intelligence"
            case .ollama: return "Ollama"
            case .localCLIAgent: return "CLI Agent"
            }
        #if TALLY_OFFICIAL
        case .generalAndAccount: return appState.cloudAccount.user?.displayName ?? ""
        #endif
        case .advanced: return "CLI · MCP"
        default: return ""
        }
    }

    private func settingsGroup<Content: View>(
        _ title: String,
        subtitle: String? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(paper.secondary)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(paper.tertiary)
                }
            }
            .padding(.horizontal, 4)

            VStack(alignment: .leading, spacing: 0) {
                content()
            }
            .background(paper.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(paper.engraveDark, lineWidth: 0.6)
            )
        }
    }

    private func flightTextField(_ placeholder: String, text: Binding<String>, monospaced: Bool = false) -> some View {
        TextField(placeholder, text: text)
            .textFieldStyle(.plain)
            .font(monospaced ? .system(size: 12.5, design: .monospaced) : .system(size: 12.5))
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(
                colorScheme == .dark ? paper.stageBg : paper.plateTop,
                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(paper.engraveDark, lineWidth: 0.75)
            )
    }

    // MARK: - 1. AI 模型

    #if TALLY_OFFICIAL
    private var managedControls: some View {
        let catalog = appState.managedCatalog
        let ai = appState.canUseManagedAI
        let stt = appState.speechAccess.canEnable
        return VStack(alignment: .leading, spacing: 10) {
            Text(L10n.tr("managed.notice", default: "Cloud use sends meeting data to Tally and its providers and costs credits."))
                .font(.system(size: 12)).foregroundStyle(paper.secondary)
            if let catalog, appState.managedConsent.validated(for: catalog) != appState.managedConsent {
                Text(L10n.tr("managed.reviewProvider", default: "Provider changed. Turn this feature off and back on to review."))
                    .foregroundStyle(paper.stateCaution)
            }
            HStack {
                Toggle(L10n.tr("managed.ai", default: "Managed AI"), isOn: Binding(
                    get: { appState.managedConsent.ai },
                    set: { enabled in
                        connectionResult = nil
                        if enabled {
                            requestedProviders = catalog?.providers(speech: false) ?? []
                            aiConfirmationOwner = appState.managedAccountID
                        } else { appState.setManagedConsent(.init(stt: appState.managedConsent.stt)) }
                    }
                )).disabled(!ai && !appState.managedConsent.ai)
                Toggle(L10n.tr("managed.stt", default: "Managed transcription"), isOn: Binding(
                    get: { appState.managedConsent.stt },
                    set: { enabled in
                        if enabled { chooseSpeech(.managed) }
                        else { appState.setManagedConsent(.init(ai: appState.managedConsent.ai)) }
                    }
                )).disabled(!stt && !appState.managedConsent.stt)
                Spacer()
            }.toggleStyle(.switch).tint(palette.homeSwitchAccent)
            HStack {
                if let balance = catalog?.credits {
                    Text("\(L10n.tr("managed.credits", default: "Credits left"))  \(balance.monthly_remaining) / \(balance.monthly_limit)")
                    if balance.daily_warning == true {
                        Text(L10n.tr("managed.warning", default: "High credit usage today")).foregroundStyle(paper.stateCaution)
                    }
                } else { Text(L10n.tr("managed.unavailable", default: "Cloud service unavailable")) }
                Spacer()
                Button { Task { await appState.refreshManagedCatalog() } } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.plain).help(L10n.tr("managed.refresh", default: "Refresh"))
            }
            if let catalog {
                ProgressView(value: Double(catalog.credits.monthly_remaining), total: Double(max(1, catalog.credits.monthly_limit)))
                    .tint(palette.homeSwitchAccent)
                HStack {
                    ForEach(catalog.data.filter { $0.enabled }) { route in
                        if let rate = route.credits_per_minute, rate > 0, catalog.credits.can_stt {
                            let label = route.id == "tally-stt-realtime" ? "managed.live" : "managed.offline"
                            Text("\(L10n.tr(label, default: route.id)) ≈ \(catalog.credits.monthly_remaining / rate) \(L10n.tr("managed.minutes", default: "min"))")
                        } else if let price = route.base_credits, price > 0, catalog.credits.can_ai {
                            Text("\(route.id) ≥ \(price)")
                        }
                    }
                }.font(.system(size: 11)).foregroundStyle(paper.secondary)
            }
            if let owner = appState.managedAccountID {
                if let amount = appState.lastManagedCharge, catalog != nil {
                    Text("\(L10n.tr("managed.charged", default: "Last charge"))  \(amount) \(L10n.tr("managed.creditsUnit", default: "credits"))")
                        .foregroundStyle(paper.secondary)
                }
                DisclosureGroup(L10n.tr("managed.usage", default: "Recent usage"), isExpanded: $usageExpanded) {
                    if usageExpanded {
                        CreditUsageList(appState: appState, owner: owner)
                            .id(owner)
                    }
                }
            }
        }
        .font(.system(size: 12, weight: .medium)).monospacedDigit().padding(14)
        .task { await appState.refreshManagedCatalog() }
    }
    #endif

    private var aiModelSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            #if TALLY_OFFICIAL
            settingsGroup(
                "Tally Cloud 托管 AI（可选 · Meeting Pro / Tally Pro）",
                subtitle: "本地离线模型与自带 API Key 永久免费；开通 Meeting Pro 或 Tally Pro 后额外享免配 Key 的月度云端托管 AI 与转写额度。"
            ) {
                if appState.hasMeetingCloudProAccess || appState.prefersManagedAI || appState.prefersManagedSpeech {
                    managedControls
                    SettingsRowDivider(palette: palette)
                }

                HStack(spacing: 10) {
                    Circle()
                        .fill(appState.hasMeetingCloudProAccess ? paper.stateOk : paper.meetingAccent)
                        .frame(width: 6.5, height: 6.5)
                    if appState.hasMeetingCloudProAccess {
                        Text(appState.meetingExpires.isEmpty
                            ? "Meeting Pro 已生效"
                            : "Meeting Pro 已生效（有效期至 \(appState.meetingExpires)）")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(paper.stateOk)
                    } else if !appState.cloudAccount.isFeatureEnabled {
                        Text("开源本地构建 · 全量免费使用自带 API Key、Ollama 或 Apple 端侧模型")
                            .font(.system(size: 11.5))
                            .foregroundStyle(paper.secondary)
                    } else {
                        Text("FREE · 本地录音、离线转写、模板与自带 Key 永久免费")
                            .font(.system(size: 11.5))
                            .foregroundStyle(paper.secondary)
                    }
                    Spacer()
                    if appState.cloudAccount.isFeatureEnabled && appState.cloudAccount.isAuthenticated && !appState.hasMeetingCloudProAccess && appState.managedCatalog?.configured(speech: false) == true {
                        if appState.meetingTrialAvailable {
                            Button("领取 7 天 Pro 试用") {
                                claimProTrial()
                            }
                            .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                            .disabled(isRedeemingCode)
                        }
                        Button("兑换 Pro 卡密") {
                            appState.selectedSettingsSection = .generalAndAccount
                        }
                        .buttonStyle(DingPinButtonStyle(.subtle, size: .compact, palette: palette))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
            #endif

            settingsGroup(
                "自带 API Key 与本地模型（永久免费）",
                subtitle: "用于会议总结与实时解答，API Key 仅保存在本机 \(MeetingEdition.storage) 加密库。"
            ) {
            SettingsIconRow(symbol: "cpu", title: "主推理通道", palette: palette) {
                Picker("", selection: Binding(
                    get: { appState.persisted.listenConfig.preferredProvider },
                    set: {
                        appState.persisted.listenConfig.preferredProvider = $0
                        appState.schedulePersist()
                        connectionResult = nil
                    }
                )) {
                    ForEach(ReasoningProviderKind.allCases.filter { $0 != .localCLIAgent }) { kind in
                        Text(kind.displayName).tag(kind)
                    }
                }
                .labelsHidden()
                .frame(width: 220)
            }

            SettingsRowDivider(palette: palette)

            if appState.persisted.listenConfig.preferredProvider == .openAICompatible {
                VStack(alignment: .leading, spacing: 12) {
                    LazyVGrid(
                        columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                        spacing: 10
                    ) {
                        ForEach(AIProviderPreset.catalog) { preset in
                            let selected = activePresetID == preset.id
                            let hasStored = appState.persisted.listenConfig.hasStoredOpenAIAPIKey(for: preset.id)
                            Button {
                                appState.persisted.listenConfig.aiProviderPresetID = preset.id
                                appState.persisted.listenConfig.openAIBaseURL = preset.baseURL
                                appState.persisted.listenConfig.openAIModel = preset.defaultModel
                                appState.scheduleQuickPersist()
                                connectionResult = nil
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(preset.name)
                                            .font(.system(size: 12.5, weight: .semibold))
                                            .foregroundStyle(paper.ink)
                                        Spacer()
                                        Text(hasStored ? "已存 Key" : preset.badge)
                                            .font(.system(size: 9.5, weight: .semibold))
                                            .foregroundStyle(selected ? paper.meetingAccentInk : (hasStored ? paper.stateOk : paper.meetingAccent))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(
                                                selected ? paper.meetingAccent : (hasStored ? paper.stateOk.opacity(0.14) : paper.meetingAccentSoft),
                                                in: Capsule()
                                            )
                                    }
                                    Text(preset.defaultModel)
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(paper.secondary)
                                        .lineLimit(1)
                                }
                                .padding(11)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    selected ? paper.meetingAccentSoft : paper.plateTop,
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(selected ? paper.meetingAccent : paper.engraveDark, lineWidth: selected ? 1.2 : 0.7)
                                )
                            }
                            .buttonStyle(TactilePressButtonStyle())
                        }
                    }

                    HStack(spacing: 10) {
                        Text("Base URL")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(paper.secondary)
                            .frame(width: 78, alignment: .leading)
                        flightTextField(
                            "https://api.openai.com/v1",
                            text: Binding(
                                get: { appState.persisted.listenConfig.openAIBaseURL },
                                set: {
                                    appState.persisted.listenConfig.openAIBaseURL = $0
                                    appState.scheduleQuickPersist()
                                }
                            ),
                            monospaced: true
                        )
                    }

                    HStack(spacing: 10) {
                        Text("模型名称")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(paper.secondary)
                            .frame(width: 78, alignment: .leading)
                        flightTextField(
                            "gpt-4o-mini / deepseek-chat",
                            text: Binding(
                                get: { appState.persisted.listenConfig.openAIModel },
                                set: {
                                    appState.persisted.listenConfig.openAIModel = $0
                                    appState.scheduleQuickPersist()
                                }
                            ),
                            monospaced: true
                        )
                    }

                    HStack(spacing: 10) {
                        Text("API Key")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(paper.secondary)
                            .frame(width: 78, alignment: .leading)
                        RevealableAPIKeyField(
                            placeholder: "sk-...",
                            text: Binding(
                                get: { appState.persisted.listenConfig.resolvedOpenAIAPIKey(for: activePresetID) },
                                set: {
                                    appState.persisted.listenConfig.setOpenAIAPIKey($0, for: activePresetID)
                                    appState.scheduleQuickPersist()
                                }
                            ),
                            palette: palette,
                            onCommit: { appState.persistNow() }
                        )
                    }

                    HStack(spacing: 10) {
                        Button {
                            isTestingAI = true
                            Task { @MainActor in
                                appState.persistNow()
                                connectionResult = await appState.testListenConnection()
                                isTestingAI = false
                            }
                        } label: {
                            if isTestingAI {
                                ProgressView().controlSize(.small)
                            } else {
                                Text("测试当前模型连通性")
                            }
                        }
                        .buttonStyle(DingPinButtonStyle(.primary, size: .regular, palette: palette))
                        .disabled(isTestingAI)

                        if let res = connectionResult {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(res.ok ? paper.stateOk : paper.stateCaution)
                                    .frame(width: 6.5, height: 6.5)
                                Text(res.message)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(res.ok ? paper.stateOk : paper.stateCaution)
                            }
                        }
                    }
                }
                .padding(14)
            } else if appState.persisted.listenConfig.preferredProvider == .appleIntelligence {
                let ready = appState.isAppleIntelligenceReady()
                HStack(spacing: 10) {
                    Circle().fill(ready ? paper.stateOk : paper.stateCaution).frame(width: 7, height: 7)
                    Text(ready
                        ? "Apple 端侧大模型 (macOS 26+) 已就绪，完全离线零费用。"
                        : "当前系统暂未就绪（需 macOS 26 且在系统设置启用 Apple 智能）。")
                        .font(.system(size: 12))
                        .foregroundStyle(paper.secondary)
                }
                .padding(14)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        Text("Ollama 地址")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(paper.secondary)
                            .frame(width: 84, alignment: .leading)
                        flightTextField(
                            "http://127.0.0.1:11434",
                            text: Binding(
                                get: { appState.persisted.listenConfig.ollamaBaseURL },
                                set: {
                                    appState.persisted.listenConfig.ollamaBaseURL = $0
                                    appState.schedulePersist()
                                }
                            ),
                            monospaced: true
                        )
                    }
                    HStack(spacing: 10) {
                        Text("Ollama 模型")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(paper.secondary)
                            .frame(width: 84, alignment: .leading)
                        flightTextField(
                            "qwen2.5:7b",
                            text: Binding(
                                get: { appState.persisted.listenConfig.ollamaModel },
                                set: {
                                    appState.persisted.listenConfig.ollamaModel = $0
                                    appState.schedulePersist()
                                }
                            ),
                            monospaced: true
                        )
                    }
                }
                .padding(14)
            }
        }
        }
    }

    // MARK: - 2. 语音转写与会议

    private func updateDetection() {
        appState.refreshCalendarConfig()
        appState.schedulePersist()
    }

    private var detectionSettings: some View {
        settingsGroup(detectionText("title"), subtitle: detectionText("notice")) {
            SettingsIconRow(symbol: "video", title: detectionText("enabled"),
                            subtitle: appState.meetingDetector.unavailable ? detectionText("unavailable") : nil,
                            palette: palette) {
                Toggle("", isOn: Binding(get: { appState.persisted.autoDetectMeetingsEnabled }, set: {
                    appState.persisted.autoDetectMeetingsEnabled = $0
                    updateDetection()
                })).labelsHidden().toggleStyle(.switch).tint(palette.homeSwitchAccent)
            }
            if appState.persisted.autoDetectMeetingsEnabled {
                SettingsRowDivider(palette: palette)
                SettingsIconRow(symbol: "app.badge", title: detectionText("apps"), palette: palette) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), alignment: .leading)], alignment: .leading) {
                        ForEach(MeetingCallApp.allCases, id: \.self) { app in
                            Toggle(detectionText(app.rawValue), isOn: Binding(
                                get: { appState.persisted.detectionApps.contains(app) },
                                set: { enabled in
                                    if enabled { appState.persisted.detectionApps.insert(app) }
                                    else { appState.persisted.detectionApps.remove(app) }
                                    updateDetection()
                                }
                            )).toggleStyle(.checkbox)
                        }
                    }.frame(maxWidth: 430).padding(.vertical, 5)
                }
                SettingsRowDivider(palette: palette)
                SettingsIconRow(symbol: "calendar", title: detectionText("calendar"), palette: palette) {
                    Toggle("", isOn: Binding(get: { appState.persisted.calendarSyncEnabled && appState.permissionManager.hasCalendarAccess() }, set: { enabled in
                        Task { @MainActor in
                            if enabled && appState.permissionManager.isCalendarDenied() {
                                appState.permissionManager.openCalendarPreferences()
                                return
                            }
                            appState.persisted.calendarSyncEnabled = enabled ? await appState.permissionManager.requestCalendarAccess() : false
                            updateDetection()
                        }
                    })).labelsHidden().toggleStyle(.switch).tint(palette.homeSwitchAccent)
                }
                SettingsRowDivider(palette: palette)
                SettingsIconRow(symbol: "bell", title: detectionText("notifications"),
                                subtitle: appState.meetingDetector.notificationDenied ? detectionText("permission") : nil,
                                palette: palette) {
                    Toggle("", isOn: Binding(get: { appState.persisted.detectionNotifications }, set: { enabled in
                        Task { @MainActor in
                            appState.persisted.detectionNotifications = enabled ? await appState.meetingDetector.requestNotifications() : false
                            updateDetection()
                        }
                    })).labelsHidden().toggleStyle(.switch).tint(palette.homeSwitchAccent)
                }
            }
            SettingsRowDivider(palette: palette)
            SettingsIconRow(symbol: "keyboard", title: detectionText("shortcut"),
                            subtitle: appState.meetingDetector.shortcutBusy ? detectionText("shortcutBusy") : nil,
                            palette: palette) {
                Text(appState.meetingDetector.shortcutName).monospaced().foregroundStyle(paper.secondary)
                Toggle("", isOn: Binding(get: { appState.persisted.detectionShortcut }, set: {
                    appState.persisted.detectionShortcut = $0
                    updateDetection()
                })).labelsHidden().toggleStyle(.switch).tint(palette.homeSwitchAccent)
            }
        }
    }

    // Tally Cloud is a per-account preference. Keep the user's personal engine and keys intact.
    private enum SpeechChoice: Hashable {
        case personal(ListenSTTEngineKind)
        #if TALLY_OFFICIAL
        case managed
        #endif
    }

    private var speechChoice: SpeechChoice {
        #if TALLY_OFFICIAL
        if appState.prefersManagedSpeech { return .managed }
        #endif
        return .personal(appState.persisted.listenConfig.sttEngine)
    }

    private func chooseSpeech(_ choice: SpeechChoice) {
        switch choice {
        case .personal(let engine):
            appState.selectPersonalSpeechEngine(engine)
        #if TALLY_OFFICIAL
        case .managed:
            guard appState.speechAccess.canEnable, !appState.prefersManagedSpeech else { return }
            requestedProviders = appState.managedCatalog?.providers(speech: true) ?? []
            speechConfirmationOwner = appState.managedAccountID
        #endif
        }
    }

    private var speechPicker: some View {
        let title = L10n.tr("speech.engine", default: "Speech engine")
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(title, systemImage: "waveform.and.mic")
                    .font(.system(size: 13, weight: .medium))
                Spacer()
                Text(L10n.tr("speech.nextSession", default: "Changes apply to the next transcription."))
                    .font(.system(size: 11.5))
                    .foregroundStyle(paper.secondary)
            }
            Picker(title, selection: Binding(get: { speechChoice }, set: { chooseSpeech($0) })) {
                ForEach(ListenSTTEngineKind.allCases) { engine in
                    Text(engine.settingsTitle).tag(SpeechChoice.personal(engine))
                }
                #if TALLY_OFFICIAL
                Text(L10n.tr("speech.cloud", default: "Tally Cloud"))
                    .tag(SpeechChoice.managed)
                    .disabled(!appState.speechAccess.canEnable && !appState.prefersManagedSpeech)
                #endif
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .controlSize(.regular)
        }
        .padding(14)
    }

    #if TALLY_OFFICIAL
    private var speechConsentText: String {
        var lines = [L10n.tr("speech.cloudConsent", default: "Cloud transcription sends audio to the voice provider.")]
        let access = appState.speechAccess
        for route in MeetingSpeechAccess.Route.allCases {
            guard let price = access.creditsPerMinute(route) else { continue }
            let label = route == .realtime ? L10n.tr("managed.live", default: "Live") : L10n.tr("managed.offline", default: "File")
            let provider = access.catalog?.data.first(where: { $0.id == route.rawValue })?.provider_label
            lines.append([label, provider, "\(price) " + L10n.tr("speech.rates", default: "credits/min")].compactMap { $0 }.joined(separator: " · "))
        }
        lines.append(L10n.tr("speech.ratesHint", default: "Each audio track is billed separately."))
        return lines.joined(separator: "\n\n")
    }

    private var fallbackLabel: String {
        L10n.tr("speech.fallbackEngine", default: "Fallback engine") + " · "
            + appState.persisted.listenConfig.sttEngine.settingsTitle
    }

    private func refreshSpeech() async {
        guard !isCheckingSpeech else { return }
        isCheckingSpeech = true
        defer { isCheckingSpeech = false }
        await appState.refreshManagedCatalog()
    }

    private func speechRoute(_ route: MeetingSpeechAccess.Route, access: MeetingSpeechAccess) -> some View {
        let available = access.available(route)
        let label = route == .realtime ? L10n.tr("managed.live", default: "Live") : L10n.tr("managed.offline", default: "File")
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: route == .realtime ? "waveform" : "doc")
                    .foregroundStyle(paper.secondary)
                    .accessibilityHidden(true)
                Text(label).fontWeight(.medium)
                Spacer(minLength: 0)
                Text(available ? L10n.tr("speech.available", default: "Available")
                               : L10n.tr("speech.unavailable", default: "Unavailable"))
                    .foregroundStyle(available ? paper.meetingAccent : paper.secondary)
            }
            if let provider = access.catalog?.data.first(where: { $0.id == route.rawValue })?.provider_label, !provider.isEmpty {
                Text(provider).foregroundStyle(paper.secondary)
            }
            if let rate = access.creditsPerMinute(route), let balance = access.catalog?.credits {
                Text("\(rate) \(L10n.tr("speech.rates", default: "credits/min"))  ·  ≈ \(balance.monthly_remaining / rate) \(L10n.tr("managed.minutes", default: "min"))")
                    .foregroundStyle(paper.secondary)
                    .monospacedDigit()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var speechCloudDetails: some View {
        let access = appState.speechAccess
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label(L10n.tr("speech.cloud", default: "Tally Cloud"), systemImage: "cloud")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                if let balance = access.catalog?.credits {
                    Text("\(L10n.tr("managed.credits", default: "Credits left"))  \(balance.monthly_remaining) / \(balance.monthly_limit)")
                        .monospacedDigit()
                }
                if isCheckingSpeech {
                    ProgressView().controlSize(.small)
                } else {
                    Button { Task { await refreshSpeech() } } label: {
                        Image(systemName: "arrow.clockwise").frame(width: 24, height: 22)
                    }
                    .buttonStyle(.plain)
                    .help(L10n.tr("managed.refresh", default: "Refresh"))
                    .accessibilityLabel(L10n.tr("managed.refresh", default: "Refresh"))
                }
            }
            if appState.managedConsent.stt && access.catalog != nil && !appState.validCloudConsent.stt {
                Text(L10n.tr("managed.reviewProvider", default: "Provider changed. Turn this feature off and back on to review."))
                    .foregroundStyle(paper.stateCaution)
            } else if access.catalog?.configured(speech: true) != true {
                Text(L10n.tr("managed.unavailable", default: "Cloud service unavailable"))
            } else if access.entitled == false {
                HStack {
                    Text(L10n.tr("speech.needsPro", default: "Requires Meeting Pro or Tally Pro"))
                    Spacer()
                    Button(L10n.tr("nav.account", default: "Settings & account")) {
                        appState.selectedSettingsSection = .generalAndAccount
                    }
                    .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                }
            } else if let balance = access.catalog?.credits, balance.monthly_remaining <= 0 {
                Text(L10n.tr("managed.exhausted", default: "No cloud credits left")).foregroundStyle(paper.stateCaution)
            } else if !access.canEnable && !isCheckingSpeech {
                Text(L10n.tr("managed.unavailable", default: "Cloud service unavailable"))
            } else if access.canEnable {
                Text(L10n.tr("speech.cloudHint", default: "Transcribe meetings or files without an API key."))
                if access.catalog?.credits.daily_warning == true {
                    Text(L10n.tr("managed.warning", default: "High credit usage today")).foregroundStyle(paper.stateCaution)
                }
            }
            if access.catalog != nil {
                HStack(alignment: .top, spacing: 14) {
                    speechRoute(.realtime, access: access)
                    Divider()
                    speechRoute(.file, access: access)
                }
                .padding(12)
                .background(paper.plateTop, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                if access.canEnable {
                    Text(L10n.tr("speech.ratesHint", default: "Each audio track is billed separately."))
                        .foregroundStyle(paper.secondary)
                }
            }
            if appState.prefersManagedSpeech {
                Text(fallbackLabel).fontWeight(.medium)
                Text(L10n.tr("speech.fallback", default: "Your personal settings are saved. Transcription may pause if the service is unavailable."))
                    .foregroundStyle(paper.secondary)
            }
        }
        .font(.system(size: 12))
        .padding(14)
        .task(id: appState.managedAccountID) { await refreshSpeech() }
    }
    #endif

    @ViewBuilder
    private var personalSpeechDetails: some View {
        if appState.persisted.listenConfig.sttEngine == .appleNative {
            SettingsRowDivider(palette: palette)
            HStack(spacing: 8) {
                Circle()
                    .fill(modernSTTStatus?.isInstalled == true ? paper.stateOk : paper.tertiary)
                    .frame(width: 6.5, height: 6.5)
                Text(modernSTTStatus?.summary ?? "正在检测端侧语音识别状态…")
                    .font(.system(size: 11.5))
                    .foregroundStyle(paper.secondary)
                Spacer()
                if modernSTTStatus?.canDownload == true {
                    Button(isDownloadingSTTAsset ? "下载中…" : "下载高精度语音包") {
                        guard !isDownloadingSTTAsset else { return }
                        isDownloadingSTTAsset = true
                        let loc = appState.persisted.listenConfig.speechLocaleIdentifier
                        Task { @MainActor in
                            sttAssetFeedback = await SpeechTranscriptionService.downloadModernAnalyzerAsset(localeIdentifier: loc)
                            modernSTTStatus = await SpeechTranscriptionService.inspectModernAnalyzerStatus(localeIdentifier: loc)
                            isDownloadingSTTAsset = false
                        }
                    }
                    .buttonStyle(DingPinButtonStyle(.primary, size: .compact, palette: palette))
                    .disabled(isDownloadingSTTAsset)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        } else if appState.persisted.listenConfig.sttEngine == .localONNX {
            SettingsRowDivider(palette: palette)
            localONNXSection.padding(14)
        } else {
            SettingsRowDivider(palette: palette)
            cloudSTTSection.padding(14)
        }
    }

    private var voiceAndMeetingSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            settingsGroup(
                "语音转写与麦克风",
                subtitle: L10n.tr("speech.engineHint", default: "Use an on-device engine or your own API key.")
            ) {
                speechPicker
                #if TALLY_OFFICIAL
                SettingsRowDivider(palette: palette)
                speechCloudDetails
                #endif
                if case .personal = speechChoice {
                    personalSpeechDetails
                }

                SettingsRowDivider(palette: palette)

                SettingsIconRow(symbol: "globe", title: "主识别语种", palette: palette) {
                    Picker("", selection: Binding(
                        get: { appState.persisted.listenConfig.speechLocaleIdentifier },
                        set: { newValue in
                            appState.persisted.listenConfig.speechLocaleIdentifier = newValue
                            appState.schedulePersist()
                            Task { @MainActor in
                                modernSTTStatus = await SpeechTranscriptionService.inspectModernAnalyzerStatus(localeIdentifier: newValue)
                            }
                        }
                    )) {
                        Text("自动 (中英双语)").tag("auto")
                        Text("简体中文 (zh-CN)").tag("zh-CN")
                        Text("英文 (en-US)").tag("en-US")
                        Text("日语 (ja-JP)").tag("ja-JP")
                        Text("韩语 (ko-KR)").tag("ko-KR")
                    }
                    .labelsHidden()
                    .frame(width: 170)
                }

                SettingsRowDivider(palette: palette)

                SettingsIconRow(symbol: "mic.fill", title: "输入麦克风", palette: palette) {
                    HStack(spacing: 8) {
                        Picker("", selection: Binding(
                            get: { appState.persisted.listenConfig.preferredMicDeviceUID },
                            set: {
                                appState.persisted.listenConfig.preferredMicDeviceUID = $0
                                appState.schedulePersist()
                            }
                        )) {
                            Text("系统默认").tag("")
                            ForEach(inputDevices) { dev in
                                Text(dev.name).tag(dev.uid)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 170)

                    }
                }
                if !appState.persisted.listenConfig.ambientNoAudioMode {
                    SettingsRowDivider(palette: palette)
                    HStack {
                        MeetingAudioSourcePicker(appState: appState)
                            .disabled(appState.standaloneListenCoordinator?.canStartRecording == false)
                        MeetingAudioTestView(appState: appState, palette: palette)
                    }.padding(12)
                }
            }

            Picker(L10n.tr("compact.qa", default: "Live Q&A"), selection: Binding(
                get: { appState.persisted.listenConfig.answerLength },
                set: { appState.persisted.listenConfig.answerLength = $0; appState.schedulePersist() }
            )) {
                ForEach(ListenAnswerLength.allCases) { value in Text(value.displayName).tag(value) }
            }.pickerStyle(.segmented)
            settingsGroup(
                "本地录音留存与自动归档",
                subtitle: "录音默认保存在本机，用于双轨波形回放与事后换模型重转写；可随时关闭或在单场会议中仅删音频。"
            ) {
                SettingsIconRow(
                    symbol: "waveform.badge.mic",
                    title: "录音时本地留存双声道音频（.m4a）",
                    subtitle: "默认开启，仅保存在本机 \(MeetingEdition.storage) 目录，绝不自动上传。",
                    palette: palette
                ) {
                    Toggle("", isOn: Binding(
                        get: { appState.persisted.listenConfig.retainLocalAudioRecording },
                        set: {
                            appState.persisted.listenConfig.retainLocalAudioRecording = $0
                            appState.schedulePersist()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(palette.homeSwitchAccent)
                }

                if appState.persisted.listenConfig.retainLocalAudioRecording {
                    SettingsRowDivider(palette: palette)
                    SettingsIconRow(symbol: "calendar.badge.clock", title: "本地音频自动保留时长", palette: palette) {
                        Picker("", selection: Binding(
                            get: { appState.persisted.listenConfig.localAudioRetentionDays },
                            set: {
                                appState.persisted.listenConfig.localAudioRetentionDays = $0
                                appState.schedulePersist()
                            }
                        )) {
                            Text("7 天").tag(7)
                            Text("30 天（默认）").tag(30)
                            Text("90 天").tag(90)
                            Text("永久保留").tag(0)
                        }
                        .labelsHidden()
                        .frame(width: 148)
                    }
                }

                SettingsRowDivider(palette: palette)

                SettingsIconRow(
                    symbol: "doc.text.fill",
                    title: "生成纪要后自动归档 Markdown",
                    subtitle: "按 YAML session_id 防同名覆盖保护，可直接指向 Obsidian Vault。",
                    palette: palette
                ) {
                    Toggle("", isOn: Binding(
                        get: { appState.persisted.listenConfig.autoExportMarkdownOnSummary },
                        set: {
                            appState.persisted.listenConfig.autoExportMarkdownOnSummary = $0
                            appState.schedulePersist()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(palette.homeSwitchAccent)
                }

                if appState.persisted.listenConfig.autoExportMarkdownOnSummary {
                    SettingsRowDivider(palette: palette)
                    HStack(spacing: 10) {
                        Text("归档目录")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(paper.secondary)
                        Text(appState.persisted.listenConfig.obsidianExportDirectory.isEmpty
                             ? "~/Documents/\(MeetingEdition.notesFolder)（默认）"
                             : appState.persisted.listenConfig.obsidianExportDirectory)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(paper.ink)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button("选择目录") {
                            appState.chooseAutoExportDirectory()
                        }
                        .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }
            }

            settingsGroup("会议与专有热词") {
                SettingsIconRow(symbol: "person.wave.2", title: "我的发言人姓名（「这是我」）", palette: palette) {
                    flightTextField(
                        "留空默认显示「我」",
                        text: Binding(
                            get: { appState.persisted.listenConfig.selfSpeakerDisplayName },
                            set: {
                                appState.persisted.listenConfig.selfSpeakerDisplayName = $0
                                appState.schedulePersist()
                            }
                        )
                    )
                    .frame(width: 190)
                }

                SettingsRowDivider(palette: palette)

                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        flightTextField("添加专有热词、人名或缩写（逗号分隔）", text: $newDictionaryTermInput)
                            .onSubmit { addDictionaryTerms() }
                        Button("添加", action: addDictionaryTerms)
                            .buttonStyle(DingPinButtonStyle(.primary, size: .compact, palette: palette))
                    }
                    if !appState.persisted.listenConfig.customDictionaryTerms.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(appState.persisted.listenConfig.customDictionaryTerms, id: \.self) { term in
                                    HStack(spacing: 4) {
                                        Text(term)
                                            .font(.system(size: 11, weight: .medium))
                                            .foregroundStyle(paper.ink)
                                        Button {
                                            appState.persisted.listenConfig.customDictionaryTerms.removeAll { $0 == term }
                                            appState.schedulePersist()
                                        } label: {
                                            Image(systemName: "xmark")
                                                .font(.system(size: 8.5, weight: .bold))
                                                .foregroundStyle(paper.secondary)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(paper.well, in: Capsule())
                                    .overlay(Capsule().strokeBorder(paper.engraveDark, lineWidth: 0.5))
                                }
                            }
                        }
                    }
                }
                .padding(14)
            }
        }
    }

    // MARK: - 3. 通用、权限与免费账号

    private var generalAndAccountSection: some View {
        #if TALLY_OFFICIAL
        let userName = appState.cloudAccount.user?.displayName.isEmpty == false
            ? appState.cloudAccount.user!.displayName
            : (appState.cloudAccount.user?.identifier ?? "未登录")
        let initial = String(userName.prefix(1)).uppercased()
        #endif

        return VStack(alignment: .leading, spacing: 16) {
            #if TALLY_OFFICIAL
            settingsGroup(
                "Tally 账号与会议会员",
                subtitle: "本地录音、离线转写、纪要模板、CLI/MCP 与自带 Key 永久免费；Meeting Pro 或 Tally Pro 额外解锁官方托管云端 AI/STT 额度，不占用远程电脑名额。"
            ) {
                HStack(spacing: 12) {
                    Circle()
                        .fill(paper.meetingAccentSoft)
                        .frame(width: 34, height: 34)
                        .overlay {
                            Text(initial.isEmpty ? "T" : initial)
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(paper.meetingAccent)
                        }
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text(userName)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(paper.ink)
                            if appState.hasMeetingCloudProAccess {
                                HStack(spacing: 4) {
                                    Circle().fill(paper.meetingAccent).frame(width: 5.5, height: 5.5)
                                    Text(appState.meetingExpires.isEmpty
                                         ? "Meeting Pro · 含云端 AI/STT"
                                         : "Meeting Pro · 至 \(appState.meetingExpires)")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(paper.meetingAccent)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2.5)
                                .background(paper.meetingAccentSoft, in: Capsule())
                            } else {
                                HStack(spacing: 4) {
                                    Circle().fill(paper.stateOk).frame(width: 5.5, height: 5.5)
                                    Text("FREE · 本地与 BYOK 永久免费")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(paper.chipSageInk)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2.5)
                                .background(paper.chipSage, in: Capsule())
                            }
                        }
                        Text("本机数据独立存放于 Application Support/\(MeetingEdition.storage)，与 Tally Remote 完全隔离。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(paper.secondary)
                    }
                    Spacer()
                    if appState.cloudAccount.isAuthenticated {
                        Button("退出登录") {
                            Task { await appState.cloudAccount.logout() }
                        }
                        .buttonStyle(DingPinButtonStyle(.destructive, size: .compact, palette: palette))
                    }
                }
                .padding(14)

                if appState.cloudAccount.isFeatureEnabled && appState.cloudAccount.isAuthenticated {
                    if appState.managedAccountID != nil {
                        SettingsRowDivider(palette: palette)
                        MeetingCheckoutView(app: appState, palette: palette)
                    }
                    SettingsRowDivider(palette: palette)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            flightTextField("输入 Tally Pro 兑换卡密（TALLY-PRO-...）", text: $redeemCodeInput, monospaced: true)
                                .onSubmit { redeemProCode() }
                            Button(isRedeemingCode ? "兑换中…" : "兑换 Pro") {
                                redeemProCode()
                            }
                            .buttonStyle(DingPinButtonStyle(.primary, size: .compact, palette: palette))
                            .disabled(isRedeemingCode || redeemCodeInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                            if appState.meetingTrialAvailable && !appState.hasMeetingCloudProAccess {
                                Button("7 天试用") {
                                    claimProTrial()
                                }
                                .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                                .disabled(isRedeemingCode)
                            }
                        }
                        if let fb = redeemFeedback {
                            HStack(spacing: 5) {
                                Circle().fill(fb.ok ? paper.stateOk : paper.stateCaution).frame(width: 6, height: 6)
                                Text(fb.message)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(fb.ok ? paper.stateOk : paper.stateCaution)
                            }
                        }
                    }
                    .padding(14)
                }
            }
            #endif

        }
    }

    private var advancedSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            settingsGroup(
                "开发者接入：本地 CLI、零端口 Stdio MCP 与 Hooks",
                subtitle: "让 Antigravity / Claude / Cursor 只读检索会议纪要与转写，零本地监听端口，写入统一走审阅提案。"
            ) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("零端口 Stdio MCP 配置")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(paper.ink)
                        Text(appState.resolvedCLIBinaryPath())
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(paper.tertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    Button(mcpCopiedFeedback ? "已复制 JSON" : "复制 MCP JSON") {
                        _ = appState.copyStdioMCPConfigJSON()
                        mcpCopiedFeedback = true
                        Task { @MainActor in
                            try? await Task.sleep(for: .seconds(2.2))
                            mcpCopiedFeedback = false
                        }
                    }
                    .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

                SettingsRowDivider(palette: palette)

                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("本地生命周期 Hooks（hooks.json）")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(paper.ink)
                        Text("支持 beforeListeningStarted / afterListeningStopped / afterSummaryReady")
                            .font(.system(size: 11))
                            .foregroundStyle(paper.secondary)
                    }
                    Spacer()
                    Button("在 Finder 中打开") {
                        appState.openHooksConfigInFinder()
                    }
                    .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }

        }
    }

    private var generalSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            settingsGroup("基础与外观") {
                SettingsIconRow(symbol: "power", title: "开机自启", palette: palette) {
                    Toggle("", isOn: Binding(
                        get: { appState.launchAtLogin },
                        set: { appState.setLaunchAtLogin($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(palette.homeSwitchAccent)
                }

                if appState.loginItemStatus == .requiresApproval {
                    SettingsRowDivider(palette: palette)
                    HStack(spacing: 8) {
                        Circle().fill(paper.stateCaution).frame(width: 6.5, height: 6.5)
                        Text("需要在「系统设置 → 登录项」中手动允许后生效")
                            .font(.system(size: 11))
                            .foregroundStyle(paper.secondary)
                        Spacer()
                        Button("打开登录项设置") {
                            appState.openLoginItemsSettings()
                        }
                        .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                }

                SettingsRowDivider(palette: palette)

                SettingsIconRow(symbol: "eye.slash", title: "防录屏隐身提词浮窗", subtitle: "开启后共享屏幕或录屏时自动隐藏实时解答浮窗。", palette: palette) {
                    Toggle("", isOn: Binding(
                        get: { appState.isStealthEnabled },
                        set: { appState.isStealthEnabled = $0 }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(palette.homeSwitchAccent)
                }

                SettingsRowDivider(palette: palette)

                SettingsIconRow(symbol: "circle.lefthalf.filled", title: "界面外观", palette: palette) {
                    Picker("", selection: Binding(
                        get: { appState.persisted.appearanceMode },
                        set: { appState.setAppearanceMode($0) }
                    )) {
                        ForEach(AppAppearanceMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .controlSize(.small)
                    .frame(width: 210)
                }

                SettingsRowDivider(palette: palette)

                SettingsIconRow(symbol: "globe", title: "界面语言", palette: palette) {
                    Picker("", selection: Binding(
                        get: { appState.persisted.appLanguage },
                        set: { appState.setAppLanguage($0) }
                    )) {
                        ForEach(AppLanguage.allCases) { lang in
                            Text(lang.displayName).tag(lang)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 170)
                }
            }

            let _ = permissionRefreshNonce
            settingsGroup("系统权限（仅音频与可选日历，零辅助功能权限）") {
                permissionRow("系统声音回采（录屏与系统录音）", granted: appState.permissionManager.hasScreenRecordingAccess()) {
                    _ = appState.permissionManager.requestScreenRecordingAccess()
                    permissionRefreshNonce &+= 1
                }
                SettingsRowDivider(palette: palette)
                permissionRow("麦克风（双轨分人）", granted: appState.permissionManager.hasMicrophoneAccess()) {
                    Task {
                        await appState.permissionManager.guideMicrophoneAccess()
                        permissionRefreshNonce &+= 1
                    }
                }
                SettingsRowDivider(palette: palette)
                permissionRow("Apple 语音识别（端侧转写）", granted: appState.permissionManager.hasSpeechRecognitionAccess()) {
                    Task {
                        await appState.permissionManager.guideSpeechAccess()
                        permissionRefreshNonce &+= 1
                    }
                }
                SettingsRowDivider(palette: palette)
                permissionRow("Apple 本地日历（可选日程一键开听）", granted: appState.permissionManager.hasCalendarAccess()) {
                    Task {
                        if appState.permissionManager.isCalendarDenied() {
                            appState.permissionManager.openCalendarPreferences()
                            return
                        }
                        if await appState.permissionManager.requestCalendarAccess() {
                            appState.persisted.calendarSyncEnabled = true
                            appState.refreshCalendarConfig()
                            appState.schedulePersist()
                        }
                    }
                }
                SettingsRowDivider(palette: palette)
                HStack {
                    Text(L10n.tr("audio.restartHint", default: "Reopen the app if macOS requests it."))
                        .font(.system(size: 11))
                        .foregroundStyle(paper.secondary)
                    Spacer()
                    Button("打开权限引导") {
                        appState.openPermissionGuide()
                    }
                    .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
    }

    private func permissionRow(_ title: String, granted: Bool, action: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Circle()
                .fill(granted ? paper.stateOk : paper.stateCaution)
                .frame(width: 7, height: 7)
            Text(title)
                .font(.system(size: 13))
                .foregroundStyle(paper.ink)
            Spacer()
            if granted {
                Text("已授权")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(paper.stateOk)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(paper.stateOk.opacity(0.14), in: Capsule())
            } else {
                Button("前往授权", action: action)
                    .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func addDictionaryTerms() {
        let seps = CharacterSet(charactersIn: ",，、;\n")
        let additions = newDictionaryTermInput
            .components(separatedBy: seps)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        newDictionaryTermInput = ""
        guard !additions.isEmpty else { return }
        for item in additions where !appState.persisted.listenConfig.customDictionaryTerms.contains(item) {
            appState.persisted.listenConfig.customDictionaryTerms.append(item)
        }
        appState.schedulePersist()
    }

    #if TALLY_OFFICIAL
    private func redeemProCode() {
        let code = redeemCodeInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty, !isRedeemingCode else { return }
        isRedeemingCode = true
        redeemFeedback = nil
        Task { @MainActor in
            do {
                let res = try await appState.cloudAccount.redeemCode(code)
                redeemCodeInput = ""
                await appState.refreshManagedCatalog()
                redeemFeedback = (true, res.rewardLabel)
            } catch {
                redeemFeedback = (false, error.localizedDescription)
            }
            isRedeemingCode = false
        }
    }

    private func claimProTrial() {
        guard !isRedeemingCode else { return }
        isRedeemingCode = true
        redeemFeedback = nil
        Task { @MainActor in
            await appState.refreshManagedCatalog(claimTrial: true)
            let ok = appState.hasMeetingCloudProAccess
            redeemFeedback = (ok, ok ? "Meeting Pro 试用已激活" : "未能确认会议试用，请刷新后重试")
            isRedeemingCode = false
        }
    }
    #endif

    @ViewBuilder
    private var cloudSTTSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            flightTextField(
                "STT Base URL（留空复用 AI 模型接口）",
                text: Binding(
                    get: { appState.persisted.listenConfig.sttBaseURL },
                    set: { appState.persisted.listenConfig.sttBaseURL = $0; appState.scheduleQuickPersist() }
                ),
                monospaced: true
            )

            flightTextField(
                "模型（如 FunAudioLLM/SenseVoiceSmall / whisper-1）",
                text: Binding(
                    get: { appState.persisted.listenConfig.sttModel },
                    set: { appState.persisted.listenConfig.sttModel = $0; appState.scheduleQuickPersist() }
                ),
                monospaced: true
            )

            RevealableAPIKeyField(
                placeholder: "语音专用 API Key（留空复用当前 AI Key）",
                text: Binding(
                    get: { appState.persisted.listenConfig.sttAPIKey },
                    set: { appState.persisted.listenConfig.sttAPIKey = $0.trimmingCharacters(in: .whitespacesAndNewlines); appState.scheduleQuickPersist() }
                ),
                palette: palette,
                onCommit: { appState.persistNow() }
            )
        }
    }

    @ViewBuilder
    private var localONNXSection: some View {
        let manager = appState.localONNXManager
        let selectedID = appState.persisted.listenConfig.localONNXModelId
        let mirrorPrefix = appState.persisted.listenConfig.localONNXDownloadMirror
        let localeID = appState.persisted.listenConfig.speechLocaleIdentifier
        let primaryIDs: Set<String> = ["sensevoice-small-int8", "sensevoice-small-fp32", "qwen3-asr-0.6b-int8"]
        let primaryPresets = LocalONNXModelCatalog.presets.filter { preset in
            let assessment = preset.qualityAssessment(forLocale: localeID)
            return assessment.isRecommendedForLocale || primaryIDs.contains(preset.id) || selectedID == preset.id || manager.installedModelIDs.contains(preset.id)
        }
        let primarySet = Set(primaryPresets.map(\.id))
        let secondaryPresets = LocalONNXModelCatalog.presets.filter { !primarySet.contains($0.id) }

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle()
                    .fill(manager.isRuntimeInstalled ? paper.stateOk : paper.tertiary)
                    .frame(width: 7, height: 7)
                Text(manager.isRuntimeInstalled ? "sherpa-onnx \(LocalONNXModelCatalog.runtimeVersion) 就绪" : "运行时未安装（首次下载模型时自动安装）")
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(paper.ink)
                Spacer()
                if manager.installedModelIDs.contains(selectedID) && manager.isRuntimeInstalled {
                    Button(manager.isTesting ? "自检中…" : "测试模型") {
                        onnxTestResult = nil
                        Task { @MainActor in
                            onnxTestResult = await manager.testModel(id: selectedID, localeIdentifier: localeID)
                        }
                    }
                    .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                    .disabled(manager.isTesting || manager.isBusy)
                }
                Button("打开目录") { manager.revealStorageInFinder() }
                    .buttonStyle(DingPinButtonStyle(.subtle, size: .compact, palette: palette))
            }

            if manager.isBusy {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(manager.activeStageTitle ?? "正在处理本地模型…")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(paper.ink)
                        Spacer()
                        Button("取消") { manager.cancelActiveDownload() }
                            .buttonStyle(DingPinButtonStyle(.subtle, size: .compact, palette: palette))
                    }
                    ProgressView(value: manager.downloadProgress)
                        .progressViewStyle(.linear)
                        .tint(paper.meetingAccent)
                }
            }

            if let res = onnxTestResult {
                HStack(spacing: 6) {
                    Circle().fill(res.ok ? paper.stateOk : paper.stateCaution).frame(width: 6, height: 6)
                    Text(res.message)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(res.ok ? paper.stateOk : paper.stateCaution)
                }
            }

            ForEach(primaryPresets) { preset in
                onnxRow(preset: preset, manager: manager, selectedID: selectedID, mirrorPrefix: mirrorPrefix)
            }

            if !secondaryPresets.isEmpty {
                DisclosureGroup(isExpanded: $showMoreONNXModels) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(secondaryPresets) { preset in
                            onnxRow(preset: preset, manager: manager, selectedID: selectedID, mirrorPrefix: mirrorPrefix)
                        }
                    }
                    .padding(.top, 4)
                } label: {
                    Text("展开更多离线语音模型（\(secondaryPresets.count)）")
                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(paper.secondary)
                }
            }

            DisclosureGroup(isExpanded: $showONNXMirrorInput) {
                flightTextField(
                    "可选下载镜像前缀（留空直连 GitHub Releases）",
                    text: Binding(
                        get: { appState.persisted.listenConfig.localONNXDownloadMirror },
                        set: { appState.persisted.listenConfig.localONNXDownloadMirror = $0; appState.scheduleQuickPersist() }
                    ),
                    monospaced: true
                )
                .padding(.top, 6)
            } label: {
                Text("下载镜像加速（国内网络可选）")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(paper.secondary)
            }
        }
    }

    private func onnxRow(preset: LocalONNXModelPreset, manager: LocalONNXModelManager, selectedID: String, mirrorPrefix: String) -> some View {
        let isInstalled = manager.installedModelIDs.contains(preset.id)
        let isReady = isInstalled && manager.isRuntimeInstalled
        let isSelected = selectedID == preset.id
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(preset.name)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(paper.ink)
                Text("\(preset.summary) · \(manager.modelDiskSizes[preset.id] ?? "\(preset.approxSizeMB) MB")")
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(paper.secondary)
            }
            Spacer()
            if isReady && isSelected {
                Text("使用中")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(paper.stateOk)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(paper.stateOk.opacity(0.14), in: Capsule())
            } else if isReady {
                Button("启用") {
                    appState.persisted.listenConfig.localONNXModelId = preset.id
                    appState.schedulePersist()
                }
                .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
            } else {
                Button(manager.isBusy && manager.activeModelDownloadID == preset.id ? "下载中" : "下载") {
                    manager.installAndActivate(modelID: preset.id, mirrorPrefix: mirrorPrefix) { activatedID in
                        appState.persisted.listenConfig.localONNXModelId = activatedID
                        appState.schedulePersist()
                    }
                }
                .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                .disabled(manager.isBusy)
            }
        }
        .padding(.vertical, 4)
    }
}
