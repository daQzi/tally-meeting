import AppKit
@preconcurrency import AVFoundation
import CoreAudio
import TallyMeetingCore
import TallySharedUI
import Foundation

public struct AudioDeviceInfo: Identifiable, Hashable, Sendable {
    public let deviceID: AudioDeviceID
    public let uid: String
    public let name: String
    public let isInput: Bool
    public let isDefault: Bool

    public var id: String { uid }
}

public enum AudioDeviceCatalog {
    public static func listInputDevices() -> [AudioDeviceInfo] {
        enumerateDevices(wantInput: true)
    }

    public static func listOutputDevices() -> [AudioDeviceInfo] {
        enumerateDevices(wantInput: false)
    }

    public static func deviceID(forUID uid: String) -> AudioDeviceID? {
        let trimmed = uid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return listInputDevices().first(where: { $0.uid == trimmed })?.deviceID
    }

    private static func enumerateDevices(wantInput: Bool) -> [AudioDeviceInfo] {
        let defaultID = defaultDeviceID(isInput: wantInput)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize
        ) == noErr, dataSize > 0 else {
            return []
        }

        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize,
            &deviceIDs
        ) == noErr else {
            return []
        }

        let scope = wantInput ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput
        var results: [AudioDeviceInfo] = []
        for devID in deviceIDs {
            guard channelCount(deviceID: devID, scope: scope) > 0,
                  let name = stringProperty(deviceID: devID, selector: kAudioDevicePropertyDeviceNameCFString),
                  let uid = stringProperty(deviceID: devID, selector: kAudioDevicePropertyDeviceUID)
            else {
                continue
            }
            results.append(AudioDeviceInfo(
                deviceID: devID,
                uid: uid,
                name: name,
                isInput: wantInput,
                isDefault: devID == defaultID
            ))
        }
        return results
    }

    private static func defaultDeviceID(isInput: Bool) -> AudioDeviceID {
        var address = AudioObjectPropertyAddress(
            mSelector: isInput ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        _ = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID)
        return deviceID
    }

    private static func channelCount(deviceID: AudioDeviceID, scope: AudioObjectPropertyScope) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr, size > 0 else {
            return 0
        }
        let rawPtr = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawPtr.deallocate() }
        let listPtr = rawPtr.assumingMemoryBound(to: AudioBufferList.self)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, listPtr) == noErr else {
            return 0
        }
        let buffers = UnsafeMutableAudioBufferListPointer(listPtr)
        return buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func stringProperty(deviceID: AudioDeviceID, selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfStr: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &cfStr) == noErr,
              let retained = cfStr?.takeRetainedValue()
        else {
            return nil
        }
        return retained as String
    }
}

/// 设置页双轨声卡实时电平自检监视器（开启测试时短时运行，停止或离页即销毁零唤醒）
@Observable
@MainActor
public final class AudioLevelTestMonitor {
    public private(set) var isTesting: Bool = false
    public private(set) var inputLevel: Float = 0.0
    public private(set) var systemAudioLevel: Float = 0.0
    public private(set) var statusMessage: String?

    private var micPeak: Float = 0
    private var systemPeak: Float = 0
    private(set) var signalVerified = false
    private var test: Task<Void, Never>?
    private var generation = 0

    public init() {}

    /// This short-lived tap has no recorder, transcriber or network destination.
    func start(config: ListenSettingsConfig, permissions: MeetingPermissionManager) {
        stop()
        guard !config.ambientNoAudioMode else { return }
        guard (!config.requiresMicrophone || permissions.hasMicrophoneAccess()),
              (!config.requiresSystemAudio || permissions.hasScreenRecordingAccess()) else {
            statusMessage = L10n.tr("record.permission", default: "Check audio permissions")
            return
        }
        let capture = ListenAudioCaptureService()
        let id = generation
        capture.onStatusError = { [weak self] message in
            Task { @MainActor [weak self] in
                guard let self, self.generation == id else { return }
                self.stop()
                self.statusMessage = message
            }
        }
        capture.onMicPCM = { [weak self] chunk in
            let level = min(1, chunk.rms * 11)
            Task { @MainActor [weak self] in
                guard self?.generation == id else { return }
                self?.inputLevel = level
                if let self { self.micPeak = max(self.micPeak, level) }
            }
        }
        capture.onWindowPCM = { [weak self] chunk in
            let level = min(1, chunk.rms * 11)
            Task { @MainActor [weak self] in
                guard self?.generation == id else { return }
                self?.systemAudioLevel = level
                if let self { self.systemPeak = max(self.systemPeak, level) }
            }
        }
        isTesting = true
        test = Task { @MainActor [weak self] in
            var failure: String?
            do {
                try Task.checkCancellation()
                if config.requiresSystemAudio {
                    try await capture.startWindowAudioCapture(bundleID: "", pid: nil, displayID: nil, standalone: true)
                }
                try Task.checkCancellation()
                if config.requiresMicrophone {
                    try capture.startMicrophoneCapture(preferredDeviceUID: config.preferredMicDeviceUID)
                }
                try await Task.sleep(for: .seconds(5))
            } catch is CancellationError {
                // Leaving the pane or switching sources stops the test without starting a recording.
            } catch {
                failure = error.localizedDescription
            }
            await capture.stopAll()
            guard let self, self.generation == id else { return }
            let missing = config.missingTestSignals(microphone: self.micPeak, system: self.systemPeak)
            self.stop()
            if let failure {
                self.statusMessage = failure
            } else if missing.isEmpty {
                self.signalVerified = true
                self.statusMessage = L10n.tr("setup.signal", default: "Sound detected on all selected inputs")
            } else {
                self.statusMessage = missing.map(\.title).joined(separator: " · ") + " — " +
                    L10n.tr("setup.silent", default: "No sound detected. Check the source and retry.")
            }
        }
    }

    public func stop() {
        generation &+= 1
        test?.cancel()
        test = nil
        isTesting = false
        micPeak = 0
        systemPeak = 0
        signalVerified = false
        inputLevel = 0
        systemAudioLevel = 0
        statusMessage = nil
    }
}
