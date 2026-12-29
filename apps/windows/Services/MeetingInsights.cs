using System.Globalization;
using System.IO;
using System.Security.Cryptography;
using System.Text;
using Microsoft.Data.Sqlite;

namespace DingPin.Windows.Services;

internal sealed record InsightHit(string SessionId, string WindowTitle, DateTimeOffset StartedAtUtc,
    string Project, string Series, string Kind, long? RowId, double? ElapsedSeconds, string Content)
{
    internal string SourceDigest { get; init; } = "";
    internal int Offset { get; init; }
}

internal sealed record InsightReport(DateOnly Monday, DateOnly Sunday, FollowUp[] Completed,
    FollowUp[] InProgress, FollowUp[] Blocked, FollowUp[] NextWeek)
{
    internal Dictionary<string, (DateOnly Day, bool Estimated)> CompletionDates { get; } = new();

    private static string Date(DateOnly date) => date.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);

    private static string Plain(string text) => text.ReplaceLineEndings(" ").Replace("&", "&amp;")
        .Replace("<", "&lt;").Replace(">", "&gt;").Replace("[", "&#91;").Replace("]", "&#93;");

    internal string Markdown(Func<string, string> localize)
    {
        var output = new StringBuilder();
        output.AppendLine($"# {localize("insights.weekReport")} · {Date(Monday)} – {Date(Sunday)}");
        foreach (var (key, items) in new[] { ("completed", Completed), ("inProgress", InProgress),
                     ("blocked", Blocked), ("nextWeek", NextWeek) })
        {
            output.AppendLine().AppendLine("## " + localize("insights." + key));
            if (items.Length == 0) output.AppendLine(localize("insights.none"));
            foreach (var task in items)
            {
                output.Append("- ").Append(Plain(task.Title));
                if (CompletionDates.TryGetValue(task.Id, out var completion))
                {
                    output.Append(" · ");
                    if (completion.Estimated) output.Append(localize("insights.updatedAt")).Append(' ');
                    output.Append(Date(completion.Day));
                }
                else if (task.Due is { } due) output.Append(" · ").Append(Date(due));
                output.AppendLine();
                foreach (var source in task.Sources.Where(q => q.RowId.HasValue))
                {
                    var stamp = TimeSpan.FromSeconds(source.Start).ToString("g", CultureInfo.InvariantCulture);
                    output.AppendLine($"  > {Plain(task.Meeting)} · {Date(DateOnly.FromDateTime(task.Made.LocalDateTime))} · {stamp} · {Plain(source.Quote)}");
                }
            }
        }
        return output.ToString();
    }

    internal static string Export(string filePath, string markdown)
    {
        var path = Path.GetFullPath(filePath);
        var folder = Path.GetDirectoryName(path)!;
        var name = Path.GetFileNameWithoutExtension(path);
        var ext = Path.GetExtension(path);
        var stage = Path.Combine(folder, $".{Guid.NewGuid():N}.tmp");
        try
        {
            File.WriteAllText(stage, markdown, new UTF8Encoding(false));
            for (int n = 1; ; n++)
            {
                var target = n == 1 ? path : Path.Combine(folder, $"{name} ({n}){ext}");
                try { File.Move(stage, target); return target; }
                catch (IOException) when (n < 10000 && File.Exists(target)) { }
            }
        }
        finally { File.Delete(stage); }
    }
}

public sealed partial class LocalMeetingStore
{
    private bool _insightsReady;
    private bool _insightIndexReady;

