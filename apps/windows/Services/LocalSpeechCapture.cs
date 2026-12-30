using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading.Channels;
using DingPin.Windows.Meeting.Services;
using NAudio.CoreAudioApi;
using NAudio.CoreAudioApi.Interfaces;
using NAudio.Wave;

namespace DingPin.Windows.Services;

internal sealed class MicrophoneAccessDeniedException(Exception cause)
    : UnauthorizedAccessException(L10nService.Instance["record.micHint"], cause) { }

/// <summary>
/// Listens for Windows CoreAudio default input/output device changes with debounce so Bluetooth/headset
/// switches trigger seamless WASAPI stream rebind instead of terminating the whole meeting.
/// </summary>
internal sealed class WasapiDeviceChangeWatcher : IMMNotificationClient, IDisposable
{
    private readonly MMDeviceEnumerator _enumerator;
    private readonly Action _onDefaultDeviceChanged;
    private long _lastSignalTicks;
    private bool _disposed;

    public WasapiDeviceChangeWatcher(Action onDefaultDeviceChanged)
    {
        _onDefaultDeviceChanged = onDefaultDeviceChanged;
        _enumerator = new MMDeviceEnumerator();
        _enumerator.RegisterEndpointNotificationCallback(this);
    }

    public void OnDefaultDeviceChanged(DataFlow flow, Role role, string defaultDeviceId)
    {
        if (role != Role.Console && role != Role.Communications) return;
        var now = Environment.TickCount64;
        var prev = Interlocked.Read(ref _lastSignalTicks);
        if (now - prev < 400) return;
        Interlocked.Exchange(ref _lastSignalTicks, now);
        _onDefaultDeviceChanged();
    }

    public void OnDeviceAdded(string pwstrDeviceId) { }
    public void OnDeviceRemoved(string deviceId) { }
    public void OnDeviceStateChanged(string deviceId, DeviceState newState) { }
    public void OnPropertyValueChanged(string pwstrDeviceId, PropertyKey key) { }

    public void Dispose()
    {
        if (_disposed) return;
        _disposed = true;
        try { _enumerator.UnregisterEndpointNotificationCallback(this); } catch { }
        _enumerator.Dispose();
    }
}

/// <summary>
/// Thread-safe streaming stereo 16kHz PCM16 WAV writer (Left = system audio, Right = microphone)
/// for local recording retention and post-meeting click-to-seek playback / re-transcription.
/// </summary>
internal sealed class DualTrackWavRecorder : IDisposable
{
    private readonly object _lock = new();
    private readonly WaveFileWriter _writer;
    private readonly Queue<short> _left = new();
    private readonly Queue<short> _right = new();
    private readonly bool _hasMic;
    private bool _disposed;

    public string FilePath { get; }

    public DualTrackWavRecorder(string filePath, bool hasMic)
    {
        FilePath = filePath;
        _hasMic = hasMic;
        var dir = Path.GetDirectoryName(filePath);
        if (!string.IsNullOrWhiteSpace(dir)) Directory.CreateDirectory(dir);
        _writer = new WaveFileWriter(filePath, new WaveFormat(SpeechSegmenter.Rate, 16, 2));
    }

    public void WriteTrack(bool isMic, ReadOnlySpan<short> samples)
    {
        if (samples.Length == 0) return;
        lock (_lock)
        {
            if (_disposed) return;
            var target = isMic ? _right : _left;
            for (var i = 0; i < samples.Length; i++) target.Enqueue(samples[i]);
            DrainLocked(flushAll: false);
        }
    }

    private void DrainLocked(bool flushAll)
    {
        var count = flushAll
            ? Math.Max(_left.Count, _right.Count)
            : (_hasMic ? Math.Min(_left.Count, _right.Count) : _left.Count);
        if (!flushAll && _hasMic && Math.Abs(_left.Count - _right.Count) > SpeechSegmenter.Rate)
        {
            count = Math.Max(_left.Count, _right.Count) - SpeechSegmenter.Rate / 2;
        }
        if (count <= 0) return;

        var buf = new byte[count * 4];
        var pos = 0;
        for (var i = 0; i < count; i++)
        {
            var l = _left.Count > 0 ? _left.Dequeue() : (short)0;
            var r = _right.Count > 0 ? _right.Dequeue() : (short)0;
            buf[pos++] = (byte)(l & 0xFF);
            buf[pos++] = (byte)((l >> 8) & 0xFF);
            buf[pos++] = (byte)(r & 0xFF);
            buf[pos++] = (byte)((r >> 8) & 0xFF);
        }
        _writer.Write(buf, 0, buf.Length);
    }

