import Foundation

public enum MeetingCloudTimestamp {
    public static func parse(_ text: String) -> Date? {
        // Cloud timestamps include a full date and timezone, with optional fractional seconds.
        (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text))
            ?? (try? Date.ISO8601FormatStyle().parse(text))
    }
}

public struct MeetingUsageHistory: Decodable, Sendable {
    public struct Entry: Decodable, Sendable {
        public let model: String
        public let created_at: String
        public let credits: Int
        public let status: String

        public var modelKey: String {
            switch model {
            case "tally-fast": return "managed.fast"
            case "tally-pro": return "managed.pro"
            case "tally-vision": return "managed.vision"
            case "tally-stt-realtime": return "managed.live"
            case "tally-stt-offline": return "managed.offline"
            default: return "managed.title"
            }
        }

        public var localTime: String {
            let date = MeetingCloudTimestamp.parse(created_at)
            return date?.formatted(date: .abbreviated, time: .shortened) ?? created_at
        }
    }
    public let items: [Entry]
}

public struct MeetingCloudCatalog: Decodable, Sendable {
    public struct Model: Decodable, Sendable, Identifiable {
        public let id: String
        public let enabled: Bool
        public let credits_per_minute: Int?
        public let base_credits: Int?
    }

    public struct Balance: Decodable, Sendable {
        public var monthly_remaining: Int
        public let monthly_limit: Int
        public let can_ai: Bool
        public let can_stt: Bool
        public var daily_warning: Bool?
    }

    public var credits: Balance
    public let data: [Model]

    public func available(_ model: String) -> Bool {
        let allowed = model.hasPrefix("tally-stt-") ? credits.can_stt : credits.can_ai
        return allowed && credits.monthly_remaining > 0 && data.contains { $0.id == model && $0.enabled }
    }
}

public struct MeetingCloudConsent: Codable, Sendable, Equatable {
    public var ai: Bool
    public var stt: Bool

    public init(ai: Bool = false, stt: Bool = false) {
        self.ai = ai
        self.stt = stt
    }
}

#if TALLY_OFFICIAL
public enum MeetingCloudEndpoint {
    public static func origin(_ raw: String) -> String? {
        guard let url = URLComponents(string: raw), let scheme = url.scheme?.lowercased(),
              ["https", "wss"].contains(scheme), url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil,
              let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        return "https://\(host):\(url.port ?? 443)"
    }

    public static func matches(_ url: URL, cloud: String, suffix: String) -> Bool {
        guard let expected = origin(cloud), expected == origin(url.absoluteString),
              let base = URLComponents(string: cloud), base.scheme?.lowercased() == "https",
              url.scheme?.lowercased() == (suffix == "audio/realtime" ? "wss" : "https") else { return false }
        return url.path == base.path + "/v1/products/tally/ai/v1/" + suffix
    }
}
#endif
