import AppKit
import SwiftUI
import TallySharedCore
import TallyMeetingCore
import TallySharedUI

/// Flight Deck Startup Permission Guide Sheet for Tally Meeting (aligned with Tally Remote's PermissionGuideModalView).
/// Guides users through Microphone, Apple Speech Recognition, and Screen & System Audio Recording upfront (zero Accessibility needed).
struct MeetingPermissionGuideSheet: View {
    @Bindable var appState: MeetingAppState
    let palette: PrismPalette
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss

    @State private var canCaptureSystemAudio = false
    @State private var micGranted = false
    @State private var micDenied = false
    @State private var speechGranted = false
    @State private var speechDenied = false
    @State private var calendarGranted = false

    @State private var requestingPromptables = false
    @State private var promptableNotice: String?
    @State private var waitingScreenToggle = false
    @State private var isRelaunching = false
    @State private var tccResetNotice: String?

    private var paper: BrushedReelTokens.Palette {
        ThemeManager.shared.effectiveIsDark(systemScheme: colorScheme)
            ? BrushedReelTokens.dark
            : BrushedReelTokens.light
    }

    private var needsSystemAudio: Bool { appState.persisted.listenConfig.requiresSystemAudio }
    private var screenGranted: Bool { !needsSystemAudio || canCaptureSystemAudio }
    private var needsMic: Bool { appState.persisted.listenConfig.requiresMicrophone }
    private var needsAppleSpeech: Bool { !appState.usesManagedSTT && appState.persisted.listenConfig.requiresAppleSpeech }

    private var allPromptablesReady: Bool {
        (!needsMic || micGranted) && (!needsAppleSpeech || speechGranted)
    }

    private var isCoreSatisfied: Bool {
        screenGranted && allPromptablesReady
    }

    var body: some View {
        Group {
            if needsSystemAudio {
                recordingGuide
            } else {
                actionPane
                    .frame(minHeight: 360)
                    .foregroundStyle(paper.ink)
                    .preferredColorScheme(ThemeManager.shared.preferredSwiftUIColorScheme)
            }
        }
        .onAppear {
            refreshStatuses()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshStatuses()
        }
        .task {
            while !Task.isCancelled {
                refreshStatuses()
                try? await Task.sleep(for: .milliseconds(800))
            }
        }
    }

