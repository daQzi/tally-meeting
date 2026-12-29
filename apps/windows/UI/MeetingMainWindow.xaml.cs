using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using DingPin.Windows.Meeting.Services;
using DingPin.Windows.Models;
using DingPin.Windows.Services;
using DingPin.Windows.UI.Styles;
using Microsoft.Win32;

namespace DingPin.Windows.Meeting.UI;

public partial class MeetingMainWindow : Window
{
    private readonly MeetingSettingsStore _settings;
    private readonly DpapiSecretStore _secrets;
    private readonly CloudAccountService _cloudAccount;
    private readonly ListenEngine _listenEngine;

    private static readonly SolidColorBrush CockpitReadyBrush = CreateFrozenBrush(0x22, 0xC5, 0x5E);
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
    private bool _isRegister;
    private bool _initializing = true;
    private string? _selectedSessionId;
    private string _activeHistorySubtab = "summary";
    private string? _pendingUndoDeletedId;
    private string? _pendingProposalId;
    private MediaPlayer? _audioPlayer;
    private bool _isPlayingAudio;
    private string? _recentId;
    private string? _renderedAnswer;
    private bool _closePending;
    private static string T(string key) => L10nService.Instance["record." + key];

    private sealed record HistorySessionRowItem(string Id, string Title, string MetaLine);

    private LocalSpeechModel SelectedModel =>
        ListenModelCombo.SelectedIndex == 1 ? LocalSpeechModel.SenseVoice : LocalSpeechModel.Qwen;

    private void RefreshModelInstalledCache() => _selectedModelInstalled = SelectedModel.Installed;

    public MeetingMainWindow(
        MeetingSettingsStore settings,
        DpapiSecretStore secrets,
        CloudAccountService cloudAccount,
        ListenEngine listenEngine)
    {
        InitializeComponent();
        _settings = settings;
        _secrets = secrets;
        _cloudAccount = cloudAccount;
        _listenEngine = listenEngine;

        _listenEngine.StateChanged += () => Dispatcher.BeginInvoke(RefreshListenUi);
        _listenEngine.HistoryChanged += () => Dispatcher.BeginInvoke(RefreshHistoryList);
        _cloudAccount.StateChanged += () => Dispatcher.BeginInvoke(RefreshAccountUi);

        SourceInitialized += (_, _) =>
        {
            DwmThemeHelper.ApplyWindowTheme(this, ThemeService.Instance.IsCurrentlyDark);
            ApplyStealthWindowAttribute();
        };
        ThemeService.Instance.ThemeApplied += isDark =>
            Dispatcher.BeginInvoke(() => DwmThemeHelper.ApplyWindowTheme(this, isDark));

        PopulateInitialControls();
        RefreshModelInstalledCache();
        SwitchSection("listen");
        RefreshRecent();
        Closing += (_, e) =>
        {
            if (!_listenEngine.Busy) { StopAudioPlayback(); return; }
            e.Cancel = true;
            if (_closePending || MessageBox.Show(this, T("close"), Title, MessageBoxButton.YesNo, MessageBoxImage.Question, MessageBoxResult.No) != MessageBoxResult.Yes) return;
            _closePending = true;
            _listenEngine.Stop(summarize: false);
            RefreshListenUi();
        };
        RefreshAccountUi();
        RefreshListenUi();
    }

