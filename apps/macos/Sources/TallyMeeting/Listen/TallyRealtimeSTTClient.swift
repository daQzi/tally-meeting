import Foundation
import TallyMeetingCore
import TallySharedCore

/// A serial writer and a parallel reader per track. The capture callback never waits on I/O.
final class TallyRealtimeSTTClient: Sendable {
    typealias Transcript = @MainActor @Sendable (TranscriptSpeaker, String, Double, Bool) -> Void
    typealias Failure = @MainActor @Sendable (String) -> Void
    typealias Usage = @MainActor @Sendable (Int, Bool) -> Void
    private let tracks: [TranscriptSpeaker: Track]

    init(token: String, language: String, terms: [String], usage: @escaping Usage, transcript: @escaping Transcript, failure: @escaping Failure) {
        let meeting = UUID().uuidString
        var result: [TranscriptSpeaker: Track] = [:]
        for speaker in [TranscriptSpeaker.window, .mic] {
            result[speaker] = Track(token: token, meeting: meeting, speaker: speaker, language: language,
                                    terms: terms, usage: usage, transcript: transcript, failure: failure)
        }
        tracks = result
    }

    func append(_ samples: [Float], speaker: TranscriptSpeaker, elapsedMS: Int) {
        tracks[speaker]?.append(samples, elapsedMS: elapsedMS)
    }

    func finish() async {
        for track in tracks.values { track.end() }
        for track in tracks.values { await track.writer.value }
    }

    func cancel() {
        for track in tracks.values { track.cancel() }
    }

    private final class Track: Sendable {
        let input: AsyncStream<RealtimeAudioGate.Event>.Continuation
        let writer: Task<Void, Never>
        private let connection: Connection
        private let gate = NSLock()
        private nonisolated(unsafe) var vad = RealtimeAudioGate()

        init(token: String, meeting: String, speaker: TranscriptSpeaker, language: String, terms: [String],
             usage: @escaping Usage, transcript: @escaping Transcript, failure: @escaping Failure) {
            let (stream, input) = AsyncStream<RealtimeAudioGate.Event>.makeStream(bufferingPolicy: .bufferingOldest(100))
            self.input = input
            let channel = Connection(token: token, meeting: meeting, speaker: speaker, language: language,
                                     terms: terms, usage: usage, transcript: transcript, failure: failure)
            self.connection = channel
            writer = Task {
                do {
                    for await event in stream {
                        try Task.checkCancellation()
                        try await channel.push(event)
                    }
                    try Task.checkCancellation()
                    try await channel.finish()
                } catch {
                    if !Task.isCancelled { await channel.fail() }
                }
                await channel.close()
            }
        }

        func append(_ samples: [Float], elapsedMS: Int) {
            gate.withLock {
                for event in vad.append(samples, elapsedMS: elapsedMS) {
                    if case .dropped = input.yield(event) { Task { await connection.fail() } }
                }
            }
        }

        func end() {
            gate.withLock {
                for event in vad.finish() { input.yield(event) }
                input.finish()
            }
        }

        func cancel() {
            writer.cancel()
            input.finish()
            Task { await connection.close() }
        }
    }

