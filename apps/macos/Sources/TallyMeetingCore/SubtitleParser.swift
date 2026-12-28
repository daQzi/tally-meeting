import Foundation

/// 纯 Swift `.srt`（SubRip）与 `.vtt`（WebVTT）字幕解析器，支持解析时间轴、说话人标签（`<v Name>` 或 `姓名：`）并直接导入为会议转写。
public enum SubtitleParser {
    public struct Cue: Sendable, Equatable {
        public let elapsedSeconds: TimeInterval
        public let speaker: TranscriptSpeaker
        public let speakerClusterID: String?
        public let speakerName: String?
        public let text: String

        public init(
            elapsedSeconds: TimeInterval,
            speaker: TranscriptSpeaker,
            speakerClusterID: String? = nil,
            speakerName: String? = nil,
            text: String
        ) {
            self.elapsedSeconds = elapsedSeconds
            self.speaker = speaker
            self.speakerClusterID = speakerClusterID
            self.speakerName = speakerName
            self.text = text
        }

        public func toTranscriptEntry() -> TranscriptEntry {
            TranscriptEntry(
                elapsedSeconds: elapsedSeconds,
                speaker: speaker,
                text: text,
                isFinal: true,
                speakerClusterID: speakerClusterID,
                speakerName: speakerName
            )
        }
    }

    private static let timeRegex = try? NSRegularExpression(
        pattern: #"(?:(\d{1,2}):)?(\d{1,2}):(\d{1,2})[,.](\d{1,3})\s*-->\s*(?:(\d{1,2}):)?(\d{1,2}):(\d{1,2})[,.](\d{1,3})"#,
        options: []
    )
    private static let vttVoiceRegex = try? NSRegularExpression(
        pattern: #"^<v(?:\.[^>\s]+)?\s+([^>]+)>(.*)$"#,
        options: [.caseInsensitive]
    )
    private static let htmlTagRegex = try? NSRegularExpression(pattern: #"<[^>]+>"#, options: [])

    public static func parse(_ rawContent: String) -> [Cue] {
        var normalized = rawContent
        if normalized.hasPrefix("\u{FEFF}") {
            normalized.removeFirst()
        }
        normalized = normalized
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")

        var cues: [Cue] = []
        var speakerIndexByName: [String: String] = [:]
        var nextClusterNum = 1
        var idx = 0

        func clusterID(for name: String) -> String {
            let key = name.lowercased()
            if let existing = speakerIndexByName[key] { return existing }
            let id = "spk-\(nextClusterNum)"
            nextClusterNum += 1
            speakerIndexByName[key] = id
            return id
        }

        while idx < lines.count {
            let line = lines[idx].trimmingCharacters(in: .whitespaces)
            guard let startSec = parseStartSeconds(from: line) else {
                idx += 1
                continue
            }
            idx += 1
            var bodyLines: [String] = []
            while idx < lines.count {
                let candidate = lines[idx].trimmingCharacters(in: .whitespaces)
                if candidate.isEmpty { break }
                bodyLines.append(candidate)
                idx += 1
            }
            guard !bodyLines.isEmpty else { continue }

            var text = bodyLines.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            var speaker: TranscriptSpeaker = .window
            var resolvedCluster: String?
            var resolvedName: String?

            if let voice = extractVTTVoiceTag(text) {
                text = voice.body
                let cleanName = voice.name.replacingOccurrences(of: "|", with: " ")
                if ["我", "me", "you"].contains(cleanName.lowercased()) {
                    speaker = .mic
                } else if !cleanName.isEmpty {
                    speaker = .window
                    resolvedName = cleanName
                    resolvedCluster = clusterID(for: cleanName)
                }
            } else if let prefixed = extractColonSpeakerPrefix(text) {
                text = prefixed.body
                let cleanName = prefixed.name.replacingOccurrences(of: "|", with: " ")
                if ["我", "me"].contains(cleanName.lowercased()) {
                    speaker = .mic
                } else if !cleanName.isEmpty {
                    speaker = .window
                    resolvedName = cleanName
                    resolvedCluster = clusterID(for: cleanName)
                }
            }

            text = stripHTMLTags(text).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }

            cues.append(Cue(
                elapsedSeconds: startSec,
                speaker: speaker,
                speakerClusterID: resolvedCluster,
                speakerName: resolvedName,
                text: text
            ))
        }
        return cues
    }

    private static func parseStartSeconds(from line: String) -> TimeInterval? {
        guard let regex = timeRegex else { return nil }
        let ns = line as NSString
        guard let match = regex.firstMatch(in: line, options: [], range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }
        let hRange = match.range(at: 1)
        let hours = hRange.location != NSNotFound ? (Int(ns.substring(with: hRange)) ?? 0) : 0
        let minutes = Int(ns.substring(with: match.range(at: 2))) ?? 0
        let seconds = Int(ns.substring(with: match.range(at: 3))) ?? 0
        var msStr = ns.substring(with: match.range(at: 4))
        while msStr.count < 3 { msStr.append("0") }
        let millis = Int(msStr.prefix(3)) ?? 0
        return Double(hours * 3600 + minutes * 60 + seconds) + Double(millis) / 1000.0
    }

    private static func extractVTTVoiceTag(_ text: String) -> (name: String, body: String)? {
        guard let regex = vttVoiceRegex else { return nil }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges >= 3 else { return nil }
        let name = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
        let body = ns.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        return (name, body)
    }

    private static func extractColonSpeakerPrefix(_ text: String) -> (name: String, body: String)? {
        guard let colonIdx = text.firstIndex(where: { $0 == ":" || $0 == "：" }) else { return nil }
        let distance = text.distance(from: text.startIndex, to: colonIdx)
        guard distance >= 1, distance <= 18 else { return nil }
        let prefix = String(text[..<colonIdx]).trimmingCharacters(in: .whitespaces)
        guard !prefix.isEmpty,
              !prefix.contains("http"),
              prefix.split(separator: " ").count <= 2 else { return nil }
        let body = String(text[text.index(after: colonIdx)...]).trimmingCharacters(in: .whitespaces)
        guard !body.isEmpty else { return nil }
        return (prefix, body)
    }

    private static func stripHTMLTags(_ text: String) -> String {
        guard let regex = htmlTagRegex, text.contains("<") else { return text }
        let ns = text as NSString
        return regex.stringByReplacingMatches(in: text, options: [], range: NSRange(location: 0, length: ns.length), withTemplate: "")
    }
}
