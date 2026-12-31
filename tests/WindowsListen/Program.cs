using DingPin.Windows.Meeting.Services;
using DingPin.Windows.Services;

// dotnet run --project tests/WindowsListen — no audio device, models or AI account required.
static void Check(bool ok, string failure)
{
    if (!ok) throw new InvalidOperationException(failure);
}

var micOnly = AudioSetupCheck.FromPeaks(0, .02);
var computerOnly = AudioSetupCheck.FromPeaks(.02, 0);
Check(micOnly.Verified(false, true) && computerOnly.Verified(true, false), "single-source audio tests");
Check(!micOnly.Verified(true, true) && !computerOnly.Verified(true, true), "one channel cannot confirm both");
Check(!AudioSetupCheck.FromPeaks(double.NaN, .0001).Verified(true, true), "invalid and silent levels");
Check(AudioSetupCheck.FromPeaks(.02, .02).Verified(true, true), "both sources heard");

static short[] Speech(int count) => Enumerable.Range(0, count).Select(i => (short)(3000 * Math.Sin(i * .125))).ToArray();

static List<SpeechSegment> Record(short[] samples, bool preview)
{
    var jobs = new List<SpeechSegment>();
    var track = new SpeechSegmenter("Remote", preview, jobs.Add);
    for (var i = 0; i < samples.Length; i += 811)
    {
        var count = Math.Min(811, samples.Length - i);
        track.Feed(samples.AsSpan(i, count), (i + count) / 16000d);
    }
    track.Flush();
    return jobs;
}

static MeetingRelease? UpdateCandidate(string repository = "tally-meeting", bool preview = false, string suffix = "Windows-Setup-x64.exe")
{
    var name = "Tally-Meeting-v0.10.0-" + suffix;
    var body = System.Text.Json.JsonSerializer.SerializeToElement(new
    {
        tag_name = "v0.10.0", draft = false, prerelease = preview,
        assets = new[] { new { name, size = 3, digest = "sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
            browser_download_url = $"https://github.com/daQzi/{repository}/releases/download/v0.10.0/{name}" } }
    });
    Check(MeetingRelease.Parse(body, "0.10.0") == null, "Equal versions should not update");
    return MeetingRelease.Parse(body, "0.9.9");
}

foreach (var invalid in new Func<MeetingRelease?>[] { () => UpdateCandidate("tally-agent"), () => UpdateCandidate(preview: true), () => UpdateCandidate(suffix: "macOS-arm64.dmg") })
{
    var rejected = false;
    try { invalid(); }
    catch (Exception ex) when (ex is InvalidDataException or InvalidOperationException) { rejected = true; }
    Check(rejected, "Untrusted or incompatible release");
}
var updateFile = Path.GetTempFileName();
try
{
    var update = UpdateCandidate() ?? throw new InvalidOperationException("Missed newer release");
    File.WriteAllText(updateFile, "abc");
    await update.VerifyAsync(updateFile, CancellationToken.None);
    var launched = 0;
    var probes = 0;
    Check(!await update.TryInstallAsync(updateFile, () => true, _ => launched++, default), "Busy meeting must block installation");
    Check(!await update.TryInstallAsync(updateFile, () => ++probes > 1, _ => launched++, default),
        "Meeting began during verification");
    Check(launched == 0 && probes == 2, "Should recheck before launching the installer");
    Check(await update.TryInstallAsync(updateFile, () => false, _ => launched++, default) && launched == 1, "Install when idle");
    using var cancelled = new CancellationTokenSource();
    cancelled.Cancel();
    try { await update.TryInstallAsync(updateFile, () => false, _ => launched++, cancelled.Token); }
    catch (OperationCanceledException) { }
    File.WriteAllText(updateFile, "xyz");
    try { await update.TryInstallAsync(updateFile, () => false, _ => launched++, default); }
    catch (InvalidDataException) { }
    Check(launched == 1, "Cancelled or modified package launched");
    try { await update.VerifyAsync(updateFile, CancellationToken.None); throw new InvalidOperationException("Invalid digest accepted"); }
    catch (InvalidDataException) { }
}
finally { File.Delete(updateFile); }