    public void Dispose()
    {
        lock (_lock)
        {
            if (_disposed) return;
            _disposed = true;
            try { DrainLocked(flushAll: true); } catch { }
            _writer.Dispose();
        }
    }
}

// Each source has its own WASAPI client; the remote host's playback stream stays independent.
internal sealed class LocalSpeechCapture
{
    private readonly TaskCompletionSource _stop = new(TaskCreationOptions.RunContinuationsAsynchronously);
    private readonly Channel<SpeechSegment> _queue = Channel.CreateBounded<SpeechSegment>(64);
    private readonly Stopwatch _clock = new();
    private int _pending;
    private int _rebindRequested;
    private Exception? _error;

    public void Stop() => _stop.TrySetResult();

    private void Fail(Exception error)
    {
        Interlocked.CompareExchange(ref _error, error, null);
        Stop();
    }

    private void Enqueue(SpeechSegment segment)
    {
        // Never spend extra inference time on a draft while a previous utterance is in flight.
        if (!segment.IsFinal && Volatile.Read(ref _pending) != 0) return;
        Interlocked.Increment(ref _pending);
        if (_queue.Writer.TryWrite(segment)) return;
        Interlocked.Decrement(ref _pending);
        if (segment.IsFinal) Fail(new InvalidOperationException("识别积压，已停止录音，末尾可能不完整。请改用轻量模型。"));
    }

    #if TALLY_OFFICIAL
    private void Start(WasapiCapture source, SpeechSegmenter segmenter, bool isMic, DualTrackWavRecorder? recorder,
        CloudRealtimeTrack? track)
    #else
    private void Start(WasapiCapture source, SpeechSegmenter segmenter, bool isMic, DualTrackWavRecorder? recorder)
    #endif
    {
        // Shared-mode WASAPI does channel mixing and rate conversion with AutoConvertPcm.
        source.WaveFormat = new WaveFormat(SpeechSegmenter.Rate, 16, 1);
        source.DataAvailable += (_, e) =>
        {
            if (e.BytesRecorded == 0) return;
            var span = MemoryMarshal.Cast<byte, short>(e.Buffer.AsSpan(0, e.BytesRecorded));
            recorder?.WriteTrack(isMic, span);
            var now = _clock.Elapsed.TotalSeconds;
            #if TALLY_OFFICIAL
            track?.Feed(span, now);
            #endif
            lock (segmenter) segmenter.Feed(span, now);
        };
        source.RecordingStopped += (_, e) =>
        {
            if (isMic && e.Exception?.HResult == unchecked((int)0x80070005))
            {
                Fail(new MicrophoneAccessDeniedException(e.Exception));
                return;
            }
            if (!_stop.Task.IsCompleted && Volatile.Read(ref _rebindRequested) == 0)
            {
                Interlocked.Exchange(ref _rebindRequested, 1);
            }
        };
        source.StartRecording();
    }

    // Intentionally separate from RunAsync. A level check never creates a writer, model or network track.
    internal static async Task<AudioSetupCheck> TestLevelsAsync(bool system, bool microphone,
        IProgress<(bool Microphone, double Peak)> meter, CancellationToken token)
    {
        using var output = system ? new WasapiLoopbackCapture() : null;
        using var input = microphone ? new WasapiCapture() : null;
        var failure = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);

        double systemPeak = 0, micPeak = 0;
        void Monitor(WasapiCapture? device, bool mic)
        {
            if (device == null) return;
            device.WaveFormat = new WaveFormat(SpeechSegmenter.Rate, 16, 1);
            device.DataAvailable += (_, e) =>
            {
                var peak = 0;
                foreach (var sample in MemoryMarshal.Cast<byte, short>(e.Buffer.AsSpan(0, e.BytesRecorded)))
                    peak = Math.Max(peak, Math.Abs((int)sample));
                var level = peak / 32768d;
                if (mic) Volatile.Write(ref micPeak, Math.Max(micPeak, level));
                else Volatile.Write(ref systemPeak, Math.Max(systemPeak, level));
                meter.Report((mic, level));
            };
            device.RecordingStopped += (_, e) =>
            {
                if (e.Exception != null) failure.TrySetException(e.Exception);
            };
            device.StartRecording();
        }

