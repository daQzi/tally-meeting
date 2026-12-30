import Foundation
import SQLite3

private let sqliteTransientDestructor = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public enum LocalKnowledgeStoreError: Error, LocalizedError, Sendable {
    case openFailed(String)
    case prepareFailed(String)
    case stepFailed(String)

    public var errorDescription: String? {
        switch self {
        case let .openFailed(msg): return "打开知识库数据库失败：\(msg)"
        case let .prepareFailed(msg): return "准备 SQL 语句失败：\(msg)"
        case let .stepFailed(msg): return "执行 SQL 语句失败：\(msg)"
        }
    }
}

/// 纯 SQLite3 + FTS5 本地知识库与会议转写检索存储（支持中英文混合检索）
public final class LocalKnowledgeFTSStore: @unchecked Sendable {
    let lock = NSLock()
    private var db: OpaquePointer?
    private var transcriptRowIDs: [UUID: Int64] = [:]
    private var transcriptRowIDOrder: [UUID] = []
    public let databasePath: String

    public init(databaseURL: URL) throws {
        self.databasePath = databaseURL.path
        try FileManager.default.createDirectory(
            at: databaseURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        if sqlite3_open_v2(databaseURL.path, &handle, flags, nil) != SQLITE_OK {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "未知错误"
            sqlite3_close(handle)
            throw LocalKnowledgeStoreError.openFailed(msg)
        }
        self.db = handle
        try backUpBeforeFollowUpMigration()
        try migrateSchema()
    }

    /// 只读连接模式（供本地 CLI `doctor` 与只读查询使用，绝不改动数据库文件）
    public init(readOnlyDatabaseURL: URL) throws {
        self.databasePath = readOnlyDatabaseURL.path
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX
        if sqlite3_open_v2(readOnlyDatabaseURL.path, &handle, flags, nil) != SQLITE_OK {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "未知错误"
            sqlite3_close(handle)
            throw LocalKnowledgeStoreError.openFailed(msg)
        }
        self.db = handle
    }

    /// 校验数据库核心表结构是否完整（只读安全）
    public func verifySchemaHealth() throws {
        try lock.withLock {
            let tables = [
                "knowledge_sources",
                "knowledge_chunks",
                "meeting_sessions",
                "meeting_transcripts",
                "meeting_transcript_fts"
            ]
            for table in tables {
                var found = false
                try withPreparedStatementLocked(
                    "SELECT 1 FROM sqlite_master WHERE name = ? LIMIT 1;"
                ) { stmt in
                    bindText(stmt, index: 1, value: table)
                    found = try nextRowLocked(stmt)
                }
                guard found else {
                    throw LocalKnowledgeStoreError.stepFailed("缺少核心数据表：\(table)")
                }
            }
        }
    }

    /// 便于单元测试构造内存数据库
    public init(inMemory: Bool = true) throws {
        self.databasePath = inMemory ? ":memory:" : ""
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        if sqlite3_open_v2(":memory:", &handle, flags, nil) != SQLITE_OK {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "未知错误"
            sqlite3_close(handle)
            throw LocalKnowledgeStoreError.openFailed(msg)
        }
        self.db = handle
        try migrateSchema()
    }

    deinit {
        lock.withLock {
            if let db {
                sqlite3_close(db)
                self.db = nil
            }
        }
    }

    public static func defaultDatabaseURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return base
            .appendingPathComponent(MeetingEdition.storage, isDirectory: true)
            .appendingPathComponent("knowledge.sqlite", isDirectory: false)
    }

    private func migrateSchema() throws {
        if databasePath != ":memory:" && !databasePath.isEmpty {
            try? executeLocked("PRAGMA journal_mode = WAL;")
            try? executeLocked("PRAGMA synchronous = NORMAL;")
        }
        let statements = [
            """
            CREATE TABLE IF NOT EXISTS knowledge_sources (
                id TEXT PRIMARY KEY,
                title TEXT NOT NULL,
                kind TEXT NOT NULL,
                file_path TEXT NOT NULL,
                updated_at REAL NOT NULL,
                chunk_count INTEGER NOT NULL
            );
            """,
            """
            CREATE TABLE IF NOT EXISTS knowledge_chunks (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                source_id TEXT NOT NULL,
                chunk_index INTEGER NOT NULL,
                heading TEXT NOT NULL,
                content TEXT NOT NULL
            );
            """,
            """
            CREATE INDEX IF NOT EXISTS idx_knowledge_chunks_source_id
            ON knowledge_chunks(source_id);
            """,
            """
            CREATE VIRTUAL TABLE IF NOT EXISTS knowledge_chunks_fts USING fts5(
                source_id UNINDEXED,
                title,
                heading,
                content,
                tokenize='unicode61'
            );
            """,
            """
            CREATE TABLE IF NOT EXISTS meeting_sessions (
                id TEXT PRIMARY KEY,
                started_at REAL NOT NULL,
                ended_at REAL,
                window_title TEXT NOT NULL,
                app_bundle_id TEXT NOT NULL,
                mode_id TEXT NOT NULL,
                summary_md TEXT NOT NULL DEFAULT '',
                notepad_text TEXT NOT NULL DEFAULT ''
            );
            """,
            """
            CREATE INDEX IF NOT EXISTS idx_meeting_sessions_started_id
            ON meeting_sessions(started_at DESC, id DESC);
            """,
            """
            CREATE TABLE IF NOT EXISTS meeting_transcripts (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                session_id TEXT NOT NULL,
                speaker TEXT NOT NULL,
                timestamp_sec REAL NOT NULL,
                content TEXT NOT NULL
            );
            """,
            """
            CREATE INDEX IF NOT EXISTS idx_meeting_transcripts_session_ts
            ON meeting_transcripts(session_id, timestamp_sec, id);
            """,
            """
            CREATE VIRTUAL TABLE IF NOT EXISTS meeting_transcript_fts USING fts5(
                session_id UNINDEXED,
                speaker UNINDEXED,
                timestamp_sec UNINDEXED,
                content,
                tokenize='unicode61'
            );
            """,
            """
            CREATE TABLE IF NOT EXISTS summary_templates (
                id TEXT PRIMARY KEY,
                name TEXT NOT NULL,
                summary TEXT NOT NULL DEFAULT '',
                sections_json TEXT NOT NULL DEFAULT '[]',
                custom_directive TEXT NOT NULL DEFAULT '',
                updated_at REAL NOT NULL
            );
            """,
            """
            CREATE TABLE IF NOT EXISTS series_template_bindings (
                series_id TEXT PRIMARY KEY,
                template_id TEXT NOT NULL DEFAULT 'auto',
                folder_path TEXT NOT NULL DEFAULT '',
                updated_at REAL NOT NULL
            );
            """,
            """
            CREATE TABLE IF NOT EXISTS meeting_proposals (
                id TEXT PRIMARY KEY,
                meeting_id TEXT NOT NULL,
                kind TEXT NOT NULL,
                proposed_content TEXT NOT NULL,
                diff_text TEXT NOT NULL DEFAULT '',
                source TEXT NOT NULL DEFAULT 'chat',
                status TEXT NOT NULL DEFAULT 'pending',
                created_at REAL NOT NULL
            );
            """,
            """
            CREATE INDEX IF NOT EXISTS idx_meeting_proposals_meeting_status
            ON meeting_proposals(meeting_id, status, created_at DESC);
            """,
            """
            CREATE TABLE IF NOT EXISTS speaker_profiles (
                id TEXT PRIMARY KEY,
                display_name TEXT NOT NULL,
                email TEXT NOT NULL DEFAULT '',
                organization TEXT NOT NULL DEFAULT '',
                is_self INTEGER NOT NULL DEFAULT 0,
                embedding_json TEXT NOT NULL DEFAULT '[]',
                sample_count INTEGER NOT NULL DEFAULT 1,
                updated_at REAL NOT NULL
            );
            """
        ]

        try lock.withLock {
            for sql in statements {
                try executeLocked(sql)
            }
            // 向后兼容旧本地数据库结构
            try? executeLocked("ALTER TABLE meeting_sessions ADD COLUMN notepad_text TEXT NOT NULL DEFAULT '';")
            try? executeLocked("ALTER TABLE meeting_sessions ADD COLUMN folder_path TEXT NOT NULL DEFAULT '';")
            try? executeLocked("ALTER TABLE meeting_sessions ADD COLUMN template_id TEXT NOT NULL DEFAULT 'auto';")
            try? executeLocked("ALTER TABLE meeting_sessions ADD COLUMN calendar_series_id TEXT NOT NULL DEFAULT '';")
            try? executeLocked("ALTER TABLE meeting_sessions ADD COLUMN pre_meeting_memo TEXT NOT NULL DEFAULT '';")
            try? executeLocked("ALTER TABLE meeting_sessions ADD COLUMN audio_file_path TEXT NOT NULL DEFAULT '';")
            try? executeLocked("ALTER TABLE meeting_sessions ADD COLUMN deleted_at REAL;")
            try? executeLocked("ALTER TABLE meeting_sessions ADD COLUMN updated_at REAL NOT NULL DEFAULT 0;")
            try migrateLegacyTranscriptsIfNeededLocked()
            try migrateFollowUpsLocked()
        }
    }

