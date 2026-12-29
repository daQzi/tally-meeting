import Foundation
import SQLite3
import TallySharedCore

extension LocalKnowledgeFTSStore {
    // Use SQLite itself so a pre-upgrade copy also contains committed WAL pages.
    func backUpBeforeFollowUpMigration() throws {
        let legacy = try followRows("""
            SELECT 1 WHERE EXISTS (SELECT 1 FROM sqlite_master WHERE name = 'meeting_sessions')
            AND NOT EXISTS (SELECT 1 FROM sqlite_master WHERE name = 'meeting_followups')
            """) { _ in true }
        guard !legacy.isEmpty else { return }
        let path = databasePath + ".before-followups-" + UUID().uuidString + ".sqlite"
        try followWrite("VACUUM INTO ?", [path])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
    }

    func migrateFollowUpsLocked() throws {
        try transactionLocked {
            try executeLocked("""
                CREATE TABLE IF NOT EXISTS meeting_followups (
                    id TEXT PRIMARY KEY, session_id TEXT NOT NULL,
                    candidate_key TEXT NOT NULL, data TEXT NOT NULL,
                    UNIQUE(session_id, candidate_key)
                );
                CREATE TABLE IF NOT EXISTS meeting_followup_meta (
                    session_id TEXT PRIMARY KEY, revision INTEGER NOT NULL DEFAULT 1, zone TEXT NOT NULL
                );
                CREATE TABLE IF NOT EXISTS meeting_marked_lines (
                    session_id TEXT NOT NULL, line_id INTEGER NOT NULL, PRIMARY KEY(session_id, line_id)
                );
                CREATE TRIGGER IF NOT EXISTS delete_followup_marker AFTER DELETE ON meeting_transcripts
                BEGIN DELETE FROM meeting_marked_lines WHERE session_id = OLD.session_id AND line_id = OLD.id; END;
                """)
            try followWrite("INSERT OR IGNORE INTO meeting_followup_meta(session_id,zone) SELECT id,? FROM meeting_sessions", [TimeZone.current.identifier])
            // Some early exports persisted is_todo; 0.2.0 only kept live flags in memory.
            let columns = try followRows("PRAGMA table_info(meeting_transcripts)") { columnText($0, 1) }
            if columns.contains("is_todo") {
                try executeLocked("INSERT OR IGNORE INTO meeting_marked_lines SELECT session_id,id FROM meeting_transcripts WHERE is_todo = 1")
            }
        }
    }

    func ensureMeetingZoneLocked(_ sessionID: String) throws {
        try followWrite("INSERT OR IGNORE INTO meeting_followup_meta(session_id,zone) VALUES(?,?)", [sessionID, TimeZone.current.identifier])
    }

    func bumpTranscriptRevisionLocked(_ sessionID: String) throws {
        try ensureMeetingZoneLocked(sessionID)
        try followWrite("UPDATE meeting_followup_meta SET revision=revision+1 WHERE session_id=?", [sessionID])
    }

    func markTodoLocked(sessionID: String, rowID: Int64, marked: Bool) throws {
        let sql = marked ? "INSERT OR IGNORE INTO meeting_marked_lines VALUES(?,?)" : "DELETE FROM meeting_marked_lines WHERE session_id=? AND line_id=?"
        try followWrite(sql, [sessionID, String(rowID)])
    }

    public func meetingTimeZone(_ sessionID: String) throws -> TimeZone {
        try lock.withLock {
            let zone = try followRows("SELECT zone FROM meeting_followup_meta WHERE session_id=?", [sessionID]) { columnText($0, 0) }.first
            return zone.flatMap(TimeZone.init(identifier:)) ?? .current
        }
    }

    private func transactionLocked<T>(_ work: () throws -> T) throws -> T {
        try executeLocked("BEGIN IMMEDIATE")
        do {
            let value = try work()
            try executeLocked("COMMIT")
            return value
        } catch {
            try executeLocked("ROLLBACK")
            throw error
        }
    }

    private func followWrite(_ sql: String, _ args: [String]) throws {
        try withPreparedStatementLocked(sql) { stmt in
            for (i, value) in args.enumerated() { bindText(stmt, index: Int32(i+1), value: value) }
            try stepDoneLocked(stmt)
        }
    }