        token.ThrowIfCancellationRequested();
        Monitor(output, false);
        Monitor(input, true);
        await await Task.WhenAny(Task.Delay(TimeSpan.FromSeconds(5), token), failure.Task);
        token.ThrowIfCancellationRequested();
        return AudioSetupCheck.FromPeaks(Volatile.Read(ref systemPeak), Volatile.Read(ref micPeak));
    }

    public async Task<bool> RunAsync(LocalSpeechModel model, string terms, bool microphone, bool meeting, bool autoFinish,
        bool microphoneOnly,
        #if TALLY_OFFICIAL
        Action started, Action stopping, Action<SpeechSegment, string> publish, ulong? window = null, string? recordingOutputPath = null,
        MeetingCloudApi? managed = null, Action<bool>? fallback = null, Action? usageChanged = null)
    {
        using var recognizer = managed == null ? model.Open(terms) : null;
        #else
        Action started, Action stopping, Action<SpeechSegment, string> publish, ulong? window = null, string? recordingOutputPath = null)
    {
        using var recognizer = model.Open(terms);
        #endif
        if (microphoneOnly && (!microphone || window.HasValue)) throw new InvalidOperationException();
        if (_stop.Task.IsCompleted) return false;
        using var watcher = window.HasValue ? null : new WasapiDeviceChangeWatcher(() => Interlocked.Exchange(ref _rebindRequested, 1));
        using var recorder = string.IsNullOrWhiteSpace(recordingOutputPath)
            ? null
            : new DualTrackWavRecorder(recordingOutputPath, microphone);
        #if TALLY_OFFICIAL
        var localAvailable = managed == null || model.Installed;
        var local = managed == null;
        var switching = new object();
        var buffered = new Queue<SpeechSegment>();
        CloudRealtimeTrack? outputTrack = null, micTrack = null;
        void DecodeLocal(SpeechSegment job)
        {
            var track = job.Speaker == "Me" ? micTrack : outputTrack;
            if (track == null) { Enqueue(job); return; }
            var skip = (int)Math.Clamp(Math.Round((track.LastFinalEnd - job.Start) * SpeechSegmenter.Rate), 0, job.Samples.Length);
            if (skip < job.Samples.Length)
                Enqueue(skip == 0 ? job : job with { Start = track.LastFinalEnd, Samples = job.Samples[skip..] });
        }
        void Route(SpeechSegment job)
        {
            lock (switching)
            {
                if (!localAvailable) return;
                if (local) DecodeLocal(job);
                else if (job.IsFinal && job.Samples.Length != 0)
                {
                    buffered.Enqueue(job);
                    while (buffered.Count > 12) buffered.Dequeue();
                }
            }
        }
        void SwitchToLocal()
        {
            lock (switching)
            {
                if (local) return;
                local = true;
                outputTrack?.Abort();
                micTrack?.Abort();
                fallback?.Invoke(localAvailable);
                while (buffered.TryDequeue(out var job)) DecodeLocal(job);
            }
        }
        void PublishCloud(SpeechSegment job, string text)
        {
            lock (switching) { if (!local) publish(job, text); }
        }
        var output = new SpeechSegmenter("Remote", meeting, Route);
        var mic = new SpeechSegmenter("Me", meeting, Route);
        if (managed != null)
        {
            var meetingId = Guid.NewGuid().ToString();
            if (!microphoneOnly) outputTrack = new CloudRealtimeTrack(managed, meetingId, "window", terms, PublishCloud, SwitchToLocal, usageChanged);
            if (microphone) micTrack = new CloudRealtimeTrack(managed, meetingId, "mic", terms, PublishCloud, SwitchToLocal, usageChanged);
        }
        #else
        var output = new SpeechSegmenter("Remote", meeting, Enqueue);
        var mic = new SpeechSegmenter("Me", meeting, Enqueue);
        #endif
        var idle = false;
        var decode = Task.Run(async () =>
        {
            SherpaOnnx.OfflineRecognizer? backup = null;
            try
            {
                await foreach (var job in _queue.Reader.ReadAllAsync())
                {
                    if (job.IsFinal || Volatile.Read(ref _pending) == 1)
                    {
                        var text = job.Samples.Length == 0 ? "" : LocalSpeechModel.Decode(recognizer ?? (backup ??= model.Open(terms)), job.Samples);
                        publish(job, text);
                    }
                    Interlocked.Decrement(ref _pending);
                }
            }
            catch (Exception e)
            {
                #if TALLY_OFFICIAL
                if (managed == null) Fail(e);
                else
                {
                    lock (switching) localAvailable = false;
                    fallback?.Invoke(false);
                }
                #else
                Fail(e);
                #endif
            }
            finally { backup?.Dispose(); }
        });
        WasapiLoopbackCapture? systemAudio = null;
        WasapiCapture? microphoneAudio = null;
        try
        {
            using var samples = new AutoResetEvent(false);
            var pid = window.HasValue ? ApplicationAudio.Process(window.Value) : 0;
            using var app = window.HasValue ? await ApplicationAudio.OpenAsync(pid, samples) : null;

            void OpenMicrophone()
            {
                if (!microphone) return;
                try
                {
                    microphoneAudio = new WasapiCapture();
                    #if TALLY_OFFICIAL
                    Start(microphoneAudio, mic, isMic: true, recorder, micTrack);
                    #else
                    Start(microphoneAudio, mic, isMic: true, recorder);
                    #endif
                }
                catch (Exception ex) when (ex.HResult == unchecked((int)0x80070005))
                {
                    throw new MicrophoneAccessDeniedException(ex);
                }
            }

            void OpenDefaultStreams()
            {
                try { systemAudio?.StopRecording(); systemAudio?.Dispose(); } catch { }
                try { microphoneAudio?.StopRecording(); microphoneAudio?.Dispose(); } catch { }
                systemAudio = microphoneOnly || window.HasValue ? null : new WasapiLoopbackCapture();
                #if TALLY_OFFICIAL
                if (systemAudio != null) Start(systemAudio, output, isMic: false, recorder, outputTrack);
                #else
                if (systemAudio != null) Start(systemAudio, output, isMic: false, recorder);
                #endif
                OpenMicrophone();
            }

            _clock.Start();
            if (_stop.Task.IsCompleted) return false;
            if (app != null)
            {
                app.Start();
                OpenMicrophone();
            }
            else
            {
                OpenDefaultStreams();
            }
            started();

            while (!_stop.Task.IsCompleted)
            {
                #if TALLY_OFFICIAL
                if (managed != null && !managed.IsCurrent) SwitchToLocal();
                #endif
                if (Interlocked.Exchange(ref _rebindRequested, 0) == 1 && app == null && !_stop.Task.IsCompleted)
                {
                    await Task.Delay(350);
                    if (!_stop.Task.IsCompleted)
                    {
                        try { OpenDefaultStreams(); }
                        catch (MicrophoneAccessDeniedException ex) { Fail(ex); break; }
                        catch (Exception ex) { Fail(new InvalidOperationException($"音频设备热切换恢复失败：{ex.Message}", ex)); break; }
                    }
                }
                if (app != null)
                {
                    if (samples.WaitOne(100)) ApplicationAudio.Drain(app.AudioCaptureClient, output, _clock.Elapsed.TotalSeconds);
                    if (ApplicationAudio.Process(window!.Value) != pid) throw new InvalidOperationException("音源窗口已关闭。");
                }
                else await Task.WhenAny(_stop.Task, Task.Delay(200));
                var now = _clock.Elapsed.TotalSeconds;
                double last;
                lock (output) { output.CheckGap(now); last = output.LastVoiceTime; }
                lock (mic) { mic.CheckGap(now); last = Math.Max(last, mic.LastVoiceTime); }
                if (autoFinish && now - last >= 15 * 60) { idle = true; Stop(); }
            }
            app?.Stop();
            // Let the final shared-mode packet reach DataAvailable before Dispose joins the capture threads.
            await Task.Delay(60);
        }
        finally
        {
            try { systemAudio?.StopRecording(); systemAudio?.Dispose(); } catch { }
            try { microphoneAudio?.StopRecording(); microphoneAudio?.Dispose(); } catch { }
            stopping();
            output.Flush();
            mic.Flush();
            #if TALLY_OFFICIAL
            try
            {
                await Task.WhenAll(outputTrack?.FinishAsync() ?? Task.CompletedTask, micTrack?.FinishAsync() ?? Task.CompletedTask);
            }
            finally
            {
                outputTrack?.Dispose();
                micTrack?.Dispose();
                _queue.Writer.Complete();
                await decode;
            }
            #else
            _queue.Writer.Complete();
            await decode;
            #endif
        }
        if (_error != null) throw _error;
        return idle;
    }
}
