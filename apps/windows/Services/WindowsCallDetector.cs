using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;
using NAudio.CoreAudioApi;
using NAudio.CoreAudioApi.Interfaces;

namespace DingPin.Windows.Services;

internal static class WindowsCallDetector
{
    // Enumerate only capture endpoints. No audio samples, window titles or process list are retained.
    public static CaptureSample? Observe(IReadOnlySet<string> allowed)
    {
        var apps = new HashSet<string>();
        var ids = new List<string>();
        try
        {
            using var enumerator = new MMDeviceEnumerator();
            var devices = enumerator.EnumerateAudioEndPoints(DataFlow.Capture, DeviceState.Active);
            foreach (var device in devices)
            {
                using (device)
                {
                    ids.Add(device.ID);
                    var sessions = device.AudioSessionManager.Sessions;
                    for (var i = 0; i < sessions.Count; ++i)
                    {
                        using var session = sessions[i];
                        if (session.State != AudioSessionState.AudioSessionStateActive) continue;
                        var pid = (int)session.GetProcessID;
                        if (pid <= 0 || pid == Environment.ProcessId) continue;
                        using var process = Process.GetProcessById(pid);
                        var app = MeetingCallState.Identify(process.ProcessName);
                        if (app != null && allowed.Contains(app)) apps.Add(app);
                    }
                }
            }
            if (ids.Count == 0) return null;
            ids.Sort(StringComparer.Ordinal);
            using var communications = enumerator.GetDefaultAudioEndpoint(DataFlow.Capture, Role.Communications);
            using var console = enumerator.GetDefaultAudioEndpoint(DataFlow.Capture, Role.Console);
            ids.Add(communications.ID);
            ids.Add(console.ID);
            return new CaptureSample(string.Join('|', ids), apps);
        }
        catch (Exception ex) when (ex is COMException or InvalidCastException or InvalidOperationException or
            ArgumentException or Win32Exception or UnauthorizedAccessException or NotSupportedException)
        {
            // Device hot-plug and process exit can invalidate the COM snapshot mid-scan.
            return null;
        }
    }
}
