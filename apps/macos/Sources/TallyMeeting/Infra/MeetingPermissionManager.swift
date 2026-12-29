import AppKit
import AVFoundation
import CoreGraphics
@preconcurrency import EventKit
import Foundation
import os
@preconcurrency import Speech
import TallyMeetingCore

/// Permission manager dedicated to `Tally Meeting`:
/// System Audio / Screen Recording, Microphone, Speech Recognition, and optional Apple Calendar.
/// Intentionally omits Accessibility / Event Injection APIs.
@MainActor
public final class MeetingPermissionManager {
    private var pendingMicrophoneRequest: Task<Bool, Never>?
    private var pendingSpeechRequest: Task<Bool, Never>?
    private var pendingCalendarRequest: Task<Bool, Never>?
    public private(set) var hasPromptedScreenRecording: Bool = false

    public init() {}

    // MARK: - System Audio / Screen Recording

    public func hasScreenRecordingAccess() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    @discardableResult
    public func requestScreenRecordingAccess() -> Bool {
        if hasScreenRecordingAccess() {
            return true
        }
        let alreadyPrompted = hasPromptedScreenRecording
        hasPromptedScreenRecording = true
        let granted = CGRequestScreenCaptureAccess()
        DiagnosticLogger.app.info("Meeting Screen Recording request returned granted=\(granted)")
        if !granted && alreadyPrompted {
            openScreenRecordingPreferences()
        }
        return granted
    }

    public func openScreenRecordingPreferences() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") else { return }
        NSWorkspace.shared.open(url)
    }

    public func resetScreenCaptureTCC(openPreferencesAfter: Bool = true) -> Bool {
        let bundleID = Bundle.main.bundleIdentifier ?? ""
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-")
        guard !bundleID.isEmpty,
              bundleID.contains("."),
              bundleID.unicodeScalars.allSatisfy(allowed.contains) else {
            return false
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        proc.arguments = ["reset", "ScreenCapture", bundleID]
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        var ok = false
        do {
            try proc.run()
            proc.waitUntilExit()
            ok = (proc.terminationStatus == 0)
        } catch {
            ok = false
        }
        hasPromptedScreenRecording = false
        if openPreferencesAfter {
            _ = requestScreenRecordingAccess()
            openScreenRecordingPreferences()
        }
        return ok
    }

    public func requestPromptablePermissions(microphone: Bool, speech: Bool) async -> String? {
        var deniedHints: [String] = []
        let micOK = microphone ? await requestMicrophoneAccess() : true
        if !micOK && isMicrophoneDenied() {
            deniedHints.append("麦克风")
        }
        let speechOK = speech ? await requestSpeechRecognitionAccess() : true
        if !speechOK && isSpeechRecognitionDenied() {
            deniedHints.append("语音识别")
        }
        if deniedHints.isEmpty { return nil }
        return "「\(deniedHints.joined(separator: "、"))」此前被拒绝，请点击对应胶囊前往系统设置开启。"
    }

    public func relaunchApp() {
        let appURL = Bundle.main.bundleURL
        let pid = ProcessInfo.processInfo.processIdentifier
        let quotedPath = appURL.path.replacingOccurrences(of: "'", with: "'\\''")
        let cmd = "sleep 0.45; while kill -0 \(pid) 2>/dev/null; do sleep 0.1; done; open -n '\(quotedPath)'"
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", cmd]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try? proc.run()
        NSApp?.terminate(nil)
    }

    // MARK: - Microphone

    public func hasMicrophoneAccess() -> Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    public func isMicrophoneDenied() -> Bool {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        return status == .denied || status == .restricted
    }

    public func requestMicrophoneAccess() async -> Bool {
        if let pendingMicrophoneRequest {
            return await pendingMicrophoneRequest.value
        }
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        switch status {
        case .authorized:
            return true
        case .notDetermined:
            NSApp?.activate()
            let task = Task<Bool, Never> {
                await Self.requestMicrophoneAccessNonisolated()
            }
            pendingMicrophoneRequest = task
            let granted = await task.value
            pendingMicrophoneRequest = nil
            DiagnosticLogger.app.info("Meeting Microphone request returned granted=\(granted)")
            return granted
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    private nonisolated static func requestMicrophoneAccessNonisolated() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }

    public func openMicrophonePreferences() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Speech Recognition

    public func hasSpeechRecognitionAccess() -> Bool {
        SFSpeechRecognizer.authorizationStatus() == .authorized
    }

    public func isSpeechRecognitionDenied() -> Bool {
        let sp = SFSpeechRecognizer.authorizationStatus()
        return sp == .denied || sp == .restricted
    }

    public func requestSpeechRecognitionAccess() async -> Bool {
        if let pendingSpeechRequest {
            return await pendingSpeechRequest.value
        }
        let status = SFSpeechRecognizer.authorizationStatus()
        switch status {
        case .authorized:
            return true
        case .notDetermined:
            NSApp?.activate()
            let task = Task<Bool, Never> {
                let newStatus = await Self.requestSpeechAuthorizationNonisolated()
                return newStatus == .authorized
            }
            pendingSpeechRequest = task
            let granted = await task.value
            pendingSpeechRequest = nil
            DiagnosticLogger.app.info("Meeting Speech request returned granted=\(granted)")
            return granted
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    private nonisolated static func requestSpeechAuthorizationNonisolated() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            let resumed = OSAllocatedUnfairLock(initialState: false)
            SFSpeechRecognizer.requestAuthorization { authStatus in
                let shouldResume = resumed.withLock { flag -> Bool in
                    guard !flag else { return false }
                    flag = true
                    return true
                }
                if shouldResume {
                    continuation.resume(returning: authStatus)
                }
            }
        }
    }

    public func openSpeechRecognitionPreferences() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition") else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Apple Calendar (Optional Read-Only)

    public func hasCalendarAccess() -> Bool {
        EKEventStore.authorizationStatus(for: .event) == .fullAccess
    }

    public func isCalendarDenied() -> Bool {
        let status = EKEventStore.authorizationStatus(for: .event)
        return status == .denied || status == .restricted
    }

    public func requestCalendarAccess() async -> Bool {
        if let pendingCalendarRequest {
            return await pendingCalendarRequest.value
        }
        let status = EKEventStore.authorizationStatus(for: .event)
        switch status {
        case .fullAccess:
            return true
        case .notDetermined, .writeOnly:
            NSApp?.activate()
            let task = Task<Bool, Never> {
                await Self.requestCalendarFullAccessNonisolated()
            }
            pendingCalendarRequest = task
            let granted = await task.value
            pendingCalendarRequest = nil
            DiagnosticLogger.app.info("Meeting Calendar request returned granted=\(granted)")
            return granted
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    private nonisolated static func requestCalendarFullAccessNonisolated() async -> Bool {
        let store = EKEventStore()
        return (try? await store.requestFullAccessToEvents()) ?? false
    }

    public func openCalendarPreferences() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") else { return }
        NSWorkspace.shared.open(url)
    }

    public func revealAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }
}