    private func migrateLegacyTranscriptsIfNeededLocked() throws {
        var indexedCount: Int64 = 0
        var ftsCount: Int64 = 0
        try withPreparedStatementLocked(
            "SELECT (SELECT COUNT(*) FROM meeting_transcripts), (SELECT COUNT(*) FROM meeting_transcript_fts);"
        ) { stmt in
            if sqlite3_step(stmt) == SQLITE_ROW {
                indexedCount = sqlite3_column_int64(stmt, 0)
                ftsCount = sqlite3_column_int64(stmt, 1)
            }
        }
        guard indexedCount == 0 && ftsCount > 0 else { return }
        try executeLocked("BEGIN IMMEDIATE TRANSACTION;")
        do {
            try executeLocked(
                """
                INSERT INTO meeting_transcripts (id, session_id, speaker, timestamp_sec, content)
                SELECT rowid, session_id, speaker, CAST(timestamp_sec AS REAL), content
                FROM meeting_transcript_fts;
                """
            )
            try executeLocked("COMMIT TRANSACTION;")
        } catch {
            try? executeLocked("ROLLBACK TRANSACTION;")
            throw error
        }
    }

    public func clearTrackedTranscriptRowIDs() {
        lock.withLock {
            transcriptRowIDs.removeAll(keepingCapacity: false)
            transcriptRowIDOrder.removeAll(keepingCapacity: false)
        }
    }

    func trackedRowIDLocked(_ entryID: UUID) -> Int64? { transcriptRowIDs[entryID] }

    public func markTranscriptTodo(sessionID: String, entry: TranscriptEntry) throws {
        try lock.withLock {
            guard let row = entry.dbRowID ?? transcriptRowIDs[entry.id] else {
                throw LocalKnowledgeStoreError.stepFailed("未找到原话")
            }
            try markTodoLocked(sessionID: sessionID, rowID: row, marked: entry.isTodo)
        }
    }

    private func trackTranscriptRowIDLocked(_ entryID: UUID, rowID: Int64) {
        if transcriptRowIDs[entryID] == nil {
            transcriptRowIDOrder.append(entryID)
        }
        transcriptRowIDs[entryID] = rowID
        if transcriptRowIDOrder.count > 512 {
            let overflow = transcriptRowIDOrder.count - 512
            for oldID in transcriptRowIDOrder.prefix(overflow) {
                transcriptRowIDs.removeValue(forKey: oldID)
            }
            transcriptRowIDOrder.removeFirst(overflow)
        }
    }

    /// 写入或刷新一份本地资料（自动分块并同步建立 FTS5 索引）
    @discardableResult
    public func upsertKnowledgeSource(
        id: String = UUID().uuidString,
        title: String,
        kind: String,
        filePath: String,
        rawText: String,
        maxChunkCharacters: Int = 550
    ) throws -> KnowledgeSourceRecord {
        let chunks = Self.chunkText(rawText, defaultHeading: title, maxCharacters: maxChunkCharacters)
        let now = Date()
        let record = KnowledgeSourceRecord(
            id: id,
            title: title,
            kind: kind,
            filePath: filePath,
            updatedAt: now,
            chunkCount: chunks.count
        )

        try lock.withLock {
            try executeLocked("BEGIN IMMEDIATE TRANSACTION;")
            do {
                try deleteSourceLocked(id: id)

                try withPreparedStatementLocked(
                    "INSERT OR REPLACE INTO knowledge_sources (id, title, kind, file_path, updated_at, chunk_count) VALUES (?, ?, ?, ?, ?, ?);"
                ) { stmt in
                    bindText(stmt, index: 1, value: id)
                    bindText(stmt, index: 2, value: title)
                    bindText(stmt, index: 3, value: kind)
                    bindText(stmt, index: 4, value: filePath)
                    sqlite3_bind_double(stmt, 5, now.timeIntervalSince1970)
                    sqlite3_bind_int(stmt, 6, Int32(chunks.count))
                    try stepDoneLocked(stmt)
                }

                for (idx, chunk) in chunks.enumerated() {
                    try withPreparedStatementLocked(
                        "INSERT INTO knowledge_chunks (source_id, chunk_index, heading, content) VALUES (?, ?, ?, ?);"
                    ) { stmt in
                        bindText(stmt, index: 1, value: id)
                        sqlite3_bind_int(stmt, 2, Int32(idx))
                        bindText(stmt, index: 3, value: chunk.heading)
                        bindText(stmt, index: 4, value: chunk.content)
                        try stepDoneLocked(stmt)
                    }
                    let chunkRowId = sqlite3_last_insert_rowid(db)

                    try withPreparedStatementLocked(
                        "INSERT INTO knowledge_chunks_fts (rowid, source_id, title, heading, content) VALUES (?, ?, ?, ?, ?);"
                    ) { stmt in
                        sqlite3_bind_int64(stmt, 1, chunkRowId)
                        bindText(stmt, index: 2, value: id)
                        bindText(stmt, index: 3, value: title)
                        bindText(stmt, index: 4, value: chunk.heading)
                        bindText(stmt, index: 5, value: chunk.content)
                        try stepDoneLocked(stmt)
                    }
                }

                try executeLocked("COMMIT TRANSACTION;")
            } catch {
                try? executeLocked("ROLLBACK TRANSACTION;")
                throw error
            }
        }
        return record
    }

    public func deleteKnowledgeSource(id: String) throws {
        try lock.withLock {
            try executeLocked("BEGIN IMMEDIATE TRANSACTION;")
            do {
                try deleteSourceLocked(id: id)
                try executeLocked("COMMIT TRANSACTION;")
            } catch {
                try? executeLocked("ROLLBACK TRANSACTION;")
                throw error
            }
        }
    }

