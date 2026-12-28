using System;
using System.Collections.Generic;
using System.Diagnostics;
using NAudio.CoreAudioApi;
using NAudio.CoreAudioApi.Interfaces;

namespace DingPin.Windows.Services;

/// <summary>
/// Zero-UI-automation Windows call detector using WASAPI <see cref="AudioSessionManager"/>
/// to detect active communications/browser capture sessions (Zoom, Teams, Tencent Meeting, Feishu, Chrome/Edge Meet).
/// </summary>
public static class WindowsCallDetector
{
    private static readonly HashSet<string> KnownMeetingProcesses = new(StringComparer.OrdinalIgnoreCase)
    {
        "Zoom", "Teams", "ms-teams", "wemeetapp", "Feishu", "Lark", "WXWork", "Webex"
    };

    public static string? DetectActiveMeetingApp()
    {
        try
        {
            using var enumerator = new MMDeviceEnumerator();
            using var captureDevice = enumerator.GetDefaultAudioEndpoint(DataFlow.Capture, Role.Communications);
            var sessions = captureDevice.AudioSessionManager.Sessions;
            var ownPid = Environment.ProcessId;
            for (var i = 0; i < sessions.Count; i++)
            {
                var session = sessions[i];
                if (session.State != AudioSessionState.AudioSessionStateActive) continue;
                var pid = (int)session.GetProcessID;
                if (pid <= 0 || pid == ownPid) continue;
                try
                {
                    using var proc = Process.GetProcessById(pid);
                    var name = proc.ProcessName;
                    if (KnownMeetingProcesses.Contains(name)) return name;
                    if (name.Contains("chrome", StringComparison.OrdinalIgnoreCase) ||
                        name.Contains("msedge", StringComparison.OrdinalIgnoreCase) ||
                        name.Contains("firefox", StringComparison.OrdinalIgnoreCase))
                    {
                        return $"{name} 网页会议";
                    }
                    return name;
                }
                catch { }
            }
        }
        catch { }
        return null;
    }
}
