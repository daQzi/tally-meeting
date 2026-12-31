using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Windows;
using System.Windows.Controls;
using DingPin.Windows.Meeting.Services;
using DingPin.Windows.Services;

namespace DingPin.Windows.Meeting.UI;

public partial class MeetingMainWindow
{
    private static readonly string CurrentVersion = Assembly.GetExecutingAssembly()
        .GetCustomAttribute<AssemblyInformationalVersionAttribute>()?.InformationalVersion.Split('+')[0]
        ?? Assembly.GetExecutingAssembly().GetName().Version!.ToString(3);
    private MeetingRelease? _update;
    private string? _installer;
    private CancellationTokenSource? _updateRequest;
    private bool _checking, _updateFailed, _checked, _closed, _showLaunchUpdate, _updatesInitialized;
    private DateTimeOffset? _lastCheck;

    private void OnOpenLicenses(object sender, RoutedEventArgs e)
    {
        try
        {
            var file = Path.Combine(AppContext.BaseDirectory, "Tally-Licenses.txt");
            Process.Start(new ProcessStartInfo(file) { UseShellExecute = true });
        }
        catch (Exception error) when (error is System.ComponentModel.Win32Exception or InvalidOperationException or IOException)
        {
            MessageBox.Show(this, L10nService.Instance["legal.unavailable"], Title, MessageBoxButton.OK, MessageBoxImage.Warning);
        }
    }

    private static bool OfficialUpdates
    {
#if TALLY_OFFICIAL && !TALLY_DEV
        get => true;
#else
        get => false;
#endif
    }

    private bool RequiredUpdate => OfficialUpdates && MeetingRelease.RequiresUpdate(CurrentVersion, _settings.Current.MinimumVersion);
    private bool UpdateBlocked => RequiresLogin || _listenEngine.Busy || _listenEngine.PausedSessionId != null ||
        _pendingAdjustments > 0 ||
#if TALLY_OFFICIAL
        _transcribing != null ||
#endif
        _audioTest != null || _installing != null;

    private void InitializeUpdates()
    {
        VersionText.Text = "v" + CurrentVersion;
        if (!OfficialUpdates) return;
        UpdateButton.Visibility = AutomaticUpdates.Visibility = UpdateChannelRow.Visibility = Visibility.Visible;
        AutomaticUpdates.IsChecked = _settings.Current.AutomaticUpdateChecks;
        UpdateChannel.SelectedIndex = _settings.Current.BetaUpdates ? 1 : 0;
        _updatesInitialized = true;
        Loaded += (_, _) => CheckForUpdatesIfDue();
        Activated += (_, _) => CheckForUpdatesIfDue();
        Closed += (_, _) =>
        {
            _closed = true;
            _updateRequest?.Cancel();
            ClearInstaller();
        };
    }

