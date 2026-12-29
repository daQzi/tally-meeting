using System.IO;
using System.Net.Http;
using System.Net.WebSockets;
using System.Text.Json;
using System.Threading.Channels;
using DingPin.Windows.Services;

namespace DingPin.Windows.Meeting.Services;

internal sealed class RealtimeTranscript(string track, Action<SpeechSegment, string> publish)
{
    private readonly HashSet<string> _seen = new();
    private string _entry = Guid.NewGuid().ToString();
    public double LastFinalEnd { get; private set; }

    public void Receive(JsonElement ev, bool final)
    {
        var start = ev.GetProperty("start_ms").GetDouble() / 1000;
        var end = ev.GetProperty("end_ms").GetDouble() / 1000;
        var text = ev.GetProperty("text").GetString()?.Trim() ?? "";
        if (final)
        {
            var utterance = ev.TryGetProperty("utterance_id", out var id) ? id.GetString() : null;
            if (!_seen.Add(utterance ?? $"{start}:{end}:{text}")) return;
            LastFinalEnd = Math.Max(LastFinalEnd, end);
        }
        publish(new SpeechSegment(track == "mic" ? "Me" : "Remote", _entry, start, [], final, false), text);
        if (final) _entry = Guid.NewGuid().ToString();
    }
}

internal sealed class CloudRealtimeTrack : IDisposable
{
    private readonly MeetingCloudApi _api;
    private readonly Channel<AudioFrame?> _input = Channel.CreateBounded<AudioFrame?>(120);
    private readonly Queue<AudioFrame> _pending = new();
    private readonly object _lock = new();
    private readonly CancellationTokenSource _stop = new();
    private readonly RealtimeAudioGate _gate;
    private readonly RealtimeTranscript _transcript;
    private readonly byte[] _start;
    private readonly Task _worker;
    private readonly Action _fallback;
    private readonly Action? _usageChanged;
    private long _sent, _acked;
    private bool _finishing;
    private static readonly byte[] Commit = JsonSerializer.SerializeToUtf8Bytes(new { type = "session.commit" });
    private static readonly byte[] Finish = JsonSerializer.SerializeToUtf8Bytes(new { type = "session.finish" });

    public double LastFinalEnd => _transcript.LastFinalEnd;

