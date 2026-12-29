@preconcurrency import AVFoundation
import Foundation
import TallyMeetingCore
import TallySharedCore

/// 离线音视频导入（`.wav`/`.mp3`/`.m4a`/`.mp4`/`.flac`/`.aac`）与事后高精度重转写管线：
/// - 通过原生 `AVAssetReader` 解码并重采样为 16kHz Float32 PCM（保留双声道左右轨：左=系统音，右=麦克风）；
/// - 自动按 `AdaptiveSpeechSegmenter` 切分语段并送入已选本地 ONNX 模型或云端 Whisper 批处理识别。
public enum RecordingImportService {
    public struct DecodedTracks: Sendable {
        public let leftSystemSamples: [Float]
        public let rightMicSamples: [Float]
        public let isDualTrack: Bool
        public let durationSeconds: TimeInterval
    }

    /// 读取任意原生支持的音视频文件并解码为 16kHz Float32 PCM
    public static func decodeAudioFileTo16kPCM(url: URL) async throws -> DecodedTracks {
        try await Task.detached(priority: .userInitiated) {
            let asset = AVURLAsset(url: url)
            let audioTracks = try await asset.loadTracks(withMediaType: .audio)
            guard let track = audioTracks.first else {
                throw NSError(
                    domain: "app.tally.import",
                    code: -1,
                    userInfo: [NSLocalizedDescriptionKey: "文件中未检测到可用音轨。"]
                )
            }

            let formatDescs = try await track.load(.formatDescriptions)
            var sourceChannels = 1
            if let firstDesc = formatDescs.first,
               let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(firstDesc) {
                sourceChannels = max(1, Int(asbd.pointee.mChannelsPerFrame))
            }
            let targetChannels = sourceChannels >= 2 ? 2 : 1

            let reader = try AVAssetReader(asset: asset)
            let outputSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 16_000,
                AVNumberOfChannelsKey: targetChannels,
                AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false
            ]
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: outputSettings)
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else {
                throw NSError(
                    domain: "app.tally.import",
                    code: -2,
                    userInfo: [NSLocalizedDescriptionKey: "无法初始化音轨解码器。"]
                )
            }
            reader.add(output)
            guard reader.startReading() else {
                throw reader.error ?? NSError(
                    domain: "app.tally.import",
                    code: -3,
                    userInfo: [NSLocalizedDescriptionKey: "开始解码音频文件失败。"]
                )
            }

            var left: [Float] = []
            var right: [Float] = []
            while let sampleBuffer = output.copyNextSampleBuffer() {
                defer { CMSampleBufferInvalidate(sampleBuffer) }
                guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { continue }
                var lengthAtOffset = 0
                var totalLength = 0
                var rawPtr: UnsafeMutablePointer<CChar>?
                let status = CMBlockBufferGetDataPointer(
                    blockBuffer,
                    atOffset: 0,
                    lengthAtOffsetOut: &lengthAtOffset,
                    totalLengthOut: &totalLength,
                    dataPointerOut: &rawPtr
                )
                guard status == kCMBlockBufferNoErr, let rawPtr, totalLength >= MemoryLayout<Float>.size else { continue }
                let floatCount = totalLength / MemoryLayout<Float>.size
                rawPtr.withMemoryRebound(to: Float.self, capacity: floatCount) { fPtr in
                    if targetChannels == 2 {
                        let frames = floatCount / 2
                        left.reserveCapacity(left.count + frames)
                        right.reserveCapacity(right.count + frames)
                        for f in 0..<frames {
                            left.append(fPtr[f * 2])
                            right.append(fPtr[f * 2 + 1])
                        }
                    } else {
                        left.reserveCapacity(left.count + floatCount)
                        for i in 0..<floatCount {
                            left.append(fPtr[i])
                        }
                    }
                }
            }

            if reader.status == .failed {
                throw reader.error ?? NSError(
                    domain: "app.tally.import",
                    code: -4,
                    userInfo: [NSLocalizedDescriptionKey: "音频文件解码中途失败。"]
                )
            }