    private void ClearInstaller()
    {
        if (_installer == null) return;
        try { File.Delete(_installer); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { Trace.TraceWarning("Meeting installer cleanup deferred."); }
        _installer = null;
    }

    private void OnAutomaticUpdatesClicked(object sender, RoutedEventArgs e)
    {
        _settings.Current.AutomaticUpdateChecks = AutomaticUpdates.IsChecked == true;
        _settings.Save();
        CheckForUpdatesIfDue();
    }

    private async void OnUpdateChannelChanged(object sender, SelectionChangedEventArgs e)
    {
        if (!_updatesInitialized || RequiredUpdate || _updateRequest != null) return;
        _settings.Current.BetaUpdates = UpdateChannel.SelectedIndex == 1;
        _settings.Save();
        _showLaunchUpdate = false;
        _update = null;
        await UpdateAsync(check: true);
    }

    private void CheckForUpdatesIfDue()
    {
        if (!OfficialUpdates || !IsLoaded || RequiresLogin || (!_settings.Current.AutomaticUpdateChecks && !RequiredUpdate) ||
            _closed || _update != null || _updateRequest != null || _lastCheck > DateTimeOffset.UtcNow.AddDays(-1)) return;
        _ = UpdateAsync(check: true, onLaunch: true);
    }

    private void RefreshUpdateUi()
    {
        if (!_updatesInitialized || _closed) return;
        var l10n = L10nService.Instance;
        var required = RequiredUpdate;
        var blocked = UpdateBlocked;
        var running = _updateRequest != null;
        var show = (required || _showLaunchUpdate) && !blocked;
        var title = _update == null ? "" : $"{l10n["update.available"]} · {_update.Tag}";
        var status = _updateFailed ? l10n["update.failed"] : _checking ? l10n["update.checking"] :
            _update != null && blocked ? l10n["update.busy"] : running ? l10n["update.downloading"] :
            _update == null && _checked ? l10n["update.current"] : "";
        UpdateDot.Visibility = VisibleWhen(_update != null);
        UpdateButton.IsEnabled = !running && (_update == null || !blocked);
        CheckAgain.Visibility = VisibleWhen(_update != null);
        CheckAgain.IsEnabled = !running;
        UpdateButton.Content = l10n[_checking ? "update.checking" : running ? "update.downloading" :
            _installer != null ? "update.now" : _update != null ? "update.download_install" : "update.check"];
        UpdateStatus.Text = string.Join(Environment.NewLine, new[] { title, status, _update?.Notes }.Where(s => !string.IsNullOrEmpty(s)));
        UpdateChannel.IsEnabled = AutomaticUpdates.IsEnabled = !running && !required;
        UpdateProgress.Visibility = DialogProgress.Visibility = VisibleWhen(running);
        UpdateProgress.IsIndeterminate = DialogProgress.IsIndeterminate = _checking;
        UpdateDialog.Visibility = VisibleWhen(show);
        Sidebar.IsEnabled = WorkspaceHeader.IsEnabled = MainContent.IsEnabled = !show && !RequiresLogin;
        DialogTitle.Text = required ? l10n["update.required_title"] : title;
        DialogStatus.Text = string.Join(Environment.NewLine, new[] { required ? title : "", status, _update?.Notes }.Where(s => !string.IsNullOrEmpty(s)));
        DialogInstall.Visibility = VisibleWhen(_update != null);
        DialogRetry.Visibility = DialogQuit.Visibility = VisibleWhen(required);
        DialogLater.Visibility = VisibleWhen(!required);
        DialogInstall.IsEnabled = DialogRetry.IsEnabled = DialogQuit.IsEnabled = DialogLater.IsEnabled = !running;
    }

    private void OnUpdateLater(object sender, RoutedEventArgs e)
    {
        if (RequiredUpdate) return;
        _showLaunchUpdate = false;
        RefreshUpdateUi();
    }

    private void OnUpdateQuit(object sender, RoutedEventArgs e)
    {
        if (!UpdateBlocked) Close();
    }

    private async void OnUpdateClicked(object sender, RoutedEventArgs e) => await UpdateAsync(check: _update == null || sender == DialogRetry || sender == CheckAgain);

    private async Task UpdateAsync(bool check, bool onLaunch = false)
    {
        if (!OfficialUpdates || RequiresLogin || _closed || _updateRequest != null) return;
        if (!check && UpdateBlocked) { RefreshUpdateUi(); return; }
        using var request = new CancellationTokenSource(check ? TimeSpan.FromSeconds(30) : TimeSpan.FromMinutes(15));
        _updateRequest = request;
        _checking = check;
        _updateFailed = false;
        UpdateProgress.Value = DialogProgress.Value = 0;
        RefreshUpdateUi();
        try
        {
            if (check)
            {
                ClearInstaller();
                _lastCheck = DateTimeOffset.UtcNow;
                var release = await MeetingRelease.CheckAsync(CurrentVersion, _settings.Current.BetaUpdates, request.Token);
                if (_closed) return;
                _checked = true;
                _update = release;
                _settings.Current.MinimumVersion = release?.Minimum;
                _settings.Save();
                _showLaunchUpdate = onLaunch && release != null;
            }
            else if (_update is { } update)
            {
                var progress = new Progress<int>(value =>
                {
                    if (!_closed && _updateRequest == request) UpdateProgress.Value = DialogProgress.Value = value;
                });
                _installer ??= await update.DownloadAsync(request.Token, progress);
                if (_closed) { ClearInstaller(); return; }
                if (await update.TryInstallAsync(_installer, () => _closed || UpdateBlocked, path =>
                {
                    using var process = Process.Start(new ProcessStartInfo(path) { UseShellExecute = true });
                    if (process == null) throw new InvalidOperationException();
                }, request.Token))
                {
                    _installer = null;
                    Close();
                }
            }
        }
        catch (Exception ex) when (ex is not OutOfMemoryException)
        {
            _updateFailed = true;
            ClearInstaller();
        }
        finally
        {
            _checking = false;
            _updateRequest = null;
            RefreshUpdateUi();
        }
    }
}
