using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using DingPin.Windows.Meeting.Models;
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
    private string? _renderedScope;
    private int _creditsRevision;
    private CancellationTokenSource? _transcribing;
    private static string T(string key) => L10nService.Instance["managed." + key];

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
        _listenEngine.Charged += (scope, model, amount) => Dispatcher.BeginInvoke(() =>
        {
            if (scope != _listenEngine.ConsentScope) return;
            ChargedText.Text = $"{T("charged")} · {ModelLabel(model)}  {amount:N0} {T("creditsUnit")}";
        });
        _listenEngine.UsageChanged += () => Dispatcher.BeginInvoke(() =>
        {
            if (AiPanel.IsVisible && RefreshCreditsBtn.IsEnabled) _ = RefreshCreditsAsync();
        });
        _cloudAccount.StateChanged += () => Dispatcher.BeginInvoke(RefreshAccountUi);
        Closed += (_, _) => _transcribing?.Cancel();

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
            CallAutoCountdownCheck.IsChecked = _settings.Current.CallAutoRecordCountdownEnabled;
            CallAutoStopCheck.IsChecked = _settings.Current.CallAutoStopOnMicRelease;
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
        ListenPanel.Visibility = section == "listen" ? Visibility.Visible : Visibility.Collapsed;
        HistoryPanel.Visibility = section == "history" ? Visibility.Visible : Visibility.Collapsed;
        SpeechPanel.Visibility = section == "speech" ? Visibility.Visible : Visibility.Collapsed;
        AiPanel.Visibility = section == "ai" ? Visibility.Visible : Visibility.Collapsed;
        AccountPanel.Visibility = section == "account" ? Visibility.Visible : Visibility.Collapsed;
        if (section == "ai") _ = RefreshCreditsAsync();

        TasksPanel.Visibility = section == "tasks" ? Visibility.Visible : Visibility.Collapsed;
        if (section == "tasks") OpenFollowUps();
        foreach (var btn in new[] { NavListenBtn, NavHistoryBtn, NavTasksBtn, NavSpeechBtn, NavAiBtn, NavAccountBtn })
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
        var scope = _listenEngine.ConsentScope;
        if (_renderedScope != scope)
        {
            _transcribing?.Cancel();
            CreditsText.Text = string.Empty;
            ChargedText.Text = RecentUsageText.Text = string.Empty;
            RecentUsage.IsExpanded = false;
        }
        _renderedScope = scope;
        var consent = _listenEngine.Consent;
        UseCloudAiCheck.IsChecked = consent.Ai;
        UseCloudSttCheck.IsChecked = consent.Stt;
        if (!consent.Stt) _transcribing?.Cancel();
        RetranscribeBtn.Visibility = consent.Stt && PlayAudioBtn.Visibility == Visibility.Visible ? Visibility.Visible : Visibility.Collapsed;
        UseCloudAiCheck.IsEnabled = UseCloudSttCheck.IsEnabled = scope != null;
        EnableCloudBtn.Visibility = scope != null && (!consent.Ai || !consent.Stt) ? Visibility.Visible : Visibility.Collapsed;
        CreditsRow.Visibility = scope == null ? Visibility.Collapsed : Visibility.Visible;
        RecentUsage.Visibility = ChargedText.Visibility = CreditsRow.Visibility;
        CloudAiTierHintText.Text = isPro ? T("notice") : "本地离线模型与自带 API Key 永久免费；托管 AI 与转写需要 Tally Pro。";
        if (AiPanel.Visibility == Visibility.Visible) _ = RefreshCreditsAsync();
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

        var isLiveQa = string.Equals(_settings.Current.ListenMode, "interview", StringComparison.OrdinalIgnoreCase);

        StartSummaryBtn.IsEnabled = !busy;
        StartLiveQaBtn.IsEnabled = !busy;
        StopListenBtn.Visibility = busy ? Visibility.Visible : Visibility.Collapsed;
        AskNowBtn.Visibility = listening ? Visibility.Visible : Visibility.Collapsed;

        CockpitStateText.Text = busy
            ? (isLiveQa ? "LIVE Q&A" : "RECORDING")
            : "FREE · READY";
        CockpitStateDot.Fill = busy && !isLiveQa ? CockpitRecordingBrush : CockpitReadyBrush;

        ListenStatusText.Text = busy
            ? $"{(isLiveQa ? "实时解答中" : "会议总结录制中")} · {(status.Length > 0 ? status : "正在监听")}"
            : (status.Length > 0 ? status : "尚未开启实时听会，点击上方卡片即可直接开始。");

        var latestCard = snap.LatestCard;
        if (latestCard is not null)
        {
            var body = latestCard.IsStreaming && latestCard.MarkdownAnswer.Length == 0 ? "正在生成实时要点…" : latestCard.MarkdownAnswer;
            var markdown = $"### {latestCard.QuestionSummary}\n\n{body}";
            ListenPreviewHost.Children.Clear();
            ListenPreviewHost.Children.Add(DingPin.Windows.UI.Controls.MarkdownBlockRenderer.Build(markdown, fontSize: 12.5));
        }
        else if (snap.RecentEntries.Count > 0)
        {
            ListenPreviewHost.Children.Clear();
            ListenPreviewText.Text = string.Join("\n", snap.RecentEntries.Select(ListenEngine.FormatEntry));
            ListenPreviewHost.Children.Add(ListenPreviewText);
        }
        else if (!busy)
        {
            ListenPreviewHost.Children.Clear();
            ListenPreviewText.Text = "开始「会议总结」或「实时解答」后，实时转写与 AI 解答要点将自动显示在这里。";
            ListenPreviewHost.Children.Add(ListenPreviewText);
        }
    }

    private void OnStartSummaryClicked(object sender, RoutedEventArgs e) => StartListenMode(isLiveQa: false);
    private void OnStartLiveQaClicked(object sender, RoutedEventArgs e) => StartListenMode(isLiveQa: true);

    private void StartListenMode(bool isLiveQa)
    {
        _settings.Current.ListenMode = isLiveQa ? "interview" : "meeting";
        _settings.Save();
        if (_listenEngine.Busy) return;

        var model = SelectedModel;
        _selectedModelInstalled = model.Installed;
        if (!_selectedModelInstalled && !_listenEngine.Consent.Stt)
        {
            ListenStatusText.Text = "尚未安装本地语音转写模型，请先在「本地语音模型」下载或导入模型。";
            SwitchSection("speech");
            return;
        }

        _ = _listenEngine.StartAsync(
            model,
            _settings.Current.ListenHotwords,
            isLiveQa: isLiveQa,
            microphone: true,
            autoFinish: true);
        RefreshListenUi();
    }

    private void OnStopListenClicked(object sender, RoutedEventArgs e)
    {
        if (_listenEngine.Busy)
            _listenEngine.Stop(summarize: true);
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

    private void OnEnableCloudClicked(object sender, RoutedEventArgs e) => UpdateConsent(new(true, true));

    private void OnCloudToggleChanged(object sender, RoutedEventArgs e) =>
        UpdateConsent(new(UseCloudAiCheck.IsChecked == true, UseCloudSttCheck.IsChecked == true));

    private void OfferCloudOnce()
    {
        if (_renderedScope != null && !_settings.Current.ManagedByAccount.ContainsKey(_renderedScope))
            UpdateConsent(new(true, true));
    }

    private void UpdateConsent(ManagedConsent selected)
    {
        var scope = _renderedScope;
        var current = _listenEngine.Consent;
        var expanding = (selected.Ai && !current.Ai) || (selected.Stt && !current.Stt);
        if (scope != null && scope == _listenEngine.ConsentScope && expanding &&
            MessageBox.Show(this, T("notice"), T("title"), MessageBoxButton.OKCancel,
                MessageBoxImage.Information, MessageBoxResult.Cancel) != MessageBoxResult.OK) selected = current;
        if (scope != null && scope == _listenEngine.ConsentScope)
        {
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
        if (_listenEngine.CloudApi(_ => true) is not { } api) return;
        var revision = ++_creditsRevision;
        RefreshCreditsBtn.IsEnabled = false;
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(10));
        try
        {
            var credits = await api.GetCreditsAsync(timeout.Token);
            if (!api.IsCurrent || revision != _creditsRevision) return;
            var parts = new List<string> { $"{T("credits")} {credits.Remaining:N0} / {credits.Limit:N0}" };
            if (credits.RealtimeRate > 0) parts.Add($"{T("live")} ≈ {credits.Remaining / credits.RealtimeRate} {T("minutes")} ({credits.RealtimeRate}/{T("minutes")})");
            if (credits.OfflineRate > 0) parts.Add($"{T("offline")} ≈ {credits.Remaining / credits.OfflineRate} {T("minutes")} ({credits.OfflineRate}/{T("minutes")})");
            if (credits.FastPrice > 0) parts.Add($"tally-fast ≥ {credits.FastPrice}");
            if (credits.ProPrice > 0) parts.Add($"tally-pro ≥ {credits.ProPrice}");
            if (credits.DailyWarning) parts.Add(T("warning"));
            if (credits.Remaining == 0) parts.Add(T("exhausted"));
            CreditsText.Text = string.Join(" · ", parts);
            await RefreshUsageAsync();
        }
        catch (Exception)
        {
            if (api.IsCurrent && revision == _creditsRevision) CreditsText.Text = T("unavailable");
        }
        finally
        {
            if (revision == _creditsRevision) RefreshCreditsBtn.IsEnabled = true;
        }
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
        RefreshAccountUi();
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
            OfferCloudOnce();
        }
        catch (Exception ex)
        {
            LoginStatusText.Text = ex.Message;
        }
    }

    private async void OnLogoutClicked(object sender, RoutedEventArgs e)
    {
        _listenEngine.Stop(summarize: false);
        _transcribing?.Cancel();
        await _cloudAccount.LogoutAsync();
        RefreshAccountUi();
    }

    private void OnAudioRetentionChanged(object sender, RoutedEventArgs e)
    {
        if (_initializing) return;
        _settings.Current.RetainLocalAudioRecording = RetainAudioCheck.IsChecked == true;
        _settings.Current.AutoExportMarkdownOnSummary = AutoExportMdCheck.IsChecked == true;
        _settings.Current.CallAutoRecordCountdownEnabled = CallAutoCountdownCheck.IsChecked == true;
        _settings.Current.CallAutoStopOnMicRelease = CallAutoStopCheck.IsChecked == true;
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
            OfferCloudOnce();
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
        var query = HistorySearchBox?.Text?.Trim();
        var sessions = _listenEngine.Store.ListSessions(limit: 80, query: string.IsNullOrWhiteSpace(query) ? null : query);
        var items = sessions.Select(s =>
        {
            var folder = string.IsNullOrWhiteSpace(s.FolderPath) ? "" : $" · {s.FolderPath}";
            var audioMark = !string.IsNullOrWhiteSpace(s.AudioFilePath) && File.Exists(s.AudioFilePath) ? " · 音频" : "";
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
        _pendingProposalId = null;
        ProposalBanner.Visibility = Visibility.Collapsed;
        HistoryChatAnswerText.Visibility = Visibility.Collapsed;

        if (string.IsNullOrWhiteSpace(sessionId))
        {
            SelectedTitleBox.Text = string.Empty;
            SelectedMemoBox.Text = string.Empty;
            SelectedSummaryBox.Text = string.Empty;
            TranscriptRows.ItemsSource = null;
            RelinkBtn.Visibility = Visibility.Collapsed;
            TranscriptMetaText.Text = "请选择或新建一场会议";
            PlayAudioBtn.Visibility = DeleteAudioBtn.Visibility = RetranscribeBtn.Visibility = Visibility.Collapsed;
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

        var hasAudio = !string.IsNullOrWhiteSpace(session.AudioFilePath) && File.Exists(session.AudioFilePath);
        PlayAudioBtn.Visibility = DeleteAudioBtn.Visibility = hasAudio ? Visibility.Visible : Visibility.Collapsed;
        RetranscribeBtn.Visibility = hasAudio && _listenEngine.Consent.Stt ? Visibility.Visible : Visibility.Collapsed;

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

    private async void OnImportMediaOrSubtitleClicked(object sender, RoutedEventArgs e)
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
            SwitchHistorySubtab("transcript");
            if (_listenEngine.Consent.Stt && _transcribing == null) await RetranscribeAsync(id);
        }
    }

    private async void OnRetranscribeClicked(object sender, RoutedEventArgs e)
    {
        if (_transcribing != null) _transcribing.Cancel();
        else if (_selectedSessionId != null) await RetranscribeAsync(_selectedSessionId);
    }

    private async Task RetranscribeAsync(string id)
    {
        if (_listenEngine.CloudApi(c => c.Stt) is not { } api) return;
        var session = _listenEngine.Store.ListSessions(limit: 1, id: id).FirstOrDefault();
        if (session == null || (_listenEngine.Busy && id == _listenEngine.CurrentSessionId)) return;
        if (MessageBox.Show(this, T("retranscribeConfirm"), T("retranscribe"), MessageBoxButton.OKCancel,
                MessageBoxImage.Question, MessageBoxResult.Cancel) != MessageBoxResult.OK || !api.IsCurrent) return;

        using var cancel = _transcribing = new CancellationTokenSource();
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
                using var input = File.OpenRead(session.AudioFilePath);
                return await CloudWavTranscriber.RunAsync(input, session.AppBundleId == "TallyMeeting.Windows", api, progress, cancel.Token);
            });
            if (!api.IsCurrent || cancel.IsCancellationRequested ||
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
        _listenEngine.Store.UpdateSessionFields(_selectedSessionId, notepadText: SelectedMemoBox.Text);
        HistoryStatusText.Text = "已保存本场速记。";
    }

    private void OnSaveSelectedSummaryClicked(object sender, RoutedEventArgs e)
    {
        if (string.IsNullOrWhiteSpace(_selectedSessionId)) return;
        _listenEngine.Store.UpdateSessionFields(_selectedSessionId, summaryMarkdown: SelectedSummaryBox.Text);
        HistoryStatusText.Text = "已保存纪要修改。";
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
        if (session is null || string.IsNullOrWhiteSpace(session.AudioFilePath) || !File.Exists(session.AudioFilePath)) return;
        var at = (TranscriptRows.SelectedItem as TranscriptRow)?.Line.ElapsedSeconds ?? 0;
        var player = _audioPlayer = new MediaPlayer();
        player.MediaEnded += (_, _) => { if (player == _audioPlayer) StopAudioPlayback(); };
        player.MediaFailed += (_, _) => { if (player == _audioPlayer) StopAudioPlayback(); };
        player.MediaOpened += (_, _) =>
        {
            if (player != _audioPlayer) return;
            player.Position = TimeSpan.FromSeconds(Math.Max(0, at));
            player.Play();
        };
        player.Open(new Uri(session.AudioFilePath));
        _isPlayingAudio = true;
        PlayAudioBtn.Content = "停止播放";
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
        if (PlayAudioBtn is not null) PlayAudioBtn.Content = "播放录音";
    }

    private void OnDeleteAudioOnlyClicked(object sender, RoutedEventArgs e)
    {
        if (string.IsNullOrWhiteSpace(_selectedSessionId)) return;
        StopAudioPlayback();
        var session = _listenEngine.Store.ListSessions(limit: 1, id: _selectedSessionId).FirstOrDefault();
        if (session is null) return;
        if (!string.IsNullOrWhiteSpace(session.AudioFilePath) && File.Exists(session.AudioFilePath))
        {
            try { File.Delete(session.AudioFilePath); } catch { }
        }
        _listenEngine.Store.UpdateSessionFields(_selectedSessionId, audioFilePath: string.Empty);
        LoadSelectedSession(_selectedSessionId);
        RefreshHistoryList();
        HistoryStatusText.Text = "已仅删除本地录音文件，完整转写与纪要均已保留。";
    }
}