var betaList = System.Text.Json.JsonSerializer.SerializeToElement(new[]
{
    new { tag_name = "v0.11.0-beta.10", draft = false },
    new { tag_name = "v0.11.0-beta.2", draft = false },
    new { tag_name = "v0.11.0-beta.012", draft = false },
    new { tag_name = "v0.11.0", draft = true },
});
Check(MeetingRelease.Newest(betaList, "0.10.0")?.GetProperty("tag_name").GetString() == "v0.11.0-beta.10", "Beta ordering");
Check(MeetingRelease.Newest(betaList, "0.11.0") == null, "Do not downgrade a stable installation");
var policyRelease = UpdateCandidate()!;
var policy = System.Text.Json.JsonSerializer.SerializeToElement(new
{
    tag_name = "v0.10.0", minimum_supported_versions = new { stable = new { windows = "0.9.0" }, beta = new { macos = "0.10.0" } }
});
Check(policyRelease.ApplyPolicy(policy, "0.8.9", false).Minimum == "0.9.0", "Required Windows update");
Check(policyRelease.ApplyPolicy(policy, "0.9.0", false).Minimum == null, "Equal to minimum");
Check(policyRelease.ApplyPolicy(policy, "0.8.9", true).Minimum == null, "Isolate platform and channel");
Check(MeetingRelease.RequiresUpdate("0.10.0-beta.1", "0.10.0"), "Required stable upgrade from prerelease");
foreach (var floor in new[] { "0.11.0", "0.9.0-beta", "invalid" })
{
    var invalidPolicy = System.Text.Json.JsonSerializer.SerializeToElement(new
    {
        tag_name = "v0.10.0", minimum_supported_versions = new { stable = new { windows = floor } }
    });
    try { policyRelease.ApplyPolicy(invalidPolicy, "0.8.0", false); throw new InvalidOperationException("Invalid update policy accepted"); }
    catch (InvalidDataException) { }
}
Console.WriteLine("Meeting updates: versions, channels, policy, concurrent recording, cancellation and integrity passed.");

var recordings = Directory.CreateTempSubdirectory("meeting-segments-");
try
{
    var id = Guid.NewGuid().ToString();
    var first = Path.Combine(recordings.FullName, id + ".wav");
    var second = Path.Combine(recordings.FullName, $"{id}-{Guid.NewGuid():N}.wav");
    var playlist = RecordingSegments.Append(first, second);
    Check(RecordingSegments.Read(first).SequenceEqual(new[] { first }), "Legacy WAV should remain playable");
    Check(RecordingSegments.Read(RecordingSegments.Append(playlist, "")).SequenceEqual(new[] { first, second }), "Resume with audio disabled dropped segments");
    File.WriteAllText(first, "sample");
    Directory.CreateDirectory(second);
    var cleared = false;
    try { RecordingSegments.Delete(recordings.FullName, id, playlist, () => cleared = true); }
    catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
    Check(!cleared && Directory.Exists(second), "Delete failure lost retry metadata");
    Directory.Delete(second);
    File.WriteAllText(second, "sample");
    RecordingSegments.Delete(recordings.FullName, id, playlist, () => cleared = true);
    Check(cleared && !File.Exists(first) && !File.Exists(second), "Retry did not remove all audio");
    var external = Path.Combine(recordings.FullName, "import-source.wav");
    File.WriteAllText(first, "owned");
    File.WriteAllText(second, "shared");
    File.WriteAllText(external, "original");
    RecordingSegments.Delete(recordings.FullName, id, RecordingSegments.Append(playlist, external), () => { }, [second]);
    Check(!File.Exists(first) && File.Exists(second) && File.Exists(external), "Deleted a shared or imported source");
}
finally { recordings.Delete(recursive: true); }

