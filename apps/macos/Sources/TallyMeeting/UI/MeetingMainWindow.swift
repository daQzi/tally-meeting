import AppKit
import SwiftUI
import TallyMeetingCore
import TallySharedCore
import TallySharedUI

struct MeetingMainRootView: View {
    @Bindable var appState: MeetingAppState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var sectionIndicator
    @State private var showCommandPalette: Bool = false
    #if TALLY_OFFICIAL
    @State private var managedPromptOwner: String?
    #endif

    private var effectiveIsDark: Bool {
        ThemeManager.shared.effectiveIsDark(systemScheme: colorScheme)
    }

    private var palette: PrismPalette {
        ThemeManager.shared.resolvedPalette(for: colorScheme)
    }

    private var paper: BrushedReelTokens.Palette {
        effectiveIsDark ? BrushedReelTokens.dark : BrushedReelTokens.light
    }

    var body: some View {
        let _ = appState.persisted.appearanceMode
        let _ = appState.languageRevision

        Group {
            #if TALLY_OFFICIAL
            if appState.requiresLogin {
                CloudLoginGateView(
                    cloud: appState.cloudAccount,
                    palette: palette,
                    productName: MeetingEdition.appName,
                    productSubtitle: "与 Tally Remote 共用同一账号 · 本地与自带 API Key 免费",
                    productEyebrow: "MEETING & LIVE QA",
                    heroStyle: .meetingWaveform,
                    features: [
                        CloudLoginFeatureItem(
                            title: "1. 双轨会议总结",
                            subtitle: "同时捕获系统声音与麦克风，支持 Apple 原生、本机离线 ONNX 与云端 Whisper，结束自动生成纪要与待办。"
                        ),
                        CloudLoginFeatureItem(
                            title: "2. 隐身实时解答与知识库",
                            subtitle: "关键场合边听边出答复，支持防录屏隐身提词浮窗与本地简历 / 文档全文检索。"
                        )
                    ],
                    footnote: "会议功能不占用远控主机名额"
                )
            } else {
                unifiedFlightDeckShell
            }
            #else
            unifiedFlightDeckShell
            #endif
        }
        .background(palette.homeBackground)
        .foregroundStyle(palette.homeInk)
        .preferredColorScheme(ThemeManager.shared.preferredSwiftUIColorScheme)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: appState.requiresLogin, initial: true) { _, requiresLogin in
            if requiresLogin { showCommandPalette = false }
            appState.runStartupPermissionCheckIfNeeded()
        }
        #if TALLY_OFFICIAL
        .task(id: appState.managedAccountID) {
            appState.store.bind(appState.managedAccountID)
            managedPromptOwner = nil
            await appState.refreshManagedCatalog()
            guard !Task.isCancelled, let id = appState.managedAccountID,
                  appState.persisted.managedConsent[id] == nil,
                  appState.canUseManagedAI,
                  appState.canUseManagedSTT else { return }
            managedPromptOwner = id
        }
        .alert(L10n.tr("managed.title", default: "Managed AI and transcription"), isPresented: Binding(
            get: { managedPromptOwner != nil && !appState.isShowingPermissionGuide },
            set: { if !$0 { managedPromptOwner = nil } }
        ), presenting: managedPromptOwner) { owner in
            Button(L10n.tr("managed.enable", default: "Enable both")) {
                if owner == appState.managedAccountID { appState.setManagedConsent(.init(ai: true, stt: true)) }
            }
            Button(L10n.tr("managed.later", default: "Not now"), role: .cancel) {
                if owner == appState.managedAccountID { appState.setManagedConsent(.init()) }
            }
        } message: { _ in
            Text(L10n.tr("managed.notice", default: "Text, screenshots and audio go to Tally Cloud and providers and consume credits."))
        }
        #endif
        .sheet(isPresented: $appState.isShowingPermissionGuide) {
            MeetingPermissionGuideSheet(appState: appState, palette: palette)
        }
        .disabled(showCommandPalette)
        .accessibilityHidden(showCommandPalette)
        .overlay {
            ZStack {
                if showCommandPalette && !appState.requiresLogin {
                    CommandPaletteOverlay(appState: appState, paper: paper, isPresented: $showCommandPalette)
                        .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: showCommandPalette)
        }
        .background {
            // 隐藏快捷键触发器：⌘K 打开全局命令与会议快搜
            Button("") {
                showCommandPalette.toggle()
            }
            .keyboardShortcut("k", modifiers: [.command])
            .disabled(appState.requiresLogin)
            .accessibilityHidden(true)
            .opacity(0)
            .allowsHitTesting(false)
        }
    }

    // MARK: - Unified 40pt Tally Instrument Top Navigation Shell (matching Tally Remote)

    private var unifiedFlightDeckShell: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    // Traffic-light safe inset on left
                    Spacer().frame(width: 68)