    private var recordingGuide: some View {
        HStack(spacing: 0) {
            actionPane

            Rectangle()
                .fill(paper.engraveDark)
                .frame(width: 0.75)

            rightVisualColumn
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.homeSidebar)
        }
        .frame(width: 696, height: 572)
        .background(paper.surface)
        .foregroundStyle(paper.ink)
        .preferredColorScheme(ThemeManager.shared.preferredSwiftUIColorScheme)
    }

    // MARK: - Left Column

    private var actionPane: some View {
        leftActionColumn
            .frame(width: 404)
            .padding(.horizontal, 22)
            .padding(.vertical, 20)
            .background(paper.surface)
    }

    private var leftActionColumn: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("STARTUP PERMISSIONS")
                    .font(.system(size: 10, weight: .medium))
                    .tracking(0.8)
                    .foregroundStyle(paper.tertiary)
                Text(needsSystemAudio ? L10n.tr("record.permission", default: "授权当前录音所需权限") : L10n.tr("record.notesPermission", default: "纯速记无需申请录音权限"))
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(paper.ink)
                if needsSystemAudio {
                    Text(L10n.tr("record.restartHint", default: "开启系统录音权限后，重启一次 Tally Meeting 即可。")
                        .replacingOccurrences(of: "Tally Meeting", with: MeetingEdition.appName))
                        .font(.system(size: 11.5))
                        .foregroundStyle(paper.secondary)
                        .lineSpacing(2.5)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            // 1. Promptable in-app permissions (Mic + Apple Speech)
            if needsMic || needsAppleSpeech { promptableCard }

            if needsSystemAudio {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Text(L10n.tr("record.systemAudio", default: "录屏与系统录音"))
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(paper.ink)
                        Spacer()
                        if screenGranted {
                            Text("已就绪")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(paper.stateOk)
                        }
                    }

                    Button {
                        _ = appState.permissionManager.requestScreenRecordingAccess()
                        if !appState.permissionManager.hasScreenRecordingAccess() {
                            appState.permissionManager.openScreenRecordingPreferences()
                            waitingScreenToggle = true
                        }
                        refreshStatuses()
                    } label: {
                        HStack(spacing: 10) {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(screenGranted ? paper.stateOk.opacity(0.14) : paper.meetingAccentSoft)
                                .frame(width: 32, height: 32)
                                .overlay(
                                    Image(systemName: "waveform.badge.mic")
                                        .font(.system(size: 13.5, weight: .semibold))
                                        .foregroundStyle(screenGranted ? paper.stateOk : paper.meetingAccent)
                                )

                            VStack(alignment: .leading, spacing: 2) {
                                Text("录屏与系统录音")
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(paper.ink)
                                Text(screenGranted
                                     ? "已授权，系统声音回采已就绪"
                                     : (waitingScreenToggle
                                        ? "请在系统设置中勾选 \(MeetingEdition.appName)，勾完点下方「立即重启」生效"
                                        : "点击直达「系统设置 → 录屏与系统录音」勾选 \(MeetingEdition.appName)"))
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(paper.secondary)
                                    .lineLimit(2)
                                    .fixedSize(horizontal: false, vertical: true)
                            }

                            Spacer(minLength: 6)

                            if screenGranted {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 15))
                                    .foregroundStyle(paper.stateOk)
                            } else if waitingScreenToggle {
                                ProgressView().controlSize(.small)
                            } else {
                                Text("去开启")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(paper.meetingAccentInk)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(paper.meetingAccent, in: Capsule())
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(paper.plateTop, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(
                                    screenGranted ? paper.stateOk.opacity(0.4) : paper.meetingAccent.opacity(0.65),
                                    lineWidth: screenGranted ? 0.8 : 1.2
                                )
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            optionalConvenienceCard

            Spacer(minLength: 4)

            // Primary CTA + secondary links
            VStack(spacing: 8) {
                Button(action: handlePrimaryCTA) {
                    HStack(spacing: 6) {
                        if isRelaunching {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: primaryCTASymbol)
                                .font(.system(size: 12, weight: .semibold))
                        }
                        Text(primaryCTALabel)
                    }
                }
                .buttonStyle(DingPinButtonStyle(.primary, size: .regular, fullWidth: true, palette: palette))
                .disabled(isRelaunching)

                HStack(spacing: 14) {
                    if !screenGranted {
                        Button("手动打开系统设置") {
                            appState.permissionManager.openScreenRecordingPreferences()
                            waitingScreenToggle = true
                        }
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(paper.meetingAccent)
                        .buttonStyle(.plain)
                    }

                    Button("稍后再说，先进入工作台") {
                        appState.isShowingPermissionGuide = false
                        dismiss()
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(paper.secondary)
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var promptableCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle()
                    .fill(allPromptablesReady ? paper.stateOk : paper.meetingAccent)
                    .frame(width: 7, height: 7)
                Text("1. 应用内弹窗权限（一键触发）")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(paper.ink)
                Spacer()
                if allPromptablesReady {
                    Text("已就绪")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(paper.stateOk)
                } else {
                    Button {
                        guard !requestingPromptables else { return }
                        requestingPromptables = true
                        promptableNotice = nil
                        Task { @MainActor in
                            promptableNotice = await appState.permissionManager.requestPromptablePermissions(microphone: needsMic, speech: needsAppleSpeech)
                            refreshStatuses()
                            requestingPromptables = false
                        }
                    } label: {
                        Text(requestingPromptables ? "请求中…" : "一键授权")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(paper.meetingAccentInk)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(paper.meetingAccent, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(requestingPromptables)
                }
            }

            HStack(spacing: 7) {
                if needsMic {
                    miniPermPill(
                        title: micDenied ? "麦克风 · 去开启" : "麦克风（双轨分人）",
                        granted: micGranted,
                        denied: micDenied
                    ) {
                        Task { @MainActor in
                            let ok = await appState.permissionManager.requestMicrophoneAccess()
                            if !ok { appState.permissionManager.openMicrophonePreferences() }
                            refreshStatuses()
                        }
                    }
                }
                if needsAppleSpeech {
                    miniPermPill(
                        title: speechDenied ? "语音识别 · 去开启" : "Apple 语音识别",
                        granted: speechGranted,
                        denied: speechDenied
                    ) {
                        Task { @MainActor in
                            let ok = await appState.permissionManager.requestSpeechRecognitionAccess()
                            if !ok { appState.permissionManager.openSpeechRecognitionPreferences() }
                            refreshStatuses()
                        }
                    }
                }
            }

            if let promptableNotice, !promptableNotice.isEmpty {
                Text(promptableNotice)
                    .font(.system(size: 10))
                    .foregroundStyle(paper.stateCaution)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(paper.plateTop, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(allPromptablesReady ? paper.stateOk.opacity(0.36) : paper.engraveDark, lineWidth: 0.8)
        )
    }

    private var optionalConvenienceCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("3. 可选便捷项")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(paper.ink)

            HStack(spacing: 8) {
                Image(systemName: "power")
                    .font(.system(size: 11))
                    .foregroundStyle(paper.secondary)
                    .frame(width: 16)
                Text("开机自动启动 \(MeetingEdition.appName)")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(paper.ink)
                Spacer()
                Toggle("", isOn: Binding(
                    get: { appState.launchAtLogin },
                    set: { appState.setLaunchAtLogin($0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .tint(palette.homeSwitchAccent)
            }

            Rectangle().fill(paper.engraveDark).frame(height: 0.5)

            HStack(spacing: 8) {
                Image(systemName: "calendar")
                    .font(.system(size: 11))
                    .foregroundStyle(calendarGranted ? paper.stateOk : paper.secondary)
                    .frame(width: 16)
                Text("本地日历日程提醒（只读）")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(paper.ink)
                Spacer()
                if calendarGranted {
                    Text("已授权")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(paper.stateOk)
                } else {
                    Button("按需开启") {
                        Task { @MainActor in
                            let ok = await appState.permissionManager.requestCalendarAccess()
                            if ok {
                                appState.persisted.calendarSyncEnabled = true
                                appState.refreshCalendarConfig()
                                appState.schedulePersist()
                            } else {
                                appState.permissionManager.openCalendarPreferences()
                            }
                            refreshStatuses()
                        }
                    }
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(paper.meetingAccent)
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(paper.plateTop, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(paper.engraveDark, lineWidth: 0.8)
        )
    }

    private func miniPermPill(title: String, granted: Bool, denied: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Circle()
                    .fill(granted ? paper.stateOk : (denied ? paper.stateCaution : paper.tertiary))
                    .frame(width: 6, height: 6)
                Text(title)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(paper.ink)
                    .lineLimit(1)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4.5)
            .background(paper.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(paper.engraveDark, lineWidth: 0.7))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Right Visual Guide Column

    private var rightVisualColumn: some View {
        ZStack(alignment: .topTrailing) {
            Canvas { ctx, size in
                let step: CGFloat = 18
                var path = Path()
                var x: CGFloat = 0
                while x <= size.width {
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: size.height))
                    x += step
                }
                var y: CGFloat = 0
                while y <= size.height {
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: size.width, y: y))
                    y += step
                }
                ctx.stroke(path, with: .color(paper.ink.opacity(0.05)), lineWidth: 0.7)
            }
            .allowsHitTesting(false)

            VStack(spacing: 12) {
                Spacer(minLength: 16)

                // Mock macOS TCC prompt card
                VStack(spacing: 10) {
                    TallyLogo().frame(width: 34, height: 34)
                    Text("“\(MeetingEdition.appName)”想要录制此电脑的屏幕与音频内容。")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(paper.ink)
                        .multilineTextAlignment(.center)
                        .lineSpacing(2)

                    HStack(spacing: 8) {
                        Text("拒绝")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(paper.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .background(paper.plateTop, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(paper.engraveDark, lineWidth: 0.7))

                        Text("打开系统设置")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(palette.homeAccentInk)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .background(palette.homeAccent, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                }
                .padding(14)
                .frame(width: 226)
                .background(paper.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(paper.engraveDark, lineWidth: 0.8))

                Rectangle()
                    .fill(paper.engraveDark)
                    .frame(width: 1, height: 14)

                // Mock System Settings switch row
                HStack(spacing: 10) {
                    TallyLogo().frame(width: 20, height: 20)
                    Text(MeetingEdition.appName)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(paper.ink)
                    Spacer()
                    ZStack(alignment: .trailing) {
                        Capsule()
                            .fill(paper.stateOk)
                            .frame(width: 34, height: 19)
                        Circle()
                            .fill(.white)
                            .frame(width: 15, height: 15)
                            .padding(2)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .frame(width: 226)
                .background(paper.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(paper.engraveDark, lineWidth: 0.8))

                Text("系统设置 → 隐私与安全性 → 录屏与系统录音")
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(paper.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 18)

                Spacer(minLength: 8)

                VStack(spacing: 6) {
                    Button {
                        appState.permissionManager.revealAppInFinder()
                    } label: {
                        Label("在访达中定位 \(MeetingEdition.appName)", systemImage: "folder")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(paper.secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(paper.surface, in: Capsule())
                            .overlay(Capsule().strokeBorder(paper.engraveDark, lineWidth: 0.7))
                    }
                    .buttonStyle(.plain)

                    if !screenGranted {
                        Button {
                            let ok = appState.permissionManager.resetScreenCaptureTCC(openPreferencesAfter: true)
                            waitingScreenToggle = true
                            refreshStatuses()
                            tccResetNotice = ok
                                ? "已重置旧授权记录，请在系统设置重新勾选并重启 \(MeetingEdition.appName)"
                                : "未能自动重置，请在系统设置中先移除旧条目再重新添加"
                        } label: {
                            Label("重置授权记录并重新勾选", systemImage: "arrow.counterclockwise")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(paper.meetingAccent)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(paper.surface, in: Capsule())
                                .overlay(Capsule().strokeBorder(paper.meetingAccent.opacity(0.4), lineWidth: 0.7))
                        }
                        .buttonStyle(.plain)
                    }

                    if let tccResetNotice {
                        Text(tccResetNotice)
                            .font(.system(size: 9.5))
                            .foregroundStyle(paper.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 16)
                    }
                }
                .padding(.bottom, 14)
            }
            .frame(maxWidth: .infinity)

            Button {
                appState.isShowingPermissionGuide = false
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(paper.secondary)
                    .frame(width: 26, height: 26)
                    .background(paper.surface, in: Circle())
                    .overlay(Circle().strokeBorder(paper.engraveDark, lineWidth: 0.7))
            }
            .buttonStyle(.plain)
            .padding(12)
        }
    }

    // MARK: - Actions & Status Polling

    private var primaryCTALabel: String {
        if isRelaunching {
            return "正在重启 \(MeetingEdition.appName)…"
        }
        if isCoreSatisfied {
            return "核心权限已就绪，开始使用"
        }
        if !allPromptablesReady {
            return L10n.tr("record.permission", default: "授权当前录音所需权限")
        }
        if !screenGranted && !waitingScreenToggle {
            return L10n.tr("record.systemAudio", default: "录屏与系统录音")
        }
        return "已勾选？立即重启 \(MeetingEdition.appName) 生效"
    }

    private var primaryCTASymbol: String {
        if isCoreSatisfied { return "checkmark.circle.fill" }
        if !screenGranted && waitingScreenToggle { return "arrow.clockwise" }
        return "shield.lefthalf.filled"
    }

    private func handlePrimaryCTA() {
        guard !isRelaunching else { return }
        if isCoreSatisfied {
            appState.isShowingPermissionGuide = false
            dismiss()
            return
        }
        if !allPromptablesReady {
            guard !requestingPromptables else { return }
            requestingPromptables = true
            promptableNotice = nil
            Task { @MainActor in
                promptableNotice = await appState.permissionManager.requestPromptablePermissions(microphone: needsMic, speech: needsAppleSpeech)
                refreshStatuses()
                requestingPromptables = false
            }
            return
        }
        if !screenGranted && !waitingScreenToggle {
            _ = appState.permissionManager.requestScreenRecordingAccess()
            if !appState.permissionManager.hasScreenRecordingAccess() {
                appState.permissionManager.openScreenRecordingPreferences()
                waitingScreenToggle = true
            }
            refreshStatuses()
            return
        }
        isRelaunching = true
        do {
            try appState.relaunchApplication()
            dismiss()
        } catch {
            isRelaunching = false
            promptableNotice = error.localizedDescription
        }
    }

    private func refreshStatuses() {
        canCaptureSystemAudio = needsSystemAudio && appState.permissionManager.hasScreenRecordingAccess()
        micGranted = appState.permissionManager.hasMicrophoneAccess()
        micDenied = appState.permissionManager.isMicrophoneDenied()
        speechGranted = appState.permissionManager.hasSpeechRecognitionAccess()
        speechDenied = appState.permissionManager.isSpeechRecognitionDenied()
        calendarGranted = appState.permissionManager.hasCalendarAccess()
    }
}
