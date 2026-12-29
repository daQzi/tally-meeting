import CoreAudio
import Foundation
import TallyMeetingCore

/// Inspect the audio server's process metadata, without opening or sampling an audio stream.
enum MeetingInputMonitor {
    private static let system = AudioObjectID(kAudioObjectSystemObject)

    static func read() -> MeetingInputSample? {
        guard let processes = objects(kAudioHardwarePropertyProcessObjectList),
              let devices = objects(kAudioHardwarePropertyDevices),
              let microphone = number(system, kAudioHardwarePropertyDefaultInputDevice),
              microphone != kAudioObjectUnknown else { return nil }
        var apps = Set<MeetingCallApp>()
        for process in processes {
            guard let running = number(process, kAudioProcessPropertyIsRunningInput) else { return nil }
            guard running != 0 else { continue }
            guard let pid = number(process, kAudioProcessPropertyPID) else { return nil }
            guard pid != UInt32(ProcessInfo.processInfo.processIdentifier) else { continue }
            var property = address(kAudioProcessPropertyBundleID)
            var value: Unmanaged<CFString>?
            var size = UInt32(MemoryLayout.size(ofValue: value))
            guard AudioObjectGetPropertyData(process, &property, 0, nil, &size, &value) == noErr else { return nil }
            guard let bundle = value?.takeRetainedValue() as String?,
                  let app = MeetingCallApp.resolve(bundleID: bundle) else { continue }
            apps.insert(app)
        }
        return MeetingInputSample(apps: apps, devices: [microphone] + devices.sorted())
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    private static func number(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var property = address(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(object, &property, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private static func objects(_ selector: AudioObjectPropertySelector) -> [AudioObjectID]? {
        var property = address(selector)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &property, 0, nil, &size) == noErr else { return nil }
        guard size > 0 else { return [] }
        let width = MemoryLayout<AudioObjectID>.stride
        var result = [AudioObjectID](repeating: 0, count: Int(size) / width)
        let status = result.withUnsafeMutableBytes { raw in
            AudioObjectGetPropertyData(system, &property, 0, nil, &size, raw.baseAddress!)
        }
        guard status == noErr else { return nil }
        return Array(result.prefix(Int(size) / width))
    }
}
