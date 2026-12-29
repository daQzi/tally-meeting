namespace DingPin.Windows.Services;

internal sealed record CaptureSample(string Devices, IReadOnlySet<string> ActiveApps);
internal sealed record CallReminder(string App, string? RecordingId = null);

// No recording commands live here. Missing observations are not evidence of a call ending.
internal sealed class MeetingCallState
{
    internal static readonly string[] Apps = ["tencent", "feishu", "teams", "zoom", "dingtalk"];
    internal static string? Identify(string processName) => processName.ToLowerInvariant() switch
    {
        "wemeetapp" or "wemeet" or "wemeetapphelper" or "voovmeeting" => "tencent",
        "feishu" or "lark" or "larkmeetings" or "feishumeetings" => "feishu",
        "teams" or "ms-teams" => "teams",
        "zoom" or "zoomus" => "zoom",
        "dingtalk" or "dingtalkmeeting" => "dingtalk",
        _ => null
    };

    private string? _devices, _candidate, _active, _recording;
    private long? _sampleAt, _activeSince, _inactiveSince, _snoozedUntil;
    private bool _notified;
    internal CallReminder? Reminder { get; private set; }

    internal void Dismiss() => Reminder = null;
    internal void Later(long now)
    {
        if (Reminder is not { RecordingId: null }) return;
        _snoozedUntil = now + 300_000;
        Reminder = null;
    }

    internal void RecordingChanged(string? recordingId)
    {
        if (Reminder?.RecordingId != null && Reminder.RecordingId != recordingId) Dismiss();
        if (_active == null || recordingId == null) return;
        if (_recording == null && _inactiveSince == null) _recording = recordingId;
        _snoozedUntil = null;
        _notified = true;
        Dismiss();
    }

    internal void Observe(long now, CaptureSample? sample, string? recordingId)
    {
        RecordingChanged(recordingId);
        if (sample == null || _devices != sample.Devices || (now - _sampleAt) > 4500)
        {
            _activeSince = _inactiveSince = null;
            _candidate = null;
            _devices = sample?.Devices;
            if (sample == null) return;
        }
        _sampleAt = now;
        var app = _active != null && sample.ActiveApps.Contains(_active)
            ? _active : Apps.FirstOrDefault(sample.ActiveApps.Contains);
        if (app == null)
        {
            _candidate = null;
            _activeSince = null;
            if (_active == null) return;
            _inactiveSince ??= now;
            if (now - _inactiveSince < 120_000) return;
            Reminder = _recording != null && _recording == recordingId ? new CallReminder(_active, _recording) : null;
            _active = _recording = null;
            _inactiveSince = _snoozedUntil = null;
            _notified = false;
            return;
        }
        _inactiveSince = null;
        if (Reminder?.RecordingId != null) Dismiss();
        if (_active == null)
        {
            if (app != _candidate) { _candidate = app; _activeSince = now; }
            if (now - _activeSince < 3000) return;
            _active = app;
        }
        RecordingChanged(recordingId);
        if (!_notified || now >= _snoozedUntil)
        {
            _notified = true;
            _snoozedUntil = null;
            Reminder = new CallReminder(app);
        }
    }
}