            let rightHasSignal = right.contains { abs($0) >= 0.008 }
            let duration = Double(left.count) / 16_000.0
            return DecodedTracks(
                leftSystemSamples: left,
                rightMicSamples: rightHasSignal ? right : [],
                isDualTrack: rightHasSignal,
                durationSeconds: duration
            )
        }.value
    }

    /// 离线批处理转写本地音视频文件（支持指定本地 ONNX 模型或云端 Whisper）
    public static func transcribeAudioFile(
        url: URL,
        config: ListenSettingsConfig,
        managedToken: String? = nil,
        sttAPIKey: String,
        overrideONNXModelID: String? = nil,
        onProgress: @escaping @Sendable (String) -> Void
    ) async throws -> [TranscriptEntry] {
        onProgress("正在解码音视频轨道…")
        let decoded = try await decodeAudioFileTo16kPCM(url: url)
        guard !decoded.leftSystemSamples.isEmpty else {
            throw NSError(
                domain: "app.tally.import",
                code: -5,
                userInfo: [NSLocalizedDescriptionKey: "未在文件中读取到有效声音内容。"]
            )
        }

        #if TALLY_OFFICIAL
        if let token = managedToken, overrideONNXModelID == nil {
            return try await transcribeManaged(decoded, token: token, locale: config.speechLocaleIdentifier, onProgress: onProgress)
        }
        #endif

        let leftSegments = segmentTrack(decoded.leftSystemSamples)
        let rightSegments = decoded.isDualTrack ? segmentTrack(decoded.rightMicSamples) : []
        let allJobs: [(speaker: TranscriptSpeaker, segment: AdaptiveSpeechSegmenter.SegmentOutput)] =
            leftSegments.map { (.window, $0) } + rightSegments.map { (.mic, $0) }
        guard !allJobs.isEmpty else {
            throw NSError(
                domain: "app.tally.import",
                code: -6,
                userInfo: [NSLocalizedDescriptionKey: "未检测到有效人声片段。"]
            )
        }

        let targetModelID = overrideONNXModelID ?? config.localONNXModelId
        if let bundle = await MainActor.run(body: { LocalONNXModelManager.resolveLaunchBundle(modelID: targetModelID) }) {
            let service = LocalONNXSTTService()
            onProgress("正在启动本地 \(bundle.preset.shortName) 模型…")
            try await service.start(
                bundle: bundle,
                localeIdentifier: config.speechLocaleIdentifier,
                dictionaryTerms: config.customDictionaryTerms
            )
            defer { service.stop() }

            var results: [TranscriptEntry] = []
            var lastTextBySpeaker: [TranscriptSpeaker: String] = [:]
            for (idx, job) in allJobs.enumerated() {
                try Task.checkCancellation()
                onProgress("正在离线转写第 \(idx + 1)/\(allJobs.count) 段…")
                let raw = try await service.transcribeBatchSegment(job.segment.samples)
                guard !raw.isEmpty else { continue }
                let text = job.segment.isForcedContinuation
                    ? AdaptiveSpeechSegmenter.mergeTranscriptOverlap(
                        previous: lastTextBySpeaker[job.speaker] ?? "",
                        incoming: raw
                    ).appendedSuffix
                    : raw
                lastTextBySpeaker[job.speaker] = raw
                guard !text.isEmpty else { continue }
                let selfName = (job.speaker == .mic && !config.selfSpeakerDisplayName.isEmpty)
                    ? config.selfSpeakerDisplayName
                    : nil
                results.append(TranscriptEntry(
                    elapsedSeconds: job.segment.startElapsed,
                    speaker: job.speaker,
                    text: text,
                    isFinal: true,
                    speakerName: selfName
                ))
            }
            return results.sorted { $0.elapsedSeconds < $1.elapsedSeconds }
        }

        // 若未安装本地 ONNX 模型但配置了云端 Whisper，则回退云端 Whisper 批处理
        let cleanKey = sttAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseURL = (config.sttBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? config.openAIBaseURL
            : config.sttBaseURL).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty, !baseURL.isEmpty else {
            throw NSError(
                domain: "app.tally.import",
                code: -7,
                userInfo: [NSLocalizedDescriptionKey: "请先在「设置 → 语音与会议」下载一个本地离线 ONNX 模型，或配置云端 Whisper 接口后再导入音频。"]
            )
        }

        var results: [TranscriptEntry] = []
        let dictHint = config.customDictionaryTerms.prefix(40).joined(separator: "、")
        for (idx, job) in allJobs.enumerated() {
            try Task.checkCancellation()
            onProgress("正在云端高精度转写第 \(idx + 1)/\(allJobs.count) 段…")
            let wav = PCM16WAVEncoder.encodeMono16BitWAV(samples: job.segment.samples, sampleRate: 16_000)
            let text = try await uploadWAVToWhisperEndpoint(
                wavData: wav,
                baseURL: baseURL,
                apiKey: cleanKey,
                model: config.sttModel.isEmpty ? "whisper-1" : config.sttModel,
                locale: config.speechLocaleIdentifier,
                prompt: dictHint
            )
            let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty, !LocalONNXModelCatalog.isLikelyHallucinationOrLoop(cleaned) else { continue }
            results.append(TranscriptEntry(
                elapsedSeconds: job.segment.startElapsed,
                speaker: job.speaker,
                text: cleaned,
                isFinal: true
            ))
        }
        return results.sorted { $0.elapsedSeconds < $1.elapsedSeconds }
    }

    #if TALLY_OFFICIAL
    private struct ManagedResult: Decodable {
        struct Segment: Decodable {
            let start_ms: Int
            let text: String
        }
        let text: String
        let segments: [Segment]?
    }

    private static func transcribeManaged(
        _ decoded: DecodedTracks,
        token: String,
        locale: String,
        onProgress: @escaping @Sendable (String) -> Void
    ) async throws -> [TranscriptEntry] {
        let tracks: [(TranscriptSpeaker, [Float])] = [(.window, decoded.leftSystemSamples), (.mic, decoded.rightMicSamples)]
        let size = 16_000 * 60
        let total = tracks.reduce(0) { $0 + ($1.1.count + size - 1) / size }
        var completed = 0
        var result: [TranscriptEntry] = []
        for (speaker, samples) in tracks {
            for offset in stride(from: 0, to: samples.count, by: size) {
                try Task.checkCancellation()
                completed += 1
                onProgress("\(L10n.tr("managed.processing", default: "Transcribing")) \(completed)/\(total)")
                let slice = samples[offset..<min(samples.count, offset + size)]
                guard slice.contains(where: { abs($0) >= 0.008 }) else { continue }
                var req = try MeetingCloudTransport.request("audio/transcriptions", token: token)
                let boundary = "Tally-\(UUID().uuidString)"
                let lang = LocalONNXModelCatalog.normalizedShortLanguageCode(forLocale: locale) ?? ""
                var body = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"model\"\r\n\r\ntally-stt-offline\r\n".utf8)
                if !lang.isEmpty { body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"language\"\r\n\r\n\(lang)\r\n".utf8)) }
                body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"clip.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8))
                body.append(PCM16WAVEncoder.encodeMono16BitWAV(samples: Array(slice)))
                body.append(Data("\r\n--\(boundary)--\r\n".utf8))
                req.httpMethod = "POST"
                req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
                req.httpBody = body
                let (data, response) = try await MeetingCloudTransport.session.data(for: req)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard (200..<300).contains(status) else {
                    throw ReasoningRouterError.httpError(status, L10n.tr("managed.unavailable", default: "Cloud service unavailable"))
                }
                let page = try JSONDecoder().decode(ManagedResult.self, from: data)
                let segments = page.segments?.isEmpty == false ? page.segments ?? [] : [.init(start_ms: 0, text: page.text)]
                for segment in segments {
                    let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty, segment.start_ms >= 0, segment.start_ms <= slice.count / 16 else { continue }
                    result.append(TranscriptEntry(elapsedSeconds: Double(offset) / 16_000 + Double(segment.start_ms) / 1000,
                                                  speaker: speaker, text: text, isFinal: true))
                }
            }
        }
        guard !result.isEmpty else { throw ReasoningRouterError.providerUnavailable(L10n.tr("managed.empty", default: "No speech detected")) }
        return result.sorted { $0.elapsedSeconds < $1.elapsedSeconds }
    }
    #endif

    private static func segmentTrack(_ samples: [Float]) -> [AdaptiveSpeechSegmenter.SegmentOutput] {
        let segmenter = AdaptiveSpeechSegmenter(
            sampleRate: 16_000,
            silenceCommitDuration: 0.85,
            softMaxDuration: 12.0,
            hardMaxDuration: 20.0,
            shortPauseDuration: 0.28,
            minSegmentDuration: 0.25,
            preRollDuration: 0.30,
            overlapDuration: 0.35
        )
        var outputs: [AdaptiveSpeechSegmenter.SegmentOutput] = []
        let chunkLen = 1600 // 100ms
        var offset = 0
        while offset < samples.count {
            let end = min(samples.count, offset + chunkLen)
            let slice = Array(samples[offset..<end])
            var sumSq: Float = 0
            for s in slice { sumSq += s * s }
            let rms = sqrt(sumSq / Float(max(1, slice.count)))
            let elapsed = Double(end) / 16_000.0
            if let seg = segmenter.appendChunk(samples: slice, rms: rms, atElapsed: elapsed) {
                outputs.append(seg)
            } else if let idleSeg = segmenter.flushIfIdle(atElapsed: elapsed) {
                outputs.append(idleSeg)
            }
            offset = end
        }
        if let tail = segmenter.flushAll() {
            outputs.append(tail)
        }
        return outputs
    }

    private static func uploadWAVToWhisperEndpoint(
        wavData: Data,
        baseURL: String,
        apiKey: String,
        model: String,
        locale: String,
        prompt: String
    ) async throws -> String {
        let trimmedBase = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let endpointStr = trimmedBase.hasSuffix("/audio/transcriptions")
            ? trimmedBase
            : "\(trimmedBase)/audio/transcriptions"
        guard let url = URL(string: endpointStr) else {
            throw NSError(domain: "app.tally.import", code: -8, userInfo: [NSLocalizedDescriptionKey: "无效的语音接口地址"])
        }

        let boundary = "TallyImport-\(UUID().uuidString)"
        var body = Data()
        func appendField(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        appendField("model", model)
        if let lang = LocalONNXModelCatalog.normalizedShortLanguageCode(forLocale: locale) {
            appendField("language", lang)
        }
        if !prompt.isEmpty {
            appendField("prompt", prompt)
        }
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"segment.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8))
        body.append(wavData)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 45
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = body

        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw NSError(domain: "app.tally.import", code: -9, userInfo: [NSLocalizedDescriptionKey: "云端语音接口返回错误"])
        }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let text = json["text"] as? String {
            return text
        }
        return String(decoding: data, as: UTF8.self)
    }
}
