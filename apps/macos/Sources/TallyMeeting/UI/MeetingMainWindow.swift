import AppKit
import SwiftUI
import TallyMeetingCore
import TallySharedCore
import TallySharedUI

struct MeetingMainRootView: View {
    @Bindable var appState: MeetingAppState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
                workspace
            }
            #else
            workspace
            #endif
        }
        .background(palette.homeBackground)
        .foregroundStyle(palette.homeInk)
        .preferredColorScheme(ThemeManager.shared.preferredSwiftUIColorScheme)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
        .disabled(showCommandPalette || appState.showUpdatePrompt)
        .accessibilityHidden(showCommandPalette || appState.showUpdatePrompt)
        .overlay {
            ZStack {
                if appState.showUpdatePrompt {
                    Color.black.opacity(0.32).ignoresSafeArea()
                    MeetingUpdateView(appState: appState, palette: palette, dialog: true)
                        .frame(maxWidth: 460).padding(24)
                } else if showCommandPalette && !appState.requiresLogin {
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

    private var workspace: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Text(appState.selectedMainSection == .settings
                         ? appState.selectedSettingsSection.title : appState.selectedMainSection.title)
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(paper.ink)
                    Spacer()
                    Button { showCommandPalette = true } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "magnifyingglass")
                            Text(L10n.tr("insights.search", default: "Search"))
                            Text("⌘ K").font(.caption).foregroundStyle(paper.secondary)
                        }
                    }
                    .help(L10n.tr("palette.search", default: "Search meetings, notes and commands"))
                    Button { appState.onMinimizeToCapsule?() } label: {
                        HStack(spacing: 7) {
                            Image(systemName: "pip.enter")
                            if appState.isListenActive {
                                Circle().fill(paper.stateAlert).frame(width: 7, height: 7)
                                Text(appState.activeElapsedClockText).monospacedDigit()
                            } else {
                                Text(L10n.tr("compact.float", default: "Float"))
                            }
                        }
                    }
                    .help(L10n.tr("compact.float", default: "Float"))
                }
                .buttonStyle(MeetingButtonStyle())
                .padding(.horizontal, 28).padding(.top, 34).padding(.bottom, 21)
                detailContent.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(paper.plateTop)
        }
        .ignoresSafeArea(.container, edges: .top)
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "waveform")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(BrushedReelTokens.dark.meetingAccent)
                    .frame(width: 34, height: 34)
                    .background(paper.stageBg, in: RoundedRectangle(cornerRadius: 10))
                Text(MeetingEdition.appName).font(.system(size: 16, weight: .bold))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 22).padding(.top, 34).padding(.bottom, 21)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach([MeetingMainSection.meetingAndQA, .knowledgeAndHistory, .followUps, .insights]) { page in
                        navigationRow(page.title, page.symbol, active: page == appState.selectedMainSection,
                                      dot: page == .meetingAndQA && appState.isListenActive) {
                            appState.selectedMainSection = page
                        }
                    }
                    Divider().padding(.horizontal, 10).padding(.vertical, 13)
                    Text(MeetingMainSection.settings.title)
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(paper.secondary)
                        .padding(.leading, 14).padding(.bottom, 6)
                    settingsRow(.voiceAndMeeting)
                    settingsRow(.aiModel)
                    #if TALLY_OFFICIAL
                    settingsRow(.generalAndAccount)
                    #endif
                    settingsRow(.reminders)
                    settingsRow(.general)
                    settingsRow(.advanced)
                }
                .padding(.horizontal, 13)
            }
            Divider().padding(.horizontal, 22).padding(.bottom, 10)
            settingsRow(.updates).padding(.horizontal, 13).padding(.bottom, 14)
        }
        .frame(width: 218)
        .background(paper.surface)
    }

    private func settingsRow(_ page: MeetingSettingsSection) -> some View {
        navigationRow(page.title, page.symbol,
                      active: appState.selectedMainSection == .settings && appState.selectedSettingsSection == page,
                      dot: page == .updates && appState.updater.hasUpdate,
                      version: page == .updates && !MeetingUpdater.version.isEmpty ? MeetingUpdater.versionLabel : nil) {
            appState.selectedSettingsSection = page
            appState.selectedMainSection = .settings
        }
    }

    private func navigationRow(_ title: String, _ icon: String, active: Bool, dot: Bool = false,
                               version: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 11) {
                Image(systemName: icon).font(.system(size: 15, weight: .medium)).frame(width: 20)
                Text(title).font(.system(size: 14, weight: active ? .semibold : .medium))
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if dot { Circle().fill(paper.stateAlert).frame(width: 7, height: 7) }
                if let version { Text(version).font(.caption).foregroundStyle(paper.secondary).fixedSize() }
            }
            .foregroundStyle(active ? paper.meetingAccent : paper.ink)
            .padding(.horizontal, 13).padding(.vertical, 7).frame(minHeight: 41)
            .background(active ? paper.meetingAccentSoft : .clear, in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(MeetingButtonStyle(kind: .row))
        .accessibilityAddTraits(active ? .isSelected : [])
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
                    .padding(.horizontal, 28).padding(.bottom, 24)
                }
                .background(paper.plateTop)
            }
        case .settings:
            MeetingSettingsView(appState: appState, palette: palette)
        }
    }
}
