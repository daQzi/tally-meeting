import Foundation

public struct MeetingEvidence: Codable, Sendable, Equatable, Identifiable {
    public var id: Int64 { rowID }
    public let sessionID: String
    public let revision: Int
    public let rowID: Int64
    public let track: TranscriptSpeaker
    public let start: Double
    public let end: Double
    public let quote: String
}

public struct MeetingFollowUp: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable { case task, decision }
    public enum Status: String, Codable, Sendable { case candidate, open, done, cancelled, ignored }
    public enum Scope: String, CaseIterable, Identifiable, Sendable {
        case all, today, overdue, upcoming, undated, done, watching, cancelled, decisions
        public var id: Self { self }
    }
    public let id: String
    public var kind: Kind
    public var status: Status
    public var title: String
    public var owner: String
    public var mine: Bool
    public var dueDay: String
    public var dateHint: String
    public var timeZoneID: String
    public internal(set) var sessionID: String
    public var sources: [MeetingEvidence]
    public var supersedes: String?
    public internal(set) var createdAt: Date
    public internal(set) var updatedAt: Date
    public internal(set) var completedAt: Date?
    public internal(set) var legacyCompletionDate: Date?
    private var blocked: Bool?
    public var isBlocked: Bool {
        get { kind == .task && status == .open && blocked == true }
        set { blocked = newValue }
    }
    // Stable across human edits and later re-extraction of the same quote.
    var candidateKey: String

    public init(sessionID: String, kind: Kind, title: String, sources: [MeetingEvidence] = [],
                owner: String = "", mine: Bool = true, dueDay: String = "", timeZoneID: String = TimeZone.current.identifier,
                dateHint: String = "", status: Status = .open, createdAt: Date = Date()) {
        self.id = UUID().uuidString
        self.sessionID = sessionID
        self.kind = kind
        self.status = status
        self.title = title
        self.owner = owner
        self.mine = mine
        self.dueDay = dueDay
        self.dateHint = dateHint
        self.timeZoneID = timeZoneID
        self.sources = sources
        self.createdAt = createdAt
        self.updatedAt = createdAt
        self.candidateKey = Self.key(kind: kind, title: title, sources: sources)
    }

    static func key(kind: Kind, title: String, sources: [MeetingEvidence]) -> String {
        let lines = sources.map { "\($0.track.rawValue):\(Int($0.start * 1_000)):\(normalize($0.quote))" }.sorted()
        return ([kind.rawValue, normalize(title)] + lines).joined(separator: "\n")
    }

    public static func normalize(_ text: String) -> String {
        // Preserve internal punctuation: 1.5, 15 and 15% must not resolve to one another.
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: "。！？.!?"))
    }

    public static func day(_ date: Date, zone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    public var timeZone: TimeZone { TimeZone(identifier: timeZoneID) ?? .current }
    public var dueDate: Date? {
        let parts = dueDay.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        guard let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12)),
              Self.day(date, zone: timeZone) == dueDay else { return nil }
        return date
    }

    public func matches(_ scope: Scope, now: Date = Date()) -> Bool {
        guard status != .candidate, status != .ignored else { return false }
        if kind == .decision { return scope == .decisions && status == .open }
        if !mine { return scope == .watching }
        if status == .done { return scope == .done }
        if status == .cancelled { return scope == .cancelled }
        let today = Self.day(now, zone: timeZone)
        switch scope {
        case .all: return true
        case .today: return dueDay == today
        case .overdue: return !dueDay.isEmpty && dueDay < today
        case .upcoming: return dueDay > today
        case .undated: return dueDay.isEmpty
        default: return false
        }
    }
}

public struct MeetingBrief: Sendable {
    public let decisions: [MeetingFollowUp]
    public let pending: [MeetingFollowUp]
    public static let empty = Self(decisions: [], pending: [])
}
