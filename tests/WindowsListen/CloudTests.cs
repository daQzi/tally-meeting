using System.Buffers.Binary;
using System.Net;
using System.Net.WebSockets;
using System.Text.Json;
using DingPin.Windows.Meeting.Services;
using DingPin.Windows.Services;

internal static class CloudTests
{
    private static void Check(bool condition, string message)
    {
        if (!condition) throw new Exception(message);
    }

    public static async Task RunAsync()
    {
        var packets = new List<AudioFrame>();
        var commits = 0;
        var vad = new RealtimeAudioGate(packets.Add, () => ++commits);
        var speech = Enumerable.Repeat((short)1000, 1600).ToArray();
        vad.Feed(new short[16000], 1);
        Check(packets.Count == 0, "Silence uploaded");
        vad.Feed(speech, 1.1);
        vad.Feed(new short[19200], 2.3);
        vad.Feed(speech, 12.1);
        vad.Flush();
        Check(commits == 2 && packets.Count == 17, "Pre-roll or VAD tail lost");
        var last = packets[^1].Packet;
        Check(last.Length == 3216 && BinaryPrimitives.ReadInt64BigEndian(last.AsSpan(8)) == 12000 &&
              BinaryPrimitives.ReadInt64BigEndian(last) == packets.Count && BinaryPrimitives.ReadInt16LittleEndian(last.AsSpan(16)) == 1000,
              "Recorder timeline or wire format drifted");
        var output = new List<SpeechSegment>();
        var track = new RealtimeTranscript("mic", (s, _) => output.Add(s));
        using var transcript = JsonDocument.Parse("""{"utterance_id":"mic:12000","text":"hello","start_ms":12000,"end_ms":12200}""");
        track.Receive(transcript.RootElement, false);
        track.Receive(transcript.RootElement, true);
        track.Receive(transcript.RootElement, true);
        Check(output.Count == 2 && output[0].Id == output[1].Id && output[1] is { IsFinal: true, Speaker: "Me", Start: 12 },
              "Draft replacement / reconnect duplicate");

        var upstream = new Upstream();
        using var http = new HttpClient(upstream);
        var enabled = true;
        var charged = new List<int>();
        var api = new MeetingCloudApi(http, "https://example.test:9443", "fixture", () => enabled, (_, amount) => charged.Add(amount));
        var usage = await api.GetCreditsAsync(default);
        using var catalog = JsonDocument.Parse("""
            {"credits":{"can_ai":true,"can_stt":true,"monthly_remaining":45,"monthly_limit":300},"data":[
              {"id":"tally-fast","enabled":true,"service_enabled":true,"provider_label":"Text","base_credits":3},
              {"id":"tally-stt-offline","enabled":true,"service_enabled":false,"provider_label":"Disabled","credits_per_minute":9},
              {"id":"tally-stt-realtime","enabled":true,"service_enabled":true,"provider_label":"Voice","credits_per_minute":4}]}
            """);
        var live = MeetingCredits.Parse(catalog.RootElement);
        Check(live is { CanUseLive: true, CanUseFile: false, CanUseAi: true } &&
              live.SpeechProviders.SequenceEqual(["Voice"]) && live.AiProviders.SequenceEqual(["Text"]), "Provider or product switch ignored");
        Check(!(live with { Remaining = 0 }).CanUseLive && !(live with { RealtimeRate = 0 }).CanUseLive, "Missing quota or rate allowed");
        Check(!new MeetingMembership(true, true, DateTimeOffset.UtcNow.AddMinutes(-1), false).Active, "Expired membership accepted");
        using var free = JsonDocument.Parse("""
            {"credits":{"can_ai":false,"can_stt":false,"monthly_remaining":0,"monthly_limit":0},"data":[
              {"id":"tally-stt-offline","enabled":false,"service_enabled":true,"credits_per_minute":9}]}
            """);
        Check(MeetingCredits.Parse(free.RootElement) is { SpeechConfigured: true, CanUseFile: false, AiConfigured: false },
              "No subscription and no provider are distinct states");
        var subscriber = new MeetingMembership(true, true, null, false);
        var basic = new MeetingMembership(false, false, null, true);
        foreach (var forSpeech in new[] { false, true })
        {
            Check(MeetingCredits.Option(forSpeech, basic, live) == MeetingCloudOption.Upgrade, "Free plan needs upgrade");
            Check(MeetingCredits.Option(forSpeech, subscriber, live) == MeetingCloudOption.Available, "Pro source unavailable");
            Check(MeetingCredits.Option(forSpeech, subscriber, live with { Remaining = 0 }) == MeetingCloudOption.Exhausted, "Depleted balance prompted upgrade");
            Check(MeetingCredits.Option(forSpeech, subscriber, null) == MeetingCloudOption.Unavailable, "Missing catalog prompted upgrade");
            Check(MeetingCredits.Option(forSpeech, null, live) == MeetingCloudOption.Unavailable, "Missing membership prompted upgrade");
        }
        Check(MeetingCredits.Option(false, basic, MeetingCredits.Parse(free.RootElement)) == MeetingCloudOption.Unavailable, "Disabled AI sold as available");
        Check(MeetingCredits.Option(true, basic, MeetingCredits.Parse(free.RootElement)) == MeetingCloudOption.Upgrade, "Speech offer hidden");
        var recent = await api.GetUsageAsync(default);
        Check(recent.Select(r => r.Status).SequenceEqual(["settled", "reserved", "released"]) && recent.Sum(x => x.Credits) == 13, "Wrong recent usage");
        Check(usage is { FastPrice: 3, RealtimeRate: 0, Remaining: 600, DailyWarning: true }, "Capability/credit display");
        var updates = new List<string>();
        Check(await api.ChatAsync("tally-fast", "", "", 90, updates.Add, default) == "AB" && updates.SequenceEqual(["A", "AB"]), "SSE deltas");
        upstream.Truncated = true;
        try { await api.ChatAsync("tally-pro", "", "", 90, null, default); throw new Exception("Truncated SSE accepted"); }
        catch (EndOfStreamException) { }
        Check(charged.SequenceEqual([3]), "Unfinished response was shown as settled");
        var pcm = new short[16000 * 300 + 1600];
        pcm[5] = pcm[^5] = 1234;
        using var wav = new MemoryStream(CloudWavTranscriber.MonoWav(pcm));
        var results = await CloudWavTranscriber.RunAsync(wav, false, api, null, default);
        Check(results.Count == 2 && results[1].Seconds == 300.05 && upstream.Uploads == 2, "WAV chunk timeline");
        Check(charged.SequenceEqual([3, 5, 10]), "File chunks not grouped");
        var directory = Directory.CreateTempSubdirectory("tally-wav-");
        try
        {
            var parts = new[] { Path.Combine(directory.FullName, "a.wav"), Path.Combine(directory.FullName, "b.wav") };
            File.WriteAllBytes(parts[0], CloudWavTranscriber.MonoWav(Enumerable.Repeat((short)900, 32000).ToArray()));
            File.WriteAllBytes(parts[1], CloudWavTranscriber.MonoWav(speech));
            Check(CloudWavTranscriber.EstimatedCredits(parts, true, 9) == 2, "Cost must round up per clip");
            var lines = await CloudWavTranscriber.RunPlaylistAsync(parts, true, api, new Progress<int>(), default);
            Check(lines.Count == 2 && Math.Abs(lines[1].Seconds - 2.05) < .0001, "Resume timestamps crossed recording segments");
            File.WriteAllBytes(parts[1], []);
            try
            {
                await CloudWavTranscriber.RunPlaylistAsync(parts, true, api, new Progress<int>(), default);
                throw new Exception("Invalid playlist accepted");
            }
            catch (EndOfStreamException) { Check(upstream.Uploads == 4, "Invalid segment caused a partial charged upload"); }
        }
        finally { directory.Delete(recursive: true); }
        using var socket = new ClientWebSocket();
        try { await api.ConnectAsync(socket, default); throw new Exception("Rejected upgrade accepted"); }
        catch (WebSocketException) { Check(upstream.Upgraded, "WSS handshake skipped pinned HTTPS client"); }
        enabled = false;
        try { await api.GetCreditsAsync(default); throw new Exception("Stale account session used"); }
        catch (InvalidOperationException) { }
        Check(!MeetingCloudApi.ValidOrigin("http://example.test") && !MeetingCloudApi.ValidOrigin("https://bad@example.test"), "Insecure gateway");
        Console.WriteLine("Windows cloud: VAD, timestamps, replay, credits, streaming, WAV, pinned upgrade and expired sessions passed.");
    }