var audio = Speech(16000 * 23 + 73);
var meeting = Record(audio, true);
var lesson = Record(audio, false);
var finals = meeting.Where(j => j.IsFinal).ToArray();
Check(meeting.Any(j => !j.IsFinal) && lesson.All(j => j.IsFinal), "Preview policy");
Check(meeting.All(j => finals.Count(f => f.Id == j.Id) == 1), "Each preview must be replaced by one final");
Check(finals.Length == lesson.Count && finals.Zip(lesson).All(p => p.First.Samples.SequenceEqual(p.Second.Samples)), "Draft changed final audio");
Check(finals.Length > 1 && finals[1].Overlaps && Math.Abs(finals[^1].Start + finals[^1].Samples.Length / 16000d - audio.Length / 16000d) < 1e-5, "Cut lost the last packet");

var output = new List<SpeechSegment>();
var system = new SpeechSegmenter("Remote", true, output.Add);
var mic = new SpeechSegmenter("Me", true, output.Add);
system.Feed(new short[32000], 2);
Check(output.Count == 0, "Silent input reached the recognizer");
system.Feed(Speech(3200), 2.2);
mic.Feed(Speech(4000), 2.25);
system.CheckGap(3.1);
mic.Flush();
Check(output.Count == 2 && output.All(j => j.IsFinal && j.Samples.Length > 0) && output[0].Speaker != output[1].Speaker, "Lost a short reply or loopback stopped without a final packet");

var source = string.Join("\n", Enumerable.Range(0, 100).Select(i => $"{i:D3}:" + new string('课', 510)));
var firstPass = new List<string>();
var result = await ListenSessionSummary.CreateAsync(source, true, (prompt, chunk) =>
{
    Check(prompt.Contains("课程") && chunk.Length <= 6000, "Incorrect summary scope");
    if (chunk.Contains('课')) firstPass.Add(chunk);
    var markers = chunk.Split('\n').Where(l => l.Contains(':')).Select(l => l[..4]);
    return Task.FromResult(string.Join("\n", markers) + "\n" + new string('摘', 900));
});
Check(string.Concat(firstPass) == source && result.Contains("000:") && result.Contains("099:"), "Recursive summary dropped part of the class");
var calls = 0;
try
{
    await ListenSessionSummary.CreateAsync(source, false, (prompt, _) =>
    {
        Check(prompt.Contains("负责人"), "Meeting prompt");
        return Task.FromResult(++calls == 2 ? "" : "first");
    });
    throw new Exception("Missing part passed as a complete summary");
}
catch (InvalidDataException) { Check(calls == 2, "Failed chunk was silently skipped"); }

// Phase 1 & 2 Windows Core Tests: Templates, Pre/Post Memo Fusion, UnifiedDiff, RFC 6902 Patch, SubtitleParser
var tdr = SummaryTemplate.Resolve("tech-design-review");
var capturedSys = "";
var capturedUsr = "";
var templated = await ListenSessionSummary.CreateAsync(
    "[00:10][对方] 建议采用 Redis 集群",
    false,
    (sys, usr) => { capturedSys = sys; capturedUsr = usr; return Task.FromResult("## 结论\n采用 Redis 集群"); },
    template: tdr,
    preMeetingMemo: "会前议程：评估缓存选型",
    meetingMemo: "**必须校验容灾回滚**",
    dictionaryHint: "Redis, Tally");
Check(templated.Contains("Redis") && capturedSys.Contains("问题背景与目标") && capturedUsr.Contains("会前议程") && capturedUsr.Contains("必须校验容灾回滚"),
    "Template & pre/post memo fusion failed");

var diff = UnifiedDiffBuilder.UnifiedText("旧一行\n保留行", "新一行\n保留行\n新增行");
Check(diff.Contains("-旧一行") && diff.Contains("+新一行") && diff.Contains("+新增行"), "UnifiedDiffBuilder failed");

