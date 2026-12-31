using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Animation;
using DingPin.Windows.Meeting.Models;
using DingPin.Windows.Meeting.Services;
using DingPin.Windows.Models;
using DingPin.Windows.Services;
using DingPin.Windows.UI.Styles;
using Microsoft.Win32;
using Windows.Devices.Enumeration;

namespace DingPin.Windows.Meeting.UI;

public partial class MeetingMainWindow : Window
{
    private readonly MeetingSettingsStore _settings;
    private readonly DpapiSecretStore _secrets;
    #if TALLY_OFFICIAL
    private readonly CloudAccountService _cloudAccount;
    private bool RequiresLogin => _cloudAccount.RequiresLoginGate;
    private string? ActiveUser => _cloudAccount.User?.Id;
    #else
    private bool RequiresLogin => false;
    private string? ActiveUser => null;
    #endif
    private readonly ListenEngine _listenEngine;

    private static readonly SolidColorBrush CockpitReadyBrush = CreateFrozenBrush(0x22, 0xC5, 0x5E);
    private static readonly SolidColorBrush CockpitPausedBrush = CreateFrozenBrush(0xF5, 0x9E, 0x0B);
    private static readonly SolidColorBrush CockpitRecordingBrush = CreateFrozenBrush(0xEF, 0x44, 0x44);

    private static SolidColorBrush CreateFrozenBrush(byte r, byte g, byte b)
    {
        var brush = new SolidColorBrush(Color.FromRgb(r, g, b));
        brush.Freeze();
        return brush;
    }

    private CancellationTokenSource? _installing;
    private string _installStatus = string.Empty;
    private bool _selectedModelInstalled;
    private bool _initializing = true;
    private string? _selectedSessionId;
    private string _activeHistorySubtab = "summary";
    private string? _pendingUndoDeletedId;
    private string? _pendingProposalId;
    private MediaPlayer? _audioPlayer;
    private bool _isPlayingAudio;
    private string? _renderedAnswer;
    private bool _closePending;
    private static string RecordText(string key) => L10nService.Instance["record." + key];
    #if TALLY_OFFICIAL
    private string? _renderedScope;
    private int _creditsRevision;
    private CancellationTokenSource? _transcribing;
    #endif
    private static string T(string key) => L10nService.Instance["managed." + key];

    private sealed record HistorySessionRowItem(string Id, string Title, string MetaLine);

    private LocalSpeechModel SelectedModel =>
        ListenModelCombo.SelectedIndex == 1 ? LocalSpeechModel.SenseVoice : LocalSpeechModel.Qwen;

    private void RefreshModelInstalledCache() => _selectedModelInstalled = SelectedModel.Installed;

    public MeetingMainWindow(
        MeetingSettingsStore settings,
        DpapiSecretStore secrets,
        #if TALLY_OFFICIAL
        CloudAccountService cloudAccount,
        #endif
        ListenEngine listenEngine)
    {
        InitializeComponent();
        _settings = settings;
        _secrets = secrets;
        _listenEngine = listenEngine;
#if TALLY_OFFICIAL
        _cloudAccount = cloudAccount;
        LoginPanel.Attach(_cloudAccount, () =>
        {
            RefreshAccountUi();
        });
#endif

        Activated += (_, _) => RefreshAudioAccess();
        Closed += (_, _) => _audioTest?.Cancel();
        Deactivated += (_, _) => _audioTest?.Cancel();
        _listenEngine.StateChanged += () => Dispatcher.BeginInvoke(RefreshListenUi);
        _listenEngine.MicrophoneAccessDenied += () => Dispatcher.BeginInvoke(ShowMicRepair);
        _listenEngine.HistoryChanged += () => Dispatcher.BeginInvoke(RefreshHistoryList);
        #if TALLY_OFFICIAL
        _listenEngine.Charged += (scope, model, amount) => Dispatcher.BeginInvoke(() =>
        {
            if (scope != _listenEngine.ConsentScope) return;
            ChargedText.Text = $"{T("charged")} · {ModelLabel(model)}  {amount:N0} {T("creditsUnit")}";
        });
        _listenEngine.UsageChanged += () => Dispatcher.BeginInvoke(() =>
        {
            if ((AiPanel.IsVisible || SpeechPanel.IsVisible) && RefreshCreditsBtn.IsEnabled) _ = RefreshCreditsAsync();
        });
        _cloudAccount.StateChanged += () => Dispatcher.BeginInvoke(() => _ = RefreshMembershipAsync());
        Closed += (_, _) => ResetCheckout(null);
        Closed += (_, _) => { CancelInsight(); _transcribing?.Cancel(); StopCallMonitoring(); };
        #else
        Closed += (_, _) => { CancelInsight(); StopCallMonitoring(); };
        #endif

        SourceInitialized += (_, _) =>
        {
            DwmThemeHelper.ApplyWindowTheme(this, ThemeService.Instance.IsCurrentlyDark);
            ApplyStealthWindowAttribute();
            StartCallMonitoring();
        };
        ThemeService.Instance.ThemeApplied += isDark =>
            Dispatcher.BeginInvoke(() => DwmThemeHelper.ApplyWindowTheme(this, isDark));

        PopulateInitialControls();
        RefreshModelInstalledCache();
        InitializeWorkspace();
        SwitchSection("listen");
        Closing += (_, e) =>
        {
            if (!_listenEngine.Busy) { StopAudioPlayback(); return; }
            e.Cancel = true;
            if (_closePending || MessageBox.Show(this, RecordText("close"), Title, MessageBoxButton.YesNo, MessageBoxImage.Question, MessageBoxResult.No) != MessageBoxResult.Yes) return;
            _closePending = true;
            _listenEngine.Stop(summarize: false);
            RefreshListenUi();
        };
        #if TALLY_OFFICIAL
        _ = RefreshMembershipAsync();
        #endif
        RefreshListenUi();
    }

    private void PopulateInitialControls()
    {
        _initializing = true;
        try
        {
            StealthToggleCheck.IsChecked = _settings.Current.StealthInScreenShare;

            ListenModelCombo.SelectedIndex = _settings.Current.ListenModel == LocalSpeechModel.SenseVoice.Id ? 1 : 0;
            HotwordsBox.Text = _settings.Current.ListenHotwords;
            RetainAudioCheck.IsChecked = _settings.Current.RetainLocalAudioRecording;
            AutoExportMdCheck.IsChecked = _settings.Current.AutoExportMarkdownOnSummary;
            AudioSourceCombo.SelectedIndex = _settings.Current.MicrophoneOnly ? 1 : _settings.Current.IncludeMicrophone ? 2 : 0;
            PopulateCallControls();
            SelfSpeakerNameBox.Text = _settings.Current.SelfSpeakerDisplayName;
            AiBaseUrlBox.Text = _settings.Current.Ai.BaseUrl;
            AiModelNameBox.Text = _settings.Current.Ai.ModelName;
            AiApiKeyBox.Password = _secrets.GetSecret("ai_api_key");
            SelectComboTag(AiProviderCombo, _settings.Current.Ai.ChannelName);
            SelectComboTag(AppearanceCombo, _settings.Current.AppearanceMode switch
            {
                AppAppearanceMode.Light => "light",
                AppAppearanceMode.Dark => "dark",
                _ => "system"
            });
            SelectComboTag(LanguageCombo, _settings.Current.LanguageCode);
        }
        finally
        {
            _initializing = false;
        }
    }

    private static void SelectComboTag(ComboBox combo, string tag)
    {
        foreach (ComboBoxItem item in combo.Items)
        {
            if (string.Equals(item.Tag?.ToString(), tag, StringComparison.OrdinalIgnoreCase))
            {
                combo.SelectedItem = item;
                return;
            }
        }
        if (combo.Items.Count > 0) combo.SelectedIndex = 0;
    }

    private void SwitchSection(string section)
    {
        if (section != "listen") _audioTest?.Cancel();
        ListenPanel.Visibility = section == "listen" ? Visibility.Visible : Visibility.Collapsed;
        HistoryPanel.Visibility = section == "history" ? Visibility.Visible : Visibility.Collapsed;
        SpeechPanel.Visibility = section == "speech" ? Visibility.Visible : Visibility.Collapsed;
        AiPanel.Visibility = section == "ai" ? Visibility.Visible : Visibility.Collapsed;
        SetWorkspaceSection(section);
        if (section == "listen") RefreshRecent();
        #if TALLY_OFFICIAL
        if (section is "ai" or "speech") _ = RefreshCreditsAsync();
        if (section == "account") BindCheckout();
        #endif

        TasksPanel.Visibility = section == "tasks" ? Visibility.Visible : Visibility.Collapsed;
        if (section == "tasks") OpenFollowUps();
        CancelInsight();
        InsightsPanel.Visibility = section == "insights" ? Visibility.Visible : Visibility.Collapsed;
        if (section == "insights") OpenInsights();
        if (string.Equals(section, "history", StringComparison.OrdinalIgnoreCase))
        {
            RefreshHistoryList();
        }
        if (string.Equals(section, "speech", StringComparison.OrdinalIgnoreCase))
        {
            RefreshModelInstalledCache();
            RefreshListenUi();
        }
    }

