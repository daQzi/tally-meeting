import AppKit
import SwiftUI
import TallyMeetingCore
import TallySharedCore
import TallySharedUI

struct MeetingMainRootView: View {
    @Bindable var appState: MeetingAppState
    @Environment(\.colorScheme) private var colorScheme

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
            if appState.cloudAccount.requiresLoginGate {
                MeetingFlightDeckLoginGateView(
                    cloud: appState.cloudAccount,
                    palette: palette
                )
            } else {
                unifiedFlightDeckShell
            }
        }
        .background(palette.homeBackground)
        .foregroundStyle(palette.homeInk)
        .preferredColorScheme(ThemeManager.shared.preferredSwiftUIColorScheme)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            appState.runStartupPermissionCheckIfNeeded()
        }
        .onChange(of: appState.cloudAccount.requiresLoginGate) { _, requiresLogin in
            if !requiresLogin {
                appState.runStartupPermissionCheckIfNeeded()
            }
        }
        .sheet(isPresented: $appState.isShowingPermissionGuide) {
            MeetingPermissionGuideSheet(appState: appState, palette: palette)
        }
    }

    // MARK: - Unified 40pt Flight Deck Top Navigation Shell (matching Tally Agent)

    private var unifiedFlightDeckShell: some View {
        VStack(spacing: 0) {
            ZStack {
                HStack(spacing: 8) {
                    // Traffic-light safe inset on left
                    Spacer().frame(width: 68)

                    HStack(spacing: 7) {
                        TallyLogo()
                            .frame(width: 18, height: 18)
                        Text("Tally Meeting")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(palette.homeInk)
                    }

                    Spacer(minLength: 8)

                    // Active recording status pill (click to open/expand HUD)
                    if appState.isListenActive {
                        Button {
                            appState.openActiveListenDrawer()
                        } label: {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(appState.isLiveQAActive ? paper.stateOk : paper.stateAlert)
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

                    // Stealth toggle pill (mirrors Tally Agent's header Capsule toggle)
                    Button {
                        appState.isStealthEnabled.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(appState.isStealthEnabled ? paper.stateOk : paper.tertiary.opacity(0.55))
                                .frame(width: 5.5, height: 5.5)
                            Text(appState.isStealthEnabled ? "隐身开" : "隐身关")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(appState.isStealthEnabled ? palette.homeInk : palette.homeMuted)
                        }
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .background(palette.homeSurface, in: Capsule())
                        .overlay(Capsule().strokeBorder(palette.homeBorder, lineWidth: 0.6))
                    }
                    .buttonStyle(.plain)
                    .help(appState.isStealthEnabled ? "共享屏幕或录屏时自动隐藏浮窗（点击关闭）" : "当前允许录屏捕获浮窗（点击开启共享隐身）")
                }

                // Centered 3-tab recessed segmented switcher (identical rhythm to Tally Agent)
                HStack(spacing: 2) {
                    ForEach(MeetingMainSection.allCases) { section in
                        let active = appState.selectedMainSection == section
                        Button {
                            appState.selectedMainSection = section
                        } label: {
                            HStack(spacing: 4) {
                                Text(section.title)
                                    .font(.system(size: 12, weight: active ? .semibold : .medium))
                                if section == .meetingAndQA && appState.isListenActive {
                                    Circle()
                                        .fill(appState.isLiveQAActive ? paper.stateOk : paper.stateAlert)
                                        .frame(width: 5.5, height: 5.5)
                                }
                            }
                            .foregroundStyle(active ? palette.homeInk : palette.homeMuted)
                            .padding(.horizontal, 12)
                            .frame(height: 26)
                            .background(
                                active ? palette.homeSurface : Color.clear,
                                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                            )
                            .overlay {
                                if active {
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .strokeBorder(palette.homeBorder, lineWidth: 0.6)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(palette.recessedBackground, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
            .padding(.horizontal, 14)
            .frame(height: 40)
            .background(palette.homeTopbar)

            Rectangle().fill(palette.homeBorder).frame(height: 0.5)

            detailContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var detailContent: some View {
        switch appState.selectedMainSection {
        case .meetingAndQA:
            MeetingAndQAHomeView(appState: appState, palette: palette)
        case .knowledgeAndHistory:
            MeetingKnowledgeHubView(appState: appState, palette: palette)
        case .settings:
            MeetingSettingsView(appState: appState, palette: palette)
        }
    }
}

// MARK: - Flight Deck Native Login Gate (Dedicated to Tally Meeting, 100% Free)

struct MeetingFlightDeckLoginGateView: View {
    @Bindable var cloud: CloudAccountManager
    let palette: PrismPalette

    private enum AuthMode: String, CaseIterable, Identifiable {
        case login = "登录账号"
        case register = "注册新账号"
        var id: String { rawValue }
    }

    @Environment(\.colorScheme) private var colorScheme
    @State private var authMode: AuthMode = .login
    @State private var username: String = ""
    @State private var password: String = ""
    @State private var confirmPassword: String = ""
    @State private var showPassword: Bool = false

    private var paper: BrushedReelTokens.Palette {
        ThemeManager.shared.effectiveIsDark(systemScheme: colorScheme)
            ? BrushedReelTokens.dark
            : BrushedReelTokens.light
    }

    private var stageGradient: LinearGradient {
        LinearGradient(
            stops: [
                .init(color: paper.stageShadow, location: 0.0),
                .init(color: paper.stageBg, location: 0.55),
                .init(color: paper.stageBg, location: 1.0)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    private let features: [CloudLoginFeatureItem] = [
        CloudLoginFeatureItem(
            title: "1. 双轨会议总结",
            subtitle: "同时捕获系统声音与麦克风，支持 Apple 原生、本机离线 ONNX 与云端 Whisper，结束自动生成纪要与待办。"
        ),
        CloudLoginFeatureItem(
            title: "2. 隐身实时解答与知识库",
            subtitle: "关键场合边听边出答复，支持防录屏隐身提词浮窗与本地简历 / 文档全文检索。"
        )
    ]

    var body: some View {
        VStack(spacing: 0) {
            // Flight Deck dark cockpit top strip (aligned with Tally Agent CloudLoginGateView)
            HStack(spacing: 10) {
                Spacer().frame(width: 58)
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(paper.stagePanel)
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(paper.stageHairline, lineWidth: 0.6)
                        )
                        .frame(width: 24, height: 24)
                    TallyLogo().frame(width: 15, height: 15)
                }
                Text("TALLY CLOUD")
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(Color(red: 0.71, green: 0.71, blue: 0.76))
                Spacer()
                HStack(spacing: 5) {
                    Circle()
                        .fill(paper.stateOk)
                        .overlay(Circle().strokeBorder(.white, lineWidth: 1.2))
                        .frame(width: 7, height: 7)
                    Text("FREE · Online")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 3)
                .background(paper.stagePanel, in: Capsule())
                .overlay(Capsule().strokeBorder(paper.stageHairline, lineWidth: 0.5))
            }
            .padding(.horizontal, 20)
            .frame(height: 46)
            .background(paper.stageBg)
            .overlay(alignment: .bottom) {
                Rectangle().fill(paper.stageHairline).frame(height: 0.5)
            }

            HStack(alignment: .center, spacing: 28) {
                VStack(alignment: .leading, spacing: 14) {
                    cockpitBanner

                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(features.enumerated()), id: \.element.id) { idx, item in
                            if idx > 0 {
                                Rectangle().fill(paper.engraveDark).frame(height: 0.5).padding(.horizontal, 14)
                            }
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.title)
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(paper.ink)
                                Text(item.subtitle)
                                    .font(.system(size: 12))
                                    .foregroundStyle(paper.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(14)
                        }
                    }
                    .background(paper.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(paper.engraveDark, lineWidth: 0.6)
                    )

                    Text("与 Tally Agent 共用同一个 Tally Cloud 账号登录；Tally Meeting 当前全功能免费开放，且不占用远程电脑绑定配额。")
                        .font(.system(size: 11))
                        .foregroundStyle(paper.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: 400, alignment: .leading)

                authCard
            }
            .padding(28)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(paper.plateTop)
        }
    }

    private var cockpitBanner: some View {
        ZStack(alignment: .bottomTrailing) {
            // Flight Deck dual-track hairline acoustic instrument
            Canvas { ctx, size in
                let midY = size.height * 0.54
                let startX = size.width * 0.52
                let endX = size.width - 18
                var axis = Path()
                axis.move(to: CGPoint(x: startX, y: midY))
                axis.addLine(to: CGPoint(x: endX, y: midY))
                ctx.stroke(axis, with: .color(paper.stageHairline.opacity(0.9)), lineWidth: 0.6)

                let heights: [CGFloat] = [8, 16, 28, 18, 36, 22, 12, 30, 42, 24, 14, 26, 16, 10]
                let step = (endX - startX) / CGFloat(max(1, heights.count))
                for (idx, h) in heights.enumerated() {
                    let x = startX + CGFloat(idx) * step + step * 0.45
                    let rect = CGRect(x: x - 1.5, y: midY - h / 2, width: 3, height: h)
                    let isPeak = idx == 4 || idx == 8
                    ctx.fill(
                        Path(roundedRect: rect, cornerRadius: 1.5),
                        with: .color(isPeak ? paper.selectedViolet : Color.white.opacity(0.28 + Double(idx % 3) * 0.14))
                    )
                }

                let liveDot = CGRect(x: startX + step * 8.45 - 4.5, y: midY - 26, width: 9, height: 9)
                ctx.fill(Path(ellipseIn: liveDot), with: .color(paper.stateOk))
                ctx.stroke(Path(ellipseIn: liveDot), with: .color(.white), lineWidth: 1.3)
            }
            .allowsHitTesting(false)

            VStack(alignment: .leading, spacing: 6) {
                Text("MEETING & LIVE QA")
                    .font(.system(size: 10, weight: .medium))
                    .tracking(0.8)
                    .foregroundStyle(Color(red: 0.47, green: 0.46, blue: 0.54))
                Text("Tally Meeting")
                    .font(.system(size: 26, weight: .bold))
                    .tracking(-0.4)
                    .foregroundStyle(.white)
                Text("会议总结 · 隐身实时解答（全功能免费）")
                    .font(.system(size: 13))
                    .foregroundStyle(Color(red: 0.71, green: 0.71, blue: 0.76))
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
        }
        .frame(minHeight: 124)
        .background(stageGradient, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(paper.stageHairline, lineWidth: 0.6)
        )
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var authCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 3) {
                ForEach(AuthMode.allCases) { mode in
                    let selected = authMode == mode
                    Button {
                        authMode = mode
                        cloud.errorMessage = nil
                    } label: {
                        Text(mode.rawValue)
                            .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                            .foregroundStyle(selected ? paper.ink : paper.secondary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 30)
                            .background(selected ? paper.surface : Color.clear, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .background(paper.well, in: Capsule())

            VStack(alignment: .leading, spacing: 11) {
                flightField(label: "用户名", icon: "person") {
                    TextField("4-32 位字母 / 数字 / 下划线", text: $username)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13.5, weight: .medium))
                }

                flightField(label: "密码", icon: "lock") {
                    HStack(spacing: 6) {
                        Group {
                            if showPassword {
                                TextField("6-18 位字符", text: $password)
                            } else {
                                SecureField("6-18 位字符", text: $password)
                            }
                        }
                        .textFieldStyle(.plain)
                        .font(.system(size: 13.5, weight: .medium))
                        Button {
                            showPassword.toggle()
                        } label: {
                            Image(systemName: showPassword ? "eye.slash" : "eye")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(paper.secondary)
                        }
                        .buttonStyle(.plain)
                        .help(showPassword ? "隐藏密码" : "显示密码")
                    }
                }

                if authMode == .register {
                    flightField(label: "确认密码", icon: "lock") {
                        Group {
                            if showPassword {
                                TextField("再次输入密码", text: $confirmPassword)
                            } else {
                                SecureField("再次输入密码", text: $confirmPassword)
                            }
                        }
                        .textFieldStyle(.plain)
                        .font(.system(size: 13.5, weight: .medium))
                    }
                }

                if let err = cloud.errorMessage, !err.isEmpty {
                    HStack(spacing: 6) {
                        Circle().fill(paper.stateAlert).frame(width: 6, height: 6)
                        Text(err)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(paper.stateAlert)
                    }
                    .padding(9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(paper.stateAlert.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                } else if !cloud.statusMessage.isEmpty {
                    Text(cloud.statusMessage)
                        .font(.system(size: 11.5))
                        .foregroundStyle(paper.secondary)
                }

                Button {
                    submitAuth()
                } label: {
                    HStack(spacing: 6) {
                        if cloud.isBusy {
                            ProgressView().controlSize(.small)
                        }
                        Text(authMode == .login ? "登录并进入工作台" : "注册并登录")
                    }
                }
                .buttonStyle(DingPinButtonStyle(.primary, size: .regular, fullWidth: true, palette: palette))
                .disabled(!canSubmit || cloud.isBusy)
                .keyboardShortcut(.defaultAction)
                .padding(.top, 2)
            }
        }
        .padding(18)
        .frame(maxWidth: 360)
        .background(paper.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(paper.engraveDark, lineWidth: 0.75)
        )
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.25 : 0.06), radius: 16, y: 6)
    }

    private func flightField<Content: View>(
        label: String,
        icon: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(paper.secondary)
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(paper.secondary)
                content()
            }
            .padding(.horizontal, 11)
            .frame(height: 38)
            .background(
                colorScheme == .dark ? paper.stageBg : paper.plateTop,
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(paper.engraveDark, lineWidth: 0.75)
            )
        }
    }

    private var canSubmit: Bool {
        let trimmed = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 4 else { return false }
        if authMode == .register {
            return password.count >= 6 && password.count <= 18 && confirmPassword == password
        }
        return password.count >= 6
    }

    private func submitAuth() {
        Task {
            do {
                if authMode == .register {
                    try await cloud.registerWithPassword(username: username, password: password)
                } else {
                    try await cloud.loginWithPassword(identifier: username, password: password)
                }
            } catch {
                cloud.errorMessage = error.localizedDescription
            }
        }
    }
}
