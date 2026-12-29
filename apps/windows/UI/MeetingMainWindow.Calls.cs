using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Data;
using System.Windows.Interop;
using System.Windows.Threading;
using DingPin.Windows.Services;

namespace DingPin.Windows.Meeting.UI;

public partial class MeetingMainWindow
{
    private const int HotKeyId = 0x544D;
    private const int WmHotKey = 0x0312;
    private const uint CtrlAltShiftNoRepeat = 0x4007;
    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool RegisterHotKey(nint hwnd, int id, uint modifiers, uint key);
    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool UnregisterHotKey(nint hwnd, int id);

    private MeetingCallState _calls = new();
    private readonly DispatcherTimer _callTimer = new() { Interval = TimeSpan.FromSeconds(1) };
    private HwndSource? _callSource;
    private Window? _callPopup;
    private bool _sampling, _registered;
    private static string D(string name) => L10nService.Instance["detection." + name];
    private string? RecordingId => _listenEngine.IsListening && !_listenEngine.Stopping ? _listenEngine.CurrentSessionId : null;

    private void PopulateCallControls()
    {
        DetectCallsCheck.IsChecked = _settings.Current.CallDetectionEnabled;
        BackgroundCallsCheck.IsChecked = _settings.Current.BackgroundCallReminders;
        RecordShortcutCheck.IsChecked = _settings.Current.RecordShortcutEnabled;
        foreach (var app in MeetingCallState.Apps)
        {
            var check = new CheckBox { Tag = app, IsChecked = _settings.Current.CallDetectionApps.Contains(app), Margin = new Thickness(0,0,20,10) };
            check.SetBinding(ContentControl.ContentProperty, new Binding("[detection." + app + "]") { Source = L10nService.Instance });
            check.Click += OnCallOptionsChanged;
            MeetingAppChecks.Children.Add(check);
        }
        BackgroundCallsCheck.IsEnabled = MeetingAppChecks.IsEnabled = _settings.Current.CallDetectionEnabled;
    }

    private void OnCallOptionsChanged(object sender, RoutedEventArgs e)
    {
        var config = _settings.Current;
        config.CallDetectionEnabled = DetectCallsCheck.IsChecked == true;
        config.BackgroundCallReminders = BackgroundCallsCheck.IsChecked == true;
        config.RecordShortcutEnabled = RecordShortcutCheck.IsChecked == true;
        config.CallDetectionApps = MeetingAppChecks.Children.OfType<CheckBox>().Where(c => c.IsChecked == true).Select(c => (string)c.Tag).ToHashSet();
        BackgroundCallsCheck.IsEnabled = MeetingAppChecks.IsEnabled = config.CallDetectionEnabled;
        if (sender != RecordShortcutCheck && sender != BackgroundCallsCheck) ResetCallMonitoring();
        ConfigureShortcut();
        _settings.Save();
    }

    private void StartCallMonitoring()
    {
        _callSource = HwndSource.FromHwnd(new WindowInteropHelper(this).Handle);
        _callSource.AddHook(OnCallShortcut);
        _callTimer.Tick += SampleCalls;
        ConfigureShortcut();
    }

    private void ConfigureShortcut()
    {
        if (_callSource == null) return;
        var config = _settings.Current;
        if (config.RecordShortcutEnabled != _registered)
        {
            if (_registered) UnregisterHotKey(_callSource.Handle, HotKeyId);
            _registered = config.RecordShortcutEnabled && RegisterHotKey(_callSource.Handle, HotKeyId, CtrlAltShiftNoRepeat, 'R');
        }
        DetectionStatus.Text = config.RecordShortcutEnabled && !_registered ? D("shortcutBusy") : "";
        _callTimer.IsEnabled = config.CallDetectionEnabled && config.CallDetectionApps.Count > 0;
    }

    private nint OnCallShortcut(nint hwnd, int message, nint wParam, nint lParam, ref bool handled)
    {
        if (message == WmHotKey && wParam == HotKeyId && _registered)
        {
            handled = true;
            Dispatcher.BeginInvoke(() =>
            {
                if (_registered && !_listenEngine.Busy && IsEnabled && !_cloudAccount.RequiresLoginGate) OpenFromReminder();
            });
        }
        return 0;
    }

