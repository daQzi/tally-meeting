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
        .onChange(of: needsReadingWindow, initial: true) { _, expanded in
            appState.onExpandWorkspace?(expanded)
        }
        .onChange(of: appState.requiresLogin, initial: true) { _, requiresLogin in
            if requiresLogin { showCommandPalette = false }
            if !requiresLogin { appState.updater.checkIfDue() }
            appState.runStartupPermissionCheckIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if !appState.requiresLogin { appState.updater.checkIfDue() }
            appState.runStartupPermissionCheckIfNeeded()
        }
        #if TALLY_OFFICIAL
        .task(id: appState.managedAccountID) {
            appState.store.bind(appState.managedAccountID)
            await appState.refreshManagedCatalog()
        }
        #endif
        .sheet(isPresented: $appState.isShowingPermissionGuide, onDismiss: appState.finishPermissionGuide) {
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

    private var needsReadingWindow: Bool {
        if appState.requiresLogin { return true }
        switch appState.selectedMainSection {
        case .knowledgeAndHistory, .followUps, .insights: return true
        case .settings: return [.generalAndAccount, .aiModel, .voiceAndMeeting].contains(appState.selectedSettingsSection)
        default: return false
        }
    }

    private var currentTab: MeetingMainSection {
        switch appState.selectedMainSection {
        case .settings: return .settings
        case .meetingAndQA: return .meetingAndQA
        default: return .library
        }
    }

    private var unifiedFlightDeckShell: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Spacer().frame(width: 58)
                ViewThatFits(in: .horizontal) {
                    sectionPicker(compact: false).fixedSize()
                    sectionPicker(compact: true).fixedSize()
                }
                Spacer(minLength: 4)
                if currentTab == .library {
                    Button { showCommandPalette = true } label: { Image(systemName: "magnifyingglass") }
                        .buttonStyle(.plain).help(L10n.tr("insights.search", default: "Search"))
                }
                Button { appState.onMinimizeToCapsule?() } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "pip.enter")
                        Text(appState.isListenActive ? appState.activeElapsedClockText : L10n.tr("compact.float", default: "Float"))
                    }
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .padding(.horizontal, 9).frame(height: 24)
                    .background(palette.homeSurface, in: Capsule())
                    .overlay(Capsule().strokeBorder(palette.homeBorder, lineWidth: 0.6))
                }.buttonStyle(.plain).help(L10n.tr("compact.float", default: "Float"))
            }
            .padding(.horizontal, 12).frame(height: 40).background(palette.homeTopbar)
            Divider()
            if currentTab == .library && appState.selectedMainSection != .library {
                Button { appState.selectedMainSection = .library } label: {
                    Label(MeetingMainSection.library.title, systemImage: "chevron.left")
                }.buttonStyle(.plain).frame(maxWidth: .infinity, alignment: .leading).padding(10)
            }
            detailContent.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func sectionPicker(compact: Bool) -> some View {
        HStack(spacing: 2) {
            ForEach([MeetingMainSection.meetingAndQA, .library, .settings]) { section in
                let active = currentTab == section
                Button {
                    if section == .settings { appState.selectedSettingsSection = .root }
                    appState.selectedMainSection = section
                } label: {
                    HStack(spacing: 4) {
                        if compact { Image(systemName: section.symbol) }
                        else { Text(section.title).font(.system(size: 12, weight: active ? .semibold : .medium)) }
                        if (section == .meetingAndQA && appState.isListenActive) || (section == .settings && appState.updater.hasUpdate) {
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
        case .library:
            MeetingAndQAHomeView(appState: appState, palette: palette, library: true)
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
