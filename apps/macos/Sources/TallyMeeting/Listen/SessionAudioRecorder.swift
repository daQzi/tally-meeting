@preconcurrency import AVFoundation
import Foundation
import TallyMeetingCore

/// 线程安全双声道 AAC `.m4a` 流式录音落盘器（左声道 = 系统/对方声音，右声道 = 麦克风/我方声音）。
/// - 16kHz Stereo AAC ~64kbps，每小时仅约 22–28 MB；
/// - 音频热路径仅追加内存队列并投递后台串行队列落盘，绝不阻塞采集或 UI；
/// - 支持单场仅删录音保留纪要、按保留天数自动清理，以及预计算双轨波形峰值用于播放器零延迟绘制。
public final class SessionAudioRecorder: @unchecked Sendable {
    public struct DualTrackWaveform: Sendable, Equatable {
        public let durationSeconds: TimeInterval
        public let leftPeaks: [Float]   // 系统音（对方）
        public let rightPeaks: [Float]  // 麦克风（我）

        public init(durationSeconds: TimeInterval, leftPeaks: [Float], rightPeaks: [Float]) {
            self.durationSeconds = durationSeconds
            self.leftPeaks = leftPeaks
            self.rightPeaks = rightPeaks
        }
    }

    private let ioQueue = DispatchQueue(label: "app.tally.meeting.recorder", qos: .utility)
    private let lock = NSLock()
    private var audioFile: AVAudioFile?
    private var stereoFormat: AVAudioFormat?
    private var leftQueue: [Float] = []
    private var rightQueue: [Float] = []
    private var micEnabled = false
    private var isActive = false
    public private(set) var currentFileURL: URL?

    public init() {}

    public static func recordingsDirectoryURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        let dir = base
            .appendingPathComponent(MeetingEdition.storage, isDirectory: true)
            .appendingPathComponent("recordings", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public static func recordingURL(for sessionID: String) -> URL {
        recordingsDirectoryURL().appendingPathComponent("\(sessionID).m4a", isDirectory: false)
    }

    @discardableResult
    public func start(sessionID: String, micEnabled: Bool, appendSuffixIfExists: Bool = false) throws -> URL {
        stop()
        var targetURL = Self.recordingURL(for: sessionID)
        guard UUID(uuidString: sessionID) != nil else { throw CocoaError(.fileWriteInvalidFileName) }
        if appendSuffixIfExists || FileManager.default.fileExists(atPath: targetURL.path) {
            var stamp = Int(Date().timeIntervalSince1970 * 1_000_000)
            repeat {
                targetURL = Self.recordingsDirectoryURL().appendingPathComponent("\(sessionID)-\(stamp).m4a", isDirectory: false)
                stamp += 1
            } while FileManager.default.fileExists(atPath: targetURL.path)
        }

        let processingFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16_000,
            channels: 2,
            interleaved: false
        )!
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 64_000
        ]
        let file = try AVAudioFile(
            forWriting: targetURL,
            settings: settings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )

