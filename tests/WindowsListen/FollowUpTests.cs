using DingPin.Windows.Services;
using Microsoft.Data.Sqlite;
using System.Text.Json;

internal static class FollowUpTests
{
    private static void Check(bool condition, string message)
    {
        if (!condition) throw new InvalidOperationException(message);
    }

    public static void Run()
    {
        var root = Directory.CreateTempSubdirectory("tally-test-");
        try
        {
            var path = Path.Combine(root.FullName, "old.sqlite");
            using (var old = new SqliteConnection("Data Source=" + path))
            {
                old.Open();
                using var cmd = old.CreateCommand();
                cmd.CommandText = """
                    CREATE TABLE meeting_sessions(id TEXT PRIMARY KEY,started_at REAL,ended_at REAL,window_title TEXT,app_bundle_id TEXT,
                        mode_id TEXT,summary_md TEXT,notepad_text TEXT);
                    CREATE TABLE meeting_transcripts(id INTEGER PRIMARY KEY AUTOINCREMENT,session_id TEXT,speaker TEXT,timestamp_sec REAL,content TEXT);
                    INSERT INTO meeting_sessions VALUES('old',123,321,'legacy','app','meeting','summary','memo');
                    INSERT INTO meeting_transcripts VALUES(1,'old','mic',10,'[待办] check');
                    """;
                cmd.ExecuteNonQuery();
            }
            for (var pass = 0; pass < 2; pass++)
            {
                using var store = new LocalMeetingStore(path);
                var existing = store.ListSessions().Single();
                var legacy = store.FetchTranscriptLines(existing.Id);
                Check(existing.NotepadText == "memo" && existing.SummaryMarkdown == "summary" && legacy.Single().Content == "[待办] check", "Old DB migration");
                foreach (var marked in FollowUpExtraction.Marked(legacy)) store.AddFollowUp(existing.Id, marked, candidate: true);
                Check(store.FollowUps().Single().State == "candidate", "Legacy marker changed or duplicated");
            }
            Check(File.Exists(path + ".before-followups.sqlite"), "No backup");
            using (var restored = new LocalMeetingStore(path + ".before-followups.sqlite"))
                Check(restored.ListSessions().Single().NotepadText == "memo" && restored.FollowUps().Count == 0, "Backup restore");
            using (var db = new LocalMeetingStore(path))
            {
                using var fixture = JsonDocument.Parse(File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "meeting-followups.json")));
                foreach (var m in fixture.RootElement.GetProperty("meetings").EnumerateArray())
                {
                    var id = m.GetProperty("id").GetString()!;
                    db.SaveSession(new(id, DateTimeOffset.Parse(m.GetProperty("day").GetString()! + "T08:00:00Z"), null,
                        m.GetProperty("title").GetString()!, "test", "meeting", "", "", CalendarSeriesId: m.GetProperty("series").GetString()!));
                    foreach (var line in m.GetProperty("lines").EnumerateArray())
                        db.AppendTranscriptLine(id, line.GetProperty("track").GetString()!, line.GetProperty("ms").GetInt32() / 1000d, line.GetProperty("text").GetString()!);
                }
                var a = db.FetchTranscriptLines("A");
                var b = db.FetchTranscriptLines("B");
                var day = new DateOnly(2027, 1, 4);
                var raw = $$"""{"items":[{"kind":"task","agreed":true,"title":"test","owner":"我","due":"周五前","rows":[{{a[0].RowId}}]},{"kind":"task","agreed":true,"title":"cases","owner":"Bob","due":"2027-01-08","rows":[{{a[2].RowId}}]}]}""";
                var drafts = FollowUpExtraction.Parse(raw, a, day);
                Check(drafts.Count == 2 && drafts[0].Mine && drafts[0].Due == day.AddDays(4) && drafts[1] is { Owner: "", Due: null, Mine: false }, "Owner/date hallucination");
                Check(FollowUpExtraction.DateFor("next Friday", day) == day.AddDays(11) && FollowUpExtraction.DateFor("下周五前", day) == day.AddDays(11), "Wrong local weekday");
                var remote = FollowUpExtraction.Parse(raw, a.Select(l => l with { SpeakerToken = "window" }).ToList(), day);
                Check(!remote[0].Mine && remote[0].Owner == "", "Remote speaker attributed to owner");
                var c = db.FetchTranscriptLines("C");
                var proposal = $$"""{"items":[{"kind":"decision","agreed":true,"title":"trial","rows":[{{c[1].RowId}}]}]}""";
                Check(FollowUpExtraction.Parse(proposal, c, day).Count == 0, "Proposal upgraded to a decision");
                foreach (var draft in drafts) db.AddFollowUp("A", draft, candidate: true);
                Check(db.Brief("B").Open.Length == 0, "Unconfirmed task leaked");
                db.AcceptAll("A");
                Check(db.FollowUps("A").Count(i => i.Matches("watching", day)) == 1, "Unassigned item treated as mine");
                var edited = db.FollowUps("A").Single(i => i.Title == "test");
                db.EditFollowUp(edited, "updated", "me", true, day, "done");
                foreach (var draft in drafts) db.AddFollowUp("A", draft, candidate: true);
                Check(db.FollowUps("A").Count == 2 && db.FollowUps("A").Any(i => i.State == "done" && i.Title == "updated"), "Manual state overwritten");
                var previous = db.AddFollowUp("A", new("decision", "phased", [a[1]]));
                Check(db.Brief("B").Decisions.Single().Id == previous && db.Brief("B").Open.Single().Title == "cases", "Brief includes completed tasks");
                Check(db.Brief("C").Open.Length == 0, "Title-based cross-project leakage");
                var current = db.AddFollowUp("B", new("decision", "all", [b[1]]));
                db.Supersede(current, previous);
                db.SetSeries("C", "refund");
                Check(db.Brief("C").Decisions.Single().Id == current, "Supersession");
                db.SoftDeleteSession("B");
                Check(!db.FetchTranscriptLines("B").Any() && !db.SearchAcrossPastMeetings("统一发布").Any() && db.Brief("C").Decisions.Single().Id == previous, "Soft delete");
                db.RestoreSession("B");
                Check(db.Brief("C").Decisions.Single().Id == current, "Restore");
                db.SetSeries("C", "");
                Check(db.Brief("C").Open.Length == 0, "Explicit unlink");
                db.ReplaceSessionTranscripts("A", [("mic", 1.3, a[0].Content), ("window", 3.2, a[1].Content), ("window", 3.6, a[1].Content), ("mic", 5.1, a[2].Content)]);
                var refreshed = db.FollowUps("A");
                Check(refreshed.Single(i => i.Id == edited.Id).Sources.Single() is { RowId: not null, Version: 2 } &&
                      refreshed.Where(i => i.Id != edited.Id).All(i => i.Sources.Single().RowId == null), "Ambiguous or wrong-track jump");
                db.SoftDeleteSession("A");
                db.PurgeMeeting("A", true);
            }
            using var reopened = new LocalMeetingStore(path);
            Check(!reopened.FollowUps("A").Any() && reopened.FollowUps().Count(i => i.MeetingId == null && i.Sources.Count == 0) == 2, "Purge/detach");
            Console.WriteLine("Windows follow-ups: migration, backup, review, decisions, series, transcript changes, deletion and restore passed.");
        }
        finally { SqliteConnection.ClearAllPools(); root.Delete(recursive: true); }
    }
}
