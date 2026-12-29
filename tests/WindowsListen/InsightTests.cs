using DingPin.Windows.Services;
using Microsoft.Data.Sqlite;
using System.Globalization;
using System.Text.Json;

internal static class InsightTests
{
    private static void Check(bool condition, string message)
    {
        if (!condition) throw new InvalidOperationException(message);
    }

    private static DateTimeOffset Noon(DateOnly day) => new(day.ToDateTime(new TimeOnly(12, 0), DateTimeKind.Local));

    public static void Run()
    {
        using var db = new LocalMeetingStore(":memory:");
        db.PrepareInsights();
        using var fixture = JsonDocument.Parse(File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "meeting-insights.json")));
        var root = fixture.RootElement;
        Check(root.GetProperty("meetings").GetArrayLength() == 20 && root.GetProperty("queries").GetArrayLength() == 20, "Incomplete retrieval fixture");
        foreach (var m in root.GetProperty("meetings").EnumerateArray())
        {
            string Get(string key) => m.GetProperty(key).GetString()!;
            var id = Get("id");
            var day = DateOnly.ParseExact(Get("day"), "yyyy-MM-dd", CultureInfo.InvariantCulture);
            db.SaveSession(new(id, Noon(day), null, Get("title"), "test", "meeting", "", "", Get("project"), CalendarSeriesId: Get("series")));
            foreach (var line in m.GetProperty("lines").EnumerateArray())
                db.AppendTranscriptLine(id, line.GetProperty("track").GetString()!, line.GetProperty("ms").GetInt32() / 1000d, line.GetProperty("text").GetString()!);
            if (m.GetProperty("deleted").GetBoolean()) db.SoftDeleteSession(id);
        }
        foreach (var q in root.GetProperty("queries").EnumerateArray())
        {
            string? Read(string key) => q.TryGetProperty(key, out var value) ? value.GetString() : null;
            DateOnly? Day(string key) => Read(key) is { } date ? DateOnly.ParseExact(date, "yyyy-MM-dd", CultureInfo.InvariantCulture) : null;
            var term = Read("query")!;
            var hits = db.SearchInsights(term, Read("project"), Read("series"), Day("from"), Day("through"));
            var expected = q.GetProperty("expected").EnumerateArray().Select(value => value.GetString()!).Order().ToArray();
            Check(hits.Select(h => h.SessionId).Order().SequenceEqual(expected), $"Unexpected scope for {term}");
            foreach (var hit in hits)
            {
                var row = db.FetchTranscriptLines(hit.SessionId).Single(l => l.RowId == hit.RowId);
                Check(hit.Kind == "transcript" && row.ElapsedSeconds == hit.ElapsedSeconds && hit.Content.Contains(term) && db.RevalidateInsight(hit), "Invalid source");
            }
        }
        SearchChanges(db);
        ReportHistory();
        Console.WriteLine("Meeting insights: 20 queries, citations, decision history and weekly reports passed.");
    }

    private static void SearchChanges(LocalMeetingStore db)
    {
        var day = new DateOnly(2027, 1, 4);
        Check(!db.SearchInsights("  ").Any() && !db.SearchInsights("退款", from: day.AddDays(1), through: day).Any(),
            "Empty or inverted search must not return unrelated content");
        Check(db.SearchInsights("退款接口", limit: 2).Select(h => h.SessionId).SequenceEqual(new[] { "s17", "s14" }) &&
            db.SearchInsights("退款接口", through: day).Select(h => h.SessionId).SequenceEqual(new[] { "s01", "s02" }),
            "Date ordering or limit changed");
        var first = db.AddFollowUp("s01", new("decision", "分批上线", [db.FetchTranscriptLines("s01")[1]]));
        var later = db.AddFollowUp("s07", new("decision", "统一上线", [db.FetchTranscriptLines("s07")[1]]));
        db.AddFollowUp("s13", new("decision", "提议", [db.FetchTranscriptLines("s13")[0]]), candidate: true);
        db.Supersede(later, first);
        Check(db.DecisionTimeline("星河", "退款例会", query: "上线") is [{ Superseded: true }, { Superseded: false }], "Decision history");
        db.SoftDeleteSession("s07");
        Check(!db.DecisionTimeline().Single().Superseded, "Deleted successor");
        db.RestoreSession("s07");
        db.SetSeries("s01", "手动");
        Check(db.SearchInsights("退款接口", series: "手动").Single().SessionId == "s01", "Manual series");
        db.SetSeries("s01", "");
        Check(!db.SearchInsights("退款接口", series: "手动").Any(), "Unlinked series");

        db.UpdateSessionFields("s20", title: "蓝色星图", summaryMarkdown: "图册份数", notepadText: "笔记%_蓝");
        Check(db.SearchInsights("蓝色").Single().Kind == "title" && db.SearchInsights("份数").Single().Kind == "summary", "Metadata source");
        var note = db.SearchInsights("%_").Single();
        Check(note.Kind == "note" && note.RowId == null && db.RevalidateInsight(note), "Literal LIKE characters");
        db.UpdateSessionFields("s20", notepadText: "已更新");
        Check(!db.RevalidateInsight(note), "Edited note leaked");
        db.AppendTranscriptLine("s20", "mic", 18, "查阅 \"PDF\" %_蓝");
        db.AppendTranscriptLine("s20", "window", 19, "保留 \"PDF\"");
        var source = db.SearchInsights("\"pdf\"").Single();
        Check(source.ElapsedSeconds == 18 && db.SearchInsights("%_蓝").Single().RowId == source.RowId, "FTS punctuation/first match");
        db.UpdateTranscriptRow(source.RowId!.Value, "s20", "星图坐标");
        Check(!db.RevalidateInsight(source) && !db.SearchInsights("%_蓝").Any(), "Stale row");
        var changed = db.SearchInsights("星图坐标").Single();
        db.ReplaceSessionTranscripts("s20", [("mic", 18, changed.Content)]);
        Check(!db.RevalidateInsight(changed), "Reused citation after retranscription");
        var renewed = db.SearchInsights("星图坐标").Single();
        db.SoftDeleteSession("s20");
        Check(!db.RevalidateInsight(renewed) && db.SearchInsights("星图").Count == 0, "Deleted source");
    }

    private static void ReportHistory()
    {
        var root = Directory.CreateTempSubdirectory("meeting-insights-");
        var path = Path.Combine(root.FullName, "report.sqlite");
        var monday = new DateOnly(2027, 1, 4);
        try
        {
            string done, legacy, blocked;
            using (var db = new LocalMeetingStore(path))
            {
                db.PrepareInsights();
                db.SaveSession(new("w", Noon(monday.AddDays(-10)), null, "周会", "test", "meeting", "", "", "星河"));
                db.SetSeries("w", "手动");
                db.AppendTranscriptLine("w", "mic", 3.5, "原话示例");
                var lines = db.FetchTranscriptLines("w");
                string Add(string name, DateOnly? due = null, bool mine = true, bool candidate = false) =>
                    db.AddFollowUp("w", new("task", name, lines, Mine: mine, Due: due), candidate);
                done = Add("实际完成");
                legacy = Add("旧库完成");
                blocked = Add("等待验收");
                Add("进行中");
                Add("次周计划", monday.AddDays(13));
                Add("远期计划", monday.AddDays(14));
                Add("他人待办", mine: false);
                Add("待确认", candidate: true);
                var cancelled = Add("已取消");
                var item = db.FollowUps().Single(i => i.Id == cancelled);
                db.EditFollowUp(item, item.Title, "", true, null, "cancelled");
                db.SetBlocked(blocked, true);
            }
            // Exercise transition timing, then simulate a pre-upgrade completion without a ledger entry.
            using (var sql = new SqliteConnection(new SqliteConnectionStringBuilder { DataSource = path }.ToString()))
            {
                sql.Open();
                using var cmd = sql.CreateCommand();
                cmd.CommandText = """
                    UPDATE meeting_followups SET state='done',updated_at=$sunday WHERE id IN ($done,$legacy);
                    DELETE FROM meeting_task_status WHERE item=$legacy;
                    """;
                cmd.Parameters.AddWithValue("$sunday", Noon(monday.AddDays(6)).ToUnixTimeSeconds());
                cmd.Parameters.AddWithValue("$done", done);
                cmd.Parameters.AddWithValue("$legacy", legacy);
                cmd.ExecuteNonQuery();
            }
            using var reopened = new LocalMeetingStore(path);
            reopened.PrepareInsights();
            var finished = reopened.FollowUps().Single(i => i.Id == done);
            reopened.EditFollowUp(finished, "修改标题", "", true, null, "done");
            var report = reopened.WeeklyReport(monday.AddDays(6), "星河", "手动");
            Check(report.Monday == monday && report.Sunday == monday.AddDays(6), "Wrong week bounds");
            Check(report.Completed.Length == 2 && !report.CompletionDates[done].Estimated && report.CompletionDates[legacy].Estimated,
                "Completion date changed or missing legacy fallback");
            Check(report.InProgress.Single().Title == "进行中" && report.Blocked.Single().Id == blocked &&
                reopened.IsBlocked(blocked) && report.NextWeek.Single().Title == "次周计划", "Weekly categories");
            Check(reopened.WeeklyReport(monday.AddDays(7)).Completed.Length == 0 &&
                reopened.WeeklyReport(monday, "其他").InProgress.Length == 0, "Cross-week/project leakage");
            var markdown = report.Markdown(s => s);
            Check(markdown.Contains("原话示例") && markdown.Contains("insights.updatedAt") && markdown.Contains("修改标题") &&
                !markdown.Contains("待确认") && !markdown.Contains("他人待办"), "Weekly references");
            var target = Path.Combine(root.FullName, "week.md");
            var first = InsightReport.Export(target, markdown);
            var second = InsightReport.Export(target, "new");
            Check(first != second && File.ReadAllText(first) == markdown && File.ReadAllText(second) == "new", "Export overwritten");
            reopened.SetBlocked(blocked, false);
            Check(!reopened.IsBlocked(blocked), "Unblock");
            var correction = reopened.FollowUps().Single(i => i.Id == done);
            reopened.EditFollowUp(correction, correction.Title, "", true, null, "open");
            var revised = reopened.WeeklyReport(monday);
            Check(revised.Completed.Single().Id == legacy && revised.InProgress.Any(i => i.Id == done),
                "Reopening a task kept it in completed totals");
            reopened.SoftDeleteSession("w");
            Check(!reopened.WeeklyReport(monday).Markdown(s => s).Contains("原话示例"), "Deleted evidence in report");
        }
        finally { SqliteConnection.ClearAllPools(); root.Delete(recursive: true); }
    }
}
