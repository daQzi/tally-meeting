import Foundation
import TallyMeetingCore
import Testing

@Suite("Meeting recording lifecycle")
struct RecordingSegmentsTests {
    @Test("A silent second track never passes the dual-input test")
    func testSignals() {
        var cfg = ListenSettingsConfig(micDualTrackEnabled: true)
        #expect(cfg.missingTestSignals(microphone: 0.4, system: 0) == [.system])
        #expect(cfg.missingTestSignals(microphone: 0, system: 0.4) == [.microphone])
        #expect(cfg.missingTestSignals(microphone: 0.4, system: 0.4).isEmpty)
        cfg.audioSource = .system
        #expect(cfg.missingTestSignals(microphone: 0, system: 0.5).isEmpty)
        cfg.audioSource = .microphone
        #expect(cfg.missingTestSignals(microphone: 0.3, system: 0).isEmpty)
        #expect(cfg.missingTestSignals(microphone: .nan, system: 1) == [.microphone])
    }

    @Test("Permission requests follow the actual input paths")
    func permissions() {
        var config = ListenSettingsConfig()
        config.ambientNoAudioMode = false
        config.micDualTrackEnabled = false
        config.sttEngine = .localONNX
        #expect(config.requiresSystemAudio && !config.requiresMicrophone && !config.requiresAppleSpeech)
        config.micDualTrackEnabled = true
        config.sttEngine = .appleNative
        #expect(config.requiresMicrophone && config.requiresAppleSpeech)
        config.ambientNoAudioMode = true
        #expect(!config.requiresSystemAudio && !config.requiresMicrophone && !config.requiresAppleSpeech)
    }

    @Test("Existing source choices survive migration and microphone-only never requests screen capture")
    func inputMigration() throws {
        var cfg = try JSONDecoder().decode(ListenSettingsConfig.self, from: Data(#"{"micDualTrackEnabled":false}"#.utf8))
        #expect(cfg.audioSource == .system)
        cfg.audioSource = .microphone
        cfg.sttEngine = .localONNX
        var saved = try JSONDecoder().decode(ListenSettingsConfig.self, from: JSONEncoder().encode(cfg))
        #expect(saved.audioSource == .microphone)
        #expect(saved.requiresMicrophone && !saved.requiresSystemAudio && !saved.requiresAppleSpeech)
        saved.sttEngine = .appleNative
        #expect(saved.requiresAppleSpeech && !saved.requiresSystemAudio)
        saved.audioSource = .both
        #expect(saved.requiresMicrophone && saved.requiresSystemAudio)
        saved.audioSource = .system
        #expect(!saved.requiresMicrophone && saved.requiresSystemAudio)
        saved.ambientNoAudioMode = true
        #expect(!saved.requiresSystemAudio && !saved.requiresAppleSpeech)
    }

    @Test("Legacy anchors recover all parts, seek across boundaries and only delete owned recordings")
    func legacySegments() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: dir) }
        let id = UUID().uuidString
        let original = dir.appendingPathComponent(id + ".wav")
        let earlier = dir.appendingPathComponent(id + "-1739000000.m4a")
        let latest = dir.appendingPathComponent(id + "-1739000001234567.m4a")
        let other = dir.appendingPathComponent(UUID().uuidString + ".m4a")
        let unrelated = dir.appendingPathComponent(id + ".txt")
        try Data().write(to: original)
        #expect(try RecordingSegments.files(path: original.path, directory: dir).map(\.lastPathComponent) == [original.lastPathComponent])
        for file in [latest, other, earlier, unrelated] { try Data().write(to: file) }
        let parts = try RecordingSegments.files(path: earlier.path, directory: dir)
        #expect(parts.map(\.lastPathComponent) == [original, earlier, latest].map(\.lastPathComponent))
        #expect(RecordingSegments.position(seconds: 10, durations: [10, 9, 3])?.index == 1)
        #expect(RecordingSegments.position(seconds: 21, durations: [10, 9, 3])?.time == 2)
        #expect(throws: CocoaError.self) { try RecordingSegments.remove(path: other.path, sessionID: id, directory: dir) }
        try RecordingSegments.remove(path: latest.path, sessionID: id, directory: dir)
        try RecordingSegments.remove(path: latest.path, sessionID: id, directory: dir)
        #expect([original, earlier, latest].allSatisfy { !fm.fileExists(atPath: $0.path) })
        #expect(fm.fileExists(atPath: other.path) && fm.fileExists(atPath: unrelated.path))
    }
}
