using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.Json;
using Microsoft.Data.Sqlite;

namespace DingPin.Windows.Services;

public sealed record StoredMeetingSession(
    string Id,
    DateTimeOffset StartedAtUtc,
    DateTimeOffset? EndedAtUtc,
    string WindowTitle,
    string AppBundleId,
    string ModeId,
    string SummaryMarkdown,
    string NotepadText,
    string FolderPath = "",
    string TemplateId = "auto",
    string CalendarSeriesId = "",
    string PreMeetingMemo = "",
    string AudioFilePath = "",
    DateTimeOffset? DeletedAtUtc = null,
    DateTimeOffset? UpdatedAtUtc = null);

public sealed record StoredTranscriptLine(
    long RowId,
    string SessionId,
    string SpeakerToken,
    double ElapsedSeconds,
    string Content)
{
    public string DisplaySpeaker
    {
        get
        {
            if (SpeakerToken == "mic" || SpeakerToken == "Me") return "我";
            if (SpeakerToken.StartsWith("mic|", StringComparison.Ordinal))
            {
                var parts = SpeakerToken.Split('|', 3);
                return parts.Length > 2 && !string.IsNullOrWhiteSpace(parts[2]) ? parts[2] : "我";
            }
            if (SpeakerToken == "note") return "标记";
            if (SpeakerToken.StartsWith("window|", StringComparison.Ordinal))
            {
                var parts = SpeakerToken.Split('|', 3);
                return parts.Length > 2 && !string.IsNullOrWhiteSpace(parts[2]) ? parts[2] : "对方";
            }
            return SpeakerToken == "Remote" ? "对方" : SpeakerToken;
        }
    }
}

public sealed record StoredPastMeetingHit(
    long RowId,
    string SessionId,
    string WindowTitle,
    DateTimeOffset StartedAtUtc,
    string Speaker,
    double ElapsedSeconds,
    string Content);

public sealed record StoredMeetingProposal(
    string Id,
    string MeetingId,
    string Kind,
    string ProposedContent,
    string DiffText,
    string Source,
    string Status,
    DateTimeOffset CreatedAtUtc);

public sealed record StoredSpeakerProfile(
    string Id,
    string DisplayName,
    string Email,
    string Organization,
    bool IsSelf,
    float[] Embedding,
    int SampleCount,
    DateTimeOffset UpdatedAtUtc);

/// <summary>
/// Local SQLite + FTS5 meeting storage on Windows sharing the exact same schema contract as macOS
/// <c>LocalKnowledgeFTSStore.swift</c> (<c>%LocalAppData%\TallyMeeting\knowledge.sqlite</c>).
/// </summary>
public sealed partial class LocalMeetingStore : IDisposable
{
    private readonly object _lock = new();
    private readonly SqliteConnection _connection;

    public string DatabasePath { get; }

    public LocalMeetingStore(string? databasePath = null)
    {
        DatabasePath = string.IsNullOrWhiteSpace(databasePath) ? DefaultDatabasePath() : databasePath;
        if (DatabasePath != ":memory:")
        {
            var dir = Path.GetDirectoryName(DatabasePath);
            if (!string.IsNullOrWhiteSpace(dir)) Directory.CreateDirectory(dir);
        }
        var csb = new SqliteConnectionStringBuilder
        {
            DataSource = DatabasePath,
            Mode = DatabasePath == ":memory:" ? SqliteOpenMode.Memory : SqliteOpenMode.ReadWriteCreate,
            Cache = SqliteCacheMode.Shared
        };
        _connection = new SqliteConnection(csb.ToString());
        _connection.Open();
        try
        {
            BackupBeforeFollowUpMigration();
            MigrateSchema();
            PrepareInsights();
        }
        catch
        {
            _connection.Dispose();
            throw;
        }
    }

