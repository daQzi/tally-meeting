using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Input;
using DingPin.Windows.Services;
using Microsoft.Win32;

namespace DingPin.Windows.Meeting.UI;

public partial class MeetingMainWindow
{
    private readonly List<InsightHit> _checkedHits = new();
    private CancellationTokenSource? _pendingQuestion;
    private string? _insightOwner;
    private bool _updatingInsights;
    private DateOnly _week;
    private string _reportPreview = "";
    private static string I(string key) => L10nService.Instance["insights." + key];
    private static string HitCaption(InsightHit hit)
    {
        var stamp = hit.ElapsedSeconds is { } seconds ? $"{(int)seconds / 60:00}:{(int)seconds % 60:00}" : "";
        var kind = hit.Kind switch { "note" => "memo", "title" => "heading", _ => hit.Kind };
        return $"{hit.StartedAtUtc.LocalDateTime:g} · {hit.WindowTitle} · {I(kind)} {stamp}";
    }

    private void OpenInsights()
    {
        _updatingInsights = true;
        try
        {
            _week = DateOnly.FromDateTime(DateTime.Today);
            InsightMode.ItemsSource = new[] { "ask", "decisions", "weekReport" }.Select(k => new Choice(k, I(k))).ToArray();
            var meetings = Notebook.ListSessions(int.MaxValue);
            InsightProject.ItemsSource = meetings.Select(s => s.FolderPath).Where(s => s.Length > 0).Distinct().Order()
                .Select(s => new Choice(s,s)).Prepend(new Choice("", F("project") + " · " + F("all"))).ToArray();
            InsightSeries.ItemsSource = meetings.Select(s => Notebook.FollowUpContext(s.Id).Series).Where(s => s.Length > 0).Distinct().Order()
                .Select(s => new Choice(s,s)).Prepend(new Choice("", I("allSeries"))).ToArray();
            InsightProject.SelectedIndex = InsightSeries.SelectedIndex = InsightMode.SelectedIndex = 0;
            InsightFrom.SelectedDate = InsightThrough.SelectedDate = null;
            InsightKeyword.Clear();
            InsightInput.Clear();
        }
        finally { _updatingInsights = false; }
        RunInsights();
    }

