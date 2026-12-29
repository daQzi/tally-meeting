using System.Globalization;
using System.IO;
using System.Security.Cryptography;
using Microsoft.Data.Sqlite;

namespace DingPin.Windows.Services;

internal sealed record FollowUpSource(long? RowId, int Version, string Track, double Start, double End, string Quote);
internal sealed record FollowUp(string Id, string? MeetingId, string Meeting, string Project, string Series,
    string Kind, string Title, string Owner, bool Mine, DateOnly? Due, string Zone, string State,
    string? Replaces, bool Superseded, DateTimeOffset Made, List<FollowUpSource> Sources, string DateHint)
{
    internal bool Matches(string filter, DateOnly today)
    {
        if (State == "candidate" || State == "ignored") return filter == "candidates" && State == "candidate";
        if (Kind == "decision") return filter == "decisions" && State == "confirmed";
        if (!Mine) return filter == "watching";
        if (State != "open") return filter == State;
        return filter switch
        {
            "today" => Due == today,
            "overdue" => Due < today,
            "upcoming" => Due > today,
            "undated" => Due == null,
            "all" => true,
            _ => false
        };
    }
}

internal sealed record MeetingBrief(FollowUp[] Open, FollowUp[] Decisions);

public sealed partial class LocalMeetingStore
{
    private SqliteCommand FollowCommand(SqliteTransaction? tx, string sql, params object?[] args)
    {
        var cmd = _connection.CreateCommand();
        cmd.Transaction = tx;
        cmd.CommandText = sql;
        for (var i = 0; i < args.Length; i++) cmd.Parameters.AddWithValue("$p" + i, args[i] ?? DBNull.Value);
        return cmd;
    }

    private int Run(SqliteTransaction tx, string sql, params object?[] args)
    {
        using var cmd = FollowCommand(tx, sql, args);
        return cmd.ExecuteNonQuery();
    }

    private void BackupBeforeFollowUpMigration()
    {
        if (DatabasePath == ":memory:") return;
        using var query = FollowCommand(null, """
            SELECT CASE
                WHEN NOT EXISTS(SELECT 1 FROM sqlite_master WHERE type='table' AND name='meeting_sessions') THEN NULL
                WHEN NOT EXISTS(SELECT 1 FROM sqlite_master WHERE type='table' AND name='meeting_followups') THEN '.before-followups.sqlite'
                WHEN NOT EXISTS(SELECT 1 FROM sqlite_master WHERE type='table' AND name='meeting_task_status') THEN '.before-insights.sqlite'
            END;
            """);
        if (query.ExecuteScalar() is not string suffix) return;
        var backup = DatabasePath + suffix;
        if (File.Exists(backup)) return;
        var stage = backup + "." + Guid.NewGuid().ToString("N");
        try
        {
            using (var target = new SqliteConnection(new SqliteConnectionStringBuilder { DataSource = stage, Pooling = false }.ToString()))
            {
                target.Open();
                _connection.BackupDatabase(target);
            }
            if (!File.Exists(backup)) File.Move(stage, backup);
        }
        finally { File.Delete(stage); }
    }

    private void MigrateFollowUps()
    {
        using var tx = _connection.BeginTransaction();
        Run(tx, """
            CREATE TABLE IF NOT EXISTS meeting_followup_sessions(
                session_id TEXT PRIMARY KEY, version INTEGER NOT NULL DEFAULT 1, manual_series TEXT, zone TEXT NOT NULL);
            CREATE TABLE IF NOT EXISTS meeting_followups(
                id TEXT PRIMARY KEY, session_id TEXT, fingerprint TEXT UNIQUE NOT NULL,
                kind TEXT NOT NULL CHECK(kind IN ('task','decision')), title TEXT NOT NULL,
                owner TEXT NOT NULL, mine INTEGER NOT NULL, due TEXT, zone TEXT NOT NULL, date_hint TEXT NOT NULL DEFAULT '',
                state TEXT NOT NULL CHECK(state IN ('candidate','open','confirmed','done','cancelled','ignored')),
                replaces TEXT UNIQUE, made_at REAL NOT NULL, updated_at REAL NOT NULL);
            CREATE INDEX IF NOT EXISTS idx_followup_session ON meeting_followups(session_id,state);
            CREATE TABLE IF NOT EXISTS meeting_followup_sources(
                item TEXT NOT NULL, ordinal INTEGER NOT NULL, row_id INTEGER, version INTEGER NOT NULL,
                track TEXT NOT NULL, start REAL NOT NULL, end REAL NOT NULL, quote TEXT NOT NULL,
                PRIMARY KEY(item,ordinal));
            INSERT OR IGNORE INTO meeting_followup_sessions(session_id,zone) SELECT id,$p0 FROM meeting_sessions;
            """, TimeZoneInfo.Local.Id);
        tx.Commit();
    }

