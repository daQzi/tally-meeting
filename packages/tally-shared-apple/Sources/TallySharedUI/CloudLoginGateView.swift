import AppKit
import SwiftUI
import TallySharedCore

public struct CloudLoginFeatureItem: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String

    public init(title: String, subtitle: String) {
        self.id = title
        self.title = title
        self.subtitle = subtitle
    }
}

public enum CloudLoginHeroStyle: Sendable {
    case agentRadar
    case meetingWaveform
}

/// Redesigned Tally Instrument native login gate shared by `Tally Agent` (compact single-canvas)
/// and `Tally Meeting` (edge-to-edge 45/55 architectural split).
public struct CloudLoginGateView: View {
    @Bindable public var cloud: CloudAccountManager
    public let palette: PrismPalette
    public let productName: String
    public let productSubtitle: String
    public let productEyebrow: String
    public let heroStyle: CloudLoginHeroStyle
    public let features: [CloudLoginFeatureItem]
    public let footnote: String
    public let compactLayout: Bool

    public init(
        cloud: CloudAccountManager,
        palette: PrismPalette,
        productName: String = "Tally Agent",
        productSubtitle: String = "代码等你，手机接手。",
        productEyebrow: String = "CODING AGENT COMPANION",
        heroStyle: CloudLoginHeroStyle = .agentRadar,
        features: [CloudLoginFeatureItem] = [
            CloudLoginFeatureItem(
                title: "19+ Coding Agent 自动提醒",
                subtitle: "零配置接入 Claude Code、Codex、Antigravity、Cursor，待确认或完成时胶囊秒弹、一键跳回原窗口。"
            ),
            CloudLoginFeatureItem(
                title: "极速低延迟手机远控",
                subtitle: "局域网与 P2P 免费直连，离开工位随时手机接管审批、语音草稿直发与电脑端无缝衔接。"
            )
        ],
        footnote: String = "四端共享 Tally Cloud 账号 · 登录后自动同步绑定电脑与会员权益",
        compactLayout: Bool = false
    ) {
        self.cloud = cloud
        self.palette = palette
        self.productName = productName
        self.productSubtitle = productSubtitle
        self.productEyebrow = productEyebrow
        self.heroStyle = heroStyle
        self.features = features
        self.footnote = footnote
        self.compactLayout = compactLayout
    }

    private enum AuthMode {
        case login
        case register
    }

    private enum FocusField: Hashable {
        case username
        case password
        case confirm
        case code
    }

    @Environment(\.colorScheme) private var colorScheme
    @State private var authMode: AuthMode = .login
    @State private var username: String = ""
    @State private var password: String = ""
    @State private var confirmPassword: String = ""
    @State private var showPassword: Bool = false
    @State private var localError: String? = nil
    @State private var emailMode = false
    @State private var code = ""
    @State private var browserProvider: CloudBrowserProvider?
    @State private var loginTask: Task<Void, Never>?
    @FocusState private var focusedField: FocusField?

    private var isDarkEffective: Bool {
        ThemeManager.shared.effectiveIsDark(systemScheme: colorScheme)
    }

    private var paper: BrushedReelTokens.Palette {
        isDarkEffective ? BrushedReelTokens.dark : BrushedReelTokens.light
    }

    private var stageDark: BrushedReelTokens.Palette {
        BrushedReelTokens.dark
    }

    private var focusAccent: Color {
        heroStyle == .meetingWaveform ? paper.meetingAccent : paper.selectedViolet
    }

    private var stageAccent: Color {
        heroStyle == .meetingWaveform ? stageDark.meetingAccent : stageDark.selectedViolet
    }

    private var surfaceCanvas: Color {
        isDarkEffective ? paper.plateTop : paper.surface
    }

    public var body: some View {
        Group {
            if compactLayout {
                compactContent
            } else {
                wideSplitContent
            }
        }
        .task {
            do {
                try await cloud.loadLoginMethods()
                if !cloud.loginMethods.password { emailMode = cloud.loginMethods.email }
            } catch {
                if !Task.isCancelled { localError = L10n.tr("cloud.login.unavailable", default: "暂时无法获取登录方式。") }
            }
        }
        .onDisappear { if !cloud.isAuthenticated { cancelAuth() } }
    }

    // MARK: - 1. PC Compact Single Canvas (Tally Agent 420pt)

