import Foundation

/// Samples arrive as 16 kHz mono PCM. Keep original capture offsets across silence and track gaps.
public struct RealtimeAudioGate: Sendable {
    public struct Packet: Sendable {
        public let sequence: UInt64
        public let captureOffsetMS: UInt64
        public let bytes: Data
    }
    public enum Event: Sendable {
        case audio(Packet)
        case commit
    }
    private struct Frame: Sendable {
        let offset: Int
        let samples: [Float]
    }
    private var preRoll: [Frame] = []
    private var buffer: [Float] = []
    private var position: Int = 0
    private var nextSequence: UInt64 = 1
    private var speaking = false
    private var quiet = 0

    public init() {}

    public mutating func append(_ samples: [Float], elapsedMS: Int) -> [Event] {
        var result: [Event] = []
        let start = max(0, elapsedMS * 16 - samples.count)
        if start > position + buffer.count + 1600 {
            result = finish()
            position = start
        }
        buffer.append(contentsOf: samples)
        while buffer.count >= 1600 {
            result += process(Array(buffer.prefix(1600)))
            buffer.removeFirst(1600)
        }
        return result
    }

    public mutating func finish() -> [Event] {
        let tail = buffer
        buffer.removeAll(keepingCapacity: true)
        var events = tail.isEmpty ? [] : process(tail)
        if speaking { events.append(.commit) }
        speaking = false
        quiet = 0
        preRoll.removeAll()
        return events
    }

    private mutating func process(_ samples: [Float]) -> [Event] {
        let frame = Frame(offset: position, samples: samples)
        position += samples.count
        let power = samples.reduce(Float(0)) { $0 + $1 * $1 } / Float(samples.count)
        let voice = power > 0.004 * 0.004
        if !speaking && !voice {
            preRoll.append(frame)
            if preRoll.count > 3 { preRoll.removeFirst() }
            return []
        }
        speaking = true
        quiet = voice ? 0 : quiet + samples.count
        var events = (preRoll + [frame]).map { part -> Event in
            let sequence = nextSequence
            nextSequence += 1
            let offset = UInt64(part.offset / 16)
            var bytes = Data()
            withUnsafeBytes(of: sequence.bigEndian) { bytes.append(contentsOf: $0) }
            withUnsafeBytes(of: offset.bigEndian) { bytes.append(contentsOf: $0) }
            bytes.append(PCM16WAVEncoder.encodeMono16BitWAV(samples: part.samples).dropFirst(44))
            return .audio(Packet(sequence: sequence, captureOffsetMS: offset, bytes: bytes))
        }
        preRoll.removeAll(keepingCapacity: true)
        if quiet >= 19_200 {
            speaking = false
            quiet = 0
            events.append(.commit)
        }
        return events
    }
}