    private void OnNavClicked(object sender, RoutedEventArgs e)
    {
        if (sender is not Button { Tag: string tag }) return;
        SwitchSection(tag);
        if (SystemParameters.ClientAreaAnimation)
        {
            MainContent.BeginAnimation(OpacityProperty, new DoubleAnimation(0.84, 1, TimeSpan.FromMilliseconds(140))
            {
                FillBehavior = FillBehavior.Stop
            });
        }
    }

    private void ApplyStealthWindowAttribute()
    {
        DwmThemeHelper.SetExcludeFromCapture(this, _settings.Current.StealthInScreenShare);
    }

    private void OnStealthChanged(object sender, RoutedEventArgs e)
    {
        if (_initializing) return;
        _settings.Current.StealthInScreenShare = StealthToggleCheck.IsChecked == true;
        _settings.Save();
        ApplyStealthWindowAttribute();
    }

    #if TALLY_OFFICIAL
    private async Task RefreshMembershipAsync()
    {
        RefreshAccountUi(loading: true);
        await _listenEngine.RefreshMembershipAsync();
        RefreshAccountUi();
    }

    private void RefreshAccountUi(bool loading = false)
    {
        var showGate = _cloudAccount.RequiresLoginGate;
        if (showGate || _insightOwner != _cloudAccount.User?.Id || _renderedScope != _listenEngine.PreferenceScope)
        {
            _insightOwner = _cloudAccount.User?.Id;
            CancelInsight();
            if (InsightsPanel.IsVisible) OpenInsights();
        }
        if (showGate) { CloseCapsule(); ResetCallMonitoring(); }
        if (!showGate) CheckForUpdatesIfDue();
        CloudLoginGate.Visibility = showGate ? Visibility.Visible : Visibility.Collapsed;
        WorkspaceHeader.IsEnabled = Sidebar.IsEnabled = !showGate;
        MainContent.IsEnabled = !showGate;
        RefreshUpdateUi();
        RefreshAudioAccess();

        var name = _cloudAccount.User?.DisplayName ?? _cloudAccount.User?.Identifier ?? "未登录";
        AccountTitleText.Text = _cloudAccount.IsAuthenticated ? name : "本地离线模式（未登录云端）";
        LogoutAccountBtn.Visibility = _cloudAccount.IsAuthenticated ? Visibility.Visible : Visibility.Collapsed;
        RedeemProRow.Visibility = _cloudAccount.IsFeatureEnabled && _cloudAccount.IsAuthenticated ? Visibility.Visible : Visibility.Collapsed;
        BindCheckout();

        var isPro = _listenEngine.Membership?.Active == true;
        MeetingTrialBtn.Visibility = !isPro && _listenEngine.Membership?.Trial == true ? Visibility.Visible : Visibility.Collapsed;
        AccountPlanBadgeText.Text = isPro
            ? (_listenEngine.Membership?.Expires is { } expires
                ? $"Meeting Pro · 至 {expires.LocalDateTime:yyyy-MM-dd}" : "Meeting Pro · 含云服务")
            : _listenEngine.Membership == null ? (loading ? "…" : T("unavailable")) : "FREE";
        var scope = _listenEngine.PreferenceScope;
        if (_renderedScope != scope)
        {
            ++_creditsRevision;
            RefreshCreditsBtn.IsEnabled = RefreshSpeechBtn.IsEnabled = true;
            _transcribing?.Cancel();
            CreditsText.Text = string.Empty;
            ChargedText.Text = RecentUsageText.Text = string.Empty;
            RecentUsage.IsExpanded = false;
        }
        _renderedScope = scope;
        var consent = _listenEngine.Preferences;
        UseCloudAiCheck.IsChecked = consent.Ai;
        UseCloudSttCheck.IsChecked = consent.Stt;
        RefreshSourceTabs();
        LocalModelHeading.Text = SpeechText(consent.Stt ? "fallbackEngine" : "local");
        LocalModelHint.Text = SpeechText(consent.Stt ? "fallback" : "localHint");
        if (!_listenEngine.UseCloudFile) _transcribing?.Cancel();
        RetranscribeBtn.Visibility = _listenEngine.UseCloudFile && PlayAudioBtn.Visibility == Visibility.Visible ? Visibility.Visible : Visibility.Collapsed;
        var credits = _listenEngine.Credits;
        var ai = MeetingCredits.Option(false, _listenEngine.Membership, credits);
        var showBalance = ai is MeetingCloudOption.Available or MeetingCloudOption.Exhausted;
        UseCloudAiCheck.Visibility = VisibleWhen(consent.Ai || ai == MeetingCloudOption.Available);
        AiAccountBtn.Visibility = VisibleWhen(ai == MeetingCloudOption.Upgrade && !loading);
        RecentUsage.Visibility = ChargedText.Visibility = CreditsText.Visibility = VisibleWhen(showBalance);
        CloudAiTierHintText.Text = CloudStatus(ai, loading);
        if (ai == MeetingCloudOption.Available && consent.Ai && !_listenEngine.Consent.Ai)
            CloudAiTierHintText.Text = T("reviewProvider");
        CloudAiTierHintText.Visibility = VisibleWhen(CloudAiTierHintText.Text.Length > 0);
        RenderSpeechCredits(credits, loading);
        RenderCredits(credits);
    }

    private static string CloudStatus(MeetingCloudOption option, bool loading) => option switch
    {
        MeetingCloudOption.Upgrade => loading ? "…" : SpeechText("needsPro"),
        MeetingCloudOption.Unavailable => loading ? "…" : T("unavailable"),
        MeetingCloudOption.Exhausted => T("exhausted"),
        _ => ""
    };

    private void RefreshSourceTabs()
    {
        var cloudAi = CloudAiChoice.IsChecked == true;
        var cloudSpeech = CloudSpeechChoice.IsChecked == true;
        var saved = _listenEngine.Preferences;
        var consent = _listenEngine.Consent;
        var credits = _listenEngine.Credits;
        CloudAiPanel.Visibility = VisibleWhen(cloudAi);
        PersonalAiPanel.Visibility = VisibleWhen(!cloudAi);
        PersonalAiPanel.IsEnabled = !saved.Ai;
        CloudSpeechPanel.Visibility = VisibleWhen(cloudSpeech);
        PersonalSpeechPanel.Visibility = VisibleWhen(!cloudSpeech);
        UsePersonalAi.Visibility = VisibleWhen(!cloudAi && saved.Ai);
        UsePersonalSpeech.Visibility = VisibleWhen(!cloudSpeech && saved.Stt);
        var paused = L10nService.Instance["cloud.pending"];
        AiCurrentSource.Text = !saved.Ai ? _settings.Current.Ai.ChannelName
            : consent.Ai && credits?.CanUseAi == true ? "Tally Cloud" : paused;
        SpeechCurrentSource.Text = !saved.Stt ? SpeechText("local")
            : _listenEngine.UseCloudLive || _listenEngine.UseCloudFile ? "Tally Cloud" : paused;
    }

    private void OnSourceTabClicked(object sender, RoutedEventArgs e) => RefreshSourceTabs();

    private void OnUsePersonalClicked(object sender, RoutedEventArgs e) =>
        UpdateConsent(speech: sender == UsePersonalSpeech, enabled: false);

    private static string SpeechText(string key) => L10nService.Instance["speech." + key];

    private void RenderSpeechCredits(MeetingCredits? credits, bool loading = false)
    {
        var option = MeetingCredits.Option(true, _listenEngine.Membership, credits);
        var available = option == MeetingCloudOption.Available;
        UseCloudSttCheck.Visibility = VisibleWhen(_listenEngine.Preferences.Stt || available);
        SpeechAccountBtn.Visibility = VisibleWhen(option == MeetingCloudOption.Upgrade && !loading);
        SpeechRatesPanel.Visibility = VisibleWhen(available || option == MeetingCloudOption.Exhausted);
        if (option is MeetingCloudOption.Upgrade or MeetingCloudOption.Unavailable || credits == null)
        {
            SpeechBalanceText.Text = CloudStatus(option, loading);
            return;
        }

        SpeechBalanceText.Text = $"{T("credits")} {credits.Remaining:N0} / {credits.Limit:N0}";
        if (credits.SpeechProviders.Length > 0) SpeechBalanceText.Text += " · " + string.Join(" · ", credits.SpeechProviders);
        if (available && _listenEngine.Preferences.Stt && !_listenEngine.Consent.Stt)
            SpeechBalanceText.Text += " · " + T("reviewProvider");
        if (credits.Remaining <= 0) SpeechBalanceText.Text += " · " + T("exhausted");
        else if (!available) SpeechBalanceText.Text += " · " + T("unavailable");
        else if (credits.DailyWarning) SpeechBalanceText.Text += " · " + T("warning");

        void RenderRate(TextBlock status, TextBlock details, string label, int rate)
        {
            var enabled = rate > 0 && credits.Remaining > 0;
            status.Text = $"{T(label)} · {SpeechText(enabled ? "available" : "unavailable")}";
            details.Visibility = rate > 0 ? Visibility.Visible : Visibility.Collapsed;
            if (rate <= 0) return;
            var minutes = credits.Remaining > 0 && credits.Remaining < rate ? "< 1" : $"{credits.Remaining / rate:N0}";
            details.Text = $"{rate:N0} {SpeechText("rates")}  ·  ≈ {minutes} {T("minutes")}";
        }
        RenderRate(SpeechLiveStatus, SpeechLiveRate, "live", credits.RealtimeRate);
        RenderRate(SpeechFileStatus, SpeechFileRate, "offline", credits.OfflineRate);
    }
    #endif

