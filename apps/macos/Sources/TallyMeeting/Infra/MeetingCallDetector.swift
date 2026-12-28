import AppKit
import CoreAudio
import TallyMeetingCore
import TallySharedUI
import Foundation

public struct MeetingQuickStartBanner: Identifiable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let isOngoing: Bool
    public let meetingItem: CalendarMeetingItem?
    public let countdownSeconds: Int?

    public init(
        id: String,
        title: String,
        subtitle: String,
        isOngoing: Bool,
        meetingItem: CalendarMeetingItem?,
        countdownSeconds: Int? = nil
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.isOngoing = isOngoing
        self.meetingItem = meetingItem
        self.countdownSeconds = countdownSeconds
    }
}

/// 系统级零辅助功能权限会议检测器：
/// 1. 本地 Apple 日历即将开始/进行中的日程；
/// 2. 常见本地会议客户端前台激活；
/// 3. CoreAudio `kAudioDevicePropertyDeviceIsRunningSomewhere` 系统麦克风活跃检测（覆盖 Chrome/Arc/Safari 里的网页会议），
///    支持排除名单、5 秒自动开录倒计时与“麦释放自动停录”。
@Observable
@MainActor
public final class MeetingCallDetector {
    public var pendingMeetingSuggestion: MeetingQuickStartBanner?
    public var autoStartCountdownRemaining: Int?

    private weak var calendarService: CalendarMeetingService?
    @ObservationIgnored nonisolated(unsafe) private var activationObserver: NSObjectProtocol?
    @ObservationIgnored nonisolated(unsafe) private var micPollTimer: Timer?
    private var countdownTask: Task<Void, Never>?
    private var dismissedSuggestionIDs: Set<String> = []
    private var isEnabled: Bool = true
    private var autoRecordCountdownEnabled: Bool = true
    private var autoStopOnMicRelease: Bool = false
    private var excludedBundleIDs: Set<String> = []
    private var isCurrentlyListeningProvider: @MainActor () -> Bool = { false }
    private var onAutoStartTriggered: (@MainActor (MeetingQuickStartBanner) -> Void)?
    private var onCallMicReleased: (@MainActor () -> Void)?
    private var preAlertMinutes: Int = 2
    private var observedExternalMicActiveWhileListening = false
    private var consecutiveMicInactiveTicks = 0

    private static let meetingBundleNames: [String: String] = [
        "us.zoom.xos": "Zoom",
        "com.tencent.meeting": "腾讯会议",
        "com.electron.lark": "飞书会议",
        "com.bytedance.lark": "飞书会议",
        "com.microsoft.teams2": "Microsoft Teams",
        "com.tencent.WeWorkMac": "企业微信",
        "com.cisco.webexmeetingsapp": "Webex"
    ]

    private static let browserBundleNames: [String: String] = [
        "com.google.Chrome": "Chrome 网页会议",
        "company.thebrowser.Browser": "Arc 网页会议",
        "com.apple.Safari": "Safari 网页会议",
        "com.microsoft.edgemac": "Edge 网页会议",
        "org.mozilla.firefox": "Firefox 网页会议"
    ]

    public init() {}

    deinit {
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
        micPollTimer?.invalidate()
    }

