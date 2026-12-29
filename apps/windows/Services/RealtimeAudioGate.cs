using System.Buffers.Binary;

namespace DingPin.Windows.Meeting.Services;

internal sealed record AudioFrame(long Sequence, byte[] Packet);

// A frame keeps its original capture time even when long silent stretches are omitted.
internal sealed class RealtimeAudioGate(Action<AudioFrame> publish, Action commit)
{
    private const int Rate = 16000;
    private readonly short[] _samples = new short[Rate / 10];
    private readonly Queue<(long Offset, short[] Pcm)> _preRoll = new();
    private int _count, _silentFrames;
    private bool _speaking;
    private long _sequence, _firstSample;

    public void Feed(ReadOnlySpan<short> samples, double endSeconds)
    {
        var start = Math.Max(0, (long)Math.Round(endSeconds * Rate) - samples.Length);
        if (start - (_firstSample + _count) >= Rate / 5)
        {
            Flush();
            _firstSample = start;
        }
        while (!samples.IsEmpty)
        {
            var n = Math.Min(samples.Length, _samples.Length - _count);
            samples[..n].CopyTo(_samples.AsSpan(_count));
            _count += n;
            samples = samples[n..];
            if (_count == _samples.Length) Process();
        }
    }

    private void Process()
    {
        var pcm = _samples.AsSpan(0, _count);
        long energy = 0;
        foreach (var sample in pcm) energy += sample * sample;
        var voiced = energy > (long)_count * 180 * 180;
        var offset = _firstSample / 16;
        _firstSample += _count;
        _count = 0;
        if (!voiced && !_speaking)
        {
            if (_preRoll.Count == 3) _preRoll.Dequeue();
            _preRoll.Enqueue((offset, pcm.ToArray()));
            return;
        }
        while (_preRoll.TryDequeue(out var pre)) Send(pre.Offset, pre.Pcm);
        Send(offset, pcm);
        _speaking = true;
        if (voiced) _silentFrames = 0;
        else if (++_silentFrames >= 12) Flush();
    }

    private void Send(long offset, ReadOnlySpan<short> pcm)
    {
        var packet = new byte[16 + pcm.Length * 2];
        BinaryPrimitives.WriteInt64BigEndian(packet, ++_sequence);
        BinaryPrimitives.WriteInt64BigEndian(packet.AsSpan(8), offset);
        for (var i = 0; i < pcm.Length; i++)
            BinaryPrimitives.WriteInt16LittleEndian(packet.AsSpan(16 + 2 * i), pcm[i]);
        publish(new AudioFrame(_sequence, packet));
    }

    public void Flush()
    {
        if (_count != 0) Process();
        _preRoll.Clear();
        if (_speaking) commit();
        _speaking = false;
        _silentFrames = 0;
    }
}