var patchItems = new[]
{
    new TranscriptPatchItem(0, 10, "对方", "太利会议支持艾皮艾"),
    new TranscriptPatchItem(1, 11, "我", "没问题")
};
var patchRes = TranscriptPatchEngine.ParseAndApply(
    """{"patch":[{"op":"replace","path":"/lines/0/text","value":"Tally Meeting 支持 API"},{"op":"remove","path":"/lines/1/text"}]}""",
    patchItems);
Check(patchRes.Operations.Count == 1 && patchRes.UpdatedItems[0].Text == "Tally Meeting 支持 API" && patchRes.UpdatedItems[1].Text == "没问题",
    "RFC 6902 TranscriptPatchEngine failed");

var cues = SubtitleParser.Parse("WEBVTT\n\n00:00:01.500 --> 00:00:04.000\n<v Alice>Hello <b>Tally</b>\n\n00:00:05.000 --> 00:00:07.000\n我：确认周五发版");
Check(cues.Count == 2 && Math.Abs(cues[0].ElapsedSeconds - 1.5) < 1e-6 && cues[0].Text == "Hello Tally" && cues[1].SpeakerToken == "mic",
    "SubtitleParser failed");

using (var store = new LocalMeetingStore(":memory:"))
{
    var id = Guid.NewGuid().ToString();
    var start = DateTimeOffset.UtcNow;
    store.SaveSession(new StoredMeetingSession(id, start, null, "Test", "Test", "meeting", "", ""));
    store.UpdateSessionFields(id, notepadText: "First draft");
    store.SetRecordingEnd(id, start.AddSeconds(30));
    var snapshot = store.ListSessions(id: id).Single();
    Check(snapshot.NotepadText == "First draft" && snapshot.EndedAtUtc.HasValue, "Stopping lost the saved notes");
    store.SetRecordingEnd(id, null);
    store.UpdateSessionFields(id, audioFilePath: "resumed.wav");
    store.SetRecordingEnd(id, start.AddSeconds(90));
    var text = await ListenSessionSummary.CreateAsync("[00:05] Test", false, (_, message) =>
    {
        Check(message.Contains("First draft"), "Summary did not use saved notes");
        store.UpdateSessionFields(id, notepadText: "Updated while generating");
        return Task.FromResult("Final");
    }, meetingMemo: snapshot.NotepadText);
    store.UpdateSessionFields(id, summaryMarkdown: text);
    var saved = store.ListSessions(id: id).Single();
    Check(saved.NotepadText == "Updated while generating" && saved.SummaryMarkdown == text && saved.AudioFilePath == "resumed.wav",
        "Summary or resume overwrote a newer saved note");
}

Console.WriteLine("Windows Listen: speech, previews, templates, diff, RFC 6902 patch, subtitles, long summaries, recordings and saved notes passed.");
await CloudTests.RunAsync();
await CheckoutTests.RunAsync();
FollowUpTests.Run();
MeetingCallTests.Run();
InsightTests.Run();
var selected = new InsightHit("id", "private-title", DateTimeOffset.UtcNow, "private-project", "private-series", "transcript", 123, 3.0, "visible");
var payload = InsightQuestion.Request("question", [selected]);
Check(payload.Contains("visible") && !payload.Contains("private-"), "Unselected meeting metadata was included");
var citation = InsightQuestion.Parse("First [2], second [1]", 2);
Check(citation.Where(p => p.Source.HasValue).Select(p => p.Source).SequenceEqual([1, 0]), "Citation mapping failed");
foreach (var bad in new[] { "None", "Bad [0]", "Bad [3]", "One [1]\nNo source", "Bad [1] [invented]", "[1]", "Claim [1]\n[2]" })
    Check(InsightQuestion.Parse(bad, 2).Count == 0, "Invalid citation accepted");