    private void OpenFromReminder()
    {
        if (_listenEngine.Busy || !IsEnabled || _cloudAccount.RequiresLoginGate) return;
        if (WindowState == WindowState.Minimized) WindowState = WindowState.Normal;
        Activate();
        SwitchSection("listen");
        StartListenMode(isLiveQa: false, resumeId: _listenEngine.PausedSessionId);
    }

    private void ResetCallMonitoring()
    {
        _calls = new();
        _callPopup?.Close();
    }

    private void StopCallMonitoring()
    {
        _callTimer.Stop();
        _callTimer.Tick -= SampleCalls;
        if (_callSource != null && !_callSource.IsDisposed)
        {
            if (_registered) UnregisterHotKey(_callSource.Handle, HotKeyId);
            _callSource.RemoveHook(OnCallShortcut);
        }
        _registered = false;
        _callSource = null;
        ResetCallMonitoring();
    }

    private async void SampleCalls(object? sender, EventArgs e)
    {
        if (_sampling || _cloudAccount.RequiresLoginGate) return;
        _sampling = true;
        try
        {
            var state = _calls;
            var allowed = _settings.Current.CallDetectionApps;
            var sample = await Task.Run(() => WindowsCallDetector.Observe(allowed));
            if (state != _calls || _cloudAccount.RequiresLoginGate) return;
            DetectionStatus.Text = sample == null ? D("unavailable") :
                _settings.Current.RecordShortcutEnabled && !_registered ? D("shortcutBusy") : "";
            state.Observe(Environment.TickCount64, sample, RecordingId);
            SyncCallReminder();
        }
        finally { _sampling = false; }
    }

    private void SyncCallReminder()
    {
        _calls.RecordingChanged(RecordingId);
        var alert = _calls.Reminder;
        if (_callPopup != null && !ReferenceEquals(_callPopup.Tag, alert)) _callPopup.Close();
        if (_callPopup != null || alert == null || _cloudAccount.RequiresLoginGate ||
            (!_settings.Current.BackgroundCallReminders && !IsActive)) return;
        var end = alert.RecordingId != null;
        var box = new StackPanel { Margin = new Thickness(16) };
        box.Children.Add(Caption(D(alert.App) + " · " + D(end ? "ended" : "active"), true));
        var actions = new WrapPanel();
        box.Children.Add(actions);
        var popup = _callPopup = new Window
        {
            Tag = alert, Title = "Tally Meeting", Width = 380, SizeToContent = SizeToContent.Height,
            Topmost = true, ShowInTaskbar = false, ShowActivated = false, ResizeMode = ResizeMode.NoResize,
            WindowStyle = WindowStyle.None, Content = box, FontFamily = FontFamily
        };
        popup.SetResourceReference(BackgroundProperty, "DpSurfaceBrush");
        popup.SetResourceReference(ForegroundProperty, "DpInkBrush");
        popup.SourceInitialized += (_, _) => DwmThemeHelper.SetExcludeFromCapture(popup, _settings.Current.StealthInScreenShare);
        popup.Loaded += (_, _) =>
        {
            var bounds = SystemParameters.WorkArea;
            popup.Left = bounds.Right - popup.ActualWidth - 18;
            popup.Top = bounds.Bottom - popup.ActualHeight - 18;
        };
        popup.Closed += (_, _) =>
        {
            _callPopup = null;
            if (ReferenceEquals(_calls.Reminder, alert)) _calls.Dismiss();
        };
        void Add(string key, Action action, bool primary = false)
        {
            var btn = new Button { Content = D(key), Style = (Style)FindResource(primary ? "FluidPrimaryButtonStyle" : "FluidGhostButtonStyle"),
                Margin = new Thickness(0,4,6,0), Padding = new Thickness(9,5,9,5) };
            btn.Click += (_, _) =>
            {
                if (ReferenceEquals(_calls.Reminder, alert) && !_cloudAccount.RequiresLoginGate) action();
                if (popup.IsVisible) popup.Close();
            };
            actions.Children.Add(btn);
        }
        if (end)
        {
            Add("continue", _calls.Dismiss, true);
            Add("stop", () => { if (RecordingId == alert.RecordingId) _listenEngine.Stop(summarize: true); });
        }
        else
        {
            Add("start", OpenFromReminder, true);
            Add("later", () => _calls.Later(Environment.TickCount64));
            Add("ignore", _calls.Dismiss);
        }
        popup.Show();
    }
}