        lock.withLock {
            self.audioFile = file
            self.stereoFormat = processingFormat
            self.leftQueue.removeAll(keepingCapacity: true)
            self.rightQueue.removeAll(keepingCapacity: true)
            self.micEnabled = micEnabled
            self.currentFileURL = targetURL
            self.isActive = true
        }
        return targetURL
    }

    public func setMicEnabled(_ enabled: Bool) {
        lock.withLock {
            self.micEnabled = enabled
        }
    }

    public func append(samples: [Float], isMic: Bool) {
        guard !samples.isEmpty else { return }
        ioQueue.async { [weak self] in
            self?.ingestOnIOQueue(samples: samples, isMic: isMic)
        }
    }

    @discardableResult
    public func stop() -> URL? {
        var finishedURL: URL?
        ioQueue.sync {
            let file: AVAudioFile? = lock.withLock {
                guard isActive else { return nil }
                isActive = false
                finishedURL = currentFileURL
                return audioFile
            }
            if let file {
                drainOnIOQueue(file: file, flushAll: true)
            }
            lock.withLock {
                audioFile = nil
                stereoFormat = nil
                leftQueue.removeAll(keepingCapacity: false)
                rightQueue.removeAll(keepingCapacity: false)
            }
        }
        return finishedURL
    }

    /// 按保留天数清理过期的本地录音文件（retentionDays <= 0 表示永不自动清理）
    public static func pruneExpiredRecordings(retentionDays: Int) {
        guard retentionDays > 0 else { return }
        let dir = recordingsDirectoryURL()
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let cutoff = Date().addingTimeInterval(-Double(retentionDays) * 86_400)
        for url in files {
            guard let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey]),
                  let modified = vals.contentModificationDate,
                  modified < cutoff else { continue }
            try? fm.removeItem(at: url)
        }
    }

    /// 快速扫描本地音频文件并生成双轨归一化波形峰值数组（供 Flight Deck 24pt 波形条绘制）
    public static func extractDualTrackWaveform(from url: URL, barCount: Int = 96) async -> DualTrackWaveform? {
        await Task.detached(priority: .utility) {
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            guard let file = try? AVAudioFile(forReading: url) else { return nil }
            let totalFrames = Int(file.length)
            let sampleRate = max(1.0, file.processingFormat.sampleRate)
            let duration = Double(totalFrames) / sampleRate
            guard totalFrames > 0, barCount > 0 else {
                return DualTrackWaveform(durationSeconds: duration, leftPeaks: [], rightPeaks: [])
            }

            let channelCount = Int(file.processingFormat.channelCount)
            let chunkFrames: AVAudioFrameCount = 16_384
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunkFrames) else {
                return nil
            }

            var leftBuckets = [Float](repeating: 0, count: barCount)
            var rightBuckets = [Float](repeating: 0, count: barCount)
            var frameCursor = 0

            while frameCursor < totalFrames {
                buffer.frameLength = 0
                do {
                    try file.read(into: buffer, frameCount: chunkFrames)
                } catch {
                    break
                }
                let count = Int(buffer.frameLength)
                guard count > 0, let floatData = buffer.floatChannelData else { break }
                let leftPtr = floatData[0]
                let rightPtr = channelCount > 1 ? floatData[1] : nil
                let strideStep = max(1, count / 128)

                var i = 0
                while i < count {
                    let globalFrame = frameCursor + i
                    let bucket = min(barCount - 1, Int(Double(globalFrame) / Double(totalFrames) * Double(barCount)))
                    let lVal = abs(leftPtr[i])
                    if lVal > leftBuckets[bucket] { leftBuckets[bucket] = lVal }
                    if let rightPtr {
                        let rVal = abs(rightPtr[i])
                        if rVal > rightBuckets[bucket] { rightBuckets[bucket] = rVal }
                    }
                    i += strideStep
                }
                frameCursor += count
            }

            let peakMax = max(0.05, max(leftBuckets.max() ?? 0.05, rightBuckets.max() ?? 0.05))
            let normLeft = leftBuckets.map { min(1.0, $0 / peakMax) }
            let normRight = rightBuckets.map { min(1.0, $0 / peakMax) }
            return DualTrackWaveform(durationSeconds: duration, leftPeaks: normLeft, rightPeaks: normRight)
        }.value
    }

    // MARK: - Private IO Queue Helpers

    private func ingestOnIOQueue(samples: [Float], isMic: Bool) {
        let file: AVAudioFile? = lock.withLock {
            guard isActive, let file = audioFile else { return nil }
            if isMic {
                rightQueue.append(contentsOf: samples)
            } else {
                leftQueue.append(contentsOf: samples)
            }
            return file
        }
        guard let file else { return }
        drainOnIOQueue(file: file, flushAll: false)
    }

    private func drainOnIOQueue(file: AVAudioFile, flushAll: Bool) {
        let extracted: (left: [Float], right: [Float], format: AVAudioFormat)? = lock.withLock {
            guard let fmt = stereoFormat else { return nil }
            var count: Int
            if flushAll {
                count = max(leftQueue.count, rightQueue.count)
            } else if micEnabled {
                count = min(leftQueue.count, rightQueue.count)
                // 防止单边静音停包导致另一边无限积压（超过 1 秒即主动补零落盘）
                if abs(leftQueue.count - rightQueue.count) > 16_000 {
                    count = max(leftQueue.count, rightQueue.count) - 8_000
                }
            } else {
                count = leftQueue.count
            }
            guard count >= (flushAll ? 1 : 2048) else { return nil }

            let takeL = min(count, leftQueue.count)
            let takeR = min(count, rightQueue.count)
            var lSlice = Array(leftQueue.prefix(takeL))
            var rSlice = Array(rightQueue.prefix(takeR))
            if takeL > 0 { leftQueue.removeFirst(takeL) }
            if takeR > 0 { rightQueue.removeFirst(takeR) }
            if lSlice.count < count { lSlice.append(contentsOf: repeatElement(0, count: count - lSlice.count)) }
            if rSlice.count < count { rSlice.append(contentsOf: repeatElement(0, count: count - rSlice.count)) }
            return (lSlice, rSlice, fmt)
        }

        guard let extracted, !extracted.left.isEmpty else { return }
        let frameCount = AVAudioFrameCount(extracted.left.count)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: extracted.format, frameCapacity: frameCount),
              let channelData = buffer.floatChannelData else { return }
        buffer.frameLength = frameCount
        extracted.left.withUnsafeBufferPointer { src in
            if let base = src.baseAddress {
                channelData[0].update(from: base, count: extracted.left.count)
            }
        }
        extracted.right.withUnsafeBufferPointer { src in
            if let base = src.baseAddress {
                channelData[1].update(from: base, count: extracted.right.count)
            }
        }
        try? file.write(from: buffer)
    }
}
