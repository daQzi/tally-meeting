import Foundation

public enum MeetingCallApp: String, CaseIterable, Sendable, Codable {
    case tencent, feishu, teams, zoom, dingtalk

    public static func resolve(bundleID: String) -> Self? {
        switch bundleID.lowercased() {
        case "com.tencent.meeting", "com.tencent.wemeet", "com.tencent.wemeetapp": .tencent
        case "com.electron.lark", "com.bytedance.lark", "com.bytedance.feishu", "com.electron.lark.helper": .feishu
        case "com.microsoft.teams", "com.microsoft.teams2", "com.microsoft.teams2.modulehost", "com.microsoft.teams.helper": .teams
        case "us.zoom.xos", "us.zoom.zoomopener", "us.zoom.caphost": .zoom
        case "com.alibaba.dingtalkmac", "com.alibaba.dingtalk": .dingtalk
        default: nil
        }
    }
}

/// The detector observes microphone activity only. Output audio and foreground windows are not evidence.
public struct MeetingInputSample: Sendable {
    public let apps: Set<MeetingCallApp>
    public let devices: [UInt32]

    public init(apps: Set<MeetingCallApp>, devices: [UInt32]) {
        self.apps = apps
        self.devices = devices
    }
}

public struct MeetingReminder: Sendable, Equatable {
    public let id: Int
    public let app: MeetingCallApp?
    public let calendarID: String?
    public let ending: Bool
}

/// Uses monotonic seconds. Returns suggestions only, never commands to start or stop audio.
public struct MeetingDetection: Sendable {
    private var lastSample: TimeInterval?
    private var devices: [UInt32]?
    private var activeSince: [MeetingCallApp: TimeInterval] = [:]
    private var quietSince: TimeInterval?
    private var currentApp: MeetingCallApp?
    private var calendarID: String?
    private var seenEvents: Set<String> = []
    private var suppressed = false
    private var snoozedUntil: TimeInterval?
    private var observedRecordingID: String?
    private var ending = false
    private var generation = 0

    public init() {}

    public static func calendarDue(start: Date, end: Date, now: Date) -> Bool {
        start.timeIntervalSince(now) <= 300 && end > now
    }

    public mutating func dismiss() {
        suppressed = true
        snoozedUntil = nil
    }

    public mutating func snooze(now: TimeInterval) {
        snoozedUntil = now + 300
        generation += 1
    }

    private mutating func reset() {
        currentApp = nil
        calendarID = nil
        quietSince = nil
        observedRecordingID = nil
        suppressed = false
        snoozedUntil = nil
        ending = false
        generation += 1
    }

    public mutating func sample(now: TimeInterval, input: MeetingInputSample?, enabled: Set<MeetingCallApp>,
                                events: [String], recordingID: String?) -> MeetingReminder? {
        // Sleep, Bluetooth reconnection, default-device changes and failed HAL reads are not hang-ups.
        if input == nil || devices != input?.devices || lastSample.map({ now - $0 > 8 || now < $0 }) == true {
            quietSince = nil
            activeSince.removeAll()
        }
        lastSample = now
        devices = input?.devices
        seenEvents.formIntersection(events)
        if let app = currentApp, !enabled.contains(app) { reset() }
        if let event = calendarID, !events.contains(event) {
            if currentApp == nil { reset() } else { calendarID = nil }
        }
        if ending && observedRecordingID != recordingID { reset() }

        if let input {
            let active = input.apps.intersection(enabled)
            activeSince = activeSince.filter { active.contains($0.key) }
            for app in active where activeSince[app] == nil { activeSince[app] = now }
            let stable = MeetingCallApp.allCases.first { app in
                activeSince[app].map { now - $0 >= 3 } == true
            }
            if let stable {
                if ending { reset() }
                currentApp = stable
                quietSince = nil
                if let recordingID { observedRecordingID = recordingID }
            } else if !active.isEmpty {
                quietSince = nil
            } else if currentApp != nil && !ending {
                if quietSince == nil { quietSince = now }
                if let since = quietSince, now - since >= 120 {
                    if recordingID != nil && observedRecordingID == recordingID {
                        ending = true
                        generation += 1
                        suppressed = false
                        snoozedUntil = nil
                    } else {
                        reset()
                    }
                }
            }
        }
        if calendarID == nil && !ending, let next = events.first(where: { !seenEvents.contains($0) }) {
            seenEvents.insert(next)
            calendarID = next
        }
        guard currentApp != nil || calendarID != nil else { return nil }
        if recordingID != nil && !ending { dismiss() }
        guard !suppressed, now >= (snoozedUntil ?? 0) else { return nil }
        if currentApp != nil && calendarID == nil && !ending && (input == nil || quietSince != nil) { return nil }
        return MeetingReminder(id: generation, app: currentApp, calendarID: calendarID, ending: ending)
    }
}
