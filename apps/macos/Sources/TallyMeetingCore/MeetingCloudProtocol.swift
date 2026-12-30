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
        public let service_enabled: Bool?
        public let provider_label: String?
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

    public func configured(speech: Bool) -> Bool {
        data.contains { $0.id.hasPrefix("tally-stt-") == speech && ($0.service_enabled ?? $0.enabled) }
    }

    public func providers(speech: Bool) -> [String] {
        let routes = data.filter { $0.id.hasPrefix("tally-stt-") == speech && $0.enabled && $0.service_enabled != false }
        return Set(routes.compactMap(\.provider_label).filter { !$0.isEmpty }).sorted()
    }

    public func available(_ model: String) -> Bool {
        let allowed = model.hasPrefix("tally-stt-") ? credits.can_stt : credits.can_ai
        return allowed && credits.monthly_remaining > 0 && data.contains { $0.id == model && $0.enabled && $0.service_enabled != false }
    }
}

public struct MeetingCloudConsent: Codable, Sendable, Equatable {
    public var ai: Bool
    public var stt: Bool
    public var aiProviders: [String]?
    public var sttProviders: [String]?

    public func validated(for catalog: MeetingCloudCatalog) -> Self {
        var value = self
        // A provider change must never extend a prior grant to another recipient.
        if !Set(catalog.providers(speech: false)).isSubset(of: aiProviders ?? []) { value.ai = false }
        if !Set(catalog.providers(speech: true)).isSubset(of: sttProviders ?? []) { value.stt = false }
        return value
    }

    public init(ai: Bool = false, stt: Bool = false) {
        self.ai = ai
        self.stt = stt
    }
}

#if TALLY_OFFICIAL
/// Display only. Selecting the Cloud tab never grants access to a service.
public enum MeetingCloudOption: Sendable, Equatable {
    case unavailable, upgrade, exhausted, available

    public init(speech: Bool, entitled: Bool?, catalog: MeetingCloudCatalog?) {
        guard let entitled, let catalog, catalog.configured(speech: speech) else { self = .unavailable; return }
        guard entitled else { self = .upgrade; return }
        guard catalog.credits.monthly_remaining > 0 else { self = .exhausted; return }
        let usable = speech ? MeetingSpeechAccess(entitled: entitled, catalog: catalog).canEnable
            : catalog.available("tally-fast") || catalog.available("tally-pro")
        self = usable ? .available : .unavailable
    }
}

/// Capability and route availability are distinct from the user's account-scoped consent.
public struct MeetingSpeechAccess: Sendable {
    public enum Route: String, CaseIterable, Sendable {
        case realtime = "tally-stt-realtime"
        case file = "tally-stt-offline"
    }

    public let entitled: Bool?
    public let catalog: MeetingCloudCatalog?

    public init(entitled: Bool?, catalog: MeetingCloudCatalog?) {
        self.entitled = entitled
        self.catalog = catalog
    }

    public func available(_ route: Route) -> Bool {
        entitled == true && catalog?.available(route.rawValue) == true
            && (catalog?.data.first(where: { $0.id == route.rawValue })?.credits_per_minute ?? 0) > 0
    }

    public var canEnable: Bool { available(.realtime) || available(.file) }

    public func permits(_ route: Route, consent: MeetingCloudConsent) -> Bool {
        consent.stt && available(route)
    }

    public func creditsPerMinute(_ route: Route) -> Int? {
        guard available(route),
              let rate = catalog?.data.first(where: { $0.id == route.rawValue && $0.enabled })?.credits_per_minute,
              rate > 0 else { return nil }
        return rate
    }
}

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