    private static string Track(string token) => token.Split('|')[0] switch { "Me" => "mic", "Remote" => "window", var t => t };

    internal (string Series, string Zone) FollowUpContext(string meeting)
    {
        lock (_lock)
        {
            using var cmd = FollowCommand(null, """
                SELECT COALESCE(c.manual_series,s.calendar_series_id,''),c.zone FROM meeting_sessions s
                JOIN meeting_followup_sessions c ON c.session_id=s.id WHERE s.id=$p0 AND s.deleted_at IS NULL;
                """, meeting);
            using var r = cmd.ExecuteReader();
            if (!r.Read()) throw new InvalidOperationException();
            return (r.GetString(0), r.GetString(1));
        }
    }

    internal void SetSeries(string meeting, string? manualSeries)
    {
        lock (_lock)
        {
            using var cmd = FollowCommand(null, "UPDATE meeting_followup_sessions SET manual_series=$p1 WHERE session_id=$p0;", meeting, manualSeries?.Trim());
            cmd.ExecuteNonQuery();
        }
    }

    // Keep the old quote if the replacement is missing or ambiguous. Candidates cannot be
    // rebound just because SQLite gave another transcript the next row ID.
    private void RefreshSources(SqliteTransaction tx, string meeting, bool replace)
    {
        if (replace) Run(tx, "UPDATE meeting_followup_sessions SET version=version+1 WHERE session_id=$p0", meeting);
        var sources = new List<(string Item, int Index, long? Row, string Track, double Start, string Quote)>();
        using (var cmd = FollowCommand(tx, """
            SELECT q.item,q.ordinal,q.row_id,q.track,q.start,q.quote FROM meeting_followup_sources q
            JOIN meeting_followups i ON i.id=q.item WHERE i.session_id=$p0
            """, meeting))
        using (var r = cmd.ExecuteReader())
            while (r.Read()) sources.Add((r.GetString(0), r.GetInt32(1), r.IsDBNull(2) ? null : r.GetInt64(2), r.GetString(3), r.GetDouble(4), r.GetString(5)));
        foreach (var source in sources)
        {
            var matches = new List<StoredTranscriptLine>();
            using (var cmd = FollowCommand(tx, """
                SELECT id,speaker,timestamp_sec,content FROM meeting_transcripts
                WHERE session_id=$p0 AND timestamp_sec BETWEEN $p1-1.0 AND $p1+1.0
                  AND (($p2=1 AND trim(content)=$p3) OR ($p2=0 AND id=$p4))
                """, meeting, source.Start, replace, source.Quote, source.Row))
            using (var r = cmd.ExecuteReader())
                while (r.Read())
                    if (Track(r.GetString(1)) == source.Track)
                        matches.Add(new(r.GetInt64(0), meeting, r.GetString(1), r.GetDouble(2), r.GetString(3)));
            var ambiguous = replace && matches.Count == 1 && sources.Any(other => other.Row != source.Row &&
                other.Track == source.Track && other.Quote == source.Quote && Math.Abs(other.Start - matches[0].ElapsedSeconds) <= 1);
            if (matches.Count == 1 && !ambiguous)
                PutSource(tx, source.Item, source.Index, matches[0]);
            else Run(tx, "UPDATE meeting_followup_sources SET row_id=NULL WHERE item=$p0 AND ordinal=$p1", source.Item, source.Index);
        }
    }