    private void RefreshListenUi()
    {
        var installing = _installing is not null || _audioTest != null;
        var ready = _selectedModelInstalled;
        var snap = _listenEngine.PreviewSnapshot(maxRecentEntries: 10);
        SyncCallReminder();
        var busy = snap.Busy;
        var listening = snap.IsListening;
        var status = snap.Status;

        #if TALLY_OFFICIAL
        NextSpeechSessionHint.Visibility = busy ? Visibility.Visible : Visibility.Collapsed;
        #endif
        HotwordsRow.Visibility = SelectedModel == LocalSpeechModel.Qwen || _listenEngine.Consent.Stt ? Visibility.Visible : Visibility.Collapsed;
        HotwordsBox.IsEnabled = ListenModelCombo.IsEnabled = !busy && !installing;
        DownloadModelBtn.Visibility = ImportModelBtn.Visibility = ready && !installing ? Visibility.Collapsed : Visibility.Visible;
        DownloadModelBtn.Content = installing ? "取消安装" : "下载模型";
        ModelStatusText.Text = !string.IsNullOrEmpty(_installStatus)
            ? _installStatus
            : ready ? "模型已就绪，可直接开始听会。" : L10nService.Instance["speech.installLocalHint"];

        var paused = _listenEngine.PausedSessionId is not null;
        var stopping = _listenEngine.Stopping;
        var card = snap.LatestCard;
        var generating = card?.IsStreaming == true;
        if (_closePending && !busy) { Dispatcher.BeginInvoke(Close); return; }
        StartSummaryBtn.IsEnabled = !busy && !installing;
        RecordGlyph.Text = paused ? "\uE768" : "\uE7C8";
        RecordTitle.Text = paused ? RecordText("resume") : L10nService.Instance["compact.start"];
        StartSummaryBtn.Visibility = !busy ? Visibility.Visible : Visibility.Collapsed;
        StartLiveQaBtn.Visibility = !busy && !paused ? Visibility.Visible : Visibility.Collapsed;
        StartLiveQaBtn.IsEnabled = !busy && !paused && !installing;
        AudioSourceCombo.IsEnabled = !paused && !busy && _audioTest == null;
        RefreshMicGuide();
        ResumeSelectedBtn.Content = RecordText("append");
        ResumeSelectedBtn.IsEnabled = !busy && !paused && !installing;
        PlayAudioBtn.IsEnabled = DeleteAudioBtn.IsEnabled = !busy;
        PlayAudioBtn.Content = RecordText(_isPlayingAudio ? "stopPlay" : "play");
        DeleteAudioBtn.Content = RecordText("delete");
        PauseListenBtn.Content = RecordText("pause");
        PauseListenBtn.Visibility = listening ? Visibility.Visible : Visibility.Collapsed;
        PauseListenBtn.IsEnabled = !stopping;
        StopListenBtn.Content = RecordText(listening || paused ? "end" : "cancel");
        StopListenBtn.Visibility = listening || paused || (busy && !generating) ? Visibility.Visible : Visibility.Collapsed;
        StopListenBtn.IsEnabled = !stopping && (!paused || !busy);
        AskNowBtn.Visibility = listening ? Visibility.Visible : Visibility.Collapsed;
        AskNowBtn.IsEnabled = !generating && !stopping;
        CockpitStateText.Text = listening ? RecordText("listening") : paused ? RecordText("paused") : busy ? RecordText("working") : RecordText("new");
        CockpitStateDot.Fill = listening ? CockpitRecordingBrush : paused || busy ? CockpitPausedBrush : CockpitReadyBrush;
        ListenStatusText.Text = !listening && generating ? RecordText("working") : status.Length > 0 ? status : RecordText("ready");

        RefreshWorkspaceControls(listening, paused, busy, snap.RecentEntries.Count > 0 || card != null);
        var transcript = snap.RecentEntries.Count == 0 ? RecordText("captions") : string.Join("\n", snap.RecentEntries.Select(ListenEngine.FormatEntry));
        if (ListenPreviewText.Text != transcript)
        {
            var follow = TranscriptPreviewScroll.ScrollableHeight - TranscriptPreviewScroll.VerticalOffset < 2;
            ListenPreviewText.Text = transcript;
            if (follow) TranscriptPreviewScroll.ScrollToBottom();
        }
        AnswerExpander.Visibility = card is null ? Visibility.Collapsed : Visibility.Visible;
        AnswerExpander.Header = RecordText("answer");
        var markdown = card is null ? null : $"### {card.QuestionSummary}\n\n{(generating && card.MarkdownAnswer.Length == 0 ? RecordText("working") : card.MarkdownAnswer)}";
        if (markdown != _renderedAnswer)
        {
            _renderedAnswer = markdown;
            AnswerHost.Children.Clear();
            if (markdown is not null) AnswerHost.Children.Add(DingPin.Windows.UI.Controls.MarkdownBlockRenderer.Build(markdown, fontSize: 12.5));
        }
    }

    private void RefreshRecent()
    {
        var sessions = _listenEngine.Store.ListSessions(limit: 5);
        RecentList.ItemsSource = sessions.Select(RecentButton).ToArray();
        RefreshListenUi();
    }

    private void OnStartSummaryClicked(object sender, RoutedEventArgs e) => StartListenMode(false, _listenEngine.PausedSessionId);
    private void OnStartLiveQaClicked(object sender, RoutedEventArgs e) => StartListenMode(true);
    private void OnPauseClicked(object sender, RoutedEventArgs e) => _listenEngine.Stop(summarize: false, pause: true);
    private void OnResumeClicked(object sender, RoutedEventArgs e)
    {
        var id = _selectedSessionId;
        if (id != null) StartListenMode(false, id);
    }

    private void StartListenMode(bool isLiveQa, string? resumeId = null)
    {
        if (_listenEngine.Busy || RequiresLogin || _installing is not null || _audioTest != null) return;
        if (RequiredUpdate && _listenEngine.PausedSessionId == null) return;
        if (resumeId is not null)
            isLiveQa = _listenEngine.Store.ListSessions(limit: 1, id: resumeId).FirstOrDefault()?.ModeId == "interview";
        _settings.Current.ListenMode = isLiveQa ? "interview" : "meeting";
        _settings.Save();
        StopAudioPlayback();
        SwitchSection("listen");

        var model = SelectedModel;
        _selectedModelInstalled = model.Installed;
        if (!_selectedModelInstalled && !_listenEngine.UseCloudLive)
        {
            ListenStatusText.Text = L10nService.Instance["speech.installLocalHint"];
            SwitchSection("speech");
#if TALLY_OFFICIAL
            PersonalSpeechChoice.IsChecked = true;
            RefreshSourceTabs();
#endif
            return;
        }

        _ = _listenEngine.StartAsync(
            model,
            _settings.Current.ListenHotwords,
            isLiveQa: isLiveQa,
            microphone: _settings.Current.IncludeMicrophone,
            autoFinish: false,
            resumeSessionId: resumeId);
        RefreshListenUi();
    }

    private async void OnStopListenClicked(object sender, RoutedEventArgs e)
    {
        if (_listenEngine.Busy)
            _listenEngine.Stop(summarize: true);
        else if (_listenEngine.PausedSessionId is not null)
        {
            try { await _listenEngine.EndPausedAsync(); }
            catch (Exception ex) { ListenStatusText.Text = RecordText("failed") + " " + ex.Message; }
        }
    }

    private void OnAskNowClicked(object sender, RoutedEventArgs e)
    {
        if (!_listenEngine.IsListening) return;
        _ = _listenEngine.AskCopilotAsync(
            "结合刚刚对话内容，直接给出清晰、可直接口播的回答要点。",
            instruction: "Output concise bullet points in the user's language.");
    }

