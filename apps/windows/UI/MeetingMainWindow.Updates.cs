using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Windows;
using DingPin.Windows.Meeting.Services;
using DingPin.Windows.Services;

namespace DingPin.Windows.Meeting.UI;

public partial class MeetingMainWindow
{
    private static readonly Version CurrentVersion = Assembly.GetExecutingAssembly().GetName().Version!;
    private MeetingRelease? _update;
    private string? _installer;
    private CancellationTokenSource? _updateRequest;
    private bool _checking;
    private bool _updateFailed;
    private bool _checked;
    private bool _closed;

    private static bool OfficialUpdates
    {
#if TALLY_OFFICIAL && !TALLY_DEV
        get => true;
#else
        get => false;
#endif
    }

    private bool UpdateBlocked => RequiresLogin || _listenEngine.Busy || _listenEngine.PausedSessionId != null ||
        _pendingAdjustments > 0 || !RegenSummaryBtn.IsEnabled || !TermCorrectBtn.IsEnabled ||
#if TALLY_OFFICIAL
        _transcribing != null ||
#endif
        _audioTest != null || _installing != null;

    private void InitializeUpdates()
    {
        VersionText.Text = "v" + CurrentVersion.ToString(3);
        if (!OfficialUpdates) return;
        UpdateButton.Visibility = AutomaticUpdates.Visibility = Visibility.Visible;
        AutomaticUpdates.IsChecked = _settings.Current.AutomaticUpdateChecks;
        Activated += (_, _) => CheckForUpdatesIfDue();
        Closed += (_, _) =>
        {
            _closed = true;
            _updateRequest?.Cancel();
            if (_installer == null) return;
            try { File.Delete(_installer); }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { Trace.TraceWarning("Meeting installer cleanup deferred."); }
        };
    }

    private void OnAutomaticUpdatesClicked(object sender, RoutedEventArgs e)
    {
        _settings.Current.AutomaticUpdateChecks = AutomaticUpdates.IsChecked == true;
        _settings.Save();
        CheckForUpdatesIfDue();
    }

    private void CheckForUpdatesIfDue()
    {
        if (!OfficialUpdates || !IsLoaded || RequiresLogin || !_settings.Current.AutomaticUpdateChecks || _closed ||
            _update != null || _updateRequest != null || _settings.Current.LastUpdateCheck > DateTimeOffset.UtcNow.AddDays(-1)) return;
        _ = UpdateAsync();
    }

    private void RefreshUpdateUi()
    {
        if (!OfficialUpdates) return;
        var l10n = L10nService.Instance;
        UpdateDot.Visibility = VisibleWhen(_update != null);
        UpdateButton.IsEnabled = !_checking && (_installer == null || !UpdateBlocked) && _updateRequest == null;
        UpdateButton.Content = l10n[_checking ? "update.checking" : _updateRequest != null ? "update.downloading" :
            _installer != null ? "update.install" : _update != null ? "update.download" : "update.check"];
        UpdateStatus.Text = _updateFailed ? l10n["update.failed"] : _installer != null && UpdateBlocked ? l10n["update.busy"] :
            _update != null ? $"{l10n["update.available"]} · {_update.Tag}{Environment.NewLine}{_update.Notes}" :
            _checked && !_checking ? l10n["update.current"] : "";
    }

    private async void OnUpdateClicked(object sender, RoutedEventArgs e) => await UpdateAsync();

    private async Task UpdateAsync()
    {
        if (!OfficialUpdates || RequiresLogin || _closed || _updateRequest != null) return;
        using var request = new CancellationTokenSource(TimeSpan.FromMinutes(10));
        _updateRequest = request;
        _checking = _update == null;
        _updateFailed = false;
        RefreshUpdateUi();
        try
        {
            if (_update == null)
            {
                _settings.Current.LastUpdateCheck = DateTimeOffset.UtcNow;
                _settings.Save();
                _update = await MeetingRelease.CheckAsync(CurrentVersion, request.Token);
                _checked = true;
            }
            else if (_installer == null) _installer = await _update.DownloadAsync(request.Token);
            else if (!UpdateBlocked)
            {
                await _update.VerifyAsync(_installer, request.Token);
                if (_closed || UpdateBlocked) return;
                using var process = Process.Start(new ProcessStartInfo(_installer) { UseShellExecute = true });
                if (process == null) throw new InvalidOperationException();
                _installer = null;
                Close();
            }
        }
        catch (Exception ex) when (ex is not OutOfMemoryException)
        {
            _updateFailed = true;
            _installer = null;
            _update = null;
        }
        finally
        {
            _checking = false;
            _updateRequest = null;
            if (!_closed) RefreshUpdateUi();
        }
    }
}