                    HStack(spacing: 7) {
                        TallyLogo()
                            .frame(width: 18, height: 18)
                        Text(MeetingEdition.appName)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(palette.homeInk)
                    }
                }
                Spacer(minLength: 4)
                ViewThatFits(in: .horizontal) {
                    sectionPicker(compact: false).fixedSize()
                    sectionPicker(compact: true).fixedSize()
                }
                Spacer(minLength: 4)
                HStack(spacing: 8) {

                    // Active recording status pill (click to open/expand HUD)
                    if appState.isListenActive {
                        Button {
                            appState.openActiveListenDrawer()
                        } label: {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(appState.isLiveQAActive ? paper.meetingAccent : paper.stateAlert)
                                    .overlay(Circle().strokeBorder(.white, lineWidth: 1))
                                    .frame(width: 6.5, height: 6.5)
                                Text(appState.activeModeLabel)
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text(appState.activeElapsedClockText)
                                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 9)
                            .frame(height: 24)
                            .background(paper.stageBg, in: Capsule())
                            .overlay(Capsule().strokeBorder(paper.stageHairline, lineWidth: 0.6))
                        }
                        .buttonStyle(.plain)
                        .help("点击展开实时会议与提词浮窗")
                    }

                    // Quick ⌘K Search Pill
                    Button {
                        showCommandPalette = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 10, weight: .semibold))
                            Text("⌘K")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        }
                        .foregroundStyle(palette.homeMuted)
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .background(palette.homeSurface, in: Capsule())
                        .overlay(Capsule().strokeBorder(palette.homeBorder, lineWidth: 0.6))
                    }
                    .buttonStyle(.plain)
                    .help("快速搜索历史会议与执行命令（⌘K）")

                    // Stealth toggle pill (mirrors Tally Remote's header Capsule toggle)
                    Button {
                        appState.isStealthEnabled.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(appState.isStealthEnabled ? paper.meetingAccent : paper.tertiary.opacity(0.55))
                                .frame(width: 5.5, height: 5.5)
                            Text(appState.isStealthEnabled
                                ? L10n.tr("nav.stealth_on", default: "隐身开")
                                : L10n.tr("nav.stealth_off", default: "隐身关"))
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(appState.isStealthEnabled ? palette.homeInk : palette.homeMuted)
                        }
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .background(palette.homeSurface, in: Capsule())
                        .overlay(Capsule().strokeBorder(palette.homeBorder, lineWidth: 0.6))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(appState.isStealthEnabled ? .isSelected : [])
                    .help(appState.isStealthEnabled ? "共享屏幕或录屏时自动隐藏浮窗（点击关闭）" : "当前允许录屏捕获浮窗（点击开启共享隐身）")
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 40)
            .background(palette.homeTopbar)

            Rectangle().fill(palette.homeBorder).frame(height: 0.5)

            detailContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func sectionPicker(compact: Bool) -> some View {
        HStack(spacing: 2) {
            ForEach(MeetingMainSection.allCases) { section in
                let active = appState.selectedMainSection == section
                Button {
                    appState.selectedMainSection = section
                } label: {
                    HStack(spacing: 4) {
                        if compact { Image(systemName: section.symbol) }
                        else { Text(section.title).font(.system(size: 12, weight: active ? .semibold : .medium)) }
                        if section == .meetingAndQA && appState.isListenActive {
                            Circle()
                                .fill(appState.isLiveQAActive ? paper.meetingAccent : paper.stateAlert)
                                .frame(width: 5.5, height: 5.5)
                        }
                    }
                    .foregroundStyle(active ? palette.homeInk : palette.homeMuted)
                    .padding(.horizontal, 12)
                    .frame(height: 26)
                    .background {
                        if active {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(palette.homeSurface)
                                .overlay {
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .strokeBorder(palette.homeBorder, lineWidth: 0.6)
                                }
                                .matchedGeometryEffect(id: compact, in: sectionIndicator)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(section.title)
                .accessibilityLabel(section.title)
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: appState.selectedMainSection)
        .padding(2)
        .background(palette.recessedBackground, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    @ViewBuilder
    private var detailContent: some View {
        switch appState.selectedMainSection {
        case .meetingAndQA:
            MeetingAndQAHomeView(appState: appState, palette: palette)
        case .knowledgeAndHistory:
            MeetingKnowledgeHubView(appState: appState, palette: palette)
        case .insights:
            if let coordinator = appState.resolveListenHubCoordinator() {
                MeetingInsightsView(appState: appState, coordinator: coordinator, palette: palette, paper: paper)
            }
        case .followUps:
            if let coordinator = appState.resolveListenHubCoordinator() {
                ScrollView {
                    FollowUpBoard(coordinator: coordinator, session: nil, paper: paper) {
                        appState.requestedHubSection = .pastMeetings
                        appState.selectedMainSection = .knowledgeAndHistory
                    }
                    .padding(22)
                }
                .background(paper.plateTop)
            }
        case .settings:
            MeetingSettingsView(appState: appState, palette: palette)
        }
    }
}