    private void OnClearInsights(object sender, RoutedEventArgs e) => OpenInsights();
    private void OnInsightScope(object sender, SelectionChangedEventArgs e)
    {
        if (!_initializing && !_updatingInsights) RunInsights();
    }
    private void OnInsightCriteria(object sender, RoutedEventArgs e)
    {
        if (_initializing || _updatingInsights) return;
        ResetHits();
        if (sender is DatePicker) RunInsights();
    }
    private void OnInsightKey(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Enter) { e.Handled = true; RunInsights(); }
    }
    private void OnInsightSearch(object sender, RoutedEventArgs e) => RunInsights();
    private void OnQuestionChanged(object sender, TextChangedEventArgs e)
    {
        if (!_initializing && !_updatingInsights) CancelInsight();
    }
    private void OnCancelQuestion(object sender, RoutedEventArgs e) => CancelInsight();
    private void CancelInsight()
    {
        _pendingQuestion?.Cancel();
        _pendingQuestion = null;
        InsightAnswer.Children.Clear();
        InsightStatus.Text = "";
        RefreshSend();
    }
    private void RefreshSend()
    {
        InsightSend.Content = $"{I("send")} · {I("selected")} {_checkedHits.Count}/{InsightQuestion.Limit}";
        InsightSend.IsEnabled = _pendingQuestion == null && _checkedHits.Count > 0 && !string.IsNullOrWhiteSpace(InsightInput.Text);
        InsightCancel.Visibility = _pendingQuestion == null ? Visibility.Collapsed : Visibility.Visible;
    }
    private void ResetHits()
    {
        _checkedHits.Clear();
        _reportPreview = "";
        CancelInsight();
        InsightResults.Children.Clear();
        InsightScroller.ScrollToTop();
    }
    private void RunInsights()
    {
        ResetHits();
        var mode = Filter(InsightMode);
        var project = Filter(InsightProject);
        var series = Filter(InsightSeries);
        InsightDetailWidth.Width = mode == "ask" ? new GridLength(1, GridUnitType.Star) : new GridLength(0);
        InsightQA.Visibility = mode == "ask" ? Visibility.Visible : Visibility.Collapsed;
        InsightCriteria.Visibility = mode == "weekReport" ? Visibility.Collapsed : Visibility.Visible;
        WeekTools.Visibility = mode == "weekReport" ? Visibility.Visible : Visibility.Collapsed;
        if (mode == "weekReport") { ShowReport(); return; }
        var term = InsightKeyword.Text.Trim();
        DateOnly? first = InsightFrom.SelectedDate is { } a ? DateOnly.FromDateTime(a) : null;
        DateOnly? last = InsightThrough.SelectedDate is { } b ? DateOnly.FromDateTime(b) : null;
        if (first > last || first == DateOnly.MinValue) { InsightStatus.Text = I("range"); return; }
        if (mode == "decisions")
        {
            var decisions = Notebook.DecisionTimeline(project, series, first, last, term);
            var byId = Notebook.FollowUps().Where(item => item.State == "confirmed").ToDictionary(item => item.Id);
            foreach (var item in decisions)
            {
                var title = item.Title;
                if (item.Replaces is { } old && byId.TryGetValue(old, out var previous)) title = previous.Title + " → " + title;
                InsightResults.Children.Add(Caption($"{item.Made.LocalDateTime:g} · {item.Meeting} · {F(item.Superseded ? "superseded" : "decisions")}", true));
                InsightResults.Children.Add(Caption(title));
                AddSource(item);
            }
            if (decisions.Count == 0) InsightStatus.Text = I("none");
            return;
        }
        if (term.Length == 0) { InsightStatus.Text = I("keywords"); return; }
        var hits = Notebook.SearchInsights(term, project, series, first, last);
        if (hits.Count == 0) InsightStatus.Text = I("none");
        foreach (var hit in hits)
        {
            var preview = new StackPanel();
            preview.Children.Add(Caption(HitCaption(hit), true));
            preview.Children.Add(Caption(hit.Content));
            var check = new CheckBox { Content = preview, HorizontalContentAlignment = HorizontalAlignment.Stretch };
            check.Click += (_, _) =>
            {
                CancelInsight();
                if (check.IsChecked != true) _checkedHits.Remove(hit);
                else if (_checkedHits.Count >= InsightQuestion.Limit)
                {
                    check.IsChecked = false;
                    InsightStatus.Text = I("limit");
                }
                else _checkedHits.Add(hit);
                RefreshSend();
            };
            InsightResults.Children.Add(check);
            InsightResults.Children.Add(CommandButton("source", () => JumpToInsight(hit)));
        }
    }

    private void AddSource(FollowUp item)
    {
        if (item.Sources.Count == 0) return;
        if (item.Sources.Any(s => s.RowId == null)) { InsightResults.Children.Add(Caption(F("missing"))); return; }
        var source = item.Sources[0];
        InsightResults.Children.Add(Caption($"{(int)source.Start / 60:00}:{(int)source.Start % 60:00} · {source.Quote}"));
        var link = CommandButton("source", () =>
        {
            var current = Notebook.FollowUps(item.MeetingId).FirstOrDefault(x => x.Id == item.Id);
            if (current == null || !current.Sources.SequenceEqual(item.Sources)) { InsightStatus.Text = I("stale"); return; }
            Jump(current, false);
        });
        link.HorizontalAlignment = HorizontalAlignment.Left;
        InsightResults.Children.Add(link);
    }

    private void JumpToInsight(InsightHit hit)
    {
        if (!Notebook.RevalidateInsight(hit)) { ResetHits(); InsightStatus.Text = I("stale"); return; }
        HistorySearchBox.Clear();
        SwitchSection("history");
        HistorySessionList.SelectedItem = HistorySessionList.Items.Cast<HistorySessionRowItem>().FirstOrDefault(x => x.Id == hit.SessionId);
        LoadSelectedSession(hit.SessionId);
        if (hit.RowId != null)
        {
            SwitchHistorySubtab("transcript");
            var row = TranscriptRows.Items.Cast<TranscriptRow>().FirstOrDefault(r => r.Line.RowId == hit.RowId);
            if (row != null) { TranscriptRows.SelectedItem = row; TranscriptRows.ScrollIntoView(row); }
            else HistoryStatusText.Text = I("stale");
            return;
        }
        SwitchHistorySubtab(hit.Kind == "summary" ? "summary" : "memo");
        var target = hit.Kind switch { "title" => SelectedTitleBox, "summary" => SelectedSummaryBox, _ => SelectedMemoBox };
        var offset = Math.Clamp(hit.Offset, 0, target.Text.Length);
        target.Focus();
        target.Select(offset, Math.Min(hit.Content.Length, target.Text.Length - offset));
        var line = target.GetLineIndexFromCharacterIndex(offset);
        if (line >= 0) target.ScrollToLine(line);
    }

    private async void OnInsightSend(object sender, RoutedEventArgs e)
    {
        if (_pendingQuestion != null || _checkedHits.Count is 0 or > InsightQuestion.Limit || _cloudAccount.RequiresLoginGate) return;
        var hits = _checkedHits.ToArray();
        var question = InsightInput.Text.Trim();
        var user = _cloudAccount.User?.Id;
        var managed = _listenEngine.Consent.Ai;
        var provider = managed ? "Tally Pro · tally-pro" : _settings.Current.Ai.ChannelName + " · " + _settings.Current.Ai.ModelName;
        using var pending = _pendingQuestion = new CancellationTokenSource();
        RefreshSend();
        InsightAnswer.Children.Clear();
        InsightStatus.Text = "";
        bool Current() => pending == _pendingQuestion && !pending.IsCancellationRequested && user == _cloudAccount.User?.Id
            && managed == _listenEngine.Consent.Ai && !_cloudAccount.RequiresLoginGate;
        try
        {
            if (!hits.All(Notebook.RevalidateInsight)) { ResetHits(); InsightStatus.Text = I("stale"); return; }
            if (MessageBox.Show(this, I("confirm") + "\n" + provider + " · " + I("selected") + " " + hits.Length,
                I("ask"), MessageBoxButton.OKCancel, MessageBoxImage.Question, MessageBoxResult.Cancel) != MessageBoxResult.OK || !Current()) return;
            var raw = await _listenEngine.AskInsightsAsync(question, hits, pending.Token);
            if (!Current()) return;
            if (!hits.All(Notebook.RevalidateInsight)) { ResetHits(); InsightStatus.Text = I("stale"); return; }
            var answer = InsightQuestion.Parse(raw, hits.Length);
            if (answer.Count == 0) { InsightStatus.Text = I("insufficient"); return; }
            var body = Caption("");
            foreach (var (text, source) in answer)
            {
                if (source == null) { body.Inlines.Add(new Run(text)); continue; }
                var hit = hits[source.Value];
                var link = new Hyperlink(new Run(text)) { ToolTip = HitCaption(hit) };
                link.Click += (_, _) => JumpToInsight(hit);
                body.Inlines.Add(link);
            }
            InsightAnswer.Children.Add(body);
            InsightAnswer.Children.Add(Caption(I("evidence"), true));
            foreach (var index in answer.Where(p => p.Source.HasValue).Select(p => p.Source!.Value).Distinct())
            {
                var hit = hits[index];
                InsightAnswer.Children.Add(Caption($"[{index + 1}] {HitCaption(hit)}\n{hit.Content}"));
            }
        }
        catch (OperationCanceledException) when (pending.IsCancellationRequested) { }
        catch (Exception ex)
        {
            if (Current()) InsightStatus.Text = ex is InvalidDataException ? I("stale") : I("failed");
        }
        finally
        {
            if (pending == _pendingQuestion) { _pendingQuestion = null; RefreshSend(); }
        }
    }

    private void OnWeekChange(object sender, RoutedEventArgs e)
    {
        _week = ((Button)sender).Tag switch { "-1" => _week.AddDays(-7), "1" => _week.AddDays(7), _ => DateOnly.FromDateTime(DateTime.Today) };
        RunInsights();
    }

    private InsightReport Report() => Notebook.WeeklyReport(_week, Filter(InsightProject), Filter(InsightSeries));
    private void ShowReport()
    {
        var report = Report();
        _reportPreview = report.Markdown(key => L10nService.Instance[key]);
        InsightResults.Children.Add(Caption($"{I("weekReport")} · {report.Monday:yyyy-MM-dd} – {report.Sunday:yyyy-MM-dd}", true));
        foreach (var (key, items) in new[] { ("completed", report.Completed), ("inProgress", report.InProgress), ("blocked", report.Blocked), ("nextWeek", report.NextWeek) })
        {
            InsightResults.Children.Add(Caption(I(key) + " · " + items.Length, true));
            if (items.Length == 0) InsightResults.Children.Add(Caption(I("none")));
            foreach (var item in items)
            {
                var date = report.CompletionDates.TryGetValue(item.Id, out var completion)
                    ? (completion.Estimated ? I("updatedAt") + " " : "") + completion.Day.ToString("yyyy-MM-dd")
                    : item.Due?.ToString("yyyy-MM-dd");
                InsightResults.Children.Add(Caption($"{item.Title}  {date}\n{item.Meeting}"));
                AddSource(item);
            }
        }
        var markdown = Input(_reportPreview);
        markdown.IsReadOnly = true;
        InsightResults.Children.Add(new Expander { Header = I("preview") + " · Markdown", Content = markdown, Margin = new Thickness(0,12,0,8) });
    }

    private void OnExportWeek(object sender, RoutedEventArgs e)
    {
        var dialog = new SaveFileDialog { FileName = $"Tally-Meeting-{Report().Monday:yyyy-MM-dd}.md", Filter = "Markdown|*.md", DefaultExt = ".md", OverwritePrompt = false };
        if (dialog.ShowDialog(this) != true) return;
        try
        {
            if (_reportPreview != Report().Markdown(k => L10nService.Instance[k]))
            {
                RunInsights();
                InsightStatus.Text = I("stale");
                return;
            }
            var path = InsightReport.Export(dialog.FileName, _reportPreview);
            InsightStatus.Text = I("exported") + " · " + path;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or ArgumentException)
        {
            InsightStatus.Text = I("failed");
        }
    }
}
