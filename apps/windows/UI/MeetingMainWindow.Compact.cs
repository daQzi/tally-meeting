using System;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Shapes;
using System.Windows.Threading;
using DingPin.Windows.Meeting.Services;
using DingPin.Windows.Services;
using DingPin.Windows.UI.Styles;

namespace DingPin.Windows.Meeting.UI;

public partial class MeetingMainWindow
{
    private string _section = "listen";
    private Size? _compactBounds;
    private readonly DispatcherTimer _clock = new() { Interval = TimeSpan.FromMilliseconds(500) };
    private Window? _capsule;
    private readonly Button _floatRecord = new(), _floatStop = new();
    private readonly TextBlock _floatClock = new() { Foreground = Brushes.White, VerticalAlignment = VerticalAlignment.Center };
    private int _pendingAdjustments;
    private static Visibility VisibleWhen(bool value) => value ? Visibility.Visible : Visibility.Collapsed;

    private void InitializeCompactWindow()
    {
        var peaks = new[] { 4, 9, 14, 7, 13, 24, 15, 9, 18, 40, 30, 16, 33, 52, 29, 18, 34, 43, 28, 11, 19, 12, 7, 4 };
        var wave = CreateFrozenBrush(0x60, 0xE5, 0xC5);
        foreach (var grid in new[] { WaveLeft, WaveRight })
        {
            foreach (var height in grid == WaveLeft ? peaks.AsEnumerable() : peaks.Reverse())
                grid.Children.Add(new Rectangle { Fill = wave, Width = 2, Height = height, RadiusX = 1, RadiusY = 1, Opacity = .45 + height / 100.0 });
        }
        _clock.Tick += (_, _) => RefreshClock();
        _floatRecord.Click += (_, _) =>
        {
            if (_listenEngine.IsListening) _listenEngine.Stop(summarize: false, pause: true);
            else StartListenMode(false, _listenEngine.PausedSessionId);
        };
        _floatStop.Click += OnStopListenClicked;
        Closed += (_, _) => { _clock.Stop(); _capsule?.Close(); };
        InitializeUpdates();
    }

    private void SetCompactSection(string section)
    {
        SettingsBack.Tag = section == "account" && _section is "ai" or "speech" ? _section : "settings";
        _section = section;
#if TALLY_OFFICIAL
        if (section is "ai" or "speech")
        {
            if (section == "ai") CloudAiChoice.IsChecked = true;
            else CloudSpeechChoice.IsChecked = true;
            RefreshSourceTabs();
        }
#endif
        var library = section is "history" or "tasks" or "insights" or "library";
        FluidAttachedProps.SetIsActive(NavListenBtn, section == "listen");
        FluidAttachedProps.SetIsActive(NavLibraryBtn, library);
        FluidAttachedProps.SetIsActive(NavSettingsBtn, !library && section != "listen");
        LibraryPanel.Visibility = VisibleWhen(section == "library");
        SettingsPanel.Visibility = VisibleWhen(section == "settings");
        AccountPanel.Visibility = VisibleWhen(section is "account" or "general" or "advanced" or "reminders");
        RemindersCard.Visibility = VisibleWhen(section == "reminders");
        MicrophoneSettings.Visibility = GeneralCard.Visibility = VisibleWhen(section == "general");
        AdvancedCard.Visibility = VisibleWhen(section == "advanced");
        var settingsTitle = section switch
        {
            "speech" => "compact.audio",
            "ai" => "compact.ai",
            "account" => "compact.account",
            "reminders" => "compact.reminders",
            "general" => "compact.general",
            "advanced" => "compact.advanced",
            _ => null
        };
        SettingsBack.Visibility = VisibleWhen(settingsTitle != null);
        if (settingsTitle != null)
        {
            SettingsPageTitle.SetBinding(TextBlock.TextProperty, new System.Windows.Data.Binding($"[{settingsTitle}]")
            {
                Source = L10nService.Instance
            });
        }
        if (section == "speech") SpeechPanel.ScrollToTop();
        if (section == "ai") AiPanel.ScrollToTop();
#if TALLY_OFFICIAL
        AccountCard.Visibility = VisibleWhen(section == "account");
#endif
        AccountPanel.ScrollToTop();
        if (section != "listen") CloseCapsule();
        ResizeWorkspace();
        RefreshUpdateUi();
    }

    private void ResizeWorkspace()
    {
        var expand = RequiresLogin || _section is "history" or "tasks" or "insights";
        if (expand == _compactBounds.HasValue) return;
        if (expand)
        {
            _compactBounds = new Size(Width, Height);
            MinWidth = 780;
            MinHeight = 540;
            Width = Math.Max(Width, 980);
            Height = Math.Max(Height, 660);
        }
        else if (_compactBounds is { } previous)
        {
            MinWidth = 390;
            MinHeight = 480;
            Width = previous.Width;
            Height = previous.Height;
            _compactBounds = null;
        }
        if (!IsLoaded || WindowState != WindowState.Normal) return;
        var area = SystemParameters.WorkArea;
        if (!area.Contains(new Point(Left, Top))) return;
        Left = Math.Max(area.Left, Math.Min(Left, area.Right - Width));
        Top = Math.Max(area.Top, Math.Min(Top, area.Bottom - Height));
    }