    private actor Connection {
        let token: String
        let meeting: String
        let speaker: TranscriptSpeaker
        let language: String
        let terms: [String]
        let transcript: Transcript
        let usage: Usage
        let failure: Failure
        private var socket: URLSessionWebSocketTask?
        private var reader: Task<Void, Never>?
        private var pending: [RealtimeAudioGate.Packet] = []
        private var finalized: Set<String> = []
        private var ack: UInt64 = 0
        private var closed = false
        private var finished = false

        init(token: String, meeting: String, speaker: TranscriptSpeaker, language: String, terms: [String],
             usage: @escaping Usage, transcript: @escaping Transcript, failure: @escaping Failure) {
            self.token = token
            self.meeting = meeting
            self.speaker = speaker
            self.language = language
            self.terms = terms
            self.transcript = transcript
            self.usage = usage
            self.failure = failure
        }

        func push(_ event: RealtimeAudioGate.Event) async throws {
            if case .audio(let packet) = event {
                guard pending.count < 100 else { throw URLError(.timedOut) }
                pending.append(packet)
            }
            for attempt in 0...2 {
                try Task.checkCancellation()
                guard !closed else { throw CancellationError() }
                do {
                    if let socket {
                        switch event {
                        case .audio(let packet): try await socket.send(.data(packet.bytes))
                        case .commit: try await socket.send(.string(#"{"type":"session.commit"}"#))
                        }
                    } else if !pending.isEmpty {
                        try await openAndReplay()
                    }
                    return
                } catch {
                    disconnect()
                    guard !closed, attempt < 2 else { throw error }
                    try await Task.sleep(for: .milliseconds(300 * (attempt + 1)))
                }
            }
        }

        private func openAndReplay() async throws {
            var req = try MeetingCloudTransport.request("audio/realtime", token: token)
            req.timeoutInterval = 10
            let channel = MeetingCloudTransport.session.webSocketTask(with: req)
            socket = channel
            channel.resume()
            let track = speaker == .window ? "window" : "mic"
            let start: [String: Any] = ["type": "session.start", "meeting_id": meeting, "track_id": track,
                                        "speaker_track": track, "model": "tally-stt-realtime", "encoding": "pcm_s16le",
                                        "sample_rate": 16000, "channels": 1, "language": language, "hotwords": Array(terms.prefix(40))]
            let text = try JSONSerialization.data(withJSONObject: start)
            try await channel.send(.string(String(decoding: text, as: UTF8.self)))
            let timeout = Task {
                do { try await Task.sleep(for: .seconds(12)) } catch { return }
                channel.cancel(with: .goingAway, reason: nil)
            }
            defer { timeout.cancel() }
            let ready = try await receive(channel)
            guard !closed, ready.type == "session.ready", ready.acked_sequence ?? 0 >= ack else {
                await fail(ready.code)
                throw URLError(.badServerResponse)
            }
            acknowledge(ready)
            reader = Task { [weak self] in await self?.read(channel) }
            for packet in pending {
                try Task.checkCancellation()
                try await channel.send(.data(packet.bytes))
            }
        }

        private struct Event: Decodable {
            let type: String
            let acked_sequence: UInt64?
            let code: String?
            let utterance_id: String?
            let text: String?
            let start_ms: Double?
            let remaining_credits: Int?
            let daily_warning: Bool?
        }

        private func receive(_ channel: URLSessionWebSocketTask) async throws -> Event {
            let data: Data
            switch try await channel.receive() {
            case .string(let line): data = Data(line.utf8)
            case .data(let raw): data = raw
            @unknown default: throw URLError(.cannotDecodeContentData)
            }
            return try JSONDecoder().decode(Event.self, from: data)
        }

        private func acknowledge(_ event: Event) {
            guard let confirmed = event.acked_sequence, confirmed >= ack else { return }
            ack = confirmed
            pending.removeAll { $0.sequence <= ack }
        }

        private func read(_ channel: URLSessionWebSocketTask) async {
            do {
                while !closed && !Task.isCancelled {
                    let event = try await receive(channel)
                    guard channel === socket else { return }
                    switch event.type {
                    case "audio.ack": acknowledge(event)
                    case "usage.update":
                        if let remaining = event.remaining_credits { await usage(remaining, event.daily_warning ?? false) }
                    case "transcript.partial", "transcript.final":
                        guard let text = event.text, !text.isEmpty, let start = event.start_ms, start >= 0 else { continue }
                        let final = event.type == "transcript.final"
                        if final, let id = event.utterance_id, !finalized.insert(id).inserted { continue }
                        await transcript(speaker, text, start / 1000, final)
                    case "session.finished": finished = true; return
                    case "error":
                        if event.code == "idle_timeout" && pending.isEmpty { disconnect(); return }
                        await fail(event.code)
                        return
                    default: break
                    }
                }
            } catch {
                if socket === channel { disconnect() }
            }
        }

        func finish() async throws {
            if socket == nil && !pending.isEmpty && !closed { try await openAndReplay() }
            guard let channel = socket else { return }
            try await channel.send(.string(#"{"type":"session.finish"}"#))
            let deadline = ContinuousClock.now + .seconds(10)
            while !finished && !closed && channel === socket && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }
            guard finished else { throw URLError(.timedOut) }
        }

        func fail(_ code: String? = nil) async {
            guard !closed else { return }
            close()
            await failure(code == "quota_exceeded"
                          ? L10n.tr("managed.exhausted", default: "No credits left")
                          : L10n.tr("managed.unavailable", default: "Cloud service unavailable"))
        }

        private func disconnect() {
            reader?.cancel()
            reader = nil
            socket?.cancel(with: .goingAway, reason: nil)
            socket = nil
        }

        func close() {
            closed = true
            disconnect()
            pending.removeAll()
        }
    }
}