    private func followRows<T>(_ sql: String, _ args: [String] = [], _ read: (OpaquePointer) throws -> T) throws -> [T] {
        var rows: [T] = []
        try withPreparedStatementLocked(sql) { stmt in
            for (i, value) in args.enumerated() { bindText(stmt, index: Int32(i+1), value: value) }
            while try nextRowLocked(stmt) { rows.append(try read(stmt)) }
        }
        return rows
    }

    private var missingSource: LocalKnowledgeStoreError {
        .stepFailed(L10n.tr("followup.missing", default: "Source changed. Relink the transcript."))
    }

    public func evidence(sessionID: String, entries: [TranscriptEntry]) throws -> [MeetingEvidence] {
        try lock.withLock {
            try entries.map { entry in
                guard let lineID = entry.dbRowID ?? trackedRowIDLocked(entry.id) else { throw missingSource }
                let rows = try followRows("""
                    SELECT m.revision,t.content,t.speaker,t.timestamp_sec,
                           (SELECT MIN(x.timestamp_sec) FROM meeting_transcripts x
                            WHERE x.session_id=t.session_id AND x.timestamp_sec>t.timestamp_sec)
                    FROM meeting_transcripts t JOIN meeting_sessions s ON s.id=t.session_id
                    JOIN meeting_followup_meta m ON m.session_id=s.id
                    WHERE s.deleted_at IS NULL AND t.session_id=? AND t.id=?
                    """, [sessionID, String(lineID)]) { stmt -> MeetingEvidence in
                        let start = sqlite3_column_double(stmt, 3)
                        let end = sqlite3_column_type(stmt, 4) == SQLITE_NULL ? start : sqlite3_column_double(stmt, 4)
                        let track = Self.decodeStoredSpeaker(columnText(stmt, 2)).speaker
                        guard track == entry.speaker, columnText(stmt, 1) == entry.text.trimmingCharacters(in: .whitespacesAndNewlines) else { throw missingSource }
                        return MeetingEvidence(sessionID: sessionID, revision: Int(sqlite3_column_int64(stmt, 0)), rowID: lineID,
                                               track: track, start: start, end: end, quote: columnText(stmt, 1))
                    }
                guard let source = rows.first else { throw missingSource }
                return source
            }
        }
    }

    public func resolveEvidence(_ source: MeetingEvidence) throws -> PastMeetingHit? {
        try lock.withLock { try resolveEvidenceLocked(source) }
    }