    public static string DefaultDatabasePath()
    {
        var dir = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            MeetingEdition.Storage);
        Directory.CreateDirectory(dir);
        return Path.Combine(dir, "knowledge.sqlite");
    }

    private void MigrateSchema()
    {
        lock (_lock)
        {
            if (DatabasePath != ":memory:")
            {
                ExecuteNonQuery("PRAGMA journal_mode = WAL;");
                ExecuteNonQuery("PRAGMA synchronous = NORMAL;");
            }

            string[] ddl =
            {
                """
                CREATE TABLE IF NOT EXISTS meeting_sessions (
                    id TEXT PRIMARY KEY,
                    started_at REAL NOT NULL,
                    ended_at REAL,
                    window_title TEXT NOT NULL,
                    app_bundle_id TEXT NOT NULL,
                    mode_id TEXT NOT NULL,
                    summary_md TEXT NOT NULL DEFAULT '',
                    notepad_text TEXT NOT NULL DEFAULT '',
                    folder_path TEXT NOT NULL DEFAULT '',
                    template_id TEXT NOT NULL DEFAULT 'auto',
                    calendar_series_id TEXT NOT NULL DEFAULT '',
                    pre_meeting_memo TEXT NOT NULL DEFAULT '',
                    audio_file_path TEXT NOT NULL DEFAULT '',
                    deleted_at REAL,
                    updated_at REAL NOT NULL DEFAULT 0
                );
                """,
                "CREATE INDEX IF NOT EXISTS idx_meeting_sessions_started_id ON meeting_sessions(started_at DESC, id DESC);",
                """
                CREATE TABLE IF NOT EXISTS meeting_transcripts (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    session_id TEXT NOT NULL,
                    speaker TEXT NOT NULL,
                    timestamp_sec REAL NOT NULL,
                    content TEXT NOT NULL
                );
                """,
                "CREATE INDEX IF NOT EXISTS idx_meeting_transcripts_session_ts ON meeting_transcripts(session_id, timestamp_sec, id);",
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
                "CREATE INDEX IF NOT EXISTS idx_meeting_proposals_meeting_status ON meeting_proposals(meeting_id, status, created_at DESC);",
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
                """,
                """
                CREATE TABLE IF NOT EXISTS series_template_bindings (
                    series_id TEXT PRIMARY KEY,
                    template_id TEXT NOT NULL DEFAULT 'auto',
                    folder_path TEXT NOT NULL DEFAULT '',
                    updated_at REAL NOT NULL
                );
                """
            };
            foreach (var sql in ddl) ExecuteNonQuery(sql);

            string[] compatAlters =
            {
                "ALTER TABLE meeting_sessions ADD COLUMN notepad_text TEXT NOT NULL DEFAULT '';",
                "ALTER TABLE meeting_sessions ADD COLUMN folder_path TEXT NOT NULL DEFAULT '';",
                "ALTER TABLE meeting_sessions ADD COLUMN template_id TEXT NOT NULL DEFAULT 'auto';",
                "ALTER TABLE meeting_sessions ADD COLUMN calendar_series_id TEXT NOT NULL DEFAULT '';",
                "ALTER TABLE meeting_sessions ADD COLUMN pre_meeting_memo TEXT NOT NULL DEFAULT '';",
                "ALTER TABLE meeting_sessions ADD COLUMN audio_file_path TEXT NOT NULL DEFAULT '';",
                "ALTER TABLE meeting_sessions ADD COLUMN deleted_at REAL;",
                "ALTER TABLE meeting_sessions ADD COLUMN updated_at REAL NOT NULL DEFAULT 0;"
            };
            foreach (var alter in compatAlters)
            {
                try { ExecuteNonQuery(alter); }
                catch (SqliteException ex) when (ex.SqliteErrorCode == 1 && ex.Message.Contains("duplicate column name")) { }
            }
            MigrateFollowUps();
        }
    }

    public void SaveSession(StoredMeetingSession session)
    {
        lock (_lock)
        {
            using var tx = _connection.BeginTransaction();
            using var cmd = _connection.CreateCommand();
            cmd.Transaction = tx;
            cmd.CommandText = """
                INSERT OR REPLACE INTO meeting_sessions (
                    id, started_at, ended_at, window_title, app_bundle_id, mode_id, summary_md, notepad_text,
                    folder_path, template_id, calendar_series_id, pre_meeting_memo, audio_file_path, deleted_at, updated_at
                ) VALUES ($id, $started, $ended, $title, $app, $mode, $summary, $notepad, $folder, $tpl, $series, $pre, $audio, $deleted, $updated);
                """;
            cmd.Parameters.AddWithValue("$id", session.Id);
            cmd.Parameters.AddWithValue("$started", session.StartedAtUtc.ToUnixTimeMilliseconds() / 1000.0);
            cmd.Parameters.AddWithValue("$ended", session.EndedAtUtc.HasValue ? session.EndedAtUtc.Value.ToUnixTimeMilliseconds() / 1000.0 : DBNull.Value);
            cmd.Parameters.AddWithValue("$title", session.WindowTitle);
            cmd.Parameters.AddWithValue("$app", session.AppBundleId);
            cmd.Parameters.AddWithValue("$mode", session.ModeId);
            cmd.Parameters.AddWithValue("$summary", session.SummaryMarkdown ?? "");
            cmd.Parameters.AddWithValue("$notepad", session.NotepadText ?? "");
            cmd.Parameters.AddWithValue("$folder", session.FolderPath ?? "");
            cmd.Parameters.AddWithValue("$tpl", string.IsNullOrWhiteSpace(session.TemplateId) ? "auto" : session.TemplateId);
            cmd.Parameters.AddWithValue("$series", session.CalendarSeriesId ?? "");
            cmd.Parameters.AddWithValue("$pre", session.PreMeetingMemo ?? "");
            cmd.Parameters.AddWithValue("$audio", session.AudioFilePath ?? "");
            cmd.Parameters.AddWithValue("$deleted", session.DeletedAtUtc.HasValue ? session.DeletedAtUtc.Value.ToUnixTimeMilliseconds() / 1000.0 : DBNull.Value);
            cmd.Parameters.AddWithValue("$updated", (session.UpdatedAtUtc ?? DateTimeOffset.UtcNow).ToUnixTimeMilliseconds() / 1000.0);
            cmd.ExecuteNonQuery();
            Run(tx, "INSERT OR IGNORE INTO meeting_followup_sessions(session_id,zone) VALUES($p0,$p1)", session.Id, TimeZoneInfo.Local.Id);
            tx.Commit();
        }
    }

    public IReadOnlyList<StoredMeetingSession> ListSessions(
        int limit = 50,
        string? id = null,
        string? folderPath = null,
        string? query = null,
        bool includeDeleted = false)
    {
        lock (_lock)
        {
            var results = new List<StoredMeetingSession>();
            using var cmd = _connection.CreateCommand();
            var cleanFolder = string.IsNullOrWhiteSpace(folderPath) ? null : folderPath.Trim();
            var cleanQuery = string.IsNullOrWhiteSpace(query) ? null : query.Trim();
            cmd.CommandText = """
                SELECT id, started_at, ended_at, window_title, app_bundle_id, mode_id, summary_md,
                       COALESCE(notepad_text, ''), COALESCE(folder_path, ''), COALESCE(template_id, 'auto'),
                       COALESCE(calendar_series_id, ''), COALESCE(pre_meeting_memo, ''),
                       COALESCE(audio_file_path, ''), deleted_at, COALESCE(updated_at, started_at)
                FROM meeting_sessions
                WHERE ($id IS NULL OR id = $id)
                  AND ($incDel = 1 OR deleted_at IS NULL)
                  AND ($folder IS NULL OR COALESCE(folder_path, '') = $folder OR COALESCE(folder_path, '') LIKE $folderPrefix)
                  AND ($q IS NULL OR window_title LIKE $q OR summary_md LIKE $q OR notepad_text LIKE $q)
                ORDER BY started_at DESC, id DESC
                LIMIT $limit;
                """;
            cmd.Parameters.AddWithValue("$id", (object?)id ?? DBNull.Value);
            cmd.Parameters.AddWithValue("$incDel", includeDeleted ? 1 : 0);
            cmd.Parameters.AddWithValue("$folder", (object?)cleanFolder ?? DBNull.Value);
            cmd.Parameters.AddWithValue("$folderPrefix", cleanFolder is null ? DBNull.Value : EscapeLike(cleanFolder) + "/%");
            cmd.Parameters.AddWithValue("$q", cleanQuery is null ? DBNull.Value : "%" + EscapeLike(cleanQuery) + "%");
            cmd.Parameters.AddWithValue("$limit", Math.Max(1, limit));

            using var reader = cmd.ExecuteReader();
            while (reader.Read())
            {
                results.Add(ReadSession(reader));
            }
            return results;
        }
    }

    public void UpdateSessionFields(
        string id,
        string? title = null,
        string? folderPath = null,
        string? templateId = null,
        string? summaryMarkdown = null,
        string? notepadText = null,
        string? preMeetingMemo = null,
        string? audioFilePath = null)
    {
        var clauses = new List<string>();
        var bindings = new List<(string Name, object Value)>();
        if (title is not null) { clauses.Add("window_title = $p0"); bindings.Add(("$p0", title)); }
        if (folderPath is not null) { clauses.Add("folder_path = $p1"); bindings.Add(("$p1", folderPath)); }
        if (templateId is not null) { clauses.Add("template_id = $p2"); bindings.Add(("$p2", string.IsNullOrWhiteSpace(templateId) ? "auto" : templateId)); }
        if (summaryMarkdown is not null) { clauses.Add("summary_md = $p3"); bindings.Add(("$p3", summaryMarkdown)); }
        if (notepadText is not null) { clauses.Add("notepad_text = $p4"); bindings.Add(("$p4", notepadText)); }
        if (preMeetingMemo is not null) { clauses.Add("pre_meeting_memo = $p5"); bindings.Add(("$p5", preMeetingMemo)); }
        if (audioFilePath is not null) { clauses.Add("audio_file_path = $p6"); bindings.Add(("$p6", audioFilePath)); }
        if (clauses.Count == 0) return;

        clauses.Add("updated_at = $updated");
        lock (_lock)
        {
            using var cmd = _connection.CreateCommand();
            cmd.CommandText = $"UPDATE meeting_sessions SET {string.Join(", ", clauses)} WHERE id = $id;";
            foreach (var (name, val) in bindings) cmd.Parameters.AddWithValue(name, val);
            cmd.Parameters.AddWithValue("$updated", DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() / 1000.0);
            cmd.Parameters.AddWithValue("$id", id);
            cmd.ExecuteNonQuery();
        }
    }

    public void SetRecordingEnd(string id, DateTimeOffset? end)
    {
        lock (_lock)
        {
            using var cmd = _connection.CreateCommand();
            cmd.CommandText = "UPDATE meeting_sessions SET ended_at = $end, updated_at = $updated WHERE id = $id;";
            cmd.Parameters.AddWithValue("$end", end.HasValue ? end.Value.ToUnixTimeMilliseconds() / 1000.0 : DBNull.Value);
            cmd.Parameters.AddWithValue("$updated", DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() / 1000.0);
            cmd.Parameters.AddWithValue("$id", id);
            if (cmd.ExecuteNonQuery() == 0) throw new InvalidOperationException("Meeting not found.");
        }
    }

    public void SoftDeleteSession(string id)
    {
        var now = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() / 1000.0;
        lock (_lock)
        {
            using var cmd = _connection.CreateCommand();
            cmd.CommandText = "UPDATE meeting_sessions SET deleted_at = $ts, updated_at = $ts WHERE id = $id;";
            cmd.Parameters.AddWithValue("$ts", now);
            cmd.Parameters.AddWithValue("$id", id);
            cmd.ExecuteNonQuery();
        }
    }

    public bool RestoreSession(string id)
    {
        var now = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() / 1000.0;
        lock (_lock)
        {
            using var cmd = _connection.CreateCommand();
            cmd.CommandText = "UPDATE meeting_sessions SET deleted_at = NULL, updated_at = $ts WHERE id = $id;";
            cmd.Parameters.AddWithValue("$ts", now);
            cmd.Parameters.AddWithValue("$id", id);
            return cmd.ExecuteNonQuery() > 0;
        }
    }

    public IReadOnlyList<string> ListFolders()
    {
        lock (_lock)
        {
            var list = new List<string>();
            using var cmd = _connection.CreateCommand();
            cmd.CommandText = "SELECT DISTINCT folder_path FROM meeting_sessions WHERE deleted_at IS NULL AND COALESCE(folder_path, '') != '' ORDER BY folder_path ASC;";
            using var reader = cmd.ExecuteReader();
            while (reader.Read())
            {
                var path = reader.GetString(0).Trim();
                if (path.Length > 0) list.Add(path);
            }
            return list;
        }
    }

    public long AppendTranscriptLine(string sessionId, string speakerToken, double elapsedSeconds, string content)
    {
        var clean = (content ?? string.Empty).Trim();
        if (clean.Length == 0) return -1;
        lock (_lock)
        {
            using var tx = _connection.BeginTransaction();
            using var ins = _connection.CreateCommand();
            ins.Transaction = tx;
            ins.CommandText = "INSERT INTO meeting_transcripts (session_id, speaker, timestamp_sec, content) VALUES ($sid, $spk, $ts, $txt); SELECT last_insert_rowid();";
            ins.Parameters.AddWithValue("$sid", sessionId);
            ins.Parameters.AddWithValue("$spk", speakerToken);
            ins.Parameters.AddWithValue("$ts", elapsedSeconds);
            ins.Parameters.AddWithValue("$txt", clean);
            var rowId = (long)(ins.ExecuteScalar() ?? 0L);

            using var fts = _connection.CreateCommand();
            fts.Transaction = tx;
            fts.CommandText = "INSERT INTO meeting_transcript_fts (rowid, session_id, speaker, timestamp_sec, content) VALUES ($rid, $sid, $spk, $ts, $txt);";
            fts.Parameters.AddWithValue("$rid", rowId);
            fts.Parameters.AddWithValue("$sid", sessionId);
            fts.Parameters.AddWithValue("$spk", speakerToken);
            fts.Parameters.AddWithValue("$ts", elapsedSeconds);
            fts.Parameters.AddWithValue("$txt", clean);
            fts.ExecuteNonQuery();

            tx.Commit();
            return rowId;
        }
    }

    public IReadOnlyList<StoredTranscriptLine> FetchTranscriptLines(string sessionId, int limit = 500, int offset = 0)
    {
        lock (_lock)
        {
            var rows = new List<StoredTranscriptLine>();
            using var cmd = _connection.CreateCommand();
            cmd.CommandText = "SELECT id, speaker, timestamp_sec, content FROM meeting_transcripts WHERE session_id = $sid AND EXISTS(SELECT 1 FROM meeting_sessions WHERE id=$sid AND deleted_at IS NULL) ORDER BY timestamp_sec, id LIMIT $limit OFFSET $offset;";
            cmd.Parameters.AddWithValue("$sid", sessionId);
            cmd.Parameters.AddWithValue("$limit", Math.Max(1, limit));
            cmd.Parameters.AddWithValue("$offset", Math.Max(0, offset));
            using var reader = cmd.ExecuteReader();
            while (reader.Read())
            {
                rows.Add(new StoredTranscriptLine(
                    reader.GetInt64(0),
                    sessionId,
                    reader.GetString(1),
                    reader.GetDouble(2),
                    reader.GetString(3)));
            }
            return rows;
        }
    }

    public void UpdateTranscriptRow(long rowId, string sessionId, string? newText = null, string? newSpeakerToken = null)
    {
        lock (_lock)
        {
            string? curSpk = null, curTxt = null;
            double curTs = 0;
            using (var sel = _connection.CreateCommand())
            {
                sel.CommandText = "SELECT speaker, timestamp_sec, content FROM meeting_transcripts WHERE id = $rid AND session_id = $sid LIMIT 1;";
                sel.Parameters.AddWithValue("$rid", rowId);
                sel.Parameters.AddWithValue("$sid", sessionId);
                using var r = sel.ExecuteReader();
                if (!r.Read()) return;
                curSpk = r.GetString(0);
                curTs = r.GetDouble(1);
                curTxt = r.GetString(2);
            }

            var finalSpk = newSpeakerToken ?? curSpk!;
            var finalTxt = (newText ?? curTxt!).Trim();
            if (finalTxt.Length == 0) return;

            using var tx = _connection.BeginTransaction();
            using (var upd = _connection.CreateCommand())
            {
                upd.Transaction = tx;
                upd.CommandText = "UPDATE meeting_transcripts SET speaker = $spk, content = $txt WHERE id = $rid;";
                upd.Parameters.AddWithValue("$spk", finalSpk);
                upd.Parameters.AddWithValue("$txt", finalTxt);
                upd.Parameters.AddWithValue("$rid", rowId);
                upd.ExecuteNonQuery();
            }
            using (var del = _connection.CreateCommand())
            {
                del.Transaction = tx;
                del.CommandText = "DELETE FROM meeting_transcript_fts WHERE rowid = $rid;";
                del.Parameters.AddWithValue("$rid", rowId);
                del.ExecuteNonQuery();
            }
            using (var ins = _connection.CreateCommand())
            {
                ins.Transaction = tx;
                ins.CommandText = "INSERT INTO meeting_transcript_fts (rowid, session_id, speaker, timestamp_sec, content) VALUES ($rid, $sid, $spk, $ts, $txt);";
                ins.Parameters.AddWithValue("$rid", rowId);
                ins.Parameters.AddWithValue("$sid", sessionId);
                ins.Parameters.AddWithValue("$spk", finalSpk);
                ins.Parameters.AddWithValue("$ts", curTs);
                ins.Parameters.AddWithValue("$txt", finalTxt);
                ins.ExecuteNonQuery();
            }
            RefreshSources(tx, sessionId, false);
            tx.Commit();
        }
    }

    public void DeleteTranscriptRow(long rowId, string sessionId)
    {
        lock (_lock)
        {
            using var tx = _connection.BeginTransaction();
            using (var fts = _connection.CreateCommand())
            {
                fts.Transaction = tx;
                fts.CommandText = "DELETE FROM meeting_transcript_fts WHERE rowid = $rid;";
                fts.Parameters.AddWithValue("$rid", rowId);
                fts.ExecuteNonQuery();
            }
            using (var del = _connection.CreateCommand())
            {
                del.Transaction = tx;
                del.CommandText = "DELETE FROM meeting_transcripts WHERE id = $rid AND session_id = $sid;";
                del.Parameters.AddWithValue("$rid", rowId);
                del.Parameters.AddWithValue("$sid", sessionId);
                del.ExecuteNonQuery();
            }
            RefreshSources(tx, sessionId, false);
            tx.Commit();
        }
    }

    public void ReplaceSessionTranscripts(string sessionId, IEnumerable<(string SpeakerToken, double ElapsedSeconds, string Content)> lines)
    {
        lock (_lock)
        {
            using var tx = _connection.BeginTransaction();
            using (var delFts = _connection.CreateCommand())
            {
                delFts.Transaction = tx;
                delFts.CommandText = "DELETE FROM meeting_transcript_fts WHERE rowid IN (SELECT id FROM meeting_transcripts WHERE session_id = $sid);";
                delFts.Parameters.AddWithValue("$sid", sessionId);
                delFts.ExecuteNonQuery();
            }
            using (var delRows = _connection.CreateCommand())
            {
                delRows.Transaction = tx;
                delRows.CommandText = "DELETE FROM meeting_transcripts WHERE session_id = $sid;";
                delRows.Parameters.AddWithValue("$sid", sessionId);
                delRows.ExecuteNonQuery();
            }
            foreach (var (spk, ts, content) in lines)
            {
                var clean = (content ?? string.Empty).Trim();
                if (clean.Length == 0) continue;
                using var ins = _connection.CreateCommand();
                ins.Transaction = tx;
                ins.CommandText = "INSERT INTO meeting_transcripts (session_id, speaker, timestamp_sec, content) VALUES ($sid, $spk, $ts, $txt); SELECT last_insert_rowid();";
                ins.Parameters.AddWithValue("$sid", sessionId);
                ins.Parameters.AddWithValue("$spk", spk);
                ins.Parameters.AddWithValue("$ts", ts);
                ins.Parameters.AddWithValue("$txt", clean);
                var rowId = (long)(ins.ExecuteScalar() ?? 0L);

                using var fts = _connection.CreateCommand();
                fts.Transaction = tx;
                fts.CommandText = "INSERT INTO meeting_transcript_fts (rowid, session_id, speaker, timestamp_sec, content) VALUES ($rid, $sid, $spk, $ts, $txt);";
                fts.Parameters.AddWithValue("$rid", rowId);
                fts.Parameters.AddWithValue("$sid", sessionId);
                fts.Parameters.AddWithValue("$spk", spk);
                fts.Parameters.AddWithValue("$ts", ts);
                fts.Parameters.AddWithValue("$txt", clean);
                fts.ExecuteNonQuery();
            }
            RefreshSources(tx, sessionId, true);
            tx.Commit();
        }
    }

    public IReadOnlyList<StoredPastMeetingHit> SearchAcrossPastMeetings(string query, string? excludingSessionId = null, int limit = 12)
    {
        var clean = (query ?? string.Empty).Trim();
        if (clean.Length == 0 || limit <= 0) return Array.Empty<StoredPastMeetingHit>();
        lock (_lock)
        {
            var hits = new List<StoredPastMeetingHit>();
            using var cmd = _connection.CreateCommand();
            cmd.CommandText = """
                SELECT t.id, t.session_id, COALESCE(s.window_title, '历史会议'), COALESCE(s.started_at, 0), t.speaker, t.timestamp_sec, t.content
                FROM meeting_transcripts t
                JOIN meeting_sessions s ON s.id = t.session_id
                WHERE t.content LIKE $pattern AND s.deleted_at IS NULL AND ($exc IS NULL OR t.session_id != $exc)
                ORDER BY s.started_at DESC, t.timestamp_sec ASC
                LIMIT $limit;
                """;
            cmd.Parameters.AddWithValue("$pattern", "%" + EscapeLike(clean) + "%");
            cmd.Parameters.AddWithValue("$exc", (object?)excludingSessionId ?? DBNull.Value);
            cmd.Parameters.AddWithValue("$limit", limit);
            using var reader = cmd.ExecuteReader();
            while (reader.Read())
            {
                var line = new StoredTranscriptLine(reader.GetInt64(0), reader.GetString(1), reader.GetString(4), reader.GetDouble(5), reader.GetString(6));
                hits.Add(new StoredPastMeetingHit(
                    line.RowId,
                    line.SessionId,
                    reader.GetString(2),
                    DateTimeOffset.FromUnixTimeMilliseconds((long)(reader.GetDouble(3) * 1000)),
                    line.DisplaySpeaker,
                    line.ElapsedSeconds,
                    line.Content));
            }
            return hits;
        }
    }

    public StoredMeetingProposal CreateProposal(string meetingId, string kind, string proposedContent, string source = "chat")
    {
        var normalizedKind = string.Equals(kind, "memo", StringComparison.OrdinalIgnoreCase) ? "memo" : "summary";
        var session = ListSessions(limit: 1, id: meetingId).FirstOrDefault()
            ?? throw new InvalidOperationException($"找不到目标会议：{meetingId}");
        var current = normalizedKind == "memo" ? session.NotepadText : session.SummaryMarkdown;
        var diff = UnifiedDiffBuilder.UnifiedText(current, proposedContent, $"current-{normalizedKind}", $"proposed-{normalizedKind}");
        var proposal = new StoredMeetingProposal(
            Guid.NewGuid().ToString(),
            meetingId,
            normalizedKind,
            proposedContent,
            diff,
            source,
            "pending",
            DateTimeOffset.UtcNow);
        lock (_lock)
        {
            using var cmd = _connection.CreateCommand();
            cmd.CommandText = """
                INSERT INTO meeting_proposals (id, meeting_id, kind, proposed_content, diff_text, source, status, created_at)
                VALUES ($id, $mid, $kind, $content, $diff, $src, $status, $ts);
                """;
            cmd.Parameters.AddWithValue("$id", proposal.Id);
            cmd.Parameters.AddWithValue("$mid", proposal.MeetingId);
            cmd.Parameters.AddWithValue("$kind", proposal.Kind);
            cmd.Parameters.AddWithValue("$content", proposal.ProposedContent);
            cmd.Parameters.AddWithValue("$diff", proposal.DiffText);
            cmd.Parameters.AddWithValue("$src", proposal.Source);
            cmd.Parameters.AddWithValue("$status", proposal.Status);
            cmd.Parameters.AddWithValue("$ts", proposal.CreatedAtUtc.ToUnixTimeMilliseconds() / 1000.0);
            cmd.ExecuteNonQuery();
        }
        return proposal;
    }

    public IReadOnlyList<StoredMeetingProposal> ListProposals(string? meetingId = null, string? status = null, int limit = 20)
    {
        lock (_lock)
        {
            var list = new List<StoredMeetingProposal>();
            using var cmd = _connection.CreateCommand();
            cmd.CommandText = """
                SELECT id, meeting_id, kind, proposed_content, diff_text, source, status, created_at
                FROM meeting_proposals
                WHERE ($mid IS NULL OR meeting_id = $mid) AND ($st IS NULL OR status = $st)
                  AND EXISTS(SELECT 1 FROM meeting_sessions s WHERE s.id=meeting_id AND s.deleted_at IS NULL)
                ORDER BY created_at DESC LIMIT $limit;
                """;
            cmd.Parameters.AddWithValue("$mid", (object?)meetingId ?? DBNull.Value);
            cmd.Parameters.AddWithValue("$st", (object?)status ?? DBNull.Value);
            cmd.Parameters.AddWithValue("$limit", Math.Max(1, limit));
            using var r = cmd.ExecuteReader();
            while (r.Read())
            {
                list.Add(new StoredMeetingProposal(
                    r.GetString(0), r.GetString(1), r.GetString(2), r.GetString(3),
                    r.GetString(4), r.GetString(5), r.GetString(6),
                    DateTimeOffset.FromUnixTimeMilliseconds((long)(r.GetDouble(7) * 1000))));
            }
            return list;
        }
    }

    public StoredMeetingProposal ResolveProposal(string id, bool apply)
    {
        var existing = ListProposals(limit: 200).FirstOrDefault(p => p.Id == id)
            ?? throw new InvalidOperationException($"找不到修订提案：{id}");
        var status = apply ? "applied" : "declined";
        lock (_lock)
        {
            using var tx = _connection.BeginTransaction();
            if (apply)
            {
                var col = existing.Kind == "memo" ? "notepad_text" : "summary_md";
                using var upd = _connection.CreateCommand();
                upd.Transaction = tx;
                upd.CommandText = $"UPDATE meeting_sessions SET {col} = $val, updated_at = $ts WHERE id = $mid;";
                upd.Parameters.AddWithValue("$val", existing.ProposedContent);
                upd.Parameters.AddWithValue("$ts", DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() / 1000.0);
                upd.Parameters.AddWithValue("$mid", existing.MeetingId);
                upd.ExecuteNonQuery();
            }
            using (var pUpd = _connection.CreateCommand())
            {
                pUpd.Transaction = tx;
                pUpd.CommandText = "UPDATE meeting_proposals SET status = $st WHERE id = $id;";
                pUpd.Parameters.AddWithValue("$st", status);
                pUpd.Parameters.AddWithValue("$id", id);
                pUpd.ExecuteNonQuery();
            }
            tx.Commit();
        }
        return existing with { Status = status };
    }

    public void UpsertSpeakerProfile(StoredSpeakerProfile profile)
    {
        var embJson = JsonSerializer.Serialize(profile.Embedding ?? Array.Empty<float>());
        lock (_lock)
        {
            using var tx = _connection.BeginTransaction();
            if (profile.IsSelf)
            {
                using var clr = _connection.CreateCommand();
                clr.Transaction = tx;
                clr.CommandText = "UPDATE speaker_profiles SET is_self = 0 WHERE is_self = 1;";
                clr.ExecuteNonQuery();
            }
            using var cmd = _connection.CreateCommand();
            cmd.Transaction = tx;
            cmd.CommandText = """
                INSERT OR REPLACE INTO speaker_profiles (id, display_name, email, organization, is_self, embedding_json, sample_count, updated_at)
                VALUES ($id, $name, $email, $org, $self, $emb, $cnt, $ts);
                """;
            cmd.Parameters.AddWithValue("$id", profile.Id);
            cmd.Parameters.AddWithValue("$name", profile.DisplayName);
            cmd.Parameters.AddWithValue("$email", profile.Email ?? "");
            cmd.Parameters.AddWithValue("$org", profile.Organization ?? "");
            cmd.Parameters.AddWithValue("$self", profile.IsSelf ? 1 : 0);
            cmd.Parameters.AddWithValue("$emb", embJson);
            cmd.Parameters.AddWithValue("$cnt", Math.Max(1, profile.SampleCount));
            cmd.Parameters.AddWithValue("$ts", profile.UpdatedAtUtc.ToUnixTimeMilliseconds() / 1000.0);
            cmd.ExecuteNonQuery();
            tx.Commit();
        }
    }

    public IReadOnlyList<StoredSpeakerProfile> ListSpeakerProfiles()
    {
        lock (_lock)
        {
            var list = new List<StoredSpeakerProfile>();
            using var cmd = _connection.CreateCommand();
            cmd.CommandText = "SELECT id, display_name, email, organization, is_self, embedding_json, sample_count, updated_at FROM speaker_profiles ORDER BY is_self DESC, updated_at DESC;";
            using var r = cmd.ExecuteReader();
            while (r.Read())
            {
                float[] emb;
                try { emb = JsonSerializer.Deserialize<float[]>(r.GetString(5)) ?? Array.Empty<float>(); }
                catch { emb = Array.Empty<float>(); }
                list.Add(new StoredSpeakerProfile(
                    r.GetString(0), r.GetString(1), r.GetString(2), r.GetString(3),
                    r.GetInt32(4) != 0, emb, r.GetInt32(6),
                    DateTimeOffset.FromUnixTimeMilliseconds((long)(r.GetDouble(7) * 1000))));
            }
            return list;
        }
    }

    private static StoredMeetingSession ReadSession(SqliteDataReader r)
    {
        var started = DateTimeOffset.FromUnixTimeMilliseconds((long)(r.GetDouble(1) * 1000));
        DateTimeOffset? ended = r.IsDBNull(2) ? null : DateTimeOffset.FromUnixTimeMilliseconds((long)(r.GetDouble(2) * 1000));
        DateTimeOffset? deleted = r.IsDBNull(13) ? null : DateTimeOffset.FromUnixTimeMilliseconds((long)(r.GetDouble(13) * 1000));
        var updatedRaw = r.GetDouble(14);
        var updated = updatedRaw > 0 ? DateTimeOffset.FromUnixTimeMilliseconds((long)(updatedRaw * 1000)) : started;
        return new StoredMeetingSession(
            r.GetString(0), started, ended, r.GetString(3), r.GetString(4), r.GetString(5),
            r.GetString(6), r.GetString(7), r.GetString(8), r.GetString(9),
            r.GetString(10), r.GetString(11), r.GetString(12), deleted, updated);
    }

    private void ExecuteNonQuery(string sql)
    {
        using var cmd = _connection.CreateCommand();
        cmd.CommandText = sql;
        cmd.ExecuteNonQuery();
    }

    private static string EscapeLike(string s) => s.Replace("%", "\\%").Replace("_", "\\_");

    public void Dispose() => _connection.Dispose();
}