    private void OnListenModelChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_initializing) return;
        _installStatus = string.Empty;
        _settings.Current.ListenModel = SelectedModel.Id;
        _settings.Save();
        RefreshModelInstalledCache();
        RefreshListenUi();
    }

    private async void OnInstallModelClicked(object sender, RoutedEventArgs e)
    {
        if (_installing is not null) { _installing.Cancel(); return; }
        var model = SelectedModel;
        string? file = null;
        if (sender == ImportModelBtn)
        {
            var dialog = new OpenFileDialog { Title = $"导入 {model.Package}.tar.bz2", Filter = "Sherpa ONNX|*.tar.bz2" };
            if (dialog.ShowDialog(this) != true) return;
            file = dialog.FileName;
        }
        using var cts = new CancellationTokenSource();
        _installing = cts;
        _installStatus = "准备安装模型…";
        RefreshListenUi();
        var progress = new Progress<string>(text => { if (_installing == cts) ModelStatusText.Text = text; });
        try
        {
            await Task.Run(() => model.InstallAsync(file, progress, cts.Token));
            _installStatus = "模型已就绪。";
        }
        catch (OperationCanceledException) { _installStatus = "已取消安装。"; }
        catch (Exception ex) { _installStatus = $"安装失败：{ex.Message}"; }
        finally { _installing = null; RefreshModelInstalledCache(); RefreshListenUi(); }
    }

    private void OnSaveHotwordsClicked(object sender, RoutedEventArgs e)
    {
        _settings.Current.ListenHotwords = HotwordsBox.Text;
        _settings.Save();
        _installStatus = "已保存热词。";
        RefreshListenUi();
    }

    #if TALLY_OFFICIAL
    private void OnCloudToggleChanged(object sender, RoutedEventArgs e) =>
        UpdateConsent(speech: sender == UseCloudSttCheck, enabled: ((CheckBox)sender).IsChecked == true);

    private void UpdateConsent(bool speech, bool enabled)
    {
        var scope = _renderedScope;
        var current = _listenEngine.Preferences;
        if (enabled == (speech ? current.Stt : current.Ai))
        {
            RefreshAccountUi();
            return;
        }
        var credits = _listenEngine.Credits;
        var providers = speech ? credits?.SpeechProviders : credits?.AiProviders;
        var confirmed = !enabled;
        if (scope != null && scope == _listenEngine.ConsentScope && enabled && credits != null &&
            MeetingCredits.Option(speech, _listenEngine.Membership, credits) == MeetingCloudOption.Available)
        {
            var detail = speech ? SpeechText("cloudConsent") : T("aiConsent");
            if (providers is { Length: > 0 }) detail += "\n" + string.Join(" · ", providers);
            if (speech)
            {
                if (credits.CanUseLive) detail += $"\n{T("live")} · {credits.RealtimeRate} {SpeechText("rates")}";
                if (credits.CanUseFile) detail += $"\n{T("offline")} · {credits.OfflineRate} {SpeechText("rates")}";
                detail += "\n" + SpeechText("ratesHint");
            }
            else detail += "\n" + CreditsText.Text;
            confirmed = MessageBox.Show(this, detail, speech ? SpeechText("enableCloud") : T("ai"),
                MessageBoxButton.OKCancel, MessageBoxImage.Information, MessageBoxResult.Cancel) == MessageBoxResult.OK
                && credits == _listenEngine.Credits
                && MeetingCredits.Option(speech, _listenEngine.Membership, credits) == MeetingCloudOption.Available;
        }
        if (confirmed && scope != null && scope == _listenEngine.PreferenceScope && (!enabled || scope == _listenEngine.ConsentScope))
        {
            var saved = _settings.Current.ManagedByAccount.GetValueOrDefault(scope) ?? new ManagedConsent();
            var selected = speech ? saved with { Stt = enabled, SttProviders = enabled ? providers : null }
                                  : saved with { Ai = enabled, AiProviders = enabled ? providers : null };
            _settings.Current.ManagedByAccount = new(_settings.Current.ManagedByAccount) { [scope] = selected };
            _settings.Save();
            _settings.Flush();
        }
        RefreshAccountUi();
        RefreshListenUi();
    }

    private async void OnRefreshCreditsClicked(object sender, RoutedEventArgs e) => await RefreshCreditsAsync();

    private static string ModelLabel(string model) => model switch
    {
        "tally-fast" => T("fast"), "tally-pro" => T("pro"), "tally-vision" => T("vision"),
        "tally-stt-realtime" => T("live"), "tally-stt-offline" => T("offline"), _ => model
    };

    private async void OnUsageExpanded(object sender, RoutedEventArgs e) => await RefreshUsageAsync();

    private async Task RefreshUsageAsync()
    {
        if (!RecentUsage.IsExpanded || _listenEngine.CloudApi(_ => true) is not { } api) return;
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(10));
        try
        {
            var rows = await api.GetUsageAsync(timeout.Token);
            if (api.IsCurrent) RecentUsageText.Text = rows.Length == 0 ? T("usageEmpty") : string.Join("\n", rows.Select(u =>
                $"{u.CreatedAt.LocalDateTime:g}   {ModelLabel(u.Model)} · {T(u.Status)}   {u.Credits:N0} {T("creditsUnit")}"));
        }
        catch (Exception) { if (api.IsCurrent) RecentUsageText.Text = T("unavailable"); }
    }

    private async Task RefreshCreditsAsync()
    {
        var revision = ++_creditsRevision;
        RefreshCreditsBtn.IsEnabled = RefreshSpeechBtn.IsEnabled = false;
        try
        {
            await RefreshMembershipAsync();
            if (revision == _creditsRevision) await RefreshUsageAsync();
        }
        finally
        {
            if (revision == _creditsRevision) RefreshCreditsBtn.IsEnabled = RefreshSpeechBtn.IsEnabled = true;
        }
    }

    private void RenderCredits(MeetingCredits? credits)
    {
        if (credits == null) { CreditsText.Text = T("unavailable"); return; }
        var parts = new List<string> { $"{T("credits")} {credits.Remaining:N0} / {credits.Limit:N0}" };
        parts.AddRange(credits.AiProviders);
        if (credits.FastPrice > 0) parts.Add($"{T("fast")} ≥ {credits.FastPrice} {T("creditsUnit")}");
        if (credits.ProPrice > 0) parts.Add($"{T("pro")} ≥ {credits.ProPrice} {T("creditsUnit")}");
        if (credits.DailyWarning) parts.Add(T("warning"));
        CreditsText.Text = string.Join(" · ", parts);
    }
    #endif

    private void OnAiProviderChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_initializing) return;
        AiApiKeyBox.Clear();
        (AiBaseUrlBox.Text, AiModelNameBox.Text) = AiProviderCombo.SelectedIndex switch
        {
            2 => ("http://localhost:11434", ""),
            1 => ("https://api.anthropic.com", ""),
            _ => (AiProviderConfig.DefaultBaseUrl, "gpt-4o-mini")
        };
    }

    private void OnSaveAiClicked(object sender, RoutedEventArgs e)
    {
        _settings.Current.Ai.ChannelName = (AiProviderCombo.SelectedItem as ComboBoxItem)?.Tag?.ToString() ?? "OpenAI-Compatible";
        _settings.Current.Ai.BaseUrl = AiBaseUrlBox.Text.Trim();
        _settings.Current.Ai.ModelName = AiModelNameBox.Text.Trim();
        _settings.Save();
        _secrets.SetSecret("ai_api_key", AiApiKeyBox.Password);
        AiSaveStatusText.Text = "已加密保存";
#if TALLY_OFFICIAL
        RefreshSourceTabs();
#endif
    }

    private void OnAppearanceChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_initializing || AppearanceCombo.SelectedItem is not ComboBoxItem item) return;
        _settings.Current.AppearanceMode = item.Tag?.ToString() switch
        {
            "light" => AppAppearanceMode.Light,
            "dark" => AppAppearanceMode.Dark,
            _ => AppAppearanceMode.System
        };
        ThemeService.Instance.Apply(_settings.Current.AppearanceMode, _settings.Current.ThemePreset);
        _settings.Save();
    }

    private void OnLanguageChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_initializing || LanguageCombo.SelectedItem is not ComboBoxItem item) return;
        _settings.Current.LanguageCode = item.Tag?.ToString() ?? "system";
        L10nService.Instance.SetLanguageCode(_settings.Current.LanguageCode);

        RefreshRecent();
        #if TALLY_OFFICIAL
        RefreshAccountUi();
        #endif
        _settings.Save();
    }

    #if TALLY_OFFICIAL
    private async void OnLogoutClicked(object sender, RoutedEventArgs e)
    {
        _listenEngine.Stop(summarize: false);
        _transcribing?.Cancel();
        await _cloudAccount.LogoutAsync();
        RefreshAccountUi();
    }
    #endif

    private void OnAudioRetentionChanged(object sender, RoutedEventArgs e)
    {
        if (_initializing) return;
        _settings.Current.RetainLocalAudioRecording = RetainAudioCheck.IsChecked == true;
        _settings.Current.AutoExportMarkdownOnSummary = AutoExportMdCheck.IsChecked == true;
        _settings.Save();
    }

    private CancellationTokenSource? _audioTest;

    private int _setupStep;
    private bool _setupRequested;
    private AudioSetupCheck? _audioCheck;
    private bool _audioFailed;
    private DeviceAccessStatus _micAccess;

    // Desktop privacy state is only a hint. Verification still requires a live WASAPI signal.
    private void RefreshAudioAccess()
    {
        _micAccess = DeviceAccessStatus.Unspecified;
        if (!RequiresLogin && !_listenEngine.Busy && _settings.Current.IncludeMicrophone)
        {
            try
            {
                _micAccess = DeviceAccessInformation.CreateFromDeviceClass(DeviceClass.AudioCapture).CurrentStatus;
            }
            catch (Exception ex) when (ex is System.Runtime.InteropServices.COMException or UnauthorizedAccessException
                                      or NotSupportedException or ArgumentException)
            {
                System.Diagnostics.Trace.TraceWarning("Cannot query microphone access ({0:X8})", ex.HResult);
            }
            if (MicBlocked) _audioCheck = null;
        }
        RefreshMicGuide();
    }

    private bool MicBlocked => _micAccess is DeviceAccessStatus.DeniedByUser or DeviceAccessStatus.DeniedBySystem;

    private void OnOpenAudioSetup(object sender, RoutedEventArgs e)
    {
        if (_listenEngine.Busy || RequiresLogin || _audioTest != null) return;
        _setupRequested = true;
        _setupStep = 0;
        SwitchSection("listen");
        RefreshAudioAccess();
        ListenPanel.ScrollToTop();
    }

    private void ShowMicRepair()
    {
        _audioCheck = null;
        _micAccess = DeviceAccessStatus.DeniedBySystem;
        _settings.Current.MicrophoneGuideDismissed = false;
        _settings.Save();
        _setupRequested = true;
        _setupStep = 1;
        RefreshMicGuide();
        ListenPanel.ScrollToTop();
    }

    private async void OnAdvanceSetup(object sender, RoutedEventArgs e)
    {
        if (_listenEngine.Busy || RequiresLogin || _audioTest != null) return;
        if (_setupStep < 2)
        {
            _setupStep = _settings.Current.IncludeMicrophone && _micAccess != DeviceAccessStatus.Allowed ? _setupStep + 1 : 2;
            RefreshMicGuide();
            return;
        }

        using var test = _audioTest = new CancellationTokenSource();
        var system = !_settings.Current.MicrophoneOnly;
        var microphone = _settings.Current.IncludeMicrophone;
        _audioCheck = null;
        _audioFailed = false;
        MicLevel.Value = SystemLevel.Value = 0;
        RefreshListenUi();
        var meter = new Progress<(bool Microphone, double Peak)>(sample =>
        {
            if (_audioTest != test || test.IsCancellationRequested) return;
            var level = sample.Microphone ? MicLevel : SystemLevel;
            level.Value = Math.Max(sample.Peak, level.Value * 0.7);
        });
        try
        {
            var check = await Task.Run(() => LocalSpeechCapture.TestLevelsAsync(system, microphone, meter, test.Token));
            if (!test.IsCancellationRequested && !RequiresLogin)
            {
                _audioCheck = check;
                if (microphone && check.Microphone) _micAccess = DeviceAccessStatus.Allowed;
            }
        }
        catch (OperationCanceledException) when (test.IsCancellationRequested) { }
        catch (Exception ex)
        {
            if (test.IsCancellationRequested) return;
            if (microphone && ex.HResult == unchecked((int)0x80070005)) ShowMicRepair();
            else _audioFailed = true;
        }
        finally
        {
            _audioTest = null;
            RefreshListenUi();
        }
    }

    private void OnAudioSourceChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_initializing || AudioSourceCombo.SelectedIndex < 0) return;
        var settings = _settings.Current;
        _audioTest?.Cancel();
        _audioCheck = null;
        _audioFailed = false;
        _setupStep = 0;
        var microphone = AudioSourceCombo.SelectedIndex != 0;
        if (!settings.IncludeMicrophone && microphone) settings.MicrophoneGuideDismissed = false;
        settings.IncludeMicrophone = microphone;
        settings.MicrophoneOnly = AudioSourceCombo.SelectedIndex == 1;
        _settings.Save();
        RefreshAudioAccess();
    }

    private void RefreshMicGuide()
    {
        var settings = _settings.Current;
        var available = !RequiresLogin && !_listenEngine.Busy && _listenEngine.PausedSessionId is null;
        var mic = settings.IncludeMicrophone;
        var system = !settings.MicrophoneOnly;
        var shown = available && (_setupRequested || !settings.AudioSetupReviewed || mic && !settings.MicrophoneGuideDismissed);
        MicGuide.Visibility = shown ? Visibility.Visible : Visibility.Collapsed;
        SetupSummary.Visibility = available && !shown ? Visibility.Visible : Visibility.Collapsed;
        if (!available)
        {
            _audioTest?.Cancel();
            return;
        }

        var l10n = L10nService.Instance;
        var verified = _audioCheck?.Verified(system, mic) == true;
        var engine = _selectedModelInstalled || _listenEngine.UseCloudLive;
        var result = _audioFailed ? RecordText("failed") : l10n[verified ? "setup.signal" : mic && MicBlocked ? "setup.missing" : "setup.pending"];
        if (_audioCheck is { } check && !verified)
        {
            var missing = new List<string>();
            if (system && !check.System) missing.Add(l10n["audio.system"]);
            if (mic && !check.Microphone) missing.Add(l10n["audio.mic"]);
            result = string.Join(" + ", missing) + " · " + l10n["setup.silent"];
        }
        var source = l10n[!mic ? "audio.system" : !system ? "audio.mic" : "workspace.both"];
        SetupStatus.Text = source + " · " + result + (engine ? "" : " · " + l10n["setup.engine"]);
        if (!shown) return;

        var testing = _audioTest != null;
        SetupList.Opacity = _setupStep == 0 ? 1 : 0.6;
        SetupAccess.Opacity = _setupStep == 1 ? 1 : 0.6;
        SetupTest.Opacity = _setupStep == 2 ? 1 : 0.6;
        SetupSource.Visibility = _setupStep == 0 ? Visibility.Visible : Visibility.Collapsed;
        SystemTrack.Visibility = system ? Visibility.Visible : Visibility.Collapsed;
        MicTrack.Visibility = mic ? Visibility.Visible : Visibility.Collapsed;
        MicHint.Visibility = !testing && (_setupStep == 1 || MicBlocked || _audioFailed)
            ? Visibility.Visible : Visibility.Collapsed;
        TestGuide.Text = l10n[!mic ? "setup.play" : !system ? "setup.speak" : "setup.guide"];
        TestGuide.Visibility = _setupStep == 2 ? Visibility.Visible : Visibility.Collapsed;
        MicLevel.Visibility = SystemLevel.Visibility = testing ? Visibility.Visible : Visibility.Collapsed;
        SetupResult.Text = result;
        SetupEngine.Visibility = engine || testing ? Visibility.Collapsed : Visibility.Visible;
        SetupNext.IsEnabled = !testing;
        SetupNext.Content = l10n[_setupStep == 0 ? "setup.start" : _setupStep == 1 ? "setup.next" : "audio.test"];
        SetupBack.Visibility = _setupStep == 0 || testing ? Visibility.Collapsed : Visibility.Visible;
        SetupLater.Content = l10n[testing ? "common.cancel" : verified && engine ? "setup.done" : "setup.later"];
    }

    private void OnDismissMicGuide(object sender, RoutedEventArgs e)
    {
        if (_audioTest != null) { _audioTest.Cancel(); return; }
        _setupRequested = false;
        _settings.Current.AudioSetupReviewed = true;
        _settings.Current.MicrophoneGuideDismissed = true;
        _settings.Save();
        RefreshMicGuide();
    }

    private void OnMicrophoneSettings(object sender, RoutedEventArgs e)
    {
        try
        {
            System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo("ms-settings:privacy-microphone")
            {
                UseShellExecute = true
            });
        }
        catch (Exception ex) when (ex is System.ComponentModel.Win32Exception or InvalidOperationException)
        {
            MessageBox.Show(this, RecordText("micHint") + Environment.NewLine + ex.Message, Title,
                MessageBoxButton.OK, MessageBoxImage.Warning);
        }
    }

    private void OnSaveSelfSpeakerClicked(object sender, RoutedEventArgs e)
    {
        _settings.Current.SelfSpeakerDisplayName = SelfSpeakerNameBox.Text.Trim();
        _settings.Save();
        _installStatus = "已保存发言人姓名。";
        RefreshListenUi();
    }

    #if TALLY_OFFICIAL
    private async void OnMeetingTrialClicked(object sender, RoutedEventArgs e)
    {
        if (_listenEngine.Membership?.Trial != true || !_cloudAccount.IsAuthenticated) return;
        var owner = _cloudAccount.User?.Id;
        MeetingTrialBtn.IsEnabled = false;
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(12));
        try
        {
            await MeetingMembership.ClaimTrialAsync(PinnedCaCloudTransport.Client,
                _cloudAccount.Config.NormalizedCloudUrl, _cloudAccount.CurrentAccessToken, timeout.Token);
            await RefreshMembershipAsync();
            if (owner == _cloudAccount.User?.Id && _listenEngine.Membership?.Active == true)
                RedeemStatusText.Text = "Meeting Pro 试用已激活";
        }
        catch (Exception ex) when (ex is System.Net.Http.HttpRequestException or OperationCanceledException or InvalidOperationException)
        {
            if (owner == _cloudAccount.User?.Id) RedeemStatusText.Text = "未能确认会议试用，请刷新后重试";
        }
        finally { MeetingTrialBtn.IsEnabled = true; }
    }

    private async void OnRedeemProClicked(object sender, RoutedEventArgs e)
    {
        var code = RedeemCodeBox.Text.Trim();
        if (string.IsNullOrWhiteSpace(code))
        {
            RedeemStatusText.Text = "请输入完整的 Tally Pro 兑换卡密。";
            return;
        }
        RedeemProBtn.IsEnabled = false;
        RedeemStatusText.Text = "正在兑换…";
        try
        {
            var resp = await _cloudAccount.RedeemCodeAsync(code);
            RedeemCodeBox.Clear();
            RedeemStatusText.Text = resp.RewardLabel;
            await RefreshMembershipAsync();
        }
        catch (Exception ex)
        {
            RedeemStatusText.Text = ex.Message;
        }
        finally
        {
            RedeemProBtn.IsEnabled = true;
        }
    }
    #endif

    private void OnCopyMcpConfigClicked(object sender, RoutedEventArgs e)
    {
        var exe = Environment.ProcessPath ?? "TallyMeeting.exe";
        var json = System.Text.Json.JsonSerializer.Serialize(new
        {
            mcpServers = new Dictionary<string, object>
            {
                ["tally-meeting"] = new { command = exe, args = new[] { "--mcp" } }
            }
        }, new System.Text.Json.JsonSerializerOptions { WriteIndented = true });
        Clipboard.SetText(json);
        McpCopyFeedbackText.Text = "已复制零端口 Stdio MCP 配置到剪贴板。";
    }

    // MARK: - History & Three-View Single Meeting Workspace

    private void RefreshHistoryList()
    {
        RefreshRecent();
        var query = HistorySearchBox?.Text?.Trim();
        var sessions = _listenEngine.Store.ListSessions(limit: 80, query: string.IsNullOrWhiteSpace(query) ? null : query);
        var items = sessions.Select(s =>
        {
            var folder = string.IsNullOrWhiteSpace(s.FolderPath) ? "" : $" · {s.FolderPath}";
            var audioMark = !string.IsNullOrWhiteSpace(s.AudioFilePath) ? " · 音频" : "";
            return new HistorySessionRowItem(s.Id, s.WindowTitle, $"{s.StartedAtUtc.LocalDateTime:MM-dd HH:mm}{folder}{audioMark}");
        }).ToList();

        HistorySessionList.ItemsSource = items;
        if (_selectedSessionId is not null)
        {
            var idx = items.FindIndex(i => i.Id == _selectedSessionId);
            if (idx >= 0) HistorySessionList.SelectedIndex = idx;
            else LoadSelectedSession(items.FirstOrDefault()?.Id);
        }
        else if (items.Count > 0)
        {
            HistorySessionList.SelectedIndex = 0;
        }
        else
        {
            LoadSelectedSession(null);
        }
    }

    private void LoadSelectedSession(string? sessionId)
    {
        StopAudioPlayback();
        _selectedSessionId = sessionId;
        ResumeSelectedBtn.Visibility = sessionId is null ? Visibility.Collapsed : Visibility.Visible;
        _pendingProposalId = null;
        ProposalBanner.Visibility = Visibility.Collapsed;

        if (string.IsNullOrWhiteSpace(sessionId))
        {
            SelectedTitleBox.Text = string.Empty;
            SelectedMemoBox.Text = string.Empty;
            SelectedSummaryBox.Text = string.Empty;
            TranscriptRows.ItemsSource = null;
            RelinkBtn.Visibility = Visibility.Collapsed;
            TranscriptMetaText.Text = "请选择或新建一场会议";
            #if TALLY_OFFICIAL
            PlayAudioBtn.Visibility = DeleteAudioBtn.Visibility = RetranscribeBtn.Visibility = Visibility.Collapsed;
            #else
            PlayAudioBtn.Visibility = DeleteAudioBtn.Visibility = Visibility.Collapsed;
            #endif
            return;
        }

        var session = _listenEngine.Store.ListSessions(limit: 1, id: sessionId).FirstOrDefault();
        if (session is null) return;
        var lines = _listenEngine.Store.FetchTranscriptLines(sessionId, int.MaxValue);
        var proposals = _listenEngine.Store.ListProposals(meetingId: sessionId, status: "pending", limit: 1);

        SelectedTitleBox.Text = session.WindowTitle;
        SelectedMemoBox.Text = session.NotepadText;
        SelectedSummaryBox.Text = session.SummaryMarkdown;
        TranscriptRows.ItemsSource = lines.Select(l => new TranscriptRow(l)).ToList();
        RelinkBtn.Visibility = _relink?.MeetingId == sessionId ? Visibility.Visible : Visibility.Collapsed;
        TranscriptMetaText.Text = $"共 {lines.Count} 条转写 · {session.StartedAtUtc.LocalDateTime:yyyy-MM-dd HH:mm}";

        var hasAudio = !string.IsNullOrWhiteSpace(session.AudioFilePath);
        PlayAudioBtn.Visibility = DeleteAudioBtn.Visibility = hasAudio ? Visibility.Visible : Visibility.Collapsed;
        #if TALLY_OFFICIAL
        RetranscribeBtn.Visibility = hasAudio && _listenEngine.UseCloudFile ? Visibility.Visible : Visibility.Collapsed;
        #endif

        _initializing = true;
        try { SelectComboTag(HistoryTemplateCombo, session.TemplateId); }
        finally { _initializing = false; }

        if (proposals.Count > 0)
        {
            _pendingProposalId = proposals[0].Id;
            ProposalBannerText.Text = $"有 1 条待审阅的{(proposals[0].Kind == "memo" ? "速记" : "纪要")}修订（来自 {proposals[0].Source}）";
            ProposalBanner.Visibility = Visibility.Visible;
        }

        SwitchHistorySubtab(string.IsNullOrWhiteSpace(session.SummaryMarkdown) ? "memo" : _activeHistorySubtab);
    }

    private void SwitchHistorySubtab(string tab)
    {
        _activeHistorySubtab = tab;
        MemoSubtabPanel.Visibility = tab == "memo" ? Visibility.Visible : Visibility.Collapsed;
        SummarySubtabPanel.Visibility = tab == "summary" ? Visibility.Visible : Visibility.Collapsed;
        TranscriptSubtabPanel.Visibility = tab == "transcript" ? Visibility.Visible : Visibility.Collapsed;
        foreach (var btn in new[] { SubtabMemoBtn, SubtabSummaryBtn, SubtabTranscriptBtn })
        {
            FluidAttachedProps.SetIsActive(btn, string.Equals(btn.Tag?.ToString(), tab, StringComparison.OrdinalIgnoreCase));
        }
    }

    private void OnSubtabClicked(object sender, RoutedEventArgs e)
    {
        if (sender is Button btn && btn.Tag is string tab) SwitchHistorySubtab(tab);
    }

    private void OnHistorySearchChanged(object sender, TextChangedEventArgs e) => RefreshHistoryList();
    private void OnRefreshHistoryClicked(object sender, RoutedEventArgs e) => RefreshHistoryList();

    private void OnHistorySessionSelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (HistorySessionList.SelectedItem is HistorySessionRowItem row)
            LoadSelectedSession(row.Id);
    }

    private void OnNewBlankNoteClicked(object sender, RoutedEventArgs e)
    {
        var id = Guid.NewGuid().ToString();
        var now = DateTimeOffset.UtcNow;
        _listenEngine.Store.SaveSession(new StoredMeetingSession(
            id, now, null, "未命名会议", "TallyMeeting.Windows", "meeting", "", "",
            TemplateId: _settings.Current.DefaultSummaryTemplateId, UpdatedAtUtc: now));
        _selectedSessionId = id;
        _activeHistorySubtab = "memo";
        if (_section == "listen")
        {
            HistorySearchBox.Clear();
            SwitchSection("history");
        }
        else RefreshHistoryList();
        LoadSelectedSession(id);
        HistoryStatusText.Text = "已新建空白会议笔记。";
    }

    #if TALLY_OFFICIAL
    private async void OnImportMediaOrSubtitleClicked(object sender, RoutedEventArgs e)
    #else
    private void OnImportMediaOrSubtitleClicked(object sender, RoutedEventArgs e)
    #endif
    {
        var dialog = new OpenFileDialog
        {
            Title = "导入字幕（.srt / .vtt）或录音文件（.wav）",
            Filter = "字幕或音频|*.srt;*.vtt;*.wav"
        };
        if (dialog.ShowDialog(this) != true) return;
        if (_section == "listen")
        {
            HistorySearchBox.Clear();
            SwitchSection("history");
        }
        var ext = Path.GetExtension(dialog.FileName).ToLowerInvariant();
        var id = Guid.NewGuid().ToString();
        var now = DateTimeOffset.UtcNow;
        var title = Path.GetFileNameWithoutExtension(dialog.FileName);
        if (ext is ".srt" or ".vtt")
        {
            var raw = File.ReadAllText(dialog.FileName);
            var cues = SubtitleParser.Parse(raw);
            _listenEngine.Store.SaveSession(new StoredMeetingSession(
                id, now, now, title, "import.subtitle", "meeting", "", "",
                TemplateId: _settings.Current.DefaultSummaryTemplateId, UpdatedAtUtc: now));
            _listenEngine.Store.ReplaceSessionTranscripts(id, cues.Select(c => (c.SpeakerToken, c.ElapsedSeconds, c.Text)));
            _selectedSessionId = id;
            _activeHistorySubtab = "transcript";
            RefreshHistoryList();
            LoadSelectedSession(id);
            HistoryStatusText.Text = $"已导入字幕「{title}」（{cues.Count} 条），可点击「重新生成」一键出纪要。";
        }
        else if (ext == ".wav")
        {
            var dest = Path.Combine(ListenEngine.RecordingsDirectory(), $"{id}.wav");
            File.Copy(dialog.FileName, dest, overwrite: true);
            _listenEngine.Store.SaveSession(new StoredMeetingSession(
                id, now, now, title, "import.audio", "meeting", "", "",
                TemplateId: _settings.Current.DefaultSummaryTemplateId, AudioFilePath: dest, UpdatedAtUtc: now));
            _selectedSessionId = id;
            RefreshHistoryList();
            LoadSelectedSession(id);
            HistoryStatusText.Text = $"已导入本地音频「{title}」，可在转写页播放回听。";
            SwitchHistorySubtab("transcript");
            #if TALLY_OFFICIAL
            if (_listenEngine.UseCloudFile && _transcribing == null) await RetranscribeAsync(id);
            #endif
        }
    }

    #if TALLY_OFFICIAL
    private async void OnRetranscribeClicked(object sender, RoutedEventArgs e)
    {
        if (_transcribing != null) _transcribing.Cancel();
        else if (_selectedSessionId != null) await RetranscribeAsync(_selectedSessionId);
    }

    private async Task RetranscribeAsync(string id)
    {
        if (_listenEngine.Credits is not { CanUseFile: true } catalog ||
            _listenEngine.CloudApi(c => c.Stt && _listenEngine.Credits?.CanUseFile == true &&
                _listenEngine.Credits.OfflineRate == catalog.OfflineRate) is not { } api) return;
        var session = _listenEngine.Store.ListSessions(limit: 1, id: id).FirstOrDefault();
        if (session == null || id == _listenEngine.PausedSessionId || (_listenEngine.Busy && id == _listenEngine.CurrentSessionId)) return;
        long estimate;
        try
        {
            estimate = CloudWavTranscriber.EstimatedCredits(RecordingSegments.Read(session.AudioFilePath),
                session.AppBundleId == "TallyMeeting.Windows", catalog.OfflineRate);
        }
        catch (Exception ex) when (ex is IOException or InvalidDataException or UnauthorizedAccessException)
        {
            HistoryStatusText.Text = T("wav");
            return;
        }
        var detail = $"{T("retranscribeConfirm")}\n\n≈ {estimate:N0} {T("creditsUnit")} · {catalog.OfflineRate} {SpeechText("rates")}";
        if (MessageBox.Show(this, detail, T("retranscribe"), MessageBoxButton.OKCancel,
                MessageBoxImage.Question, MessageBoxResult.Cancel) != MessageBoxResult.OK || !api.IsCurrent) return;

        using var cancel = _transcribing = new CancellationTokenSource();
        RefreshUpdateUi();
        RetranscribeBtn.SetCurrentValue(ContentControl.ContentProperty, L10nService.Instance["common.cancel"]);
        HistoryStatusText.Text = T("processing");
        var progress = new Progress<int>(value =>
        {
            if (_transcribing == cancel && id == _selectedSessionId) HistoryStatusText.Text = $"{T("processing")} {value}%";
        });
        try
        {
            var lines = await Task.Run(async () =>
            {
                return await CloudWavTranscriber.RunPlaylistAsync(RecordingSegments.Read(session.AudioFilePath),
                    session.AppBundleId == "TallyMeeting.Windows", api, progress, cancel.Token);
            });
            if (!api.IsCurrent || cancel.IsCancellationRequested || id == _listenEngine.PausedSessionId ||
                (_listenEngine.Busy && id == _listenEngine.CurrentSessionId) ||
                _listenEngine.Store.ListSessions(limit: 1, id: id).FirstOrDefault()?.AudioFilePath != session.AudioFilePath) return;
            if (lines.Count == 0) { HistoryStatusText.Text = T("empty"); return; }
            _listenEngine.Store.ReplaceSessionTranscripts(id, lines);
            if (_selectedSessionId == id)
            {
                LoadSelectedSession(id);
                SwitchHistorySubtab("transcript");
                HistoryStatusText.Text = string.Empty;
            }
        }
        catch (OperationCanceledException) when (cancel.IsCancellationRequested) { HistoryStatusText.Text = string.Empty; }
        catch (Exception ex) when (ex is InvalidDataException or EndOfStreamException) { HistoryStatusText.Text = T("wav"); }
        catch (Exception) { HistoryStatusText.Text = T("unavailable"); }
        finally
        {
            RetranscribeBtn.SetCurrentValue(ContentControl.ContentProperty, T("retranscribe"));
            _transcribing = null;
            RefreshUpdateUi();
        }
    }
    #endif

    private void OnSelectedTitleLostFocus(object sender, RoutedEventArgs e)
    {
        if (string.IsNullOrWhiteSpace(_selectedSessionId)) return;
        var title = SelectedTitleBox.Text.Trim();
        if (title.Length == 0) return;
        _listenEngine.Store.UpdateSessionFields(_selectedSessionId, title: title);
        RefreshHistoryList();
    }

    private void OnHistoryTemplateChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_initializing || string.IsNullOrWhiteSpace(_selectedSessionId)) return;
        var tpl = (HistoryTemplateCombo.SelectedItem as ComboBoxItem)?.Tag?.ToString() ?? "auto";
        _listenEngine.Store.UpdateSessionFields(_selectedSessionId, templateId: tpl);
    }

    private void OnSaveSelectedMemoClicked(object sender, RoutedEventArgs e)
    {
        if (string.IsNullOrWhiteSpace(_selectedSessionId)) return;
        try
        {
            _listenEngine.Store.UpdateSessionFields(_selectedSessionId, notepadText: SelectedMemoBox.Text);
            HistoryStatusText.Text = RecordText("saved");
        }
        catch (Exception ex) { HistoryStatusText.Text = RecordText("saveFailed") + " " + ex.Message; }
    }

    private void OnSaveSelectedSummaryClicked(object sender, RoutedEventArgs e)
    {
        if (string.IsNullOrWhiteSpace(_selectedSessionId)) return;
        try
        {
            _listenEngine.Store.UpdateSessionFields(_selectedSessionId, summaryMarkdown: SelectedSummaryBox.Text);
            HistoryStatusText.Text = RecordText("saved");
        }
        catch (Exception ex) { HistoryStatusText.Text = RecordText("saveFailed") + " " + ex.Message; }
    }

    private async void OnRegenerateSummaryClicked(object sender, RoutedEventArgs e)
    {
        if (string.IsNullOrWhiteSpace(_selectedSessionId)) return;
        var tpl = (HistoryTemplateCombo.SelectedItem as ComboBoxItem)?.Tag?.ToString() ?? "auto";
        HistoryStatusText.Text = "正在按所选模板重新生成纪要…";
        RegenSummaryBtn.IsEnabled = false;
        _pendingAdjustments++;
        RefreshUpdateUi();
        try
        {
            var md = await _listenEngine.RegenerateSessionSummaryAsync(_selectedSessionId, tpl);
            SelectedSummaryBox.Text = md;
            SwitchHistorySubtab("summary");
            HistoryStatusText.Text = "已按模板更新会议纪要。";
        }
        catch (Exception ex) { HistoryStatusText.Text = $"生成失败：{ex.Message}"; }
        finally { RegenSummaryBtn.IsEnabled = true; _pendingAdjustments--; RefreshUpdateUi(); }
    }

    private async void OnShorterSummaryClicked(object sender, RoutedEventArgs e) => await AdjustSummaryAsync(SummaryAdjustmentKind.Shorter);
    private async void OnLongerSummaryClicked(object sender, RoutedEventArgs e) => await AdjustSummaryAsync(SummaryAdjustmentKind.Longer);

    private async Task AdjustSummaryAsync(SummaryAdjustmentKind kind)
    {
        if (string.IsNullOrWhiteSpace(_selectedSessionId)) return;
        _pendingAdjustments++;
        RefreshUpdateUi();
        HistoryStatusText.Text = kind == SummaryAdjustmentKind.Shorter ? "正在压缩精简纪要…" : "正在补充详实细节…";
        try
        {
            var md = await _listenEngine.AdjustSessionSummaryAsync(_selectedSessionId, kind);
            SelectedSummaryBox.Text = md;
            HistoryStatusText.Text = "已更新纪要篇幅。";
        }
        catch (Exception ex) { HistoryStatusText.Text = $"调整失败：{ex.Message}"; }
        finally { _pendingAdjustments--; RefreshUpdateUi(); }
    }

    private async void OnTermCorrectClicked(object sender, RoutedEventArgs e)
    {
        if (string.IsNullOrWhiteSpace(_selectedSessionId)) return;
        HistoryStatusText.Text = "正在执行 RFC 6902 保结构术语纠错…";
        TermCorrectBtn.IsEnabled = false;
        _pendingAdjustments++;
        RefreshUpdateUi();
        try
        {
            var count = await _listenEngine.RunTermCorrectionAsync(_selectedSessionId);
            LoadSelectedSession(_selectedSessionId);
            HistoryStatusText.Text = count > 0 ? $"术语纠错完成：共修正 {count} 处。" : "校对完成，未发现需要修改的错词。";
        }
        catch (Exception ex) { HistoryStatusText.Text = $"术语纠错失败：{ex.Message}"; }
        finally { TermCorrectBtn.IsEnabled = true; _pendingAdjustments--; RefreshUpdateUi(); }
    }

    private void OnAskHistoryChatClicked(object sender, RoutedEventArgs e)
    {
        var question = HistoryChatInputBox.Text.Trim();
        SwitchSection("insights");
        InsightInput.Text = question;
        InsightKeyword.Text = question.Length <= 128 ? question : "";
        RunInsights();
        InsightKeyword.Focus();
        InsightKeyword.SelectAll();
    }

    private void OnApplyProposalClicked(object sender, RoutedEventArgs e)
    {
        if (string.IsNullOrWhiteSpace(_pendingProposalId)) return;
        _listenEngine.Store.ResolveProposal(_pendingProposalId, apply: true);
        LoadSelectedSession(_selectedSessionId);
        HistoryStatusText.Text = "已应用修订提案。";
    }

    private void OnDeclineProposalClicked(object sender, RoutedEventArgs e)
    {
        if (string.IsNullOrWhiteSpace(_pendingProposalId)) return;
        _listenEngine.Store.ResolveProposal(_pendingProposalId, apply: false);
        LoadSelectedSession(_selectedSessionId);
        HistoryStatusText.Text = "已拒绝修订提案。";
    }

    private void OnExportSelectedMarkdownClicked(object sender, RoutedEventArgs e)
    {
        if (string.IsNullOrWhiteSpace(_selectedSessionId)) return;
        var path = _listenEngine.TryAutoExportMarkdown(_selectedSessionId);
        HistoryStatusText.Text = path is not null ? $"已导出至 {path}" : "导出失败。";
    }

    private void OnDeleteSelectedSessionClicked(object sender, RoutedEventArgs e)
    {
        if (string.IsNullOrWhiteSpace(_selectedSessionId)) return;
        var deletedId = _selectedSessionId;
        if (deletedId == _listenEngine.PausedSessionId || (_listenEngine.Busy && deletedId == _listenEngine.CurrentSessionId))
        {
            HistoryStatusText.Text = RecordText("endFirst");
            return;
        }
        var title = SelectedTitleBox.Text.Trim();
        _listenEngine.Store.SoftDeleteSession(deletedId);
        _pendingUndoDeletedId = deletedId;
        UndoDeleteLabel.Text = $"已删除「{(title.Length > 0 ? title : "未命名会议")}」";
        UndoDeleteBar.Visibility = Visibility.Visible;
        _selectedSessionId = null;
        RefreshHistoryList();
    }

    private void OnUndoDeleteClicked(object sender, RoutedEventArgs e)
    {
        if (string.IsNullOrWhiteSpace(_pendingUndoDeletedId)) return;
        var id = _pendingUndoDeletedId;
        _pendingUndoDeletedId = null;
        UndoDeleteBar.Visibility = Visibility.Collapsed;
        _listenEngine.Store.RestoreSession(id);
        _selectedSessionId = id;
        RefreshHistoryList();
        LoadSelectedSession(id);
        HistoryStatusText.Text = "已撤销删除并恢复会议。";
    }

    private void OnToggleAudioPlaybackClicked(object sender, RoutedEventArgs e)
    {
        if (string.IsNullOrWhiteSpace(_selectedSessionId)) return;
        if (_isPlayingAudio)
        {
            StopAudioPlayback();
            return;
        }
        var session = _listenEngine.Store.ListSessions(limit: 1, id: _selectedSessionId).FirstOrDefault();
        if (session is null || string.IsNullOrWhiteSpace(session.AudioFilePath)) return;
        try
        {
            var at = (TranscriptRows.SelectedItem as TranscriptRow)?.Line.ElapsedSeconds ?? 0;
            PlaySegment(RecordingSegments.Read(session.AudioFilePath), 0, at);
        }
        catch (Exception ex) { HistoryStatusText.Text = RecordText("playFailed") + " " + ex.Message; }
    }

    private void PlaySegment(IReadOnlyList<string> paths, int index, double position = 0)
    {
        StopAudioPlayback();
        if (index >= paths.Count) return;
        var player = _audioPlayer = new MediaPlayer();
        player.MediaEnded += (_, _) =>
        {
            if (_audioPlayer == player) PlaySegment(paths, index + 1);
        };
        player.MediaFailed += (_, _) =>
        {
            if (_audioPlayer != player) return;
            StopAudioPlayback();
            HistoryStatusText.Text = RecordText("playFailed");
        };
        if (!File.Exists(paths[index]))
        {
            StopAudioPlayback();
            HistoryStatusText.Text = RecordText("playFailed");
            return;
        }
        player.MediaOpened += (_, _) =>
        {
            if (player != _audioPlayer) return;
            if (player.NaturalDuration.HasTimeSpan && position >= player.NaturalDuration.TimeSpan.TotalSeconds && index + 1 < paths.Count)
            {
                PlaySegment(paths, index + 1, position - player.NaturalDuration.TimeSpan.TotalSeconds);
                return;
            }
            player.Position = TimeSpan.FromSeconds(Math.Max(0, position));
            player.Play();
        };
        player.Open(new Uri(paths[index]));
        _isPlayingAudio = true;
        PlayAudioBtn.Content = RecordText("stopPlay") + (paths.Count > 1 ? $" · {index + 1}/{paths.Count}" : "");
    }

    private void StopAudioPlayback()
    {
        if (_audioPlayer is not null)
        {
            _audioPlayer.Stop();
            _audioPlayer.Close();
            _audioPlayer = null;
        }
        _isPlayingAudio = false;
        if (PlayAudioBtn is not null) PlayAudioBtn.Content = RecordText("play");
    }

    private void DeleteOwnedSegments(StoredMeetingSession session, Action clearRecord)
    {
        var others = Notebook.ListSessions(int.MaxValue, includeDeleted: true)
            .Where(s => s.Id != session.Id).Select(s => s.AudioFilePath);
        RecordingSegments.Delete(ListenEngine.RecordingsDirectory(), session.Id, session.AudioFilePath, clearRecord, others);
    }

    private void OnDeleteAudioOnlyClicked(object sender, RoutedEventArgs e)
    {
        if (string.IsNullOrWhiteSpace(_selectedSessionId)) return;
        StopAudioPlayback();
        var session = _listenEngine.Store.ListSessions(limit: 1, id: _selectedSessionId).FirstOrDefault();
        if (session is null) return;
        if (_listenEngine.Busy || MessageBox.Show(this, RecordText("confirmDelete"), RecordText("delete"), MessageBoxButton.YesNo,
                MessageBoxImage.Warning, MessageBoxResult.No) != MessageBoxResult.Yes) return;
        try
        {
            DeleteOwnedSegments(session, () => _listenEngine.Store.UpdateSessionFields(session.Id, audioFilePath: string.Empty));
        }
        catch (Exception ex)
        {
            HistoryStatusText.Text = RecordText("deleteFailed") + " " + ex.Message;
            return;
        }
        LoadSelectedSession(_selectedSessionId);
        RefreshHistoryList();
        HistoryStatusText.Text = RecordText("deleted");
    }
}
