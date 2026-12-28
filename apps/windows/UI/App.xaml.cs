using System.Windows;
using DingPin.Windows.Meeting.Services;
using DingPin.Windows.Meeting.UI;
using DingPin.Windows.Services;

namespace DingPin.Windows.Meeting;

public partial class App : Application
{
    private MeetingSettingsStore? _settings;
    private DpapiSecretStore? _secrets;
    private CloudAccountService? _cloudAccount;
    private ListenEngine? _listenEngine;

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);

        if (e.Args.Length > 0 && string.Equals(e.Args[0], "--mcp", StringComparison.OrdinalIgnoreCase))
        {
            string? scopedId = null;
            for (var i = 1; i < e.Args.Length - 1; i++)
            {
                if (string.Equals(e.Args[i], "--meeting", StringComparison.OrdinalIgnoreCase))
                    scopedId = e.Args[i + 1];
            }
            using var store = new LocalMeetingStore();
            var server = new LocalMcpServer(store, scopedId);
            server.RunStdioLoop(Console.In, Console.Out);
            Shutdown(0);
            return;
        }
        if (e.Args.Length > 0 && string.Equals(e.Args[0], "--cli", StringComparison.OrdinalIgnoreCase))
        {
            var code = LocalMcpServer.RunCli(e.Args.Skip(1).ToArray());
            Shutdown(code);
            return;
        }

        ShutdownMode = ShutdownMode.OnMainWindowClose;

        _settings = new MeetingSettingsStore();
        _secrets = new DpapiSecretStore("TallyMeeting");
        L10nService.Instance.SetLanguageCode(_settings.Current.LanguageCode);
        ThemeService.Instance.UseMeetingAccent = true;
        ThemeService.Instance.Apply(_settings.Current.AppearanceMode, _settings.Current.ThemePreset);

        // Tally Meeting shares Tally Cloud login as a free-tier client and NEVER registers remote hosts.
        _cloudAccount = new CloudAccountService(_secrets, enableHostSync: false);
        _cloudAccount.StartBackgroundLifecycle();

        _listenEngine = new ListenEngine(_settings, _secrets, _cloudAccount);

        var win = new MeetingMainWindow(_settings, _secrets, _cloudAccount, _listenEngine);
        MainWindow = win;
        win.Show();
    }

    protected override void OnExit(ExitEventArgs e)
    {
        _listenEngine?.Dispose();
        _cloudAccount?.Dispose();
        _settings?.Dispose();
        base.OnExit(e);
    }
}
