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
    private readonly DispatcherTimer _clock = new() { Interval = TimeSpan.FromMilliseconds(500) };
    private Window? _capsule;
    private readonly Button _floatRecord = new(), _floatStop = new();
    private readonly TextBlock _floatClock = new() { Foreground = Brushes.White, VerticalAlignment = VerticalAlignment.Center };
    private int _pendingAdjustments;
    private static Visibility VisibleWhen(bool value) => value ? Visibility.Visible : Visibility.Collapsed;

    private void InitializeWorkspace()
    {
        var area = SystemParameters.WorkArea;
        MinWidth = Math.Min(MinWidth, area.Width);
        MinHeight = Math.Min(MinHeight, area.Height);
        Width = Math.Min(Width, area.Width);
        Height = Math.Min(Height, area.Height);

        var peaks = new[] { 5, 10, 16, 9, 22, 34, 15, 8, 19, 40, 26, 16, 33, 65, 40, 25, 54, 73, 42, 16, 37, 22, 10, 6 };
        var wave = CreateFrozenBrush(0x2D, 0xD4, 0xA8);
        const int count = 84;
        for (var i = 0; i < count; i++)
        {
            var fade = Math.Min(1, Math.Min(i, count - 1 - i) / 14.0);
            Waveform.Children.Add(new Rectangle { Fill = wave, Width = 3, Height = 3 + peaks[i % peaks.Length] * fade,
                RadiusX = 1.5, RadiusY = 1.5, Opacity = .2 + fade * .72 });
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

    private void SetWorkspaceSection(string section)
    {
        var returning = section == "account" && _section is "ai" or "speech";
        SettingsBack.Visibility = VisibleWhen(returning);
        if (returning)
        {
            SettingsBack.Tag = _section;
            BindPageTitle(SettingsPageTitle, _section);
        }
        _section = section;
#if TALLY_OFFICIAL
        if (section is "ai" or "speech")
        {
            if (section == "ai") CloudAiChoice.IsChecked = true;
            else CloudSpeechChoice.IsChecked = true;
            RefreshSourceTabs();
        }
#endif
        foreach (var button in WorkspaceNav.Children.OfType<Button>().Append(UpdatesNav))
            FluidAttachedProps.SetIsActive(button, (string)button.Tag == section);
        BindPageTitle(PageTitle, section);
        UpdatesPanel.Visibility = VisibleWhen(section == "updates");
        AccountPanel.Visibility = VisibleWhen(section is "account" or "general" or "advanced" or "reminders");
        RemindersCard.Visibility = VisibleWhen(section == "reminders");
        MicrophoneSettings.Visibility = GeneralCard.Visibility = VisibleWhen(section == "general");
        AdvancedCard.Visibility = VisibleWhen(section == "advanced");
        if (section == "speech") SpeechPanel.ScrollToTop();
        if (section == "ai") AiPanel.ScrollToTop();
#if TALLY_OFFICIAL
        AccountCard.Visibility = VisibleWhen(section == "account");
#endif
        AccountPanel.ScrollToTop();
        if (section != "listen") CloseCapsule();
        RefreshUpdateUi();
    }

    private static void BindPageTitle(TextBlock title, string section)
    {
        var key = section switch
        {
            "listen" => "nav.workspace",
            "history" => "nav.history",
            "tasks" => "followup.title",
            "insights" => "insights.title",
            "speech" => "compact.audio",
            "ai" => "compact.ai",
            "account" => "compact.account",
            "reminders" => "compact.reminders",
            "general" => "compact.general",
            "advanced" => "compact.advanced",
            "updates" => "compact.about",
            _ => throw new ArgumentOutOfRangeException(nameof(section))
        };
        title.SetBinding(TextBlock.TextProperty, new System.Windows.Data.Binding($"[{key}]") { Source = L10nService.Instance });
    }

    private Button RecentButton(StoredMeetingSession session)
    {
        var row = new DockPanel();
        var glyph = new TextBlock { Text = session.EndedAtUtc == null ? "\uE70B" : "\uE9D9", FontFamily = new FontFamily("Segoe MDL2 Assets"),
            FontSize = 16, VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Center };
        glyph.SetResourceReference(ForegroundProperty, "DpMeetingAccentBrush");
        var tile = new Border { Child = glyph, Width = 34, Height = 34, CornerRadius = new CornerRadius(10), Margin = new Thickness(0, 0, 12, 0) };
        tile.SetResourceReference(BackgroundProperty, "DpMeetingAccentSoftBrush");
        row.Children.Add(tile);
        if (session.EndedAtUtc is { } end)
        {
            var seconds = Math.Max(0, (int)(end - session.StartedAtUtc).TotalSeconds);
            var duration = new TextBlock { Text = $"{seconds / 60:00}:{seconds % 60:00}", VerticalAlignment = VerticalAlignment.Center,
                Margin = new Thickness(18, 0, 0, 0), MinWidth = 44 };
            duration.SetResourceReference(ForegroundProperty, "DpMutedBrush");
            DockPanel.SetDock(duration, Dock.Right);
            row.Children.Add(duration);
        }
        var stamp = new TextBlock { Text = session.StartedAtUtc.LocalDateTime.ToString("MM-dd HH:mm"), FontSize = 12, VerticalAlignment = VerticalAlignment.Center };
        stamp.SetResourceReference(ForegroundProperty, "DpMutedBrush");
        DockPanel.SetDock(stamp, Dock.Right);
        row.Children.Add(stamp);
        row.Children.Add(new TextBlock { Text = session.WindowTitle, TextTrimming = TextTrimming.CharacterEllipsis,
            Margin = new Thickness(0, 0, 8, 0), FontWeight = FontWeights.SemiBold, FontSize = 14, VerticalAlignment = VerticalAlignment.Center });
        var button = new Button { Content = row, HorizontalContentAlignment = HorizontalAlignment.Stretch, Height = 62, Padding = new Thickness(16, 0, 16, 0),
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
        HeaderClock.Text = ElapsedClock.Text = _floatClock.Text = $"{(int)time.TotalHours:00}:{time.Minutes:00}:{time.Seconds:00}";
    }

    private void RefreshWorkspaceControls(bool listening, bool paused, bool busy, bool hasContent)
    {
        RefreshClock();
        _clock.IsEnabled = listening;
        EngineButton.Content = (_listenEngine.UseCloudLive ? "Tally Cloud" : L10nService.Instance["speech.local"]) + "  ›";
        LivePanel.Visibility = VisibleWhen(busy || paused || hasContent || !string.IsNullOrWhiteSpace(_listenEngine.Status));
        TranscriptArea.Visibility = VisibleWhen(listening || paused || hasContent);
        RecentPanel.Visibility = VisibleWhen(!busy && !paused);
        EmptyRecent.Visibility = VisibleWhen(!RecentList.HasItems);
        HeaderClock.Visibility = VisibleWhen(listening || paused);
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