    public func listKnowledgeSources() throws -> [KnowledgeSourceRecord] {
        try lock.withLock {
            var results: [KnowledgeSourceRecord] = []
            try withPreparedStatementLocked(
                "SELECT id, title, kind, file_path, updated_at, chunk_count FROM knowledge_sources ORDER BY updated_at DESC;"
            ) { stmt in
                while sqlite3_step(stmt) == SQLITE_ROW {
                    let record = KnowledgeSourceRecord(
                        id: columnText(stmt, 0),
                        title: columnText(stmt, 1),
                        kind: columnText(stmt, 2),
                        filePath: columnText(stmt, 3),
                        updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4)),
                        chunkCount: Int(sqlite3_column_int(stmt, 5))
                    )
                    results.append(record)
                }
            }
            return results
        }
    }

    /// 混合检索：先走 FTS5 BM25，再补充中文子串 LIKE 召回以弥补 unicode61 不分词的限制
    public func searchKnowledge(query: String, limit: Int = 5, sourceIDs: Set<String>? = nil) throws -> [KnowledgeChunkMatch] {
        let terms = Self.extractSearchTerms(from: query)
        guard !terms.isEmpty, limit > 0, sourceIDs?.isEmpty != true else { return [] }
        let ids = Array(sourceIDs ?? [])
        let scope = ids.isEmpty ? "" : " AND c.source_id IN (" + Array(repeating: "?", count: ids.count).joined(separator: ",") + ")"

        return try lock.withLock {
            var matchesById: [Int64: KnowledgeChunkMatch] = [:]

            let ftsExpression = terms
                .map { "\"\($0.replacingOccurrences(of: "\"", with: "\"\""))\"*" }
                .joined(separator: " OR ")

            if !ftsExpression.isEmpty {
                let ftsSQL = """
                SELECT c.id, c.source_id, COALESCE(s.title, ''), c.heading, c.content, bm25(knowledge_chunks_fts) AS rank
                FROM knowledge_chunks_fts
                JOIN knowledge_chunks c ON c.id = knowledge_chunks_fts.rowid
                LEFT JOIN knowledge_sources s ON s.id = c.source_id
                WHERE knowledge_chunks_fts MATCH ?\(scope)
                ORDER BY rank ASC
                LIMIT ?;
                """
                try withPreparedStatementLocked(ftsSQL) { stmt in
                    bindText(stmt, index: 1, value: ftsExpression)
                    for (i, id) in ids.enumerated() { bindText(stmt, index: Int32(i + 2), value: id) }
                    sqlite3_bind_int(stmt, Int32(ids.count + 2), Int32(limit * 2))
                    while sqlite3_step(stmt) == SQLITE_ROW {
                        let id = sqlite3_column_int64(stmt, 0)
                        let bm25Score = sqlite3_column_double(stmt, 5)
                        let normalizedScore = 10.0 - bm25Score
                        matchesById[id] = KnowledgeChunkMatch(
                            id: id,
                            sourceId: columnText(stmt, 1),
                            sourceTitle: columnText(stmt, 2),
                            heading: columnText(stmt, 3),
                            content: columnText(stmt, 4),
                            score: normalizedScore
                        )
                    }
                }
            }

            // 对中文词或 FTS5 召回不足的查询做单次合并子串补充召回（避免按词重复全表扫描 6 次）
            let hasCJKTerm = terms.contains { term in
                term.unicodeScalars.contains { $0.value >= 0x4E00 && $0.value <= 0x9FFF }
            }
            let likeTerms = Array(terms.prefix(6))
            if (hasCJKTerm || matchesById.count < limit) && !likeTerms.isEmpty {
                let termClauses = likeTerms.map { _ in
                    "(c.content LIKE ? OR c.heading LIKE ? OR COALESCE(s.title, '') LIKE ?)"
                }.joined(separator: " OR ")
                let likeSQL = """
                SELECT c.id, c.source_id, COALESCE(s.title, ''), c.heading, c.content
                FROM knowledge_chunks c
                LEFT JOIN knowledge_sources s ON s.id = c.source_id
                WHERE (\(termClauses))\(scope)
                LIMIT ?;
                """
                let loweredTerms = likeTerms.map { ($0.lowercased(), $0.count >= 3 ? 4.0 : 2.0) }
                try withPreparedStatementLocked(likeSQL) { stmt in
                    var bindIdx: Int32 = 1
                    for term in likeTerms {
                        let pattern = "%\(Self.escapeLikePattern(term))%"
                        bindText(stmt, index: bindIdx, value: pattern)
                        bindText(stmt, index: bindIdx + 1, value: pattern)
                        bindText(stmt, index: bindIdx + 2, value: pattern)
                        bindIdx += 3
                    }
                    for id in ids {
                        bindText(stmt, index: bindIdx, value: id)
                        bindIdx += 1
                    }
                    sqlite3_bind_int(stmt, bindIdx, Int32(max(limit * 4, 16)))
                    while sqlite3_step(stmt) == SQLITE_ROW {
                        let id = sqlite3_column_int64(stmt, 0)
                        let sourceId = columnText(stmt, 1)
                        let sourceTitle = columnText(stmt, 2)
                        let heading = columnText(stmt, 3)
                        let content = columnText(stmt, 4)
                        let haystack = (sourceTitle + "\n" + heading + "\n" + content).lowercased()
                        var bonus = 0.0
                        for (needle, weight) in loweredTerms where haystack.contains(needle) {
                            bonus += weight
                        }
                        if bonus <= 0 { bonus = 2.0 }
                        let existing = matchesById[id]
                        matchesById[id] = KnowledgeChunkMatch(
                            id: id,
                            sourceId: sourceId,
                            sourceTitle: sourceTitle,
                            heading: heading,
                            content: content,
                            score: (existing?.score ?? 5.0) + bonus
                        )
                    }
                }
            }

            return matchesById.values
                .sorted { lhs, rhs in
                    if lhs.score != rhs.score { return lhs.score > rhs.score }
                    return lhs.id < rhs.id
                }
                .prefix(limit)
                .map { $0 }
        }
    }

    public func saveMeetingSession(_ session: MeetingSessionRecord) throws {
        try lock.withLock {
            try withPreparedStatementLocked(
                """
                INSERT OR REPLACE INTO meeting_sessions (
                    id, started_at, ended_at, window_title, app_bundle_id, mode_id, summary_md, notepad_text,
                    folder_path, template_id, calendar_series_id, pre_meeting_memo, audio_file_path, deleted_at, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
                """
            ) { stmt in
                bindText(stmt, index: 1, value: session.id)
                sqlite3_bind_double(stmt, 2, session.startedAt.timeIntervalSince1970)
                if let endedAt = session.endedAt {
                    sqlite3_bind_double(stmt, 3, endedAt.timeIntervalSince1970)
                } else {
                    sqlite3_bind_null(stmt, 3)
                }
                bindText(stmt, index: 4, value: session.windowTitle)
                bindText(stmt, index: 5, value: session.appBundleId)
                bindText(stmt, index: 6, value: session.modeId)
                bindText(stmt, index: 7, value: session.summaryMarkdown)
                bindText(stmt, index: 8, value: session.notepadText)
                bindText(stmt, index: 9, value: session.folderPath)
                bindText(stmt, index: 10, value: session.templateId.isEmpty ? "auto" : session.templateId)
                bindText(stmt, index: 11, value: session.calendarSeriesId)
                bindText(stmt, index: 12, value: session.preMeetingMemo)
                bindText(stmt, index: 13, value: session.audioFilePath)
                if let deletedAt = session.deletedAt {
                    sqlite3_bind_double(stmt, 14, deletedAt.timeIntervalSince1970)
                } else {
                    sqlite3_bind_null(stmt, 14)
                }
                sqlite3_bind_double(stmt, 15, session.updatedAt.timeIntervalSince1970)
                try stepDoneLocked(stmt)
            }
            try ensureMeetingZoneLocked(session.id)
        }
    }

    public func listMeetingSessions(
        limit: Int = 30,
        after: MeetingSessionRecord? = nil,
        id: String? = nil,
        folderPath: String? = nil,
        query: String? = nil,
        includeDeleted: Bool = false
    ) throws -> [MeetingSessionRecord] {
        try lock.withLock {
            var sessions: [MeetingSessionRecord] = []
            let cleanFolder = folderPath?.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanQuery = query?.trimmingCharacters(in: .whitespacesAndNewlines)
            let sql = """
                SELECT id, started_at, ended_at, window_title, app_bundle_id, mode_id, summary_md,
                       COALESCE(notepad_text, ''), COALESCE(folder_path, ''), COALESCE(template_id, 'auto'),
                       COALESCE(calendar_series_id, ''), COALESCE(pre_meeting_memo, ''),
                       COALESCE(audio_file_path, ''), deleted_at, COALESCE(updated_at, started_at)
                FROM meeting_sessions
                WHERE (?1 IS NULL OR id = ?1)
                  AND (?2 IS NULL OR (started_at, id) < (?2, ?3))
                  AND (?4 = 1 OR deleted_at IS NULL)
                  AND (?5 IS NULL OR COALESCE(folder_path, '') = ?5 OR COALESCE(folder_path, '') LIKE ?6)
                  AND (?7 IS NULL OR window_title LIKE ?7 OR summary_md LIKE ?7 OR notepad_text LIKE ?7)
                ORDER BY started_at DESC, id DESC LIMIT ?8;
                """
            try withPreparedStatementLocked(sql) { stmt in
                if let id { bindText(stmt, index: 1, value: id) }
                if let after {
                    sqlite3_bind_double(stmt, 2, after.startedAt.timeIntervalSince1970)
                    bindText(stmt, index: 3, value: after.id)
                }
                sqlite3_bind_int(stmt, 4, includeDeleted ? 1 : 0)
                if let cleanFolder, !cleanFolder.isEmpty {
                    bindText(stmt, index: 5, value: cleanFolder)
                    bindText(stmt, index: 6, value: "\(Self.escapeLikePattern(cleanFolder))/%")
                }
                if let cleanQuery, !cleanQuery.isEmpty {
                    bindText(stmt, index: 7, value: "%\(Self.escapeLikePattern(cleanQuery))%")
                }
                sqlite3_bind_int(stmt, 8, Int32(clamping: max(1, limit)))
                while try nextRowLocked(stmt) {
                    sessions.append(readMeetingSessionRow(stmt))
                }
            }
            return sessions
        }
    }

    private func readMeetingSessionRow(_ stmt: OpaquePointer) -> MeetingSessionRecord {
        let endedAt: Date? = sqlite3_column_type(stmt, 2) == SQLITE_NULL
            ? nil
            : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 2))
        let deletedAt: Date? = sqlite3_column_type(stmt, 13) == SQLITE_NULL
            ? nil
            : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 13))
        let startedAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1))
        let updatedRaw = sqlite3_column_double(stmt, 14)
        let updatedAt = updatedRaw > 0 ? Date(timeIntervalSince1970: updatedRaw) : startedAt
        let tpl = columnText(stmt, 9)
        return MeetingSessionRecord(
            id: columnText(stmt, 0),
            startedAt: startedAt,
            endedAt: endedAt,
            windowTitle: columnText(stmt, 3),
            appBundleId: columnText(stmt, 4),
            modeId: columnText(stmt, 5),
            summaryMarkdown: columnText(stmt, 6),
            notepadText: columnText(stmt, 7),
            folderPath: columnText(stmt, 8),
            templateId: tpl.isEmpty ? "auto" : tpl,
            calendarSeriesId: columnText(stmt, 10),
            preMeetingMemo: columnText(stmt, 11),
            audioFilePath: columnText(stmt, 12),
            deletedAt: deletedAt,
            updatedAt: updatedAt
        )
    }

    /// 软删除会议（支持底部 Toast 撤销恢复，不立即破坏数据）
    @discardableResult
    public func softDeleteMeetingSession(id: String, at date: Date = Date()) throws -> Date {
        try lock.withLock {
            try withPreparedStatementLocked(
                "UPDATE meeting_sessions SET deleted_at = ?, updated_at = ? WHERE id = ?;"
            ) { stmt in
                sqlite3_bind_double(stmt, 1, date.timeIntervalSince1970)
                sqlite3_bind_double(stmt, 2, date.timeIntervalSince1970)
                bindText(stmt, index: 3, value: id)
                try stepDoneLocked(stmt)
            }
            return date
        }
    }

    /// 撤销软删除，瞬间恢复会议
    @discardableResult
    public func restoreMeetingSession(id: String) throws -> Bool {
        try lock.withLock {
            try withPreparedStatementLocked(
                "UPDATE meeting_sessions SET deleted_at = NULL, updated_at = ? WHERE id = ?;"
            ) { stmt in
                sqlite3_bind_double(stmt, 1, Date().timeIntervalSince1970)
                bindText(stmt, index: 2, value: id)
                try stepDoneLocked(stmt)
            }
            return sqlite3_changes(db) > 0
        }
    }

    /// 就地更新会议元数据、速记、纪要或音频路径
    public func updateSessionFields(
        id: String,
        title: String? = nil,
        folderPath: String? = nil,
        templateId: String? = nil,
        summaryMarkdown: String? = nil,
        notepadText: String? = nil,
        preMeetingMemo: String? = nil,
        audioFilePath: String? = nil,
        calendarSeriesId: String? = nil
    ) throws {
        var clauses: [String] = []
        var values: [String] = []
        if let title { clauses.append("window_title = ?"); values.append(title) }
        if let folderPath { clauses.append("folder_path = ?"); values.append(folderPath) }
        if let templateId { clauses.append("template_id = ?"); values.append(templateId.isEmpty ? "auto" : templateId) }
        if let summaryMarkdown { clauses.append("summary_md = ?"); values.append(summaryMarkdown) }
        if let notepadText { clauses.append("notepad_text = ?"); values.append(notepadText) }
        if let preMeetingMemo { clauses.append("pre_meeting_memo = ?"); values.append(preMeetingMemo) }
        if let audioFilePath { clauses.append("audio_file_path = ?"); values.append(audioFilePath) }
        if let calendarSeriesId { clauses.append("calendar_series_id = ?"); values.append(calendarSeriesId) }
        guard !clauses.isEmpty else { return }
        clauses.append("updated_at = ?")

        let sql = "UPDATE meeting_sessions SET \(clauses.joined(separator: ", ")) WHERE id = ?;"
        try lock.withLock {
            try withPreparedStatementLocked(sql) { stmt in
                for (idx, val) in values.enumerated() {
                    bindText(stmt, index: Int32(idx + 1), value: val)
                }
                let tsIdx = Int32(values.count + 1)
                sqlite3_bind_double(stmt, tsIdx, Date().timeIntervalSince1970)
                bindText(stmt, index: tsIdx + 1, value: id)
                try stepDoneLocked(stmt)
            }
        }
    }

    public func listFolders() throws -> [String] {
        try lock.withLock {
            var folders: [String] = []
            try withPreparedStatementLocked(
                """
                SELECT DISTINCT folder_path FROM meeting_sessions
                WHERE deleted_at IS NULL AND COALESCE(folder_path, '') != ''
                ORDER BY folder_path ASC;
                """
            ) { stmt in
                while try nextRowLocked(stmt) {
                    let path = columnText(stmt, 0).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !path.isEmpty { folders.append(path) }
                }
            }
            return folders
        }
    }

    public func listRecurringSeriesHistory(
        seriesId: String,
        excludingSessionId: String? = nil,
        limit: Int = 8
    ) throws -> [MeetingSessionRecord] {
        let clean = seriesId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return [] }
        return try lock.withLock {
            var sessions: [MeetingSessionRecord] = []
            let sql = """
                SELECT id, started_at, ended_at, window_title, app_bundle_id, mode_id, summary_md,
                       COALESCE(notepad_text, ''), COALESCE(folder_path, ''), COALESCE(template_id, 'auto'),
                       COALESCE(calendar_series_id, ''), COALESCE(pre_meeting_memo, ''),
                       COALESCE(audio_file_path, ''), deleted_at, COALESCE(updated_at, started_at)
                FROM meeting_sessions
                WHERE deleted_at IS NULL AND calendar_series_id = ?1 AND (?2 IS NULL OR id != ?2)
                ORDER BY started_at DESC LIMIT ?3;
                """
            try withPreparedStatementLocked(sql) { stmt in
                bindText(stmt, index: 1, value: clean)
                if let excludingSessionId { bindText(stmt, index: 2, value: excludingSessionId) }
                sqlite3_bind_int(stmt, 3, Int32(clamping: max(1, limit)))
                while try nextRowLocked(stmt) {
                    sessions.append(readMeetingSessionRow(stmt))
                }
            }
            return sessions
        }
    }

    public func upsertSeriesBinding(seriesId: String, templateId: String, folderPath: String) throws {
        let cleanSeries = seriesId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanSeries.isEmpty else { return }
        try lock.withLock {
            try withPreparedStatementLocked(
                "INSERT OR REPLACE INTO series_template_bindings (series_id, template_id, folder_path, updated_at) VALUES (?, ?, ?, ?);"
            ) { stmt in
                bindText(stmt, index: 1, value: cleanSeries)
                bindText(stmt, index: 2, value: templateId.isEmpty ? "auto" : templateId)
                bindText(stmt, index: 3, value: folderPath)
                sqlite3_bind_double(stmt, 4, Date().timeIntervalSince1970)
                try stepDoneLocked(stmt)
            }
        }
    }

    public func seriesBinding(for seriesId: String) throws -> (templateId: String, folderPath: String)? {
        let cleanSeries = seriesId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanSeries.isEmpty else { return nil }
        return try lock.withLock {
            var found: (String, String)?
            try withPreparedStatementLocked(
                "SELECT template_id, folder_path FROM series_template_bindings WHERE series_id = ? LIMIT 1;"
            ) { stmt in
                bindText(stmt, index: 1, value: cleanSeries)
                if try nextRowLocked(stmt) {
                    found = (columnText(stmt, 0), columnText(stmt, 1))
                }
            }
            return found
        }
    }

    /// 精确编辑或变更某条已持久化转写的文本/说话人（同步刷新 FTS5）
    public func updatePersistedTranscriptRow(
        rowID: Int64,
        sessionId: String,
        newText: String? = nil,
        newSpeakerToken: String? = nil
    ) throws {
        try lock.withLock {
            var currentSpeaker = ""
            var currentTS: Double = 0
            var currentContent = ""
            var found = false
            try withPreparedStatementLocked(
                "SELECT speaker, timestamp_sec, content FROM meeting_transcripts WHERE id = ? AND session_id = ? LIMIT 1;"
            ) { stmt in
                sqlite3_bind_int64(stmt, 1, rowID)
                bindText(stmt, index: 2, value: sessionId)
                if try nextRowLocked(stmt) {
                    currentSpeaker = columnText(stmt, 0)
                    currentTS = sqlite3_column_double(stmt, 1)
                    currentContent = columnText(stmt, 2)
                    found = true
                }
            }
            guard found else { return }
            let finalSpeaker = newSpeakerToken ?? currentSpeaker
            let finalText = (newText ?? currentContent).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !finalText.isEmpty else { return }

            try executeLocked("BEGIN IMMEDIATE TRANSACTION;")
            do {
                try withPreparedStatementLocked(
                    "UPDATE meeting_transcripts SET speaker = ?, content = ? WHERE id = ?;"
                ) { stmt in
                    bindText(stmt, index: 1, value: finalSpeaker)
                    bindText(stmt, index: 2, value: finalText)
                    sqlite3_bind_int64(stmt, 3, rowID)
                    try stepDoneLocked(stmt)
                }
                try withPreparedStatementLocked("DELETE FROM meeting_transcript_fts WHERE rowid = ?;") { stmt in
                    sqlite3_bind_int64(stmt, 1, rowID)
                    try stepDoneLocked(stmt)
                }
                try withPreparedStatementLocked(
                    "INSERT INTO meeting_transcript_fts (rowid, session_id, speaker, timestamp_sec, content) VALUES (?, ?, ?, ?, ?);"
                ) { stmt in
                    sqlite3_bind_int64(stmt, 1, rowID)
                    bindText(stmt, index: 2, value: sessionId)
                    bindText(stmt, index: 3, value: finalSpeaker)
                    sqlite3_bind_double(stmt, 4, currentTS)
                    bindText(stmt, index: 5, value: finalText)
                    try stepDoneLocked(stmt)
                }
                try executeLocked("COMMIT TRANSACTION;")
            } catch {
                try? executeLocked("ROLLBACK TRANSACTION;")
                throw error
            }
        }
    }

    public func deletePersistedTranscriptRow(rowID: Int64, sessionId: String) throws {
        try lock.withLock {
            try executeLocked("BEGIN IMMEDIATE TRANSACTION;")
            do {
                try withPreparedStatementLocked("DELETE FROM meeting_transcript_fts WHERE rowid = ?;") { stmt in
                    sqlite3_bind_int64(stmt, 1, rowID)
                    try stepDoneLocked(stmt)
                }
                try withPreparedStatementLocked("DELETE FROM meeting_transcripts WHERE id = ? AND session_id = ?;") { stmt in
                    sqlite3_bind_int64(stmt, 1, rowID)
                    bindText(stmt, index: 2, value: sessionId)
                    try stepDoneLocked(stmt)
                }
                try executeLocked("COMMIT TRANSACTION;")
            } catch {
                try? executeLocked("ROLLBACK TRANSACTION;")
                throw error
            }
        }
    }

    /// 原子替换整场会议转写（用于事后高精度重转写、导入或纠错撤销）
    public func replaceSessionTranscripts(sessionId: String, entries: [TranscriptEntry]) throws {
        try lock.withLock {
            try executeLocked("BEGIN IMMEDIATE TRANSACTION;")
            do {
                try bumpTranscriptRevisionLocked(sessionId)
                try withPreparedStatementLocked(
                    "DELETE FROM meeting_transcript_fts WHERE rowid IN (SELECT id FROM meeting_transcripts WHERE session_id = ?);"
                ) { stmt in
                    bindText(stmt, index: 1, value: sessionId)
                    try stepDoneLocked(stmt)
                }
                try withPreparedStatementLocked("DELETE FROM meeting_transcripts WHERE session_id = ?;") { stmt in
                    bindText(stmt, index: 1, value: sessionId)
                    try stepDoneLocked(stmt)
                }
                for entry in entries {
                    let trimmed = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { continue }
                    let encodedSpeaker = Self.encodeStoredSpeaker(entry)
                    try withPreparedStatementLocked(
                        "INSERT INTO meeting_transcripts (session_id, speaker, timestamp_sec, content) VALUES (?, ?, ?, ?);"
                    ) { stmt in
                        bindText(stmt, index: 1, value: sessionId)
                        bindText(stmt, index: 2, value: encodedSpeaker)
                        sqlite3_bind_double(stmt, 3, entry.elapsedSeconds)
                        bindText(stmt, index: 4, value: trimmed)
                        try stepDoneLocked(stmt)
                    }
                    let rowID = sqlite3_last_insert_rowid(db)
                    if entry.isTodo { try markTodoLocked(sessionID: sessionId, rowID: rowID, marked: true) }
                    try withPreparedStatementLocked(
                        "INSERT INTO meeting_transcript_fts (rowid, session_id, speaker, timestamp_sec, content) VALUES (?, ?, ?, ?, ?);"
                    ) { stmt in
                        sqlite3_bind_int64(stmt, 1, rowID)
                        bindText(stmt, index: 2, value: sessionId)
                        bindText(stmt, index: 3, value: encodedSpeaker)
                        sqlite3_bind_double(stmt, 4, entry.elapsedSeconds)
                        bindText(stmt, index: 5, value: trimmed)
                        try stepDoneLocked(stmt)
                    }
                }
                try executeLocked("COMMIT TRANSACTION;")
            } catch {
                try? executeLocked("ROLLBACK TRANSACTION;")
                throw error
            }
        }
    }

    // MARK: - Proposals (Reviewed Edits from Chat / CLI / MCP)

    @discardableResult
    public func createProposal(
        meetingId: String,
        kind: String,
        proposedContent: String,
        source: String = "chat"
    ) throws -> MeetingProposalRecord {
        let normalizedKind = kind == "memo" ? "memo" : "summary"
        guard let session = try listMeetingSessions(limit: 1, id: meetingId).first else {
            throw LocalKnowledgeStoreError.stepFailed("找不到目标会议：\(meetingId)")
        }
        let currentContent = normalizedKind == "memo" ? session.notepadText : session.summaryMarkdown
        let diff = UnifiedDiffBuilder.unifiedText(
            oldText: currentContent,
            newText: proposedContent,
            oldLabel: "current-\(normalizedKind)",
            newLabel: "proposed-\(normalizedKind)"
        )
        let record = MeetingProposalRecord(
            meetingId: meetingId,
            kind: normalizedKind,
            proposedContent: proposedContent,
            diffText: diff,
            source: source,
            status: "pending",
            createdAt: Date()
        )
        try lock.withLock {
            try withPreparedStatementLocked(
                """
                INSERT INTO meeting_proposals (id, meeting_id, kind, proposed_content, diff_text, source, status, created_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?);
                """
            ) { stmt in
                bindText(stmt, index: 1, value: record.id)
                bindText(stmt, index: 2, value: record.meetingId)
                bindText(stmt, index: 3, value: record.kind)
                bindText(stmt, index: 4, value: record.proposedContent)
                bindText(stmt, index: 5, value: record.diffText)
                bindText(stmt, index: 6, value: record.source)
                bindText(stmt, index: 7, value: record.status)
                sqlite3_bind_double(stmt, 8, record.createdAt.timeIntervalSince1970)
                try stepDoneLocked(stmt)
            }
        }
        return record
    }

    public func listProposals(
        meetingId: String? = nil,
        status: String? = nil,
        limit: Int = 50,
        offset: Int = 0
    ) throws -> [MeetingProposalRecord] {
        try lock.withLock {
            var items: [MeetingProposalRecord] = []
            let sql = """
                SELECT id, meeting_id, kind, proposed_content, diff_text, source, status, created_at
                FROM meeting_proposals
                WHERE (?1 IS NULL OR meeting_id = ?1) AND (?2 IS NULL OR status = ?2)
                ORDER BY created_at DESC LIMIT ?3 OFFSET ?4;
                """
            try withPreparedStatementLocked(sql) { stmt in
                if let meetingId { bindText(stmt, index: 1, value: meetingId) }
                if let status { bindText(stmt, index: 2, value: status) }
                sqlite3_bind_int(stmt, 3, Int32(clamping: max(1, limit)))
                sqlite3_bind_int64(stmt, 4, Int64(max(0, offset)))
                while try nextRowLocked(stmt) {
                    items.append(MeetingProposalRecord(
                        id: columnText(stmt, 0),
                        meetingId: columnText(stmt, 1),
                        kind: columnText(stmt, 2),
                        proposedContent: columnText(stmt, 3),
                        diffText: columnText(stmt, 4),
                        source: columnText(stmt, 5),
                        status: columnText(stmt, 6),
                        createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 7))
                    ))
                }
            }
            return items
        }
    }

    public func getProposal(id: String) throws -> MeetingProposalRecord? {
        try lock.withLock {
            var item: MeetingProposalRecord?
            try withPreparedStatementLocked(
                "SELECT id, meeting_id, kind, proposed_content, diff_text, source, status, created_at FROM meeting_proposals WHERE id = ? LIMIT 1;"
            ) { stmt in
                bindText(stmt, index: 1, value: id)
                if try nextRowLocked(stmt) {
                    item = MeetingProposalRecord(
                        id: columnText(stmt, 0),
                        meetingId: columnText(stmt, 1),
                        kind: columnText(stmt, 2),
                        proposedContent: columnText(stmt, 3),
                        diffText: columnText(stmt, 4),
                        source: columnText(stmt, 5),
                        status: columnText(stmt, 6),
                        createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 7))
                    )
                }
            }
            return item
        }
    }

    /// 审阅提案：apply=true 原子写入会议正文并标记 applied；apply=false 仅标记 declined 不改原会议。
    @discardableResult
    public func resolveProposal(id: String, apply: Bool) throws -> MeetingProposalRecord {
        guard var proposal = try getProposal(id: id) else {
            throw LocalKnowledgeStoreError.stepFailed("找不到修订提案：\(id)")
        }
        let targetStatus = apply ? "applied" : "declined"
        try lock.withLock {
            try executeLocked("BEGIN IMMEDIATE TRANSACTION;")
            do {
                if apply {
                    let column = proposal.kind == "memo" ? "notepad_text" : "summary_md"
                    try withPreparedStatementLocked(
                        "UPDATE meeting_sessions SET \(column) = ?, updated_at = ? WHERE id = ?;"
                    ) { stmt in
                        bindText(stmt, index: 1, value: proposal.proposedContent)
                        sqlite3_bind_double(stmt, 2, Date().timeIntervalSince1970)
                        bindText(stmt, index: 3, value: proposal.meetingId)
                        try stepDoneLocked(stmt)
                    }
                }
                try withPreparedStatementLocked(
                    "UPDATE meeting_proposals SET status = ? WHERE id = ?;"
                ) { stmt in
                    bindText(stmt, index: 1, value: targetStatus)
                    bindText(stmt, index: 2, value: id)
                    try stepDoneLocked(stmt)
                }
                try executeLocked("COMMIT TRANSACTION;")
            } catch {
                try? executeLocked("ROLLBACK TRANSACTION;")
                throw error
            }
        }
        proposal.status = targetStatus
        return proposal
    }

    // MARK: - Persistent Speaker Profiles (Cross-Meeting Voiceprints)

    public func upsertSpeakerProfile(_ profile: SpeakerProfileRecord) throws {
        let embData = (try? JSONEncoder().encode(profile.embedding)) ?? Data("[]".utf8)
        let embJSON = String(decoding: embData, as: UTF8.self)
        try lock.withLock {
            try executeLocked("BEGIN IMMEDIATE TRANSACTION;")
            do {
                if profile.isSelf {
                    try executeLocked("UPDATE speaker_profiles SET is_self = 0 WHERE is_self = 1;")
                }
                try withPreparedStatementLocked(
                    """
                    INSERT OR REPLACE INTO speaker_profiles
                        (id, display_name, email, organization, is_self, embedding_json, sample_count, updated_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?);
                    """
                ) { stmt in
                    bindText(stmt, index: 1, value: profile.id)
                    bindText(stmt, index: 2, value: profile.displayName)
                    bindText(stmt, index: 3, value: profile.email)
                    bindText(stmt, index: 4, value: profile.organization)
                    sqlite3_bind_int(stmt, 5, profile.isSelf ? 1 : 0)
                    bindText(stmt, index: 6, value: embJSON)
                    sqlite3_bind_int(stmt, 7, Int32(max(1, profile.sampleCount)))
                    sqlite3_bind_double(stmt, 8, profile.updatedAt.timeIntervalSince1970)
                    try stepDoneLocked(stmt)
                }
                try executeLocked("COMMIT TRANSACTION;")
            } catch {
                try? executeLocked("ROLLBACK TRANSACTION;")
                throw error
            }
        }
    }

    public func listSpeakerProfiles() throws -> [SpeakerProfileRecord] {
        try lock.withLock {
            var profiles: [SpeakerProfileRecord] = []
            try withPreparedStatementLocked(
                "SELECT id, display_name, email, organization, is_self, embedding_json, sample_count, updated_at FROM speaker_profiles ORDER BY is_self DESC, updated_at DESC;"
            ) { stmt in
                while try nextRowLocked(stmt) {
                    let embStr = columnText(stmt, 5)
                    let emb = (try? JSONDecoder().decode([Float].self, from: Data(embStr.utf8))) ?? []
                    profiles.append(SpeakerProfileRecord(
                        id: columnText(stmt, 0),
                        displayName: columnText(stmt, 1),
                        email: columnText(stmt, 2),
                        organization: columnText(stmt, 3),
                        isSelf: sqlite3_column_int(stmt, 4) != 0,
                        embedding: emb,
                        sampleCount: Int(sqlite3_column_int(stmt, 6)),
                        updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 7))
                    ))
                }
            }
            return profiles
        }
    }

    public func deleteSpeakerProfile(id: String) throws {
        try lock.withLock {
            try withPreparedStatementLocked("DELETE FROM speaker_profiles WHERE id = ?;") { stmt in
                bindText(stmt, index: 1, value: id)
                try stepDoneLocked(stmt)
            }
        }
    }

    public func deleteMeetingSession(id: String, keepConfirmedTasks: Bool = false) throws {
        try lock.withLock {
            try executeLocked("BEGIN IMMEDIATE TRANSACTION;")
            do {
                try removeFollowUpsLocked(id, keepConfirmedTasks: keepConfirmedTasks)
                try withPreparedStatementLocked(
                    "DELETE FROM meeting_transcript_fts WHERE rowid IN (SELECT id FROM meeting_transcripts WHERE session_id = ?);"
                ) { stmt in
                    bindText(stmt, index: 1, value: id)
                    try stepDoneLocked(stmt)
                }
                try withPreparedStatementLocked("DELETE FROM meeting_transcripts WHERE session_id = ?;") { stmt in
                    bindText(stmt, index: 1, value: id)
                    try stepDoneLocked(stmt)
                }
                try withPreparedStatementLocked("DELETE FROM meeting_sessions WHERE id = ?;") { stmt in
                    bindText(stmt, index: 1, value: id)
                    try stepDoneLocked(stmt)
                }
                try executeLocked("COMMIT TRANSACTION;")
            } catch {
                try? executeLocked("ROLLBACK TRANSACTION;")
                throw error
            }
        }
    }

    /// 跨历史会议联合检索：结合 FTS5 MATCH 与中文 LIKE 子串召回，定位“过去哪场会议几点说过什么”
    public func searchAcrossPastMeetings(
        query: String,
        excludingSessionId: String? = nil,
        limit: Int = 5
    ) throws -> [PastMeetingHit] {
        let terms = Self.extractSearchTerms(from: query)
        guard !terms.isEmpty, limit > 0 else { return [] }

        return try lock.withLock {
            var hitsByKey: [String: PastMeetingHit] = [:]

            let ftsExpression = terms
                .map { "\"\($0.replacingOccurrences(of: "\"", with: "\"\""))\"*" }
                .joined(separator: " OR ")

            if !ftsExpression.isEmpty {
                let ftsSQL = """
                SELECT t.session_id, COALESCE(s.window_title, '历史会议'), COALESCE(s.started_at, 0), t.speaker, t.timestamp_sec, t.content, t.rowid
                FROM meeting_transcript_fts t
                LEFT JOIN meeting_sessions s ON s.id = t.session_id
                WHERE meeting_transcript_fts MATCH ? AND s.deleted_at IS NULL AND (? IS NULL OR t.session_id != ?)
                LIMIT ?;
                """
                try withPreparedStatementLocked(ftsSQL) { stmt in
                    bindText(stmt, index: 1, value: ftsExpression)
                    if let excludingSessionId {
                        bindText(stmt, index: 2, value: excludingSessionId)
                        bindText(stmt, index: 3, value: excludingSessionId)
                    } else {
                        sqlite3_bind_null(stmt, 2)
                        sqlite3_bind_null(stmt, 3)
                    }
                    sqlite3_bind_int(stmt, 4, Int32(limit * 2))
                    while try nextRowLocked(stmt) {
                        let sid = columnText(stmt, 0)
                        let sec = sqlite3_column_double(stmt, 4)
                        let content = columnText(stmt, 5)
                        let spkMeta = Self.decodeStoredSpeaker(columnText(stmt, 3))
                        let key = String(sqlite3_column_int64(stmt, 6))
                        hitsByKey[key] = PastMeetingHit(
                            id: key,
                            sessionId: sid,
                            windowTitle: columnText(stmt, 1),
                            startedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 2)),
                            speaker: spkMeta.displayName ?? spkMeta.speaker.displayBadge,
                            elapsedSeconds: sec,
                            content: content
                        )
                    }
                }
            }

            let cappedTerms = Array(terms.prefix(4))
            if hitsByKey.count < limit && !cappedTerms.isEmpty {
                let likeClauses = cappedTerms.map { _ in "t.content LIKE ?" }.joined(separator: " OR ")
                let likeSQL = """
                SELECT t.session_id, COALESCE(s.window_title, '历史会议'), COALESCE(s.started_at, 0), t.speaker, t.timestamp_sec, t.content, t.id
                FROM meeting_transcripts t
                LEFT JOIN meeting_sessions s ON s.id = t.session_id
                WHERE (\(likeClauses)) AND s.deleted_at IS NULL AND (? IS NULL OR t.session_id != ?)
                LIMIT ?;
                """
                try withPreparedStatementLocked(likeSQL) { stmt in
                    for (idx, term) in cappedTerms.enumerated() {
                        let pattern = "%\(Self.escapeLikePattern(term))%"
                        bindText(stmt, index: Int32(idx + 1), value: pattern)
                    }
                    let baseIdx = Int32(cappedTerms.count)
                    if let excludingSessionId {
                        bindText(stmt, index: baseIdx + 1, value: excludingSessionId)
                        bindText(stmt, index: baseIdx + 2, value: excludingSessionId)
                    } else {
                        sqlite3_bind_null(stmt, baseIdx + 1)
                        sqlite3_bind_null(stmt, baseIdx + 2)
                    }
                    sqlite3_bind_int(stmt, baseIdx + 3, Int32(limit))
                    while try nextRowLocked(stmt) {
                        let sid = columnText(stmt, 0)
                        let sec = sqlite3_column_double(stmt, 4)
                        let content = columnText(stmt, 5)
                        let spkMeta = Self.decodeStoredSpeaker(columnText(stmt, 3))
                        let key = String(sqlite3_column_int64(stmt, 6))
                        if hitsByKey[key] == nil {
                            hitsByKey[key] = PastMeetingHit(
                                id: key,
                                sessionId: sid,
                                windowTitle: columnText(stmt, 1),
                                startedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 2)),
                                speaker: spkMeta.displayName ?? spkMeta.speaker.displayBadge,
                                elapsedSeconds: sec,
                                content: content
                            )
                        }
                    }
                }
            }

            return hitsByKey.values
                .sorted { $0.startedAt > $1.startedAt }
                .prefix(limit)
                .map { $0 }
        }
    }

    public func appendTranscriptLine(sessionId: String, entry: TranscriptEntry) throws {
        let trimmed = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let encodedSpeaker = Self.encodeStoredSpeaker(entry)
        try lock.withLock {
            try executeLocked("BEGIN IMMEDIATE TRANSACTION;")
            do {
                try withPreparedStatementLocked(
                    "INSERT INTO meeting_transcripts (session_id, speaker, timestamp_sec, content) VALUES (?, ?, ?, ?);"
                ) { stmt in
                    bindText(stmt, index: 1, value: sessionId)
                    bindText(stmt, index: 2, value: encodedSpeaker)
                    sqlite3_bind_double(stmt, 3, entry.elapsedSeconds)
                    bindText(stmt, index: 4, value: trimmed)
                    try stepDoneLocked(stmt)
                }
                let rowID = sqlite3_last_insert_rowid(db)
                if entry.isTodo { try markTodoLocked(sessionID: sessionId, rowID: rowID, marked: true) }
                try withPreparedStatementLocked(
                    "INSERT INTO meeting_transcript_fts (rowid, session_id, speaker, timestamp_sec, content) VALUES (?, ?, ?, ?, ?);"
                ) { stmt in
                    sqlite3_bind_int64(stmt, 1, rowID)
                    bindText(stmt, index: 2, value: sessionId)
                    bindText(stmt, index: 3, value: encodedSpeaker)
                    sqlite3_bind_double(stmt, 4, entry.elapsedSeconds)
                    bindText(stmt, index: 5, value: trimmed)
                    try stepDoneLocked(stmt)
                }
                try executeLocked("COMMIT TRANSACTION;")
                trackTranscriptRowIDLocked(entry.id, rowID: rowID)
            } catch {
                try? executeLocked("ROLLBACK TRANSACTION;")
                throw error
            }
        }
    }

    public func updateTranscriptLineText(sessionId: String, entry: TranscriptEntry) throws {
        let trimmed = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let encodedSpeaker = Self.encodeStoredSpeaker(entry)
        try lock.withLock {
            guard let existingRowID = transcriptRowIDs[entry.id] else {
                try executeLocked("BEGIN IMMEDIATE TRANSACTION;")
                do {
                    try withPreparedStatementLocked(
                        "INSERT INTO meeting_transcripts (session_id, speaker, timestamp_sec, content) VALUES (?, ?, ?, ?);"
                    ) { stmt in
                        bindText(stmt, index: 1, value: sessionId)
                        bindText(stmt, index: 2, value: encodedSpeaker)
                        sqlite3_bind_double(stmt, 3, entry.elapsedSeconds)
                        bindText(stmt, index: 4, value: trimmed)
                        try stepDoneLocked(stmt)
                    }
                    let rowID = sqlite3_last_insert_rowid(db)
                    try withPreparedStatementLocked(
                        "INSERT INTO meeting_transcript_fts (rowid, session_id, speaker, timestamp_sec, content) VALUES (?, ?, ?, ?, ?);"
                    ) { stmt in
                        sqlite3_bind_int64(stmt, 1, rowID)
                        bindText(stmt, index: 2, value: sessionId)
                        bindText(stmt, index: 3, value: encodedSpeaker)
                        sqlite3_bind_double(stmt, 4, entry.elapsedSeconds)
                        bindText(stmt, index: 5, value: trimmed)
                        try stepDoneLocked(stmt)
                    }
                    try executeLocked("COMMIT TRANSACTION;")
                    trackTranscriptRowIDLocked(entry.id, rowID: rowID)
                } catch {
                    try? executeLocked("ROLLBACK TRANSACTION;")
                    throw error
                }
                return
            }

            try executeLocked("BEGIN IMMEDIATE TRANSACTION;")
            do {
                try withPreparedStatementLocked(
                    "UPDATE meeting_transcripts SET speaker = ?, timestamp_sec = ?, content = ? WHERE id = ?;"
                ) { stmt in
                    bindText(stmt, index: 1, value: encodedSpeaker)
                    sqlite3_bind_double(stmt, 2, entry.elapsedSeconds)
                    bindText(stmt, index: 3, value: trimmed)
                    sqlite3_bind_int64(stmt, 4, existingRowID)
                    try stepDoneLocked(stmt)
                }
                try withPreparedStatementLocked("DELETE FROM meeting_transcript_fts WHERE rowid = ?;") { stmt in
                    sqlite3_bind_int64(stmt, 1, existingRowID)
                    try stepDoneLocked(stmt)
                }
                try withPreparedStatementLocked(
                    "INSERT INTO meeting_transcript_fts (rowid, session_id, speaker, timestamp_sec, content) VALUES (?, ?, ?, ?, ?);"
                ) { stmt in
                    sqlite3_bind_int64(stmt, 1, existingRowID)
                    bindText(stmt, index: 2, value: sessionId)
                    bindText(stmt, index: 3, value: encodedSpeaker)
                    sqlite3_bind_double(stmt, 4, entry.elapsedSeconds)
                    bindText(stmt, index: 5, value: trimmed)
                    try stepDoneLocked(stmt)
                }
                try executeLocked("COMMIT TRANSACTION;")
                trackTranscriptRowIDLocked(entry.id, rowID: existingRowID)
            } catch {
                try? executeLocked("ROLLBACK TRANSACTION;")
                throw error
            }
        }
    }

    public func updateSpeakerNameInSession(sessionId: String, clusterID: String, newName: String) throws {
        let cleanName = newName.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "|", with: " ")
        guard !sessionId.isEmpty, !clusterID.isEmpty, !cleanName.isEmpty else { return }
        let updatedSpeakerToken = "window|\(clusterID)|\(cleanName)"

        try lock.withLock {
            var rowsToReplace: [(rowid: Int64, timestampSec: Double, content: String)] = []
            try withPreparedStatementLocked(
                "SELECT id, speaker, timestamp_sec, content FROM meeting_transcripts WHERE session_id = ?;"
            ) { stmt in
                bindText(stmt, index: 1, value: sessionId)
                while try nextRowLocked(stmt) {
                    let rowid = sqlite3_column_int64(stmt, 0)
                    let rawSpeaker = columnText(stmt, 1)
                    let decoded = Self.decodeStoredSpeaker(rawSpeaker)
                    if decoded.speaker == .window && decoded.clusterID == clusterID {
                        rowsToReplace.append((rowid, sqlite3_column_double(stmt, 2), columnText(stmt, 3)))
                    }
                }
            }

            guard !rowsToReplace.isEmpty else { return }
            try executeLocked("BEGIN IMMEDIATE TRANSACTION;")
            do {
                for row in rowsToReplace {
                    try withPreparedStatementLocked(
                        "UPDATE meeting_transcripts SET speaker = ? WHERE id = ?;"
                    ) { stmt in
                        bindText(stmt, index: 1, value: updatedSpeakerToken)
                        sqlite3_bind_int64(stmt, 2, row.rowid)
                        try stepDoneLocked(stmt)
                    }
                    try withPreparedStatementLocked("DELETE FROM meeting_transcript_fts WHERE rowid = ?;") { stmt in
                        sqlite3_bind_int64(stmt, 1, row.rowid)
                        try stepDoneLocked(stmt)
                    }
                    try withPreparedStatementLocked(
                        "INSERT INTO meeting_transcript_fts (rowid, session_id, speaker, timestamp_sec, content) VALUES (?, ?, ?, ?, ?);"
                    ) { stmt in
                        sqlite3_bind_int64(stmt, 1, row.rowid)
                        bindText(stmt, index: 2, value: sessionId)
                        bindText(stmt, index: 3, value: updatedSpeakerToken)
                        sqlite3_bind_double(stmt, 4, row.timestampSec)
                        bindText(stmt, index: 5, value: row.content)
                        try stepDoneLocked(stmt)
                    }
                }
                try executeLocked("COMMIT TRANSACTION;")
            } catch {
                try? executeLocked("ROLLBACK TRANSACTION;")
                throw error
            }
        }
    }

    /// Resolve a hit in the same order used by the transcript reader, even for simultaneous speakers.
    public func transcriptOffset(for hit: PastMeetingHit) throws -> Int {
        try lock.withLock {
            guard let hitID = Int64(hit.id) else {
                throw LocalKnowledgeStoreError.stepFailed("原文已变化，请重新搜索")
            }
            var targetTimestamp: Double?
            try withPreparedStatementLocked(
                "SELECT timestamp_sec FROM meeting_transcripts WHERE id = ? AND session_id = ? AND content = ?;"
            ) { stmt in
                sqlite3_bind_int64(stmt, 1, hitID)
                bindText(stmt, index: 2, value: hit.sessionId)
                bindText(stmt, index: 3, value: hit.content)
                if try nextRowLocked(stmt) {
                    targetTimestamp = sqlite3_column_double(stmt, 0)
                }
            }
            guard let targetTimestamp else {
                throw LocalKnowledgeStoreError.stepFailed("原文已变化，请重新搜索")
            }
            var offset = 0
            try withPreparedStatementLocked(
                """
                SELECT COUNT(*) FROM meeting_transcripts
                WHERE session_id = ? AND (timestamp_sec < ? OR (timestamp_sec = ? AND id < ?));
                """
            ) { stmt in
                bindText(stmt, index: 1, value: hit.sessionId)
                sqlite3_bind_double(stmt, 2, targetTimestamp)
                sqlite3_bind_double(stmt, 3, targetTimestamp)
                sqlite3_bind_int64(stmt, 4, hitID)
                if try nextRowLocked(stmt) {
                    offset = Int(sqlite3_column_int64(stmt, 0))
                }
            }
            return offset
        }
    }

    public func fetchTranscriptLines(sessionId: String, limit: Int = 200, offset: Int = 0) throws -> [TranscriptEntry] {
        try lock.withLock {
            var rows: [TranscriptEntry] = []
            try withPreparedStatementLocked(
                "SELECT id, speaker, timestamp_sec, content FROM meeting_transcripts WHERE session_id = ? AND NOT EXISTS (SELECT 1 FROM meeting_sessions s WHERE s.id = session_id AND s.deleted_at IS NOT NULL) ORDER BY timestamp_sec, id LIMIT ? OFFSET ?;"
            ) { stmt in
                bindText(stmt, index: 1, value: sessionId)
                sqlite3_bind_int(stmt, 2, Int32(clamping: max(1, limit)))
                sqlite3_bind_int64(stmt, 3, Int64(max(0, offset)))
                while try nextRowLocked(stmt) {
                    let rowID = sqlite3_column_int64(stmt, 0)
                    let rawSpeaker = columnText(stmt, 1)
                    let spk = Self.decodeStoredSpeaker(rawSpeaker)
                    let elapsed = sqlite3_column_double(stmt, 2)
                    let content = columnText(stmt, 3)
                    rows.append(TranscriptEntry(
                        elapsedSeconds: elapsed,
                        speaker: spk.speaker,
                        text: content,
                        isFinal: true,
                        speakerClusterID: spk.clusterID,
                        speakerName: spk.displayName,
                        dbRowID: rowID
                    ))
                }
            }
            return rows
        }
    }

    public static func encodeStoredSpeaker(_ entry: TranscriptEntry) -> String {
        if entry.speaker == .mic {
            let name = (entry.speakerName ?? "").replacingOccurrences(of: "|", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? "mic" : "mic||\(name)"
        }
        guard entry.speaker == .window else {
            return entry.speaker.rawValue
        }
        let cid = (entry.speakerClusterID ?? "").replacingOccurrences(of: "|", with: "-")
        let name = (entry.speakerName ?? "").replacingOccurrences(of: "|", with: " ")
        if cid.isEmpty && name.isEmpty {
            return "window"
        }
        return "window|\(cid)|\(name)"
    }

    public static func decodeStoredSpeaker(_ raw: String) -> (speaker: TranscriptSpeaker, clusterID: String?, displayName: String?) {
        if raw == "mic" { return (.mic, nil, nil) }
        if raw.hasPrefix("mic|") {
            let parts = raw.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
            let name = parts.count > 2 && !parts[2].isEmpty ? String(parts[2]) : nil
            return (.mic, nil, name)
        }
        if raw == "note" { return (.note, nil, nil) }
        if raw.hasPrefix("window|") {
            let parts = raw.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
            let cid = parts.count > 1 && !parts[1].isEmpty ? String(parts[1]) : nil
            let name = parts.count > 2 && !parts[2].isEmpty ? String(parts[2]) : nil
            return (.window, cid, name)
        }
        return (.window, nil, nil)
    }

    public func searchTranscripts(query: String, sessionId: String? = nil, limit: Int = 8) throws -> [String] {
        let terms = Self.extractSearchTerms(from: query)
        guard !terms.isEmpty, limit > 0 else { return [] }
        return try lock.withLock {
            var hits: [String] = []
            for term in terms.prefix(4) {
                let pattern = "%\(Self.escapeLikePattern(term))%"
                let sql: String
                if sessionId != nil {
                    sql = "SELECT speaker, timestamp_sec, content FROM meeting_transcripts WHERE session_id = ? AND NOT EXISTS (SELECT 1 FROM meeting_sessions s WHERE s.id = session_id AND s.deleted_at IS NOT NULL) AND content LIKE ? LIMIT ?;"
                } else {
                    sql = "SELECT speaker, timestamp_sec, content FROM meeting_transcripts WHERE NOT EXISTS (SELECT 1 FROM meeting_sessions s WHERE s.id = session_id AND s.deleted_at IS NOT NULL) AND content LIKE ? LIMIT ?;"
                }
                try withPreparedStatementLocked(sql) { stmt in
                    if let sessionId {
                        bindText(stmt, index: 1, value: sessionId)
                        bindText(stmt, index: 2, value: pattern)
                        sqlite3_bind_int(stmt, 3, Int32(limit))
                    } else {
                        bindText(stmt, index: 1, value: pattern)
                        sqlite3_bind_int(stmt, 2, Int32(limit))
                    }
                    while sqlite3_step(stmt) == SQLITE_ROW {
                        let speaker = columnText(stmt, 0)
                        let sec = Int(sqlite3_column_double(stmt, 1))
                        let content = columnText(stmt, 2)
                        let line = String(format: "[%02d:%02d %@] %@", sec / 60, sec % 60, speaker, content)
                        if !hits.contains(line) {
                            hits.append(line)
                        }
                    }
                }
            }
            return Array(hits.prefix(limit))
        }
    }

    // MARK: - Private SQLite Helpers

    private func deleteSourceLocked(id: String) throws {
        try withPreparedStatementLocked("DELETE FROM knowledge_chunks_fts WHERE source_id = ?;") { stmt in
            bindText(stmt, index: 1, value: id)
            try stepDoneLocked(stmt)
        }
        try withPreparedStatementLocked("DELETE FROM knowledge_chunks WHERE source_id = ?;") { stmt in
            bindText(stmt, index: 1, value: id)
            try stepDoneLocked(stmt)
        }
        try withPreparedStatementLocked("DELETE FROM knowledge_sources WHERE id = ?;") { stmt in
            bindText(stmt, index: 1, value: id)
            try stepDoneLocked(stmt)
        }
    }

    func executeLocked(_ sql: String) throws {
        var errorMessage: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errorMessage) != SQLITE_OK {
            let msg = errorMessage.map { String(cString: $0) } ?? currentErrorMessage()
            sqlite3_free(errorMessage)
            throw LocalKnowledgeStoreError.stepFailed(msg)
        }
    }

    func withPreparedStatementLocked(_ sql: String, body: (OpaquePointer) throws -> Void) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw LocalKnowledgeStoreError.prepareFailed(currentErrorMessage())
        }
        defer { sqlite3_finalize(stmt) }
        try body(stmt)
    }

    func nextRowLocked(_ stmt: OpaquePointer) throws -> Bool {
        switch sqlite3_step(stmt) {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default: throw LocalKnowledgeStoreError.stepFailed(currentErrorMessage())
        }
    }

    func stepDoneLocked(_ stmt: OpaquePointer) throws {
        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else {
            throw LocalKnowledgeStoreError.stepFailed(currentErrorMessage())
        }
    }

    func bindText(_ stmt: OpaquePointer, index: Int32, value: String) {
        value.withCString { cString in
            _ = sqlite3_bind_text(stmt, index, cString, -1, sqliteTransientDestructor)
        }
    }

    func columnText(_ stmt: OpaquePointer, _ index: Int32) -> String {
        guard let ptr = sqlite3_column_text(stmt, index) else { return "" }
        return String(cString: ptr)
    }

    private func currentErrorMessage() -> String {
        guard let db else { return "数据库已关闭" }
        return String(cString: sqlite3_errmsg(db))
    }

    // MARK: - Chunking & Query Tokenizing

    struct RawChunk {
        let heading: String
        let content: String
    }

    static func chunkText(_ raw: String, defaultHeading: String, maxCharacters: Int) -> [RawChunk] {
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        var chunks: [RawChunk] = []
        var currentHeading = defaultHeading
        var buffer = ""

        func flushBuffer() {
            let trimmed = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                buffer = ""
                return
            }
            if trimmed.count <= maxCharacters {
                chunks.append(RawChunk(heading: currentHeading, content: trimmed))
            } else {
                var idx = trimmed.startIndex
                while idx < trimmed.endIndex {
                    let end = trimmed.index(idx, offsetBy: maxCharacters, limitedBy: trimmed.endIndex) ?? trimmed.endIndex
                    chunks.append(RawChunk(heading: currentHeading, content: String(trimmed[idx..<end])))
                    idx = end
                }
            }
            buffer = ""
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") {
                flushBuffer()
                currentHeading = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
                if currentHeading.isEmpty { currentHeading = defaultHeading }
                continue
            }
            if buffer.count + line.count + 1 > maxCharacters && !buffer.isEmpty {
                flushBuffer()
            }
            buffer.append(line)
            buffer.append("\n")
        }
        flushBuffer()
        return chunks
    }

    static func extractSearchTerms(from query: String) -> [String] {
        let stopWords: Set<String> = [
            "请问", "什么", "怎么", "如何", "为什么", "一下", "我们", "你们", "这个", "那个", "关于",
            "the", "and", "for", "with", "what", "how", "why", "can", "you", "this", "that"
        ]
        let separators = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        let roughParts = query.components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 2 && !stopWords.contains($0.lowercased()) }

        var terms: [String] = []
        for part in roughParts {
            if !terms.contains(part) {
                terms.append(part)
            }
            // 对较长纯中文提问提取 2-3 字滑窗词根，提升中文无空格段落匹配率
            let cjkScalars = part.unicodeScalars.filter { $0.value >= 0x4E00 && $0.value <= 0x9FFF }
            if cjkScalars.count >= 4 {
                let chars = Array(part)
                for i in 0..<(chars.count - 1) where terms.count < 12 {
                    let two = String([chars[i], chars[i + 1]])
                    if !stopWords.contains(two) && !terms.contains(two) {
                        terms.append(two)
                    }
                }
            }
        }
        return Array(terms.prefix(12))
    }

    private static func escapeLikePattern(_ s: String) -> String {
        s.replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }
}