    internal void PrepareInsights()
    {
        lock (_lock)
        {
            if (_insightsReady) return;
            using var tx = _connection.BeginTransaction();
            Run(tx, """
                CREATE TABLE IF NOT EXISTS meeting_task_status(
                    item TEXT PRIMARY KEY, blocked INTEGER NOT NULL DEFAULT 0,
                    completed_at REAL, estimated INTEGER NOT NULL DEFAULT 0);
                CREATE TRIGGER IF NOT EXISTS meeting_task_changed AFTER UPDATE OF state, mine ON meeting_followups
                WHEN NEW.kind='task' AND (OLD.state<>NEW.state OR NEW.mine=0 AND NEW.state='open')
                BEGIN
                    DELETE FROM meeting_task_status WHERE item=NEW.id;
                    INSERT INTO meeting_task_status(item, completed_at)
                        SELECT NEW.id, NEW.updated_at WHERE NEW.state='done';
                END;
                CREATE TRIGGER IF NOT EXISTS meeting_task_removed AFTER DELETE ON meeting_followups
                BEGIN
                    DELETE FROM meeting_task_status WHERE item=OLD.id;
                END;
                INSERT OR IGNORE INTO meeting_task_status(item,completed_at,estimated)
                    SELECT id,updated_at,1 FROM meeting_followups WHERE kind='task' AND state='done';
                """);
            tx.Commit();
            _insightsReady = true;
        }
    }

    // unicode61 doesn't index arbitrary Chinese substrings. Build the trigram index only on
    // the first long query; the text stays in meeting_transcripts, including legacy rows.
    private void PrepareInsightIndex()
    {
        if (_insightIndexReady) return;
        using var tx = _connection.BeginTransaction();
        using var exists = FollowCommand(tx, "SELECT 1 FROM sqlite_schema WHERE name='meeting_insight_fts'");
        if (exists.ExecuteScalar() == null)
            Run(tx, """
                CREATE VIRTUAL TABLE meeting_insight_fts USING fts5(
                    content, content='meeting_transcripts', content_rowid='id', tokenize='trigram');
                CREATE TRIGGER meeting_insight_insert AFTER INSERT ON meeting_transcripts BEGIN
                    INSERT INTO meeting_insight_fts(rowid,content) VALUES(NEW.id,NEW.content);
                END;
                CREATE TRIGGER meeting_insight_delete AFTER DELETE ON meeting_transcripts BEGIN
                    INSERT INTO meeting_insight_fts(meeting_insight_fts,rowid,content) VALUES('delete',OLD.id,OLD.content);
                END;
                CREATE TRIGGER meeting_insight_update AFTER UPDATE OF content ON meeting_transcripts BEGIN
                    INSERT INTO meeting_insight_fts(meeting_insight_fts,rowid,content) VALUES('delete',OLD.id,OLD.content);
                    INSERT INTO meeting_insight_fts(rowid,content) VALUES(NEW.id,NEW.content);
                END;
                INSERT INTO meeting_insight_fts(meeting_insight_fts) VALUES('rebuild');
                """);
        tx.Commit();
        _insightIndexReady = true;
    }

