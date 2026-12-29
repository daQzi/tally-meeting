import AppKit
import Foundation
import TallyMeetingCore
import TallySharedCore
import TallySharedUI
import UserNotifications

func detectionText(_ key: String) -> String {
    L10n.tr("detection." + key, default: key.capitalized)
}

public struct MeetingQuickStartBanner: Identifiable, Sendable, Equatable {
    public let id: Int
    public let title: String
    public let subtitle: String
    public let ending: Bool
    let recordingID: String?
    public let meetingItem: CalendarMeetingItem?
}

@Observable
@MainActor
public final class MeetingCallDetector: NSObject, UNUserNotificationCenterDelegate {
    public private(set) var pendingMeetingSuggestion: MeetingQuickStartBanner?
    public private(set) var unavailable = false
    public private(set) var notificationDenied = false
    public private(set) var shortcutBusy = false
    private let shortcut = HotkeyManager()
    private let binding = HotkeyBinding(keyCode: 15, carbonModifiers: HotkeyBinding.CarbonModifier.controlOption | HotkeyBinding.CarbonModifier.command)
    var shortcutName: String { binding.displayString }
    private var state = MeetingDetection()
    private var polling: Task<Void, Never>?
    private var notificationID: String?
    private var lastNotified: Int?
    private var reveal: (@MainActor () -> Void)?
    private var notify = false

    func configure(enabled: Bool, allowed: Set<MeetingCallApp>, calendarService: CalendarMeetingService,
                   notifications: Bool, hotkey: Bool, recording: @escaping @MainActor () -> String?,
                   canPresent: @escaping @MainActor () -> Bool, start: @escaping @MainActor () -> Void,
                   show: @escaping @MainActor () -> Void) {
        polling?.cancel()
        polling = nil
        reveal = show
        shortcut.onAction = { _ in start() }
        let conflicts = shortcut.applyBindings(hotkey ? [.toggleListenHUD: binding] : [:])
        shortcutBusy = hotkey && conflicts[.toggleListenHUD] != .ok
        notify = notifications && enabled
        if notify { UNUserNotificationCenter.current().delegate = self } else { clearNotification() }
        unavailable = false
        guard enabled else {
            state = MeetingDetection()
            lastNotified = nil
            pendingMeetingSuggestion = nil
            return
        }
        polling = Task { [weak self, weak calendarService] in
            while !Task.isCancelled {
                let input: MeetingInputSample?
                if allowed.isEmpty {
                    input = MeetingInputSample(apps: [], devices: [])
                } else {
                    input = await Task.detached(priority: .utility) { MeetingInputMonitor.read() }.value
                }
                guard !Task.isCancelled else { return }
                self?.evaluate(input: input, allowed: allowed, events: calendarService?.todayMeetings ?? [],
                               recording: recording(), canPresent: canPresent())
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
    }

    func stop() {
        polling?.cancel()
        polling = nil
        shortcut.unregisterAll()
        clearNotification()
        pendingMeetingSuggestion = nil
    }

    func dismissCurrentSuggestion() {
        state.dismiss()
        pendingMeetingSuggestion = nil
        clearNotification()
    }

    func snooze() {
        state.snooze(now: ProcessInfo.processInfo.systemUptime)
        pendingMeetingSuggestion = nil
        clearNotification()
    }

    private func evaluate(input: MeetingInputSample?, allowed: Set<MeetingCallApp>, events: [CalendarMeetingItem],
                          recording: String?, canPresent: Bool) {
        let now = Date()
        let calendar = events.filter { MeetingDetection.calendarDue(start: $0.startDate, end: $0.endDate, now: now) }
        // EventKit may reuse the same ID across occurrences of a recurring event.
        let keys = calendar.map { "\($0.id):\(Int($0.startDate.timeIntervalSince1970))" }
        let reminder = state.sample(now: ProcessInfo.processInfo.systemUptime, input: input,
                                    enabled: allowed, events: keys, recordingID: recording)
        if unavailable != (input == nil) { unavailable = input == nil }
        guard canPresent, let reminder else {
            if pendingMeetingSuggestion != nil { pendingMeetingSuggestion = nil; clearNotification() }
            return
        }
        let item = reminder.calendarID.flatMap { keys.firstIndex(of: $0) }.map { calendar[$0] }
        let label = reminder.app.map { detectionText($0.rawValue) }
        let text = detectionText(reminder.ending ? "ended" : reminder.app == nil ? "upcoming" : "active")
        let banner = MeetingQuickStartBanner(id: reminder.id, title: text,
            subtitle: [label, item?.title, item?.timeRangeLabel].compactMap { $0 }.joined(separator: " · "),
            ending: reminder.ending, recordingID: recording, meetingItem: item)
        if pendingMeetingSuggestion != banner { pendingMeetingSuggestion = banner }
        guard notify, lastNotified != reminder.id,
              !NSApp.isActive || !NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeMain && !$0.isMiniaturized }) else { return }
        lastNotified = reminder.id
        clearNotification()
        let id = "meeting-reminder-" + UUID().uuidString
        notificationID = id
        let content = UNMutableNotificationContent()
        content.title = "Tally Meeting"
        content.body = text
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { [weak self] error in
            let failed = error != nil
            Task { @MainActor in
                guard let self, self.notificationID == id else {
                    UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [id]); return
                }
                if failed { self.notificationDenied = true }
            }
        }
    }

    func requestNotifications() async -> Bool {
        do {
            let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
            notificationDenied = !granted
            return granted
        } catch {
            notificationDenied = true
            return false
        }
    }

    private func clearNotification() {
        guard let id = notificationID else { return }
        notificationID = nil
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [id])
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [id])
    }

    public nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        let id = response.notification.request.identifier
        await MainActor.run { if self.notificationID == id { self.reveal?() } }
    }
}