    private var compactContent: some View {
        ZStack {
            surfaceCanvas.ignoresSafeArea()
            RadialGradient(
                colors: [
                    focusAccent.opacity(isDarkEffective ? 0.14 : 0.10),
                    .clear
                ],
                center: UnitPoint(x: 0.5, y: -0.08),
                startRadius: 10,
                endRadius: 270
            )
            .ignoresSafeArea()
            .allowsHitTesting(false)

            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    // Centered hardware icon + title lockup
                    VStack(spacing: 0) {
                        TallyLogo()
                            .frame(width: 48, height: 48)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .shadow(color: .black.opacity(isDarkEffective ? 0.34 : 0.14), radius: 10, y: 4)

                        Text(authMode == .login ? "登录 \(productName)" : "创建 Tally 账号")
                            .font(.system(size: 21, weight: .semibold))
                            .tracking(-0.35)
                            .foregroundStyle(paper.ink)
                            .padding(.top, 14)

                        Text(authMode == .login ? productSubtitle : "四端共享账号，同步绑定主机与提醒")
                            .font(.system(size: 13))
                            .foregroundStyle(paper.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.top, 5)
                    }
                    .padding(.top, 34)
                    .padding(.bottom, 26)

                    authFormColumn(buttonLoginTitle: "登录并进入", buttonRegisterTitle: "注册并进入")
                        .frame(maxWidth: 320)

                    Spacer(minLength: 24)

                    Text(footnote)
                        .font(.system(size: 11.5))
                        .foregroundStyle(paper.secondary.opacity(0.75))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 18)
                        .padding(.bottom, 22)
                }
                .padding(.horizontal, 32)
                .frame(maxWidth: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 2. PC Wide Split (Tally Meeting / Wide Desktop 45% / 55%)

    private var wideSplitContent: some View {
        GeometryReader { geo in
            let leftWidth = min(max(geo.size.width * 0.44, 320), 430)
            HStack(spacing: 0) {
                // Left 45% matte studio panel
                ZStack {
                    LinearGradient(
                        stops: [
                            .init(color: Color(red: 0.086, green: 0.102, blue: 0.141), location: 0.0),
                            .init(color: stageDark.stageBg, location: 0.62),
                            .init(color: Color(red: 0.059, green: 0.067, blue: 0.082), location: 1.0)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    RadialGradient(
                        colors: [stageAccent.opacity(0.15), .clear],
                        center: UnitPoint(x: 0.86, y: 0.10),
                        startRadius: 12,
                        endRadius: 280
                    )
                    .allowsHitTesting(false)

                    VStack(alignment: .leading, spacing: 0) {
                        // Brand lockup
                        HStack(spacing: 11) {
                            TallyLogo()
                                .frame(width: 38, height: 38)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(productName)
                                    .font(.system(size: 15, weight: .semibold))
                                    .tracking(-0.2)
                                    .foregroundStyle(stageDark.readout)
                                Text(productSubtitle)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(stageDark.stageTertiary)
                                    .lineLimit(1)
                            }
                        }

                        Spacer(minLength: 20)

                        // One real crafted studio moment
                        studioMomentCard

                        Spacer(minLength: 20)

                        // Two quiet value bullets
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(Array(features.prefix(2))) { item in
                                HStack(alignment: .top, spacing: 8) {
                                    Circle()
                                        .fill(stageAccent)
                                        .frame(width: 5, height: 5)
                                        .padding(.top, 6)
                                    Text(item.title + " · " + item.subtitle)
                                        .font(.system(size: 12))
                                        .lineSpacing(2)
                                        .foregroundStyle(stageDark.stageSecondary)
                                        .lineLimit(2)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                    .padding(.top, 46)
                    .padding(.bottom, 28)
                    .padding(.horizontal, 28)
                }
                .frame(width: leftWidth)
                .frame(maxHeight: .infinity)
                .overlay(alignment: .trailing) {
                    Rectangle()
                        .fill(isDarkEffective ? Color.white.opacity(0.08) : Color.black.opacity(0.08))
                        .frame(width: 1)
                }

                // Right 55% calm focused auth surface
                ZStack {
                    surfaceCanvas.ignoresSafeArea()

                    ScrollView {
                        wideLoginForm
                    }
                    .defaultScrollAnchor(.center, for: .alignment)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var wideLoginForm: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(authMode == .login ? "登录账号" : "创建 Tally 账号")
                .font(.system(size: 22, weight: .semibold))
                .tracking(-0.4)
                .foregroundStyle(paper.ink)

            Text(
                authMode == .login
                    ? "使用 Tally 账号登录，与手机端及 Agent 保持同步"
                    : "注册后免费使用全部会议纪要与实时解答功能"
            )
            .font(.system(size: 13))
            .foregroundStyle(paper.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 5)
            .padding(.bottom, 24)

            authFormColumn(buttonLoginTitle: "登录并进入工作台", buttonRegisterTitle: "注册并进入工作台")

            Text(footnote)
                .font(.system(size: 11.5))
                .foregroundStyle(paper.secondary.opacity(0.75))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 22)
        }
        .frame(maxWidth: 316, alignment: .leading)
        .padding(.horizontal, 36)
        .padding(.vertical, 20)
    }

    private var studioMomentCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            if heroStyle == .meetingWaveform {
                HStack {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(stageDark.meetingAccent)
                            .frame(width: 6, height: 6)
                        Text("双轨实时转写 · 端侧离线")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.84))
                    }
                    Spacer()
                    Text("00:18:42")
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(stageDark.stageTertiary)
                }

                let heights: [CGFloat] = [10, 22, 16, 30, 18, 28, 34, 14, 24, 30, 16, 22, 28, 12, 18, 10]
                let accentIndices: Set<Int> = [3, 6, 9, 12]
                HStack(alignment: .center, spacing: 4) {
                    ForEach(Array(heights.enumerated()), id: \.offset) { idx, h in
                        Capsule()
                            .fill(accentIndices.contains(idx) ? stageDark.meetingAccent : Color.white.opacity(0.22))
                            .frame(maxWidth: .infinity)
                            .frame(height: h)
                    }
                }
                .frame(height: 36)

                Text("要点 · 本周发布 v0.2，确认端侧语音识别准确率与会后纪要模板。")
                    .font(.system(size: 12))
                    .lineSpacing(2)
                    .foregroundStyle(stageDark.stageSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                HStack {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(stageDark.stateOk)
                            .frame(width: 6, height: 6)
                        Text("Coding Agent 伴侣 · 实时守护")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.84))
                    }
                    Spacer()
                    Text("LAN · 1ms")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(stageDark.stageTertiary)
                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Circle().fill(stageDark.stateCaution).frame(width: 6, height: 6)
                        Text("Claude Code · 等待确认是否执行迁移")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(stageDark.readout)
                            .lineLimit(1)
                    }
                    HStack(spacing: 8) {
                        Circle().fill(stageDark.stateOk).frame(width: 6, height: 6)
                        Text("Codex · 单元测试 61/61 全部通过")
                            .font(.system(size: 12))
                            .foregroundStyle(stageDark.stageSecondary)
                            .lineLimit(1)
                    }
                }
            }
        }
        .padding(16)
        .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.09), lineWidth: 0.75)
        )
    }

    // MARK: - Shared Clean Auth Form

    private var passwordFields: some View {
        VStack(alignment: .leading, spacing: 14) {
            cleanField(label: identifierLabel, icon: cloud.loginMethods.emailPassword ? "envelope" : "person", isFocused: focusedField == .username) {
                TextField(cloud.loginMethods.emailPassword ? identifierLabel : "4–32 位字母、数字或下划线", text: $username)
                    .focused($focusedField, equals: .username)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5))
                    .foregroundStyle(paper.ink)
                    .onChange(of: username) { _, _ in localError = nil }
                    .onSubmit { focusedField = .password }
            }

            cleanField(label: "密码", icon: "lock", isFocused: focusedField == .password) {
                HStack(spacing: 6) {
                    Group {
                        if showPassword {
                            TextField(authMode == .register ? "6–18 位字符" : "输入密码", text: $password)
                        } else {
                            SecureField(authMode == .register ? "6–18 位字符" : "输入密码", text: $password)
                        }
                    }
                    .focused($focusedField, equals: .password)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5))
                    .foregroundStyle(paper.ink)
                    .onChange(of: password) { _, _ in localError = nil }
                    .onSubmit {
                        if authMode == .register {
                            focusedField = .confirm
                        } else if canSubmit && !cloud.isBusy {
                            submitAuth()
                        }
                    }

                    Button {
                        showPassword.toggle()
                    } label: {
                        Image(systemName: showPassword ? "eye.slash" : "eye")
                            .font(.system(size: 12.5, weight: .regular))
                            .foregroundStyle(paper.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(showPassword ? "隐藏密码" : "显示密码")
                }
            }

            if authMode == .register {
                cleanField(label: "确认密码", icon: "lock", isFocused: focusedField == .confirm) {
                    Group {
                        if showPassword {
                            TextField("再次输入密码", text: $confirmPassword)
                        } else {
                            SecureField("再次输入密码", text: $confirmPassword)
                        }
                    }
                    .focused($focusedField, equals: .confirm)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5))
                    .foregroundStyle(paper.ink)
                    .onChange(of: confirmPassword) { _, _ in localError = nil }
                    .onSubmit {
                        if canSubmit && !cloud.isBusy {
                            submitAuth()
                        }
                    }
                }
            }

        }
    }

    private var identifierLabel: String {
        guard cloud.loginMethods.emailPassword else { return "用户名" }
        return authMode == .register ? L10n.tr("cloud.login.email", default: "邮箱") : L10n.tr("cloud.login.identifier", default: "邮箱或用户名")
    }

    private func authFormColumn(buttonLoginTitle: String, buttonRegisterTitle: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if let browserProvider {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(browserProvider.name + " · " + L10n.tr("cloud.login.waiting", default: "等待浏览器授权…"))
                        .font(.system(size: 12))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(L10n.tr("cloud.login.cancel", default: "取消"), action: cancelAuth)
                        .keyboardShortcut(.cancelAction)
                }
            } else {
                if emailMode {
                    emailFields.disabled(cloud.isBusy)
                } else if cloud.loginMethods.password {
                    passwordFields.disabled(cloud.isBusy)
                }
            }

            if let err = activeError, !err.isEmpty {
                HStack(spacing: 6) {
                    Circle().fill(paper.stateAlert).frame(width: 6, height: 6)
                    Text(err)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(paper.stateAlert)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(paper.stateAlert.opacity(0.10), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            } else if !cloud.statusMessage.isEmpty {
                Text(cloud.statusMessage)
                    .font(.system(size: 11.5))
                    .foregroundStyle(paper.secondary)
            }

            if browserProvider == nil {
                if cloud.loginMethods.password || emailMode {
                    Button {
                        submitAuth()
                    } label: {
                        HStack(spacing: 6) {
                            if cloud.isBusy {
                                ProgressView().controlSize(.small)
                            }
                            Text(emailMode ? L10n.tr("cloud.login.continue", default: "登录") : (authMode == .login ? buttonLoginTitle : buttonRegisterTitle))
                                .font(.system(size: 14, weight: .semibold))
                                .tracking(-0.1)
                        }
                        .foregroundStyle(canSubmit ? paper.onInk : (isDarkEffective ? paper.secondary : paper.surface))
                        .frame(maxWidth: .infinity)
                        .frame(height: 42)
                        .background(
                            paper.ink.opacity(canSubmit ? 1.0 : (isDarkEffective ? 0.22 : 0.34)),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSubmit || cloud.isBusy)
                    .keyboardShortcut(.defaultAction)
                    .padding(.top, 4)
                }
                if cloud.loginMethods.email && cloud.loginMethods.password {
                    Button(emailMode ? L10n.tr("cloud.login.use_password", default: "使用密码登录") : L10n.tr("cloud.login.use_email", default: "使用邮箱验证码登录")) {
                        emailMode.toggle()
                        authMode = .login
                        password = ""
                        confirmPassword = ""
                        code = ""
                        cloud.statusMessage = ""
                        localError = nil
                        cloud.errorMessage = nil
                        focusedField = .username
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(focusAccent)
                    .frame(maxWidth: .infinity)
                    .disabled(cloud.isBusy)
                }
                if !emailMode && cloud.loginMethods.password {
                    HStack(spacing: 4) {
                        Spacer()
                        Text(authMode == .login ? "没有账号？" : "已有账号？")
                            .font(.system(size: 12.5))
                            .foregroundStyle(paper.secondary)
                        Button {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                authMode = authMode == .login ? .register : .login
                                localError = nil
                                cloud.errorMessage = nil
                            }
                        } label: {
                            Text(authMode == .login ? "注册新账号" : "直接登录")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(focusAccent)
                        }
                        .buttonStyle(.plain)
                        Spacer()
                    }
                    .padding(.top, 2)
                    .disabled(cloud.isBusy)
                }
                if !cloud.loginMethods.providers.isEmpty && authMode == .login {
                    providerButtons
                }
            }
        }
    }

    private var emailFields: some View {
        VStack(alignment: .leading, spacing: 14) {
            cleanField(label: L10n.tr("cloud.login.email", default: "邮箱"), icon: "envelope", isFocused: focusedField == .username) {
                TextField("name@example.com", text: $username)
                    .focused($focusedField, equals: .username)
                    .onChange(of: username) { _, _ in
                        code = ""
                        localError = nil
                        cloud.statusMessage = ""
                    }
                    .onSubmit { focusedField = .code }
            }
            cleanField(label: L10n.tr("cloud.login.code", default: "验证码"), icon: "key", isFocused: focusedField == .code) {
                TextField(L10n.tr("cloud.login.code", default: "验证码"), text: $code)
                    .focused($focusedField, equals: .code)
                    .onChange(of: code) { _, _ in localError = nil }
                    .onSubmit { submitAuth() }
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let seconds = Int(ceil(cloud.otpRetryAt.timeIntervalSince(context.date)))
                    Button(seconds > 0 ? "\(seconds)s" : L10n.tr("cloud.login.send_code", default: "发送验证码")) {
                        startLogin {
                            _ = try await cloud.sendOTP(identifier: username)
                            focusedField = .code
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(focusAccent)
                    .disabled(seconds > 0 || !CloudAccountManager.validLoginEmail(username.trimmingCharacters(in: .whitespacesAndNewlines)))
                }
            }
        }
        .textFieldStyle(.plain)
        .font(.system(size: 13.5))
        .foregroundStyle(paper.ink)
    }

    private var providerButtons: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Rectangle().fill(paper.engraveDark).frame(height: 1)
                Text(L10n.tr("cloud.login.other", default: "其他登录方式"))
                    .font(.system(size: 11.5)).foregroundStyle(paper.secondary).fixedSize()
                Rectangle().fill(paper.engraveDark).frame(height: 1)
            }
            HStack(spacing: 8) {
                ForEach(cloud.loginMethods.providers, id: \.self) { provider in
                    Button {
                        startLogin(provider) {
                            try await cloud.loginWithBrowser(provider) { NSWorkspace.shared.open($0) }
                        }
                    } label: {
                        Text(provider.name)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(paper.ink)
                            .frame(maxWidth: .infinity, minHeight: 34)
                            .background(paper.elevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(paper.engraveDark, lineWidth: 0.85))
                    }
                    .buttonStyle(.plain)
                }
            }
            .disabled(cloud.isBusy)
        }
    }

    private var activeError: String? {
        if let localError, !localError.isEmpty { return localError }
        return cloud.errorMessage
    }

    private func cleanField<Content: View>(
        label: String,
        icon: String,
        isFocused: Bool,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let fill: Color = {
            if isFocused { return surfaceCanvas }
            return isDarkEffective ? Color(red: 0.106, green: 0.114, blue: 0.133) : paper.elevated
        }()
        let border = isFocused ? focusAccent : paper.engraveDark

        return VStack(alignment: .leading, spacing: 5) {
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(paper.secondary)
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(isFocused ? focusAccent : paper.secondary.opacity(0.75))
                    .frame(width: 16)
                content()
            }
            .padding(.horizontal, 12)
            .frame(height: 40)
            .background(fill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(border, lineWidth: isFocused ? 1.25 : 0.85)
            )
            .shadow(
                color: isFocused ? focusAccent.opacity(isDarkEffective ? 0.20 : 0.12) : .clear,
                radius: 5,
                y: 0
            )
            .animation(.easeOut(duration: 0.14), value: isFocused)
        }
    }

    private var canSubmit: Bool {
        let trimmed = username.trimmingCharacters(in: .whitespacesAndNewlines)
        if emailMode {
            return CloudAccountManager.validLoginEmail(trimmed) && [6, 8].contains(code.trimmingCharacters(in: .whitespacesAndNewlines).count)
        }
        guard trimmed.count >= 4 else { return false }
        if authMode == .register {
            return password.count >= 6 && password.count <= 18 && !confirmPassword.isEmpty
        }
        return password.count >= 6
    }

    private func submitAuth() {
        guard canSubmit && !cloud.isBusy && browserProvider == nil else { return }
        if authMode == .register && confirmPassword != password {
            localError = "两次输入的密码不一致。"
            return
        }
        startLogin {
            if emailMode {
                try await cloud.verifyOTP(identifier: username, code: code)
            } else if authMode == .register {
                try await cloud.registerWithPassword(username: username, password: password)
            } else {
                try await cloud.loginWithPassword(identifier: username, password: password)
            }
        }
    }

    private func startLogin(_ provider: CloudBrowserProvider? = nil, action: @escaping @MainActor () async throws -> Void) {
        guard loginTask == nil, !cloud.isBusy else { return }
        localError = nil
        cloud.errorMessage = nil
        cloud.statusMessage = ""
        browserProvider = provider
        loginTask = Task { @MainActor in
            do {
                try await action()
            } catch {
                if !Task.isCancelled { localError = error.localizedDescription }
            }
            if !Task.isCancelled {
                browserProvider = nil
                loginTask = nil
            }
        }
    }

    private func cancelAuth() {
        guard let task = loginTask else { return }
        task.cancel()
        loginTask = nil
        browserProvider = nil
        cloud.cancelLogin()
    }
}