    private static string? ScopeValue(string? value) => string.IsNullOrWhiteSpace(value) ? null : value.Trim();
    private static DateTimeOffset Instant(double seconds) => DateTimeOffset.FromUnixTimeMilliseconds((long)Math.Round(seconds * 1000));
    private static DateOnly LocalDay(DateTimeOffset instant) => DateOnly.FromDateTime(instant.LocalDateTime);
    private static double? Midnight(DateOnly? day) => day.HasValue
        ? new DateTimeOffset(day.Value.ToDateTime(TimeOnly.MinValue, DateTimeKind.Local)).ToUnixTimeSeconds() : null;
    private static string Digest(string source) => Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(source)));

    internal IReadOnlyList<InsightHit> SearchInsights(string query, string? project = null, string? series = null,
        DateOnly? from = null, DateOnly? through = null, int limit = 100)
    {
        var term = query.Trim();
        if (term.Length == 0 || term.Contains('\0') || limit < 1 || from > through) return [];
        lock (_lock)
        {
            var indexed = term.EnumerateRunes().Take(3).Count() == 3;
            if (indexed) PrepareInsightIndex();
            var predicate = indexed
                ? "t.id IN (SELECT rowid FROM meeting_insight_fts WHERE meeting_insight_fts MATCH $phrase)"
                : "instr(lower(t.content), lower($p0))>0";

            using var cmd = FollowCommand(null, $"""
                WITH matches AS (
                    SELECT t.session_id,t.id,t.timestamp_sec,t.content,
                        row_number() OVER (PARTITION BY t.session_id ORDER BY t.timestamp_sec,t.id) AS seq
                    FROM meeting_transcripts t WHERE {predicate}
                )
                SELECT s.id,s.window_title,s.started_at,s.folder_path,coalesce(c.manual_series,s.calendar_series_id,''),
                    t.id,t.timestamp_sec,t.content,s.summary_md,s.notepad_text
                FROM meeting_sessions s LEFT JOIN meeting_followup_sessions c ON c.session_id=s.id
                LEFT JOIN matches t ON t.session_id=s.id AND t.seq=1
                WHERE s.deleted_at IS NULL AND ($p1 IS NULL OR s.folder_path=$p1)
                  AND ($p2 IS NULL OR coalesce(c.manual_series,s.calendar_series_id,'')=$p2)
                  AND ($p3 IS NULL OR s.started_at >= $p3) AND ($p4 IS NULL OR s.started_at < $p4)
                  AND (t.id IS NOT NULL OR instr(lower(s.window_title),lower($p0))>0
                      OR instr(lower(s.summary_md),lower($p0))>0 OR instr(lower(s.notepad_text),lower($p0))>0)
                ORDER BY s.started_at DESC,s.id
                """, term, ScopeValue(project), ScopeValue(series), Midnight(from),
                through == DateOnly.MaxValue ? null : Midnight(through?.AddDays(1)));
            if (indexed) cmd.Parameters.AddWithValue("$phrase", "\"" + term.Replace("\"", "\"\"") + "\"");
            using var reader = cmd.ExecuteReader();
            var hits = new List<InsightHit>();
            while (hits.Count < limit && reader.Read())
            {
                var transcript = !reader.IsDBNull(5);
                var title = reader.GetString(1);
                var summary = reader.GetString(8);
                var (kind, text) = transcript ? ("transcript", reader.GetString(7))
                    : title.Contains(term, StringComparison.OrdinalIgnoreCase) ? ("title", title)
                    : summary.Contains(term, StringComparison.OrdinalIgnoreCase) ? ("summary", summary)
                    : ("note", reader.GetString(9));
                var index = text.IndexOf(term, StringComparison.OrdinalIgnoreCase);
                if (index < 0) continue;
                var start = Math.Max(0, index - 120);
                var end = Math.Min(text.Length, index + term.Length + 240);
                if (start > 0 && char.IsLowSurrogate(text[start])) start--;
                if (end < text.Length && char.IsLowSurrogate(text[end])) end++;
                hits.Add(new(reader.GetString(0), title, Instant(reader.GetDouble(2)), reader.GetString(3),
                    reader.GetString(4), kind, transcript ? reader.GetInt64(5) : null,
                    transcript ? reader.GetDouble(6) : null, text[start..end])
                    { SourceDigest = Digest(text), Offset = start });
            }
            return hits;
        }
    }

    internal bool RevalidateInsight(InsightHit hit)
    {
        lock (_lock)
        {
            using var cmd = FollowCommand(null, """
                SELECT s.window_title,s.started_at,s.folder_path,coalesce(c.manual_series,s.calendar_series_id,''),
                    CASE $p2 WHEN 'title' THEN s.window_title WHEN 'summary' THEN s.summary_md
                        WHEN 'note' THEN s.notepad_text WHEN 'transcript' THEN t.content END, t.timestamp_sec
                FROM meeting_sessions s LEFT JOIN meeting_followup_sessions c ON c.session_id=s.id
                LEFT JOIN meeting_transcripts t ON t.session_id=s.id AND t.id=$p1
                WHERE s.id=$p0 AND s.deleted_at IS NULL
                """, hit.SessionId, hit.RowId, hit.Kind);
            using var r = cmd.ExecuteReader();
            if (!r.Read() || r.IsDBNull(4) || r.GetString(0) != hit.WindowTitle || Instant(r.GetDouble(1)) != hit.StartedAtUtc ||
                r.GetString(2) != hit.Project || r.GetString(3) != hit.Series ||
                (hit.Kind == "transcript") != hit.RowId.HasValue ||
                (r.IsDBNull(5) ? (double?)null : r.GetDouble(5)) != hit.ElapsedSeconds) return false;
            var current = r.GetString(4);
            return hit.SourceDigest == Digest(current) && hit.Offset >= 0 && hit.Offset <= current.Length &&
                current.AsSpan(hit.Offset).StartsWith(hit.Content.AsSpan(), StringComparison.Ordinal);
        }
    }

    private static bool MatchesScope(FollowUp item, string? project, string? series) =>
        (ScopeValue(project) is not { } p || item.Project == p) && (ScopeValue(series) is not { } s || item.Series == s);

    internal IReadOnlyList<FollowUp> DecisionTimeline(string? project = null, string? series = null,
        DateOnly? from = null, DateOnly? through = null, string? query = null)
    {
        var term = ScopeValue(query);
        return FollowUps().Where(i => i.Kind == "decision" && i.State == "confirmed" && i.MeetingId != null &&
            MatchesScope(i, project, series) && !(LocalDay(i.Made) < from || LocalDay(i.Made) > through) &&
            (term == null || i.Title.Contains(term, StringComparison.OrdinalIgnoreCase) ||
                i.Sources.Any(q => q.RowId.HasValue && q.Quote.Contains(term, StringComparison.OrdinalIgnoreCase))))
            .OrderBy(i => i.Made).ThenBy(i => i.Sources.FirstOrDefault()?.Start).ThenBy(i => i.Id, StringComparer.Ordinal).ToArray();
    }

    internal void SetBlocked(string id, bool blocked)
    {
        lock (_lock)
        {
            PrepareInsights();
            using var cmd = FollowCommand(null, """
                INSERT INTO meeting_task_status(item,blocked)
                SELECT i.id,$p1 FROM meeting_followups i LEFT JOIN meeting_sessions s ON s.id=i.session_id
                WHERE i.id=$p0 AND i.mine=1 AND i.kind='task' AND i.state='open'
                  AND (i.session_id IS NULL OR (s.id IS NOT NULL AND s.deleted_at IS NULL))
                ON CONFLICT(item) DO UPDATE SET blocked=excluded.blocked
                """, id, blocked);
            if (cmd.ExecuteNonQuery() != 1) throw new InvalidOperationException();
        }
    }

    internal bool IsBlocked(string id)
    {
        lock (_lock)
        {
            PrepareInsights();
            using var cmd = FollowCommand(null, "SELECT blocked FROM meeting_task_status WHERE item=$p0", id);
            return cmd.ExecuteScalar() is 1L;
        }
    }

    internal InsightReport WeeklyReport(DateOnly day, string? project = null, string? series = null)
    {
        var monday = day.AddDays(-(((int)day.DayOfWeek + 6) % 7));
        var sunday = monday.AddDays(6);
        var completed = new List<FollowUp>();
        var ongoing = new List<FollowUp>();
        var blocked = new List<FollowUp>();
        var next = new List<FollowUp>();
        var dates = new Dictionary<string, (DateOnly Day, bool Estimated)>();
        lock (_lock)
        {
            PrepareInsights();
            var flags = new HashSet<string>();
            using (var cmd = FollowCommand(null, "SELECT item,blocked,completed_at,estimated FROM meeting_task_status"))
            using (var r = cmd.ExecuteReader())
            {
                while (r.Read())
                {
                    var id = r.GetString(0);
                    if (r.GetBoolean(1)) flags.Add(id);
                    if (!r.IsDBNull(2)) dates[id] = (LocalDay(Instant(r.GetDouble(2))), r.GetBoolean(3));
                }
            }
            foreach (var item in FollowUps().Where(i => i.Kind == "task" && i.Mine && MatchesScope(i, project, series)))
            {
                if (item.State == "done" && dates.TryGetValue(item.Id, out var when) && when.Day >= monday && when.Day <= sunday)
                    completed.Add(item);
                if (item.State != "open" || LocalDay(item.Made) > sunday) continue;
                if (flags.Contains(item.Id)) blocked.Add(item);
                else if (item.Due > sunday && item.Due <= sunday.AddDays(7)) next.Add(item);
                else if (item.Due == null || item.Due <= sunday) ongoing.Add(item);
            }
        }
        var report = new InsightReport(monday, sunday, completed.ToArray(), ongoing.ToArray(), blocked.ToArray(), next.ToArray());
        foreach (var item in completed) report.CompletionDates[item.Id] = dates[item.Id];
        return report;
    }
}