    private Button RecentButton(StoredMeetingSession session)
    {
        var row = new DockPanel();
        var stamp = new TextBlock { Text = session.StartedAtUtc.LocalDateTime.ToString("MM-dd HH:mm"), FontSize = 12, VerticalAlignment = VerticalAlignment.Center };
        stamp.SetResourceReference(ForegroundProperty, "DpMutedBrush");
        DockPanel.SetDock(stamp, Dock.Right);
        row.Children.Add(stamp);
        row.Children.Add(new TextBlock { Text = session.WindowTitle, TextTrimming = TextTrimming.CharacterEllipsis,
            Margin = new Thickness(0, 0, 8, 0), FontWeight = FontWeights.SemiBold });
        var button = new Button { Content = row, HorizontalContentAlignment = HorizontalAlignment.Stretch, Height = 56,
            Style = (Style)FindResource("MeetingRowButton"), ToolTip = session.WindowTitle };
        System.Windows.Automation.AutomationProperties.SetName(button, session.WindowTitle);
        var resume = new MenuItem { Header = RecordText("append") };
        resume.Click += (_, _) => StartListenMode(false, session.Id);
        button.ContextMenu = new ContextMenu { Items = { resume } };
        button.ContextMenuOpening += (_, _) => resume.IsEnabled = !_listenEngine.Busy && _listenEngine.PausedSessionId == null;
        button.Click += (_, _) =>
        {
            HistorySearchBox.Clear();
            _selectedSessionId = session.Id;
            SwitchSection("history");
        };
        return button;
    }

    private void RefreshClock()
    {
        var time = _listenEngine.IsListening || _listenEngine.PausedSessionId != null ? _listenEngine.Elapsed : TimeSpan.Zero;
        ElapsedClock.Text = _floatClock.Text = $"{(int)time.TotalHours:00}:{time.Minutes:00}:{time.Seconds:00}";
    }

    private void RefreshCompactControls(bool listening, bool paused, bool busy, bool hasContent)
    {
        RefreshClock();
        _clock.IsEnabled = listening;
        EngineButton.Content = _listenEngine.UseCloudLive ? "Tally Cloud" : L10nService.Instance["speech.local"];
        LivePanel.Visibility = VisibleWhen(busy || paused || hasContent || !string.IsNullOrWhiteSpace(_listenEngine.Status));
        TranscriptArea.Visibility = VisibleWhen(listening || paused || hasContent);
        RecentPanel.Visibility = VisibleWhen(!busy && !paused && RecentList.Items.Count > 0);
        _floatRecord.Content = listening ? "Ⅱ" : paused ? "▶" : "●";
        _floatRecord.ToolTip = listening ? RecordText("pause") : paused ? RecordText("resume") : L10nService.Instance["compact.start"];
        System.Windows.Automation.AutomationProperties.SetName(_floatRecord, (string)_floatRecord.ToolTip);
        _floatRecord.IsEnabled = listening ? PauseListenBtn.IsEnabled : StartSummaryBtn.IsEnabled;
        _floatStop.Visibility = VisibleWhen(listening || paused);
        _floatStop.IsEnabled = StopListenBtn.IsEnabled;
        if (_capsule != null && !busy && !paused && !string.IsNullOrWhiteSpace(_listenEngine.Status)) CloseCapsule();
        RefreshUpdateUi();
    }

    private void OnFloatClicked(object sender, RoutedEventArgs e)
    {
        if (RequiresLogin || _capsule != null) return;
        var panel = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Center };
        var restore = new Button { Content = "↗", ToolTip = MeetingEdition.Name };
        restore.Click += (_, _) => CloseCapsule();
        _floatStop.Content = "■";
        _floatStop.ToolTip = RecordText("end");
        System.Windows.Automation.AutomationProperties.SetName(_floatStop, RecordText("end"));
        System.Windows.Automation.AutomationProperties.SetName(restore, MeetingEdition.Name);
        panel.Children.Add(_floatClock);
        foreach (var button in new[] { _floatRecord, _floatStop, restore })
        {
            button.Style = (Style)FindResource("MeetingStageButton");
            button.Foreground = Brushes.White;
            if (button == _floatStop) button.Background = CockpitRecordingBrush;
            button.Margin = new Thickness(6, 0, 0, 0);
            button.Padding = new Thickness(9, 4, 9, 4);
            panel.Children.Add(button);
        }
        var window = new Window
        {
            Title = MeetingEdition.Name, Topmost = true, ShowInTaskbar = false, ResizeMode = ResizeMode.NoResize,
            WindowStyle = WindowStyle.None, AllowsTransparency = true, Background = Brushes.Transparent,
            Width = 264, Height = 48, Top = SystemParameters.WorkArea.Top + 16,
            Left = SystemParameters.WorkArea.Left + (SystemParameters.WorkArea.Width - 264) / 2,
            Content = new Border { Background = CreateFrozenBrush(0x15, 0x18, 0x20), CornerRadius = new CornerRadius(24), Child = panel }
        };
        window.SourceInitialized += (_, _) => DwmThemeHelper.SetExcludeFromCapture(window, _settings.Current.StealthInScreenShare);
        window.MouseLeftButtonDown += (_, e) => { if (e.LeftButton == MouseButtonState.Pressed) window.DragMove(); };
        window.Closed += (_, _) =>
        {
            panel.Children.Clear();
            _capsule = null;
            if (IsLoaded) { Show(); Activate(); }
        };
        _capsule = window;
        window.Show();
        Hide();
    }

    private void CloseCapsule() => _capsule?.Close();
}
