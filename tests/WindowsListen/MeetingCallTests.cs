using DingPin.Windows.Services;

internal static class MeetingCallTests
{
    internal static void Run()
    {
        static void Check(bool result, string reason)
        {
            if (!result) throw new InvalidOperationException(reason);
        }
        foreach (var app in new[] { "chrome", "msedge", "vlc", "Spotify", "Other", "ZoomBackup" })
            Check(MeetingCallState.Identify(app) == null, "Detected non-call process");
        Check(new[] { "WeMeetApp", "Lark", "MS-Teams", "Zoom", "DingTalk" }.Select(MeetingCallState.Identify)
            .SequenceEqual(MeetingCallState.Apps), "Meeting aliases missing");
        var state = new MeetingCallState();
        var now = 0L;
        void Poll(int seconds, string? apps, string device = "usb", string? recording = null)
        {
            var sample = apps == null ? null : new CaptureSample(device, apps.Split(',', StringSplitOptions.RemoveEmptyEntries).ToHashSet());
            for (var i = 0; i < seconds; ++i)
            {
                state.Observe(now, sample, recording);
                now += 1000;
            }
        }
        Poll(10, ""); // Playback only: no capture session.
        Poll(3, "teams");
        Poll(1, "");
        Check(state.Reminder == null, "Brief mic access triggered a reminder");
        Poll(4, "teams");
        Check(state.Reminder?.App == "teams", "Stable session not detected");
        state.Later(now);
        Poll(300, "teams,zoom");
        Check(state.Reminder == null, "Snooze interrupted");
        Poll(1, "teams");
        Check(state.Reminder?.App == "teams", "Snooze lost");
        state.Dismiss();
        Poll(60, "");
        Poll(6, "teams");
        Check(state.Reminder == null, "Ignored call prompted after short mute");
        Poll(121, "");
        Poll(4, "feishu");
        Check(state.Reminder?.App == "feishu", "Next meeting suppressed");
        Poll(5, "feishu", recording: "one");
        Poll(119, "", recording: "one");
        Poll(30, "", device: "bt", recording: "one");
        Poll(300, null, recording: "one");
        Poll(120, "", recording: "one");
        Check(state.Reminder == null, "Device or unknown state counted as release");
        Poll(1, "", recording: "one");
        Check(state.Reminder is { RecordingId: "one" }, "No end prompt after stable mic release");
        state.RecordingChanged("two");
        Check(state.Reminder == null, "Stale stop prompt survived recording switch");
        Poll(4, "zoom", recording: "two");
        Poll(60, "", recording: "two");
        now += 900_000; // Sleep/resume is not a sequence of stable observations.
        Poll(20, "", recording: "two");
        Check(state.Reminder == null, "Sleep triggered an end prompt");
        Console.WriteLine("Windows calls: app allowlist, snooze, ignore, device changes and recording-scoped end reminders passed.");
    }
}