    private void PopulateInitialControls()
    {
        _initializing = true;
        try
        {
            StealthToggleCheck.IsChecked = _settings.Current.StealthInScreenShare;
            UpdateHeaderStealthBadge();
            ListenModelCombo.SelectedIndex = _settings.Current.ListenModel == LocalSpeechModel.SenseVoice.Id ? 1 : 0;
            HotwordsBox.Text = _settings.Current.ListenHotwords;
            RetainAudioCheck.IsChecked = _settings.Current.RetainLocalAudioRecording;
            AutoExportMdCheck.IsChecked = _settings.Current.AutoExportMarkdownOnSummary;
            IncludeMicCheck.IsChecked = _settings.Current.IncludeMicrophone;
            SelfSpeakerNameBox.Text = _settings.Current.SelfSpeakerDisplayName;
            UseCloudAiCheck.IsChecked = _settings.Current.UseTallyCloudManagedAi;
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
        ListenPanel.Visibility = section == "listen" ? Visibility.Visible : Visibility.Collapsed;
        HistoryPanel.Visibility = section == "history" ? Visibility.Visible : Visibility.Collapsed;
        SpeechPanel.Visibility = section == "speech" ? Visibility.Visible : Visibility.Collapsed;
        AiPanel.Visibility = section == "ai" ? Visibility.Visible : Visibility.Collapsed;
        AccountPanel.Visibility = section == "account" ? Visibility.Visible : Visibility.Collapsed;

        foreach (var btn in new[] { NavListenBtn, NavHistoryBtn, NavSpeechBtn, NavAiBtn, NavAccountBtn })
        {
            var active = string.Equals(btn.Tag?.ToString(), section, StringComparison.OrdinalIgnoreCase);
            FluidAttachedProps.SetIsActive(btn, active);
        }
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
        if (sender is Button btn && btn.Tag is string tag)
            SwitchSection(tag);
    }

    private void ApplyStealthWindowAttribute()
    {
        DwmThemeHelper.SetExcludeFromCapture(this, _settings.Current.StealthInScreenShare);
    }

    private void UpdateHeaderStealthBadge()
    {
        var on = _settings.Current.StealthInScreenShare;
        HeaderStealthBtn.Content = on ? "隐身开" : "隐身关";
        FluidAttachedProps.SetIsActive(HeaderStealthBtn, on);
    }

    private void OnHeaderStealthToggleClicked(object sender, RoutedEventArgs e)
    {
        var next = !_settings.Current.StealthInScreenShare;
        _settings.Current.StealthInScreenShare = next;
        _settings.Save();
        _initializing = true;
        try
        {
            StealthToggleCheck.IsChecked = next;
        }
        finally
        {
            _initializing = false;
        }
        UpdateHeaderStealthBadge();
        ApplyStealthWindowAttribute();
    }

    private void OnStealthChanged(object sender, RoutedEventArgs e)
    {
        if (_initializing) return;
        _settings.Current.StealthInScreenShare = StealthToggleCheck.IsChecked == true;
        _settings.Save();
        UpdateHeaderStealthBadge();
        ApplyStealthWindowAttribute();
    }

    private void RefreshAccountUi()
    {
        var showGate = _cloudAccount.RequiresLoginGate;
        CloudLoginGate.Visibility = showGate ? Visibility.Visible : Visibility.Collapsed;
        TopNavigationBar.IsEnabled = !showGate;
        MainContent.IsEnabled = !showGate;

        var name = _cloudAccount.User?.DisplayName ?? _cloudAccount.User?.Identifier ?? "未登录";
        AccountTitleText.Text = _cloudAccount.IsAuthenticated ? name : "本地离线模式（未登录云端）";
        LogoutAccountBtn.Visibility = _cloudAccount.IsAuthenticated ? Visibility.Visible : Visibility.Collapsed;
        RedeemProRow.Visibility = _cloudAccount.IsFeatureEnabled && _cloudAccount.IsAuthenticated ? Visibility.Visible : Visibility.Collapsed;

        var isPro = _cloudAccount.IsFeatureEnabled && _cloudAccount.IsAuthenticated && _cloudAccount.IsPro;
        AccountPlanBadgeText.Text = isPro
            ? (string.IsNullOrWhiteSpace(_cloudAccount.PlanExpiresAtText)
                ? "TALLY PRO · 含云端 AI/STT"
                : $"TALLY PRO · 至 {_cloudAccount.PlanExpiresAtText}")
            : "FREE · 本地/BYOK 永久免费";
        CloudAiTierHintText.Text = isPro
            ? "当前账号已激活 Tally Pro，开启上方开关即可直连官方托管 AI（无需第三方 API Key）。"
            : "本地离线模型与自带 API Key 永久免费；当前为 Free，开启托管开关时会自动回退到下方自有模型配置。";
    }

    private void RefreshListenUi()
    {
        var installing = _installing is not null;
        var ready = _selectedModelInstalled;
        var snap = _listenEngine.PreviewSnapshot(maxRecentEntries: 10);
        var busy = snap.Busy;
        var listening = snap.IsListening;
        var status = snap.Status;

        HotwordsRow.Visibility = SelectedModel == LocalSpeechModel.Qwen ? Visibility.Visible : Visibility.Collapsed;
        HotwordsBox.IsEnabled = ListenModelCombo.IsEnabled = !busy && !installing;
        DownloadModelBtn.Visibility = ImportModelBtn.Visibility = ready && !installing ? Visibility.Collapsed : Visibility.Visible;
        DownloadModelBtn.Content = installing ? "取消安装" : "下载模型";
        ModelStatusText.Text = !string.IsNullOrEmpty(_installStatus)
            ? _installStatus
            : ready ? "模型已就绪，可直接开始听会。" : "尚未下载模型，请先下载或导入本地 ONNX 模型包。";

        var paused = _listenEngine.PausedSessionId is not null;
        var stopping = _listenEngine.Stopping;
        var card = snap.LatestCard;
        var generating = card?.IsStreaming == true;
        if (_closePending && !busy) { Dispatcher.BeginInvoke(Close); return; }
        StartSummaryBtn.IsEnabled = !busy && !installing;
        StartSummaryBtn.Content = T(paused ? "resume" : "new");
        StartLiveQaBtn.IsEnabled = !busy && !paused && !installing;
        IncludeMicCheck.IsEnabled = !busy;
        IncludeMicCheck.Content = T("mic");
        ResumeRecentBtn.Content = ResumeSelectedBtn.Content = T("append");
        ResumeRecentBtn.Visibility = _recentId != null && !busy && !paused ? Visibility.Visible : Visibility.Collapsed;
        ResumeSelectedBtn.IsEnabled = !busy && !paused && !installing;
        ResumeRecentBtn.IsEnabled = !installing;
        PlayAudioBtn.IsEnabled = DeleteAudioBtn.IsEnabled = !busy;
        PlayAudioBtn.Content = T(_isPlayingAudio ? "stopPlay" : "play");
        DeleteAudioBtn.Content = T("delete");
        PauseListenBtn.Content = T("pause");
        PauseListenBtn.Visibility = listening ? Visibility.Visible : Visibility.Collapsed;
        PauseListenBtn.IsEnabled = !stopping;
        StopListenBtn.Content = T(listening || paused ? "end" : "cancel");
        StopListenBtn.Visibility = listening || paused || (busy && !generating) ? Visibility.Visible : Visibility.Collapsed;
        StopListenBtn.IsEnabled = !stopping && (!paused || !busy);
        AskNowBtn.Visibility = listening ? Visibility.Visible : Visibility.Collapsed;
        AskNowBtn.IsEnabled = !generating && !stopping;
        CockpitStateText.Text = listening ? "RECORDING" : paused ? T("paused") : busy ? T("working") : "FREE · READY";
        CockpitStateDot.Fill = listening ? CockpitRecordingBrush : CockpitReadyBrush;
        ListenStatusText.Text = !listening && generating ? T("working") : status.Length > 0 ? status : T("ready");

        var transcript = snap.RecentEntries.Count == 0 ? T("captions") : string.Join("\n", snap.RecentEntries.Select(ListenEngine.FormatEntry));
        if (ListenPreviewText.Text != transcript)
        {
            var follow = TranscriptPreviewScroll.ScrollableHeight - TranscriptPreviewScroll.VerticalOffset < 2;
            ListenPreviewText.Text = transcript;
            if (follow) TranscriptPreviewScroll.ScrollToBottom();
        }
        AnswerExpander.Visibility = card is null ? Visibility.Collapsed : Visibility.Visible;
        AnswerExpander.Header = T("answer");
        var markdown = card is null ? null : $"### {card.QuestionSummary}\n\n{(generating ? T("working") : card.MarkdownAnswer)}";
        if (markdown != _renderedAnswer)
        {
            _renderedAnswer = markdown;
            AnswerHost.Children.Clear();
            if (markdown is not null) AnswerHost.Children.Add(DingPin.Windows.UI.Controls.MarkdownBlockRenderer.Build(markdown, fontSize: 12.5));
        }
    }

    private void RefreshRecent()
    {
        var recent = _listenEngine.Store.ListSessions(limit: 1).FirstOrDefault();
        _recentId = recent?.Id;
        RecentTitleText.Text = recent is null ? "" : $"{T("recent")} · {recent.WindowTitle}";
        RecentTitleText.ToolTip = RecentTitleText.Text;
        System.Windows.Automation.AutomationProperties.SetName(ResumeRecentBtn, T("append") + " " + recent?.WindowTitle);
        RefreshListenUi();
    }

    private void OnStartSummaryClicked(object sender, RoutedEventArgs e) => StartListenMode(false, _listenEngine.PausedSessionId);
    private void OnStartLiveQaClicked(object sender, RoutedEventArgs e) => StartListenMode(true);
    private void OnPauseClicked(object sender, RoutedEventArgs e) => _listenEngine.Stop(summarize: false, pause: true);
    private void OnResumeClicked(object sender, RoutedEventArgs e)
    {
        var id = sender == ResumeRecentBtn ? _recentId : _selectedSessionId;
        if (id != null) StartListenMode(false, id);
    }

    private void StartListenMode(bool isLiveQa, string? resumeId = null)
    {
        if (_listenEngine.Busy || _cloudAccount.RequiresLoginGate || _installing is not null) return;
        if (resumeId is not null)
            isLiveQa = _listenEngine.Store.ListSessions(limit: 1, id: resumeId).FirstOrDefault()?.ModeId == "interview";
        _settings.Current.ListenMode = isLiveQa ? "interview" : "meeting";
        _settings.Save();
        StopAudioPlayback();
        SwitchSection("listen");

        var model = SelectedModel;
        _selectedModelInstalled = model.Installed;
        if (!_selectedModelInstalled)
        {
            ListenStatusText.Text = "尚未安装本地语音转写模型，请先在「本地语音模型」下载或导入模型。";
            SwitchSection("speech");
            return;
        }

        _ = _listenEngine.StartAsync(
            model,
            _settings.Current.ListenHotwords,
            isLiveQa: isLiveQa,
            microphone: _settings.Current.IncludeMicrophone,
            autoFinish: true,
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
            catch (Exception ex) { ListenStatusText.Text = T("failed") + " " + ex.Message; }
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

    private void OnAiCloudToggleChanged(object sender, RoutedEventArgs e)
    {
        if (_initializing) return;
        _settings.Current.UseTallyCloudManagedAi = UseCloudAiCheck.IsChecked == true;
        _settings.Save();
    }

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
        RefreshListenUi();
        _settings.Save();
    }

    private void OnLoginModeChanged(object sender, RoutedEventArgs e)
    {
        if (LoginConfirmRow is null || LoginSubmitBtn is null) return;
        _isRegister = LoginRegisterRadio.IsChecked == true;
        LoginConfirmRow.Visibility = _isRegister ? Visibility.Visible : Visibility.Collapsed;
        LoginSubmitBtn.Content = _isRegister ? "注册并登录" : "登录并进入工作台";
        LoginStatusText.Text = string.Empty;
    }

    private async void OnSubmitLoginClicked(object sender, RoutedEventArgs e)
    {
        if (_isRegister && LoginConfirmBox.Password != LoginPasswordBox.Password)
        {
            LoginStatusText.Text = "两次输入的密码不一致。";
            return;
        }
        LoginStatusText.Text = _isRegister ? "正在注册账号…" : "正在登录…";
        try
        {
            if (_isRegister)
                await _cloudAccount.RegisterWithPasswordAsync(LoginUserBox.Text, LoginPasswordBox.Password);
            else
                await _cloudAccount.LoginWithPasswordAsync(LoginUserBox.Text, LoginPasswordBox.Password);
            LoginStatusText.Text = string.Empty;
            RefreshAccountUi();
        }
        catch (Exception ex)
        {
            LoginStatusText.Text = ex.Message;
        }
    }

    private async void OnLogoutClicked(object sender, RoutedEventArgs e)
    {
        await _cloudAccount.LogoutAsync();
        RefreshAccountUi();
    }

    private void OnAudioRetentionChanged(object sender, RoutedEventArgs e)
    {
        if (_initializing) return;
        _settings.Current.RetainLocalAudioRecording = RetainAudioCheck.IsChecked == true;
        _settings.Current.AutoExportMarkdownOnSummary = AutoExportMdCheck.IsChecked == true;
        _settings.Current.IncludeMicrophone = IncludeMicCheck.IsChecked == true;
        _settings.Save();
    }

    private void OnSaveSelfSpeakerClicked(object sender, RoutedEventArgs e)
    {
        _settings.Current.SelfSpeakerDisplayName = SelfSpeakerNameBox.Text.Trim();
        _settings.Save();
        _installStatus = "已保存发言人姓名。";
        RefreshListenUi();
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
            RefreshAccountUi();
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
        HistoryChatAnswerText.Visibility = Visibility.Collapsed;

        if (string.IsNullOrWhiteSpace(sessionId))
        {
            SelectedTitleBox.Text = string.Empty;
            SelectedMemoBox.Text = string.Empty;
            SelectedSummaryBox.Text = string.Empty;
            SelectedTranscriptBox.Text = string.Empty;
            TranscriptMetaText.Text = "请选择或新建一场会议";
            PlayAudioBtn.Visibility = DeleteAudioBtn.Visibility = Visibility.Collapsed;
            return;
        }

        var session = _listenEngine.Store.ListSessions(limit: 1, id: sessionId).FirstOrDefault();
        if (session is null) return;
        var lines = _listenEngine.Store.FetchTranscriptLines(sessionId, limit: 1000);
        var proposals = _listenEngine.Store.ListProposals(meetingId: sessionId, status: "pending", limit: 1);

        SelectedTitleBox.Text = session.WindowTitle;
        SelectedMemoBox.Text = session.NotepadText;
        SelectedSummaryBox.Text = session.SummaryMarkdown;
        SelectedTranscriptBox.Text = lines.Count == 0
            ? "（该会议暂无转写条目）"
            : string.Join("\n", lines.Select(l => $"[{TimeSpan.FromSeconds(l.ElapsedSeconds):mm\\:ss}] {l.DisplaySpeaker}: {l.Content}"));
        TranscriptMetaText.Text = $"共 {lines.Count} 条转写 · {session.StartedAtUtc.LocalDateTime:yyyy-MM-dd HH:mm}";

        var hasAudio = !string.IsNullOrWhiteSpace(session.AudioFilePath);
        PlayAudioBtn.Visibility = DeleteAudioBtn.Visibility = hasAudio ? Visibility.Visible : Visibility.Collapsed;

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
        RefreshHistoryList();
        LoadSelectedSession(id);
        HistoryStatusText.Text = "已新建空白会议笔记。";
    }

    private void OnImportMediaOrSubtitleClicked(object sender, RoutedEventArgs e)
    {
        var dialog = new OpenFileDialog
        {
            Title = "导入字幕（.srt / .vtt）或录音文件（.wav）",
            Filter = "字幕或音频|*.srt;*.vtt;*.wav"
        };
        if (dialog.ShowDialog(this) != true) return;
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
        }
    }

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
            HistoryStatusText.Text = T("saved");
        }
        catch (Exception ex) { HistoryStatusText.Text = T("saveFailed") + " " + ex.Message; }
    }

    private void OnSaveSelectedSummaryClicked(object sender, RoutedEventArgs e)
    {
        if (string.IsNullOrWhiteSpace(_selectedSessionId)) return;
        try
        {
            _listenEngine.Store.UpdateSessionFields(_selectedSessionId, summaryMarkdown: SelectedSummaryBox.Text);
            HistoryStatusText.Text = T("saved");
        }
        catch (Exception ex) { HistoryStatusText.Text = T("saveFailed") + " " + ex.Message; }
    }

    private async void OnRegenerateSummaryClicked(object sender, RoutedEventArgs e)
    {
        if (string.IsNullOrWhiteSpace(_selectedSessionId)) return;
        var tpl = (HistoryTemplateCombo.SelectedItem as ComboBoxItem)?.Tag?.ToString() ?? "auto";
        HistoryStatusText.Text = "正在按所选模板重新生成纪要…";
        RegenSummaryBtn.IsEnabled = false;
        try
        {
            var md = await _listenEngine.RegenerateSessionSummaryAsync(_selectedSessionId, tpl);
            SelectedSummaryBox.Text = md;
            SwitchHistorySubtab("summary");
            HistoryStatusText.Text = "已按模板更新会议纪要。";
        }
        catch (Exception ex) { HistoryStatusText.Text = $"生成失败：{ex.Message}"; }
        finally { RegenSummaryBtn.IsEnabled = true; }
    }

    private async void OnShorterSummaryClicked(object sender, RoutedEventArgs e) => await AdjustSummaryAsync(SummaryAdjustmentKind.Shorter);
    private async void OnLongerSummaryClicked(object sender, RoutedEventArgs e) => await AdjustSummaryAsync(SummaryAdjustmentKind.Longer);

    private async Task AdjustSummaryAsync(SummaryAdjustmentKind kind)
    {
        if (string.IsNullOrWhiteSpace(_selectedSessionId)) return;
        HistoryStatusText.Text = kind == SummaryAdjustmentKind.Shorter ? "正在压缩精简纪要…" : "正在补充详实细节…";
        try
        {
            var md = await _listenEngine.AdjustSessionSummaryAsync(_selectedSessionId, kind);
            SelectedSummaryBox.Text = md;
            HistoryStatusText.Text = "已更新纪要篇幅。";
        }
        catch (Exception ex) { HistoryStatusText.Text = $"调整失败：{ex.Message}"; }
    }

    private async void OnTermCorrectClicked(object sender, RoutedEventArgs e)
    {
        if (string.IsNullOrWhiteSpace(_selectedSessionId)) return;
        HistoryStatusText.Text = "正在执行 RFC 6902 保结构术语纠错…";
        TermCorrectBtn.IsEnabled = false;
        try
        {
            var count = await _listenEngine.RunTermCorrectionAsync(_selectedSessionId);
            LoadSelectedSession(_selectedSessionId);
            HistoryStatusText.Text = count > 0 ? $"术语纠错完成：共修正 {count} 处。" : "校对完成，未发现需要修改的错词。";
        }
        catch (Exception ex) { HistoryStatusText.Text = $"术语纠错失败：{ex.Message}"; }
        finally { TermCorrectBtn.IsEnabled = true; }
    }

    private async void OnAskHistoryChatClicked(object sender, RoutedEventArgs e)
    {
        if (string.IsNullOrWhiteSpace(_selectedSessionId)) return;
        var q = HistoryChatInputBox.Text.Trim();
        if (q.Length == 0) return;
        HistoryChatInputBox.Clear();
        HistoryChatAnswerText.Text = "正在检索本场与往期记录…";
        HistoryChatAnswerText.Visibility = Visibility.Visible;
        try
        {
            var ans = await _listenEngine.AskAboutHistorySessionAsync(_selectedSessionId, q);
            HistoryChatAnswerText.Text = ans;
        }
        catch (Exception ex) { HistoryChatAnswerText.Text = $"提问失败：{ex.Message}"; }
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
            HistoryStatusText.Text = T("endFirst");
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
        try { PlaySegment(RecordingSegments.Read(session.AudioFilePath), 0); }
        catch (Exception ex) { HistoryStatusText.Text = T("playFailed") + " " + ex.Message; }
    }

    private void PlaySegment(IReadOnlyList<string> paths, int index)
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
            HistoryStatusText.Text = T("playFailed");
        };
        if (!File.Exists(paths[index]))
        {
            StopAudioPlayback();
            HistoryStatusText.Text = T("playFailed");
            return;
        }
        player.Open(new Uri(paths[index]));
        player.Play();
        _isPlayingAudio = true;
        PlayAudioBtn.Content = T("stopPlay") + (paths.Count > 1 ? $" · {index + 1}/{paths.Count}" : "");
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
        if (PlayAudioBtn is not null) PlayAudioBtn.Content = T("play");
    }

    private void OnDeleteAudioOnlyClicked(object sender, RoutedEventArgs e)
    {
        if (string.IsNullOrWhiteSpace(_selectedSessionId)) return;
        StopAudioPlayback();
        var session = _listenEngine.Store.ListSessions(limit: 1, id: _selectedSessionId).FirstOrDefault();
        if (session is null) return;
        if (_listenEngine.Busy || MessageBox.Show(this, T("confirmDelete"), T("delete"), MessageBoxButton.YesNo,
                MessageBoxImage.Warning, MessageBoxResult.No) != MessageBoxResult.Yes) return;
        try
        {
            RecordingSegments.Delete(ListenEngine.RecordingsDirectory(), session.Id, session.AudioFilePath,
                () => _listenEngine.Store.UpdateSessionFields(session.Id, audioFilePath: string.Empty));
        }
        catch (Exception ex)
        {
            HistoryStatusText.Text = T("deleteFailed") + " " + ex.Message;
            return;
        }
        LoadSelectedSession(_selectedSessionId);
        RefreshHistoryList();
        HistoryStatusText.Text = T("deleted");
    }
}