    private func resolveEvidenceLocked(_ source: MeetingEvidence) throws -> PastMeetingHit? {
        // A new transcript can reuse timing. Require one unique match, never simply the nearest row.
        let hits: [PastMeetingHit?] = try followRows("""
            SELECT t.id,t.speaker,t.timestamp_sec,t.content,s.window_title,s.started_at
            FROM meeting_transcripts t JOIN meeting_sessions s ON s.id=t.session_id
            JOIN meeting_followup_meta m ON m.session_id=t.session_id
            WHERE s.deleted_at IS NULL AND t.session_id=?1 AND t.timestamp_sec BETWEEN (?2 - 1.0) AND (?2 + 1.0)
            AND (m.revision != CAST(?3 AS INTEGER) OR t.id=?4)
            """, [source.sessionID, String(source.start), String(source.revision), String(source.rowID)]) { stmt in
            let speaker = Self.decodeStoredSpeaker(columnText(stmt, 1)).speaker
            let quote = columnText(stmt, 3)
            guard source.track == speaker,
                  MeetingFollowUp.normalize(source.quote) == MeetingFollowUp.normalize(quote) else { return nil }
            return PastMeetingHit(id: String(sqlite3_column_int64(stmt, 0)), sessionId: source.sessionID,
                                  windowTitle: columnText(stmt, 4), startedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 5)),
                                  speaker: speaker.rawValue, elapsedSeconds: sqlite3_column_double(stmt, 2), content: quote)
        }
        let valid = hits.compactMap { $0 }
        return valid.count == 1 ? valid[0] : nil
    }

    public func followUps(sessionID: String? = nil) throws -> [MeetingFollowUp] {
        try lock.withLock { try listLocked(sessionID: sessionID).filter { $0.status != .ignored } }
    }

    func listLocked(sessionID: String? = nil) throws -> [MeetingFollowUp] {
        let sql = """
            SELECT f.data FROM meeting_followups f LEFT JOIN meeting_sessions s ON f.session_id=s.id
            WHERE (f.session_id='' OR (s.id IS NOT NULL AND s.deleted_at IS NULL))
            AND (?1 IS NULL OR f.session_id=?1) ORDER BY f.rowid DESC
            """
        return try followRows(sql, sessionID.map { [$0] } ?? []) { stmt in
            try JSONDecoder().decode(MeetingFollowUp.self, from: Data(columnText(stmt, 0).utf8))
        }
    }

    /// Insert-only batch: regeneration must never change the reviewer's choices.
    @discardableResult
    public func proposeFollowUps(_ items: [MeetingFollowUp]) throws -> Int {
        try lock.withLock {
            try transactionLocked {
                var added = 0
                for var item in items {
                    guard !item.sources.isEmpty else { throw missingSource }
                    item.status = .candidate
                    item.supersedes = nil
                    let existing = try listLocked(sessionID: item.sessionID)
                    if existing.contains(where: { $0.candidateKey == item.candidateKey || ($0.kind == item.kind &&
                        MeetingFollowUp.normalize($0.title) == MeetingFollowUp.normalize(item.title) &&
                        $0.sources.contains { old in item.sources.contains { $0.track == old.track && abs($0.start - old.start) < 1 } }) }) { continue }
                    try writeLocked(item)
                    added += 1
                }
                return added
            }
        }
    }

    public func saveFollowUp(_ item: MeetingFollowUp) throws {
        try lock.withLock { try transactionLocked { try writeLocked(item) } }
    }

    public func acceptFollowUps(sessionID: String, itemIDs: Set<String>) throws {
        try lock.withLock {
            try transactionLocked {
                for var item in try listLocked(sessionID: sessionID) where item.status == .candidate && itemIDs.contains(item.id) {
                    item.status = .open
                    try writeLocked(item)
                }
            }
        }
    }

    private func writeLocked(_ newValue: MeetingFollowUp) throws {
        var item = newValue
        item.title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !item.title.isEmpty, item.dueDay.isEmpty || item.dueDate != nil else { throw missingSource }
        let current = try listLocked(sessionID: item.sessionID).first { $0.id == item.id }
        if let current, current.updatedAt != item.updatedAt { throw missingSource }
        if item.sessionID.isEmpty {
            guard item.sources.isEmpty, item.kind == .task else { throw missingSource }
        } else {
            let active = try followRows("SELECT 1 FROM meeting_sessions WHERE id=? AND deleted_at IS NULL", [item.sessionID]) { _ in true }
            guard !active.isEmpty else { throw missingSource }
            for source in item.sources where current?.sources.contains(source) != true {
                guard item.sessionID == source.sessionID, try resolveEvidenceLocked(source) != nil else { throw missingSource }
            }
        }
        if let oldID = item.supersedes, current?.supersedes != oldID {
            let active = try listLocked()
            guard item.kind == .decision, item.status == .open, oldID != item.id,
                  let old = active.first(where: { $0.id == oldID && $0.kind == .decision && $0.status == .open }),
                  old.createdAt <= item.createdAt, !active.contains(where: { $0.supersedes == oldID && $0.id != item.id }),
                  try sameSeriesLocked(old.sessionID, item.sessionID) else { throw missingSource }
            var next = old.supersedes
            var seen: Set<String> = [item.id, oldID]
            while let id = next {
                guard seen.insert(id).inserted else { throw missingSource }
                next = active.first { $0.id == id }?.supersedes
            }
        }
        let now = Date()
        if item.status == .done {
            if let current, current.status == .done {
                item.completedAt = current.completedAt
                if current.completedAt == nil { item.legacyCompletionDate = current.legacyCompletionDate ?? current.updatedAt }
            } else {
                item.completedAt = now
                item.legacyCompletionDate = nil
            }
        } else {
            item.completedAt = nil
            item.legacyCompletionDate = nil
        }
        if item.status != .open { item.isBlocked = false }
        item.updatedAt = now
        if current == nil && item.status != .candidate {
            item.candidateKey = MeetingFollowUp.key(kind: item.kind, title: item.title, sources: item.sources)
            if item.sources.isEmpty { item.candidateKey += item.id }
        }
        try persistLocked(item)
    }

    private func sameSeriesLocked(_ a: String, _ b: String) throws -> Bool {
        if a == b { return true }
        return try !followRows("""
            SELECT 1 FROM meeting_sessions a JOIN meeting_sessions b ON a.calendar_series_id=b.calendar_series_id
            WHERE a.id=? AND b.id=? AND a.calendar_series_id!='' AND a.started_at<=b.started_at
            """, [a,b]) { _ in true }.isEmpty
    }

    private func persistLocked(_ item: MeetingFollowUp) throws {
        let encoded = String(decoding: try JSONEncoder().encode(item), as: UTF8.self)
        try followWrite("""
            INSERT INTO meeting_followups(id,session_id,candidate_key,data) VALUES(?,?,?,?)
            ON CONFLICT(id) DO UPDATE SET session_id=excluded.session_id,candidate_key=excluded.candidate_key,data=excluded.data
            """, [item.id, item.sessionID, item.candidateKey, encoded])
    }

    func removeFollowUpsLocked(_ sessionID: String, keepConfirmedTasks: Bool) throws {
        if keepConfirmedTasks {
            for var item in try followRows("SELECT data FROM meeting_followups WHERE session_id=?", [sessionID], {
                try JSONDecoder().decode(MeetingFollowUp.self, from: Data(columnText($0, 0).utf8))
            }) where item.kind == .task && [.open, .done].contains(item.status) {
                if item.status == .done && item.completedAt == nil && item.legacyCompletionDate == nil {
                    item.legacyCompletionDate = item.updatedAt
                }
                item.sessionID = ""
                item.sources = []
                item.dateHint = ""
                item.candidateKey = item.id
                item.updatedAt = Date()
                try persistLocked(item)
            }
        }
        try followWrite("DELETE FROM meeting_followups WHERE session_id=?", [sessionID])
        try followWrite("DELETE FROM meeting_followup_meta WHERE session_id=?", [sessionID])
        try followWrite("DELETE FROM meeting_proposals WHERE meeting_id=?", [sessionID])
    }

    public func importMarkedLines(sessionID: String) throws -> Int {
        let ids = try lock.withLock {
            Set(try followRows("SELECT line_id FROM meeting_marked_lines WHERE session_id=?", [sessionID]) { sqlite3_column_int64($0, 0) })
        }
        guard !ids.isEmpty else { return 0 }
        let entries = try fetchTranscriptLines(sessionId: sessionID, limit: Int.max).filter { ids.contains($0.dbRowID ?? -1) }
        let zone = try meetingTimeZone(sessionID)
        let items = try evidence(sessionID: sessionID, entries: entries).map { source in
            MeetingFollowUp(sessionID: sessionID, kind: .task, title: source.quote, sources: [source],
                            mine: source.track == .mic, timeZoneID: zone.identifier)
        }
        return try proposeFollowUps(items)
    }

    /// Link the selected meeting to an existing series or create one for both meetings atomically.
    @discardableResult
    public func linkMeeting(_ selected: String, to other: String) throws -> String {
        guard selected != other else { throw missingSource }
        return try lock.withLock {
            try transactionLocked {
                let rows = try followRows("SELECT id,calendar_series_id FROM meeting_sessions WHERE id IN (?,?) AND deleted_at IS NULL", [selected, other]) {
                    (columnText($0, 0), columnText($0, 1))
                }
                guard rows.count == 2 else { throw missingSource }
                let existing = rows.first { $0.0 == other }?.1 ?? ""
                let series = existing.isEmpty ? "manual:" + UUID().uuidString : existing
                try followWrite("UPDATE meeting_sessions SET calendar_series_id=?,updated_at=? WHERE id IN (?,?)",
                                [series, String(Date().timeIntervalSince1970), selected, other])
                return series
            }
        }
    }

    public func followUpBrief(seriesID: String, before: Date = .distantFuture, excluding: String? = nil) throws -> MeetingBrief {
        guard !seriesID.isEmpty else { return .empty }
        return try lock.withLock {
            let ids = try followRows("""
                SELECT id FROM meeting_sessions WHERE calendar_series_id=?1 AND started_at<?2
                AND deleted_at IS NULL AND (?3='' OR id!=?3) ORDER BY started_at DESC,id DESC
                """, [seriesID, String(before.timeIntervalSince1970), excluding ?? ""]) { columnText($0, 0) }
            let matches = Set(ids)
            let recent = Set(ids.prefix(3))
            let active = try listLocked().filter { matches.contains($0.sessionID) && $0.status == .open }
            let replaced = Set(active.compactMap(\.supersedes))
            let decisions = active.filter { $0.kind == .decision && recent.contains($0.sessionID) && !replaced.contains($0.id) }
            return MeetingBrief(decisions: decisions.sorted { $0.createdAt > $1.createdAt }, pending: active.filter { $0.kind == .task })
        }
    }
}