    private void PutSource(SqliteTransaction tx, string item, int index, StoredTranscriptLine line)
    {
        if (Run(tx, """
            INSERT OR REPLACE INTO meeting_followup_sources(item,ordinal,row_id,version,track,start,end,quote)
            SELECT $p0,$p1,t.id,c.version,$p2,t.timestamp_sec,
                COALESCE((SELECT MIN(timestamp_sec) FROM meeting_transcripts x WHERE x.session_id=t.session_id AND
                x.timestamp_sec>t.timestamp_sec AND x.speaker=t.speaker AND x.timestamp_sec<t.timestamp_sec+15), t.timestamp_sec+5),trim(t.content)
            FROM meeting_transcripts t JOIN meeting_followup_sessions c ON c.session_id=t.session_id
            WHERE t.session_id=$p3 AND t.id=$p4 AND t.content=$p5 AND t.speaker=$p6
            """, item, index, Track(line.SpeakerToken), line.SessionId, line.RowId, line.Content, line.SpeakerToken) != 1)
            throw new InvalidOperationException();
    }

    internal string AddFollowUp(string meeting, FollowUpDraft draft, bool candidate = false)
    {
        var title = draft.Title.Trim();
        if (title.Length == 0 || draft.Kind is not ("task" or "decision") || draft.Lines.Count == 0 ||
            draft.Lines.Any(l => l.SessionId != meeting)) throw new ArgumentException();
        var lines = draft.Lines.DistinctBy(l => l.RowId).OrderBy(l => l.ElapsedSeconds).ThenBy(l => l.RowId).ToList();
        var identity = new { meeting, draft.Kind, title, sources = lines.Select(l => new { track = Track(l.SpeakerToken), text = l.Content.Trim(), time = Math.Round(l.ElapsedSeconds, 2) }) };
        var fingerprint = Convert.ToHexString(SHA256.HashData(System.Text.Json.JsonSerializer.SerializeToUtf8Bytes(identity)));
        lock (_lock)
        {
            var context = FollowUpContext(meeting);
            using var tx = _connection.BeginTransaction();
            var id = Guid.NewGuid().ToString();
            var state = candidate ? "candidate" : draft.Kind == "decision" ? "confirmed" : "open";
            if (Run(tx, """
                INSERT INTO meeting_followups(id,session_id,fingerprint,kind,title,owner,mine,due,zone,state,made_at,updated_at,date_hint)
                SELECT $p0,id,$p2,$p3,$p4,$p5,$p6,$p7,$p8,$p9,started_at,unixepoch(),$p10 FROM meeting_sessions
                WHERE id=$p1 AND deleted_at IS NULL ON CONFLICT(fingerprint) DO NOTHING
                """, id, meeting, fingerprint, draft.Kind, title, draft.Owner.Trim(), draft.Mine,
                draft.Due?.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture), context.Zone, state, draft.DateHint) == 0)
            {
                using var found = FollowCommand(tx, "SELECT id FROM meeting_followups WHERE fingerprint=$p0", fingerprint);
                return (string?)found.ExecuteScalar() ?? throw new InvalidOperationException();
            }
            for (var i = 0; i < lines.Count; i++) PutSource(tx, id, i, lines[i]);
            tx.Commit();
            return id;
        }
    }

    internal void Relink(string id, string meeting, IReadOnlyList<StoredTranscriptLine> lines)
    {
        if (lines.Count == 0 || lines.Any(l => l.SessionId != meeting)) throw new ArgumentException();
        lock (_lock)
        {
            using var tx = _connection.BeginTransaction();
            if (Run(tx, """
                DELETE FROM meeting_followup_sources WHERE item=$p0 AND EXISTS(
                SELECT 1 FROM meeting_followups i JOIN meeting_sessions s ON s.id=i.session_id
                WHERE i.id=$p0 AND i.session_id=$p1 AND s.deleted_at IS NULL)
                """, id, meeting) == 0) throw new InvalidOperationException();
            for (var i = 0; i < lines.Count; i++) PutSource(tx, id, i, lines[i]);
            tx.Commit();
        }
    }

    internal List<FollowUp> FollowUps(string? meeting = null)
    {
        lock (_lock)
        {
            var items = new List<FollowUp>();
            using var cmd = FollowCommand(null, """
                SELECT i.id,i.session_id,coalesce(s.window_title,''),coalesce(s.folder_path,''),coalesce(c.manual_series,s.calendar_series_id,''),
                    i.kind,i.title,i.owner,i.mine,i.due,i.zone,i.state,i.replaces,
                    EXISTS(SELECT 1 FROM meeting_followups n JOIN meeting_sessions m ON m.id=n.session_id
                        WHERE n.replaces=i.id AND n.state='confirmed' AND m.deleted_at IS NULL),
                    i.made_at,q.ordinal,CASE WHEN q.version=c.version AND q.quote=trim(t.content) THEN t.id ELSE NULL END,
                    q.version,q.track,q.start,q.end,q.quote,i.date_hint
                FROM meeting_followups i LEFT JOIN meeting_sessions s ON i.session_id=s.id
                LEFT JOIN meeting_followup_sessions c ON c.session_id=s.id
                LEFT JOIN meeting_followup_sources q ON q.item=i.id
                LEFT JOIN meeting_transcripts t ON t.id=q.row_id AND t.session_id=i.session_id
                WHERE (i.session_id IS NULL OR (s.id IS NOT NULL AND s.deleted_at IS NULL)) AND i.state<>'ignored'
                    AND ($p0 IS NULL OR i.session_id=$p0)
                ORDER BY i.made_at DESC,i.id,q.ordinal
                """, meeting);
            using var r = cmd.ExecuteReader();
            while (r.Read())
            {
                if (items.Count == 0 || items[^1].Id != r.GetString(0))
                    items.Add(new(r.GetString(0), r.IsDBNull(1) ? null : r.GetString(1), r.GetString(2), r.GetString(3), r.GetString(4),
                        r.GetString(5),r.GetString(6),r.GetString(7),r.GetBoolean(8),r.IsDBNull(9) ? null : DateOnly.ParseExact(r.GetString(9), "yyyy-MM-dd", CultureInfo.InvariantCulture),
                        r.GetString(10),r.GetString(11),r.IsDBNull(12) ? null : r.GetString(12),r.GetBoolean(13),
                        DateTimeOffset.FromUnixTimeMilliseconds((long)(r.GetDouble(14)*1000)), new(), r.GetString(22)));
                if (!r.IsDBNull(15)) items[^1].Sources.Add(new(r.IsDBNull(16) ? null : r.GetInt64(16), r.GetInt32(17), r.GetString(18),
                    r.GetDouble(19), r.GetDouble(20), r.GetString(21)));
            }
            return items;
        }
    }

    internal void EditFollowUp(FollowUp item, string title, string owner, bool mine, DateOnly? due, string state)
    {
        if (string.IsNullOrWhiteSpace(title) || item.Kind == "decision" && item.State == "confirmed" && item.Title != title.Trim())
            throw new ArgumentException();
        if (item.Kind == "decision" ? state is not ("candidate" or "ignored" or "confirmed") : state is not ("candidate" or "ignored" or "open" or "done" or "cancelled"))
            throw new ArgumentException();
        lock (_lock)
        {
            using var cmd = FollowCommand(null, """
                UPDATE meeting_followups SET title=$p1, owner=$p2,mine=$p3,due=$p4,state=$p5,updated_at=unixepoch()
                WHERE id=$p0 AND state=$p6 AND (session_id IS NULL OR EXISTS(SELECT 1 FROM meeting_sessions s WHERE s.id=session_id AND s.deleted_at IS NULL))
                """, item.Id, title.Trim(), owner.Trim(), mine, due?.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture), state, item.State);
            if (cmd.ExecuteNonQuery() != 1) throw new InvalidOperationException();
        }
    }

    internal void AcceptAll(string meeting)
    {
        lock (_lock)
        {
            using var cmd = FollowCommand(null, """
                UPDATE meeting_followups SET state=CASE WHEN kind='task' THEN 'open' ELSE 'confirmed' END,updated_at=unixepoch()
                WHERE session_id=$p0 AND state='candidate' AND EXISTS(SELECT 1 FROM meeting_sessions WHERE id=$p0 AND deleted_at IS NULL)
                  AND NOT EXISTS(SELECT 1 FROM meeting_followup_sources q WHERE q.item=meeting_followups.id AND q.row_id IS NULL)
                """, meeting);
            cmd.ExecuteNonQuery();
        }
    }

    internal void Supersede(string currentId, string previousId)
    {
        lock (_lock)
        {
            var decisions = FollowUps().Where(x => x.Kind == "decision" && !x.Superseded && x.State == "confirmed").ToList();
            var previous = decisions.Single(x => x.Id == previousId);
            var current = decisions.Single(x => x.Id == currentId);
            if (current.Id == previous.Id || current.Replaces != null || current.Made < previous.Made ||
                current.MeetingId != previous.MeetingId && (current.Series.Length == 0 || current.Series != previous.Series)) throw new InvalidOperationException();
            using var cmd = FollowCommand(null, "UPDATE meeting_followups SET replaces=$p1,updated_at=unixepoch() WHERE id=$p0", currentId, previousId);
            cmd.ExecuteNonQuery();
        }
    }

    internal MeetingBrief Brief(string meeting)
    {
        lock (_lock)
        {
            var (series, _) = FollowUpContext(meeting);
            if (series.Length == 0) return new([], []);
            using var cmd = FollowCommand(null, """
                SELECT s.id FROM meeting_sessions s JOIN meeting_followup_sessions c ON c.session_id=s.id
                WHERE s.deleted_at IS NULL AND s.started_at < (SELECT started_at FROM meeting_sessions WHERE id=$p0)
                AND coalesce(c.manual_series,s.calendar_series_id)=$p1 ORDER BY s.started_at DESC,s.id DESC
                """, meeting, series);
            var prior = new List<string>();
            using (var r = cmd.ExecuteReader()) while (r.Read()) prior.Add(r.GetString(0));
            var all = prior.ToHashSet();
            var lastThree = prior.Take(3).ToHashSet();
            var items = FollowUps().Where(i => i.MeetingId != null && all.Contains(i.MeetingId)).ToArray();
            var replaced = items.Where(i => i.State == "confirmed" && i.Replaces != null).Select(i => i.Replaces).ToHashSet();
            return new(items.Where(i => i.State == "open").ToArray(),
                items.Where(i => i.State == "confirmed" && !replaced.Contains(i.Id) && lastThree.Contains(i.MeetingId!)).ToArray());
        }
    }

    internal void PurgeMeeting(string id, bool keepTasks)
    {
        lock (_lock)
        {
            using var tx = _connection.BeginTransaction();
            if (Run(tx, "DELETE FROM meeting_sessions WHERE id=$p0 AND deleted_at IS NOT NULL", id) != 1) throw new InvalidOperationException();
            Run(tx, """
                DELETE FROM meeting_followup_sources WHERE item IN (SELECT id FROM meeting_followups WHERE session_id=$p0);
                UPDATE meeting_followups SET replaces=NULL WHERE replaces IN (SELECT id FROM meeting_followups WHERE session_id=$p0);
                DELETE FROM meeting_followup_sessions WHERE session_id=$p0;
                DELETE FROM meeting_proposals WHERE meeting_id=$p0;
                DELETE FROM meeting_transcript_fts WHERE session_id=$p0;
                DELETE FROM meeting_transcripts WHERE session_id=$p0;
                """, id);
            if (keepTasks) Run(tx, "UPDATE meeting_followups SET session_id=NULL,date_hint='',fingerprint=id WHERE session_id=$p0 AND kind='task' AND state IN ('open','done')", id);
            Run(tx, "DELETE FROM meeting_followups WHERE session_id=$p0", id);
            tx.Commit();
        }
    }
}