    public CloudRealtimeTrack(MeetingCloudApi api, string meetingId, string track, string terms,
        Action<SpeechSegment, string> publish, Action fallback, Action? usageChanged = null)
    {
        _api = api;
        _fallback = fallback;
        _usageChanged = usageChanged;
        _gate = new RealtimeAudioGate(Enqueue, () => Enqueue(null));
        _transcript = new RealtimeTranscript(track, publish);
        _start = JsonSerializer.SerializeToUtf8Bytes(new
        {
            type = "session.start", meeting_id = meetingId, track_id = track, speaker_track = track,
            model = "tally-stt-realtime", sample_rate = 16000, channels = 1, encoding = "pcm_s16le",
            hotwords = terms.Split([',', '，', '\n', ';', '；'], StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
                .Where(x => x.Length <= 32).Take(50).ToArray()
        });
        _worker = Task.Run(RunAsync);
    }

    public void Feed(ReadOnlySpan<short> samples, double endSeconds)
    {
        if (!_stop.IsCancellationRequested) _gate.Feed(samples, endSeconds);
    }
    public void Abort() => _stop.Cancel();
    public void Dispose() => _stop.Dispose();

    private void Enqueue(AudioFrame? frame)
    {
        if (!_input.Writer.TryWrite(frame)) _stop.Cancel();
    }

    public async Task FinishAsync()
    {
        if (!_stop.IsCancellationRequested) _gate.Flush();
        _input.Writer.TryComplete();
        _stop.CancelAfter(TimeSpan.FromSeconds(15));
        await _worker;
    }

    private async Task RunAsync()
    {
        try
        {
            if (await _input.Reader.WaitToReadAsync(_stop.Token))
            {
                for (var attempt = 0; ; attempt++)
                {
                    try
                    {
                        await SessionAsync(_stop.Token);
                        return;
                    }
                    catch (Exception ex) when (attempt < 2 && !_finishing && !_stop.IsCancellationRequested &&
                        _api.IsCurrent && ex is WebSocketException or HttpRequestException or OperationCanceledException)
                    {
                        await Task.Delay(400 << attempt, _stop.Token);
                    }
                }
            }
        }
        catch (Exception)
        {
            // Disconnects and quota denials must never stop the recorder.
            _fallback();
        }
    }

    private async Task SessionAsync(CancellationToken lifetime)
    {
        using var ws = new ClientWebSocket();
        using var connection = CancellationTokenSource.CreateLinkedTokenSource(lifetime);
        connection.CancelAfter(TimeSpan.FromSeconds(12));
        var ct = connection.Token;
        await _api.ConnectAsync(ws, ct);
        await ws.SendAsync(_start.AsMemory(), WebSocketMessageType.Text, true, ct);
        using var ready = await ReadEventAsync(ws, ct);
        if (ready.RootElement.GetProperty("type").GetString() != "session.ready") throw new InvalidDataException();
        Ack(ready.RootElement);
        connection.CancelAfter(Timeout.InfiniteTimeSpan);
        var sending = SendAsync(ws, ct);
        var receiving = ReceiveAsync(ws, ct);
        try
        {
            var first = await Task.WhenAny(sending, receiving);
            await first;
            if (first == sending) await receiving;
        }
        finally
        {
            connection.Cancel();
            // Join both tasks before another connection can use the replay buffer.
            await Task.WhenAll(sending, receiving).ConfigureAwait(ConfigureAwaitOptions.SuppressThrowing);
        }
    }

    private void Ack(JsonElement ev)
    {
        var ack = ev.GetProperty("acked_sequence").GetInt64();
        lock (_lock)
        {
            if (ack < _acked || ack > _sent) throw new InvalidDataException();
            _acked = ack;
            while (_pending.TryPeek(out var frame) && frame.Sequence <= ack) _pending.Dequeue();
        }
    }

    private async Task SendAsync(ClientWebSocket ws, CancellationToken ct)
    {
        AudioFrame[] replay;
        lock (_lock) replay = _pending.ToArray();
        foreach (var frame in replay)
        {
            if (!_api.IsCurrent) throw new InvalidOperationException();
            await ws.SendAsync(frame.Packet.AsMemory(), WebSocketMessageType.Binary, true, ct);
        }
        await foreach (var frame in _input.Reader.ReadAllAsync(ct))
        {
            if (!_api.IsCurrent) throw new InvalidOperationException();
            if (frame == null)
            {
                await ws.SendAsync(Commit.AsMemory(), WebSocketMessageType.Text, true, ct);
                continue;
            }
            lock (_lock)
            {
                if (_pending.Count >= 120) throw new TimeoutException();
                _pending.Enqueue(frame);
                _sent = frame.Sequence;
            }
            await ws.SendAsync(frame.Packet.AsMemory(), WebSocketMessageType.Binary, true, ct);
        }
        _finishing = true;
        await ws.SendAsync(Finish.AsMemory(), WebSocketMessageType.Text, true, ct);
    }

    private async Task ReceiveAsync(ClientWebSocket ws, CancellationToken ct)
    {
        while (true)
        {
            using var doc = await ReadEventAsync(ws, ct);
            var ev = doc.RootElement;
            if (!_api.IsCurrent) throw new InvalidOperationException();
            switch (ev.GetProperty("type").GetString())
            {
                case "audio.ack": Ack(ev); break;
                case "usage.update":
                    if (ev.TryGetProperty("consumed_credits", out var amount) && amount.TryGetInt32(out var value))
                        _api.OnSpeechCharge("tally-stt-realtime", value);
                    _usageChanged?.Invoke();
                    break;
                case "transcript.partial": _transcript.Receive(ev, false); break;
                case "transcript.final": _transcript.Receive(ev, true); break;
                case "session.finished" when _finishing:
                    Ack(ev);
                    if (_acked != _sent) throw new InvalidDataException();
                    return;
                case "session.finished": throw new WebSocketException();
                case "error" when ev.GetProperty("code").GetString() == "idle_timeout": throw new WebSocketException();
                case "error": throw new InvalidDataException();
            }
        }
    }

    private static async Task<JsonDocument> ReadEventAsync(ClientWebSocket ws, CancellationToken ct)
    {
        var chunk = new byte[8192];
        using var data = new MemoryStream();
        do
        {
            var read = await ws.ReceiveAsync(chunk.AsMemory(), ct);
            if (read.MessageType == WebSocketMessageType.Close) throw new WebSocketException();
            if (read.MessageType != WebSocketMessageType.Text || data.Length + read.Count > 262144) throw new InvalidDataException();
            data.Write(chunk, 0, read.Count);
            if (read.EndOfMessage) return JsonDocument.Parse(data.ToArray());
        } while (true);
    }
}
