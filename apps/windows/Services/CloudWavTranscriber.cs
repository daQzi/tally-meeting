using System.Buffers.Binary;
using System.IO;
using System.Text.Json;

namespace DingPin.Windows.Meeting.Services;

internal static class CloudWavTranscriber
{
    private const int Rate = 16_000;
    private const int ChunkSamples = Rate * 60 * 5;

    // WAV only. Ignore non-audio RIFF chunks; validate declared sizes before any upload.
    private static (int Channels, long Bytes) ReadHeader(Stream input)
    {
        Span<byte> h = stackalloc byte[16];
        input.ReadExactly(h[..12]);
        if (!h[..4].SequenceEqual("RIFF"u8) || !h[8..12].SequenceEqual("WAVE"u8)) throw new InvalidDataException();
        var channels = 0;
        while (input.Position + 8 <= input.Length)
        {
            input.ReadExactly(h[..8]);
            long size = BinaryPrimitives.ReadUInt32LittleEndian(h[4..]);
            var end = input.Position + size;
            if (end > input.Length) throw new InvalidDataException();
            if (h[..4].SequenceEqual("fmt "u8))
            {
                if (size < 16) throw new InvalidDataException();
                input.ReadExactly(h);
                channels = BinaryPrimitives.ReadUInt16LittleEndian(h[2..]);
                if (BinaryPrimitives.ReadUInt16LittleEndian(h) != 1 || channels is not (1 or 2) ||
                    BinaryPrimitives.ReadInt32LittleEndian(h[4..]) != Rate ||
                    BinaryPrimitives.ReadUInt16LittleEndian(h[12..]) != channels * 2 ||
                    BinaryPrimitives.ReadUInt16LittleEndian(h[14..]) != 16) throw new InvalidDataException();
            }
            else if (h[..4].SequenceEqual("data"u8))
            {
                if (channels == 0 || size < 2 || size % (channels * 2) != 0) throw new InvalidDataException();
                return (channels, size);
            }
            input.Position = end + (size % 2);
        }
        throw new InvalidDataException();
    }

    internal static byte[] MonoWav(ReadOnlySpan<short> samples)
    {
        var output = new byte[44 + 2 * samples.Length];
        using var writer = new BinaryWriter(new MemoryStream(output));
        writer.Write("RIFF"u8);
        writer.Write(output.Length - 8);
        writer.Write("WAVEfmt "u8);
        writer.Write(16);
        writer.Write((short)1);
        writer.Write((short)1);
        writer.Write(Rate);
        writer.Write(Rate * 2);
        writer.Write((short)2);
        writer.Write((short)16);
        writer.Write("data"u8);
        writer.Write(samples.Length * 2);
        for (var i = 0; i < samples.Length; ++i)
            BinaryPrimitives.WriteInt16LittleEndian(output.AsSpan(44 + 2 * i), samples[i]);
        return output;
    }

    internal static double Duration(string path)
    {
        using var input = File.OpenRead(path);
        var (channels, bytes) = ReadHeader(input);
        return bytes / (2d * channels * Rate);
    }

    #if TALLY_OFFICIAL
    internal static long EstimatedCredits(IReadOnlyList<string> paths, bool dualTrack, int rate)
    {
        long total = 0;
        for (var i = 0; i < paths.Count; i++)
        {
            using var input = File.OpenRead(paths[i]);
            var (channels, bytes) = ReadHeader(input);
            var tracks = dualTrack || i > 0 ? channels : 1;
            total += (long)Math.Ceiling((double)bytes / (2 * channels * Rate * 60) * rate) * tracks;
        }
        return total;
    }

    private sealed class SegmentProgress(IProgress<int> overall, int index, int count) : IProgress<int>
    {
        public void Report(int value) => overall.Report((index * 100 + value) / count);
    }

    internal static async Task<List<(string Speaker, double Seconds, string Text)>> RunPlaylistAsync(
        IReadOnlyList<string> paths, bool dualTrack, MeetingCloudApi api, IProgress<int> progress, CancellationToken ct)
    {
        // Validate every segment before the first billable request.
        var durations = paths.Select(Duration).ToArray();
        var lines = new List<(string Speaker, double Seconds, string Text)>();
        double offset = 0;
        for (var i = 0; i < paths.Count; i++)
        {
            ct.ThrowIfCancellationRequested();
            using var input = File.OpenRead(paths[i]);
            var segment = await RunAsync(input, dualTrack || i > 0, api, new SegmentProgress(progress, i, paths.Count), ct).ConfigureAwait(false);
            lines.AddRange(segment.Select(line => (line.Speaker, line.Seconds + offset, line.Text)));
            offset += durations[i];
        }
        return lines;
    }

    public static async Task<List<(string Speaker, double Seconds, string Text)>> RunAsync(
        Stream input, bool dualTrack, MeetingCloudApi api, IProgress<int>? progress, CancellationToken ct)
    {
        var (channels, bytes) = ReadHeader(input);
        var total = bytes / (2 * channels);
        var lines = new List<(string Speaker, double Seconds, string Text)>();
        var raw = new byte[Math.Min(ChunkSamples, total) * 2 * channels];
        for (long first = 0; first < total; first += ChunkSamples)
        {
            ct.ThrowIfCancellationRequested();
            var count = (int)Math.Min(ChunkSamples, total - first);
            await input.ReadExactlyAsync(raw.AsMemory(0, count * channels * 2), ct).ConfigureAwait(false);
            for (var channel = 0; channel < (dualTrack ? channels : 1); ++channel)
            {
                var pcm = new short[count];
                var audible = false;
                for (var i = 0; i < count; ++i)
                {
                    var index = (i * channels + channel) * 2;
                    var sample = BinaryPrimitives.ReadInt16LittleEndian(raw.AsSpan(index));
                    if (!dualTrack && channels == 2)
                        sample = (short)((sample + BinaryPrimitives.ReadInt16LittleEndian(raw.AsSpan(index + 2))) / 2);
                    pcm[i] = sample;
                    audible |= sample != 0;
                }
                if (!audible) continue;
                using var response = await api.TranscribeAsync(MonoWav(pcm), ct).ConfigureAwait(false);
                var json = response.RootElement;
                var speaker = channel == 0 ? "window" : "mic";
                var offset = (double)first / Rate;
                var previousCount = lines.Count;
                if (json.TryGetProperty("segments", out var segments) && segments.ValueKind == JsonValueKind.Array)
                {
                    foreach (var seg in segments.EnumerateArray())
                    {
                        var text = seg.GetProperty("text").GetString()?.Trim();
                        var start = seg.GetProperty("start_ms").GetDouble() / 1000;
                        if (!string.IsNullOrEmpty(text)) lines.Add((speaker, offset + Math.Clamp(start, 0, count / (double)Rate), text));
                    }
                }
                if (lines.Count == previousCount && json.GetProperty("text").GetString()?.Trim() is { Length: > 0 } plain)
                    lines.Add((speaker, offset, plain));
            }
            progress?.Report((int)((first + count) * 100 / total));
        }
        return lines.OrderBy(l => l.Seconds).ToList();
    }
    #endif
}