    public func configure(
        enabled: Bool,
        preAlertMinutes: Int,
        calendarService: CalendarMeetingService,
        autoRecordCountdownEnabled: Bool = true,
        autoStopOnMicRelease: Bool = false,
        excludedBundleIDs: [String] = [],
        isListeningProvider: @escaping @MainActor () -> Bool,
        onAutoStartTriggered: (@MainActor (MeetingQuickStartBanner) -> Void)? = nil,
        onCallMicReleased: (@MainActor () -> Void)? = nil
    ) {
        stop()
        guard enabled else { return }
        self.isEnabled = enabled
        self.preAlertMinutes = max(1, min(15, preAlertMinutes))
        self.calendarService = calendarService
        self.autoRecordCountdownEnabled = autoRecordCountdownEnabled
        self.autoStopOnMicRelease = autoStopOnMicRelease
        self.excludedBundleIDs = Set(excludedBundleIDs)
        self.isCurrentlyListeningProvider = isListeningProvider
        self.onAutoStartTriggered = onAutoStartTriggered
        self.onCallMicReleased = onCallMicReleased

        calendarService.onMeetingsRefreshed = { [weak self] in self?.evaluateNow() }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.evaluateNow() }
        }
        let timer = Timer(timeInterval: 3.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.pollSystemMicState() }
        }
        timer.tolerance = 0.8
        RunLoop.main.add(timer, forMode: .common)
        micPollTimer = timer
        evaluateNow()
    }

    public func stop() {
        isEnabled = false
        cancelAutoCountdown()
        pendingMeetingSuggestion = nil
        calendarService?.onMeetingsRefreshed = nil
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
        activationObserver = nil
        micPollTimer?.invalidate()
        micPollTimer = nil
    }

    public func dismissCurrentSuggestion() {
        cancelAutoCountdown()
        if let current = pendingMeetingSuggestion {
            dismissedSuggestionIDs.insert(current.id)
        }
        pendingMeetingSuggestion = nil
    }

    public func cancelAutoCountdown() {
        countdownTask?.cancel()
        countdownTask = nil
        autoStartCountdownRemaining = nil
    }

    private func pollSystemMicState() {
        guard isEnabled else { return }
        let micRunning = Self.isDefaultInputDeviceRunningSomewhere()

        if isCurrentlyListeningProvider() {
            cancelAutoCountdown()
            pendingMeetingSuggestion = nil
            if autoStopOnMicRelease {
                if micRunning {
                    observedExternalMicActiveWhileListening = true
                    consecutiveMicInactiveTicks = 0
                } else if observedExternalMicActiveWhileListening {
                    consecutiveMicInactiveTicks += 1
                    // 连续 ~9 秒确认麦克风已释放，触发自动停录
                    if consecutiveMicInactiveTicks >= 3 {
                        observedExternalMicActiveWhileListening = false
                        consecutiveMicInactiveTicks = 0
                        onCallMicReleased?()
                    }
                }
            }
            return
        }

        observedExternalMicActiveWhileListening = false
        consecutiveMicInactiveTicks = 0
        evaluateNow(systemMicRunning: micRunning)
    }

    public func evaluateNow(systemMicRunning: Bool? = nil) {
        guard isEnabled, !isCurrentlyListeningProvider() else {
            cancelAutoCountdown()
            pendingMeetingSuggestion = nil
            return
        }

        let frontBundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        if !frontBundle.isEmpty && excludedBundleIDs.contains(frontBundle) {
            return
        }

        // 1. 优先匹配本地 Apple 日历正在进行中或即将开始（<= preAlertMinutes）的会议
        if let calMeeting = calendarService?.todayMeetings.first(where: {
            $0.isOngoing || ($0.minutesUntilStart >= 0 && $0.minutesUntilStart <= preAlertMinutes)
        }) {
            let sid = "cal:\(calMeeting.id)"
            if !dismissedSuggestionIDs.contains(sid) {
                let status = calMeeting.isOngoing
                    ? "正在进行 · \(calMeeting.timeRangeLabel)"
                    : "\(calMeeting.minutesUntilStart == 0 ? "即将开始" : "\(calMeeting.minutesUntilStart) 分钟后开始") · \(calMeeting.timeRangeLabel)"
                let banner = MeetingQuickStartBanner(
                    id: sid,
                    title: calMeeting.title,
                    subtitle: status,
                    isOngoing: calMeeting.isOngoing,
                    meetingItem: calMeeting
                )
                presentBanner(banner, startCountdown: false)
                return
            }
        }

        // 2. 其次检测本地视频会议软件是否进入前台
        if let appLabel = Self.meetingBundleNames[frontBundle] {
            let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
            let sid = "app:\(frontBundle):\(pid)"
            if !dismissedSuggestionIDs.contains(sid) {
                let banner = MeetingQuickStartBanner(
                    id: sid,
                    title: "\(appLabel) 进行中",
                    subtitle: "检测到会议窗口处于前台 · 一键开启双轨听会",
                    isOngoing: true,
                    meetingItem: nil
                )
                presentBanner(banner, startCountdown: autoRecordCountdownEnabled && (systemMicRunning ?? Self.isDefaultInputDeviceRunningSomewhere()))
                return
            }
        }

        // 3. 系统级麦克风占用检测（零辅助功能权限，覆盖 Chrome / Arc / Safari 等网页通话）
        let micActive = systemMicRunning ?? Self.isDefaultInputDeviceRunningSomewhere()
        if micActive, frontBundle != Bundle.main.bundleIdentifier {
            let label = Self.browserBundleNames[frontBundle]
                ?? NSWorkspace.shared.frontmostApplication?.localizedName
                ?? "正在进行的语音/视频通话"
            let sid = "mic:\(frontBundle.isEmpty ? "sys" : frontBundle)"
            if !dismissedSuggestionIDs.contains(sid) {
                let banner = MeetingQuickStartBanner(
                    id: sid,
                    title: "检测到通话中（\(label)）",
                    subtitle: "系统麦克风正在被其他应用占用 · 无需辅助功能权限即可双轨听会",
                    isOngoing: true,
                    meetingItem: nil
                )
                presentBanner(banner, startCountdown: autoRecordCountdownEnabled)
                return
            }
        }

        cancelAutoCountdown()
        pendingMeetingSuggestion = nil
    }

    private func presentBanner(_ banner: MeetingQuickStartBanner, startCountdown: Bool) {
        let sameID = pendingMeetingSuggestion?.id == banner.id
        pendingMeetingSuggestion = banner
        guard startCountdown, !sameID, onAutoStartTriggered != nil else { return }

        cancelAutoCountdown()
        autoStartCountdownRemaining = 5
        countdownTask = Task { @MainActor [weak self] in
            for remaining in stride(from: 5, through: 1, by: -1) {
                guard !Task.isCancelled, let self, self.pendingMeetingSuggestion?.id == banner.id else { return }
                self.autoStartCountdownRemaining = remaining
                try? await Task.sleep(for: .seconds(1))
            }
            guard !Task.isCancelled, let self,
                  self.pendingMeetingSuggestion?.id == banner.id,
                  !self.isCurrentlyListeningProvider() else { return }
            self.autoStartCountdownRemaining = nil
            self.pendingMeetingSuggestion = nil
            self.onAutoStartTriggered?(banner)
        }
    }

    /// 通过 CoreAudio 只读查询系统默认麦克风是否正被任意进程采集（完全无需辅助功能权限）
    public static func isDefaultInputDeviceRunningSomewhere() -> Bool {
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var defaultAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &defaultAddress,
            0,
            nil,
            &size,
            &deviceID
        )
        guard status == noErr, deviceID != kAudioObjectUnknown else { return false }

        var isRunning: UInt32 = 0
        var runSize = UInt32(MemoryLayout<UInt32>.size)
        var runAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let runStatus = AudioObjectGetPropertyData(deviceID, &runAddress, 0, nil, &runSize, &isRunning)
        return runStatus == noErr && isRunning != 0
    }
}