    private sealed class Upstream : HttpMessageHandler
    {
        public bool Truncated, Upgraded;
        public int Uploads;
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken ct)
        {
            const string root = "https://example.test:9443/v1/products/tally/ai/v1/";
            var uri = request.RequestUri!.AbsoluteUri;
            Check(uri.StartsWith(root, StringComparison.Ordinal) && request.Headers.Authorization?.Parameter == "fixture", "Bad origin or authentication");
            var path = uri[root.Length..];
            if (path == "audio/realtime")
            {
                Upgraded = request.Headers.Upgrade.Any(h => h.Name == "websocket");
                return Task.FromResult(new HttpResponseMessage(HttpStatusCode.Forbidden));
            }
            if (path == "audio/transcriptions")
            {
                Check(request.Headers.Contains("Idempotency-Key") && request.Content is MultipartFormDataContent, "Upload framing");
                Uploads++;
            }
            var content = path switch
            {
                "models" => """{"credits":{"daily_warning":true,"monthly_remaining":600,"monthly_limit":3000,"can_ai":true,"can_stt":false},"data":[{"id":"tally-fast","enabled":true,"base_credits":3},{"id":"tally-stt-realtime","enabled":true,"credits_per_minute":12}]}""",
                "usage" => """{"items":[{"model":"tally-fast","created_at":"2027-01-01T08:00:00Z","credits":3,"status":"settled"},{"model":"tally-stt-offline","created_at":"2027-01-01T09:00:00Z","credits":10,"status":"reserved"},{"model":"tally-pro","created_at":"2027-01-01T10:00:00Z","credits":0,"status":"released"}]}""",
                "audio/transcriptions" => """{"segments":[{"start_ms":50,"text":"Hi"}],"credits_used":5}""",
                _ => "data: {\"choices\":[{\"delta\":{\"content\":\"A\"}}]}\n\ndata: {\"choices\":[{\"delta\":{\"content\":\"B\"}}]}\n\n" + "data: {\"choices\":[],\"credits_used\":3}\n\n" + (Truncated ? "" : "data: [DONE]\n\n")
            };
            return Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK) { Content = new StringContent(content) });
        }
    }
}
