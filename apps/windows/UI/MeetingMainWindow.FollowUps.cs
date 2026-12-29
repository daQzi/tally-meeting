using System.IO;
using System.Windows;
using System.Windows.Controls;
using DingPin.Windows.Meeting.Services;
using DingPin.Windows.Services;

namespace DingPin.Windows.Meeting.UI;

public partial class MeetingMainWindow
{
    private sealed record TranscriptRow(StoredTranscriptLine Line)
    {
        public string Caption => $"[{(int)Line.ElapsedSeconds/60:00}:{(int)Line.ElapsedSeconds%60:00}] {Line.DisplaySpeaker}: {Line.Content}";
    }
    private sealed record Choice(string Key, string Label) { public override string ToString() => Label; }
    private FollowUp? _relink;
    private bool _updatingTasks;
    private LocalMeetingStore Notebook => _listenEngine.Store;
    private static string F(string name) => L10nService.Instance["followup." + name];
    private static string Filter(ComboBox control) => (control.SelectedItem as Choice)?.Key ?? "";
    private static string MeetingLabel(StoredMeetingSession s) => $"{s.StartedAtUtc.LocalDateTime:yyyy-MM-dd HH:mm} · {s.WindowTitle}";
    private static TextBlock Caption(string text, bool heading = false) => new()
    {
        Text = text, FontSize = heading ? 15 : 12.5, FontWeight = heading ? FontWeights.SemiBold : FontWeights.Normal,
        TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 5, 0, 7)
    };
    private static TextBox Input(string text) => new() { Text = text, Padding = new Thickness(8,6,8,6), TextWrapping = TextWrapping.Wrap };

    private Button CommandButton(string key, Action action, bool primary = false)
    {
        var button = new Button
        {
            Content = F(key), Padding = new Thickness(10,5,10,5), Margin = new Thickness(0,5,6,4),
            Style = (Style)FindResource(primary ? "FluidPrimaryButtonStyle" : "FluidGhostButtonStyle")
        };
        button.Click += (_, _) =>
        {
            try { action(); }
            catch (Exception ex) when (ex is InvalidOperationException or ArgumentException or Microsoft.Data.Sqlite.SqliteException)
            { MessageBox.Show(this, F("missing"), F("title")); }
        };
        return button;
    }
    private bool Confirm(string text) => MessageBox.Show(this, text, F("title"), MessageBoxButton.OKCancel,
        MessageBoxImage.Question, MessageBoxResult.Cancel) == MessageBoxResult.OK;

    private List<StoredTranscriptLine> SelectedLines() => TranscriptRows.SelectedItems.Cast<TranscriptRow>()
        .Select(x => x.Line).OrderBy(x => x.ElapsedSeconds).ToList();
    private void OnCopyLines(object sender, RoutedEventArgs e) => Clipboard.SetText(string.Join("\n", SelectedLines().Select(l => new TranscriptRow(l).Caption)));
    private void OnAddTask(object sender, RoutedEventArgs e) => AddManual(false);
    private void OnAddDecision(object sender, RoutedEventArgs e) => AddManual(true);
    private void AddManual(bool decision)
    {
        var lines = SelectedLines();
        if (_selectedSessionId is not { } meeting || lines.Count == 0) { HistoryStatusText.Text = F("source"); return; }
        var title = string.Join(" ", lines.Select(l => l.Content));
        var id = Notebook.AddFollowUp(meeting, new(decision ? "decision" : "task", title, lines), candidate: decision);
        SwitchSection("tasks");
        OpenFollowUps(decision ? "candidates" : "all", meeting, id);
    }
    private void OnRelink(object sender, RoutedEventArgs e)
    {
        if (_relink is not { MeetingId: { } meeting } item || meeting != _selectedSessionId || SelectedLines().Count == 0) return;
        if (!Confirm(F("relink") + ": " + item.Title)) return;
        Notebook.Relink(item.Id, meeting, SelectedLines());
        _relink = null;
        RelinkBtn.Visibility = Visibility.Collapsed;
        SwitchSection("tasks");
        OpenFollowUps(item.State == "candidate" ? "candidates" : item.Kind == "decision" ? "decisions" :
            !item.Mine ? "watching" : item.State == "open" ? "all" : item.State, meeting, item.Id);
    }
    private void Jump(FollowUp item, bool relink)
    {
        if (item.MeetingId is not { } meeting || !Notebook.ListSessions(1, id: meeting).Any()) return;
        _relink = relink ? item : null;
        HistorySearchBox.Clear();
        SwitchSection("history");
        HistorySessionList.SelectedItem = HistorySessionList.Items.Cast<HistorySessionRowItem>().FirstOrDefault(x => x.Id == meeting);
        LoadSelectedSession(meeting);
        SwitchHistorySubtab("transcript");
        var ids = item.Sources.Select(s => s.RowId).ToHashSet();
        foreach (var row in TranscriptRows.Items.Cast<TranscriptRow>().Where(x => ids.Contains(x.Line.RowId)))
            TranscriptRows.SelectedItems.Add(row);
        if (TranscriptRows.SelectedItem != null) TranscriptRows.ScrollIntoView(TranscriptRows.SelectedItem);
        HistoryStatusText.Text = relink ? F("missing") : item.Title;
    }
    private void OpenFollowUps(string filter = "all", string? meeting = null, string? focus = null)
    {
        _updatingTasks = true;
        try
        {
            var meetings = Notebook.ListSessions(int.MaxValue);
            var filters = new[] { "all", "today", "overdue", "upcoming", "undated", "done", "watching", "cancelled", "decisions", "candidates", "brief" };
            TaskFilter.ItemsSource = filters.Select(f => new Choice(f, F(f))).ToList();
            TaskFilter.SelectedIndex = Array.IndexOf(filters, filter);
            var choices = meetings.Select(s => new Choice(s.Id, MeetingLabel(s))).Prepend(new Choice("", F("meeting") + " · " + F("all"))).ToList();
            TaskMeetingFilter.ItemsSource = choices;
            TaskMeetingFilter.SelectedIndex = Math.Max(0, choices.FindIndex(c => c.Key == meeting));
            TaskProjectFilter.ItemsSource = meetings.Select(s => s.FolderPath).Where(x => x.Length > 0).Distinct().Order()
                .Select(p => new Choice(p, p)).Prepend(new Choice("", F("project") + " · " + F("all"))).ToList();
            TaskProjectFilter.SelectedIndex = 0;
        }
        finally { _updatingTasks = false; }
        RefreshTasks(focus);
    }
    private void OnTaskFilterChanged(object sender, SelectionChangedEventArgs e)
    {
        if (!_updatingTasks && !_initializing) RefreshTasks();
    }
    private void RefreshTasks(string? focus = null)
    {
        var meeting = Filter(TaskMeetingFilter);
        var filter = Filter(TaskFilter);
        var project = Filter(TaskProjectFilter);
        TaskRows.Items.Clear();
        TaskDetails.Children.Clear();
        TaskProjectFilter.IsEnabled = filter != "brief";
        if (filter == "brief") { ShowBrief(meeting); return; }
        if (filter == "candidates" && meeting != "" && (project == "" || Notebook.ListSessions(1,id:meeting).Single().FolderPath == project))
            ReviewCommands(meeting);
        foreach (var item in Notebook.FollowUps(meeting.Length == 0 ? null : meeting))
        {
            if (project.Length > 0 && item.Project != project) continue;
            var day = DateOnly.FromDateTime(TimeZoneInfo.ConvertTime(DateTimeOffset.Now, TimeZoneInfo.FindSystemTimeZoneById(item.Zone)).DateTime);
            if (!item.Matches(filter, day)) continue;
            var row = TaskRow(item);
            TaskRows.Items.Add(row);
            if (item.Id == focus) TaskRows.SelectedItem = row;
        }
        if (TaskRows.SelectedIndex < 0) TaskRows.SelectedItem = TaskRows.Items.Cast<ListBoxItem>().FirstOrDefault(x => x.Tag is FollowUp);
        if (TaskRows.SelectedItem is not ListBoxItem { Tag: FollowUp }) TaskDetails.Children.Add(Caption(F("empty")));
    }
    private ListBoxItem TaskRow(FollowUp item)
    {
        var status = item.Superseded ? "superseded" : item.State switch { "candidate" => "candidates", "confirmed" => "decisions", "open" => "pending", _ => item.State };
        var box = new StackPanel();
        box.Children.Add(Caption(item.Title, true));
        box.Children.Add(Caption($"{F(status)} · {item.Meeting}  {item.Owner}  {item.Due:yyyy-MM-dd}".Trim()));
        return new ListBoxItem { Tag = item, Content = box, Padding = new Thickness(10,4,10,4) };
    }
    private void OnTaskSelected(object sender, SelectionChangedEventArgs e)
    {
        if (TaskRows.SelectedItem is not ListBoxItem { Tag: FollowUp item }) return;
        var content = TaskDetails.Children;
        content.Clear();
        content.Add(Caption(F(item.Kind == "task" ? "task" : "decisions") + " · " + item.Meeting, true));
        var title = Input(item.Title);
        title.IsReadOnly = item.State == "confirmed";
        content.Add(title);
        var owner = Input(item.Owner);
        var mine = new CheckBox { Content = F("mine"), IsChecked = item.Mine, Margin = new Thickness(0,8,0,0) };
        var date = new DatePicker { SelectedDate = item.Due?.ToDateTime(TimeOnly.MinValue) };
        if (item.Kind == "task")
        {
            content.Add(Caption(F("owner") + (!item.Mine && item.Owner.Length == 0 ? " · " + F("candidates") : "")));
            content.Add(owner);
            content.Add(mine);
            content.Add(Caption(F("due") + " · " + item.Zone + "  " + item.DateHint));
            content.Add(date);
            if (item.Mine && item.State == "open")
            {
                var blocked = new CheckBox { Content = I("blocked"), IsChecked = Notebook.IsBlocked(item.Id), Margin = new Thickness(0,8,0,6) };
                blocked.Click += (_, _) => Notebook.SetBlocked(item.Id, blocked.IsChecked == true);
                content.Add(blocked);
            }
        }
        void Save(string state)
        {
            if (string.IsNullOrWhiteSpace(title.Text)) { title.Focus(); return; }
            Notebook.EditFollowUp(item, title.Text, owner.Text, mine.IsChecked == true,
                date.SelectedDate.HasValue ? DateOnly.FromDateTime(date.SelectedDate.Value) : null, state);
            RefreshTasks(item.Id);
        }
        var buttons = new WrapPanel();
        if (item.State == "candidate")
        {
            if (item.Sources.All(s => s.RowId != null)) buttons.Children.Add(CommandButton("accept", () => Save(item.Kind == "task" ? "open" : "confirmed"), true));
            buttons.Children.Add(CommandButton("ignore", () => Save("ignored")));
            if (Notebook.FollowUps().Any(i => i.Id != item.Id && i.Title == item.Title && i.Kind == item.Kind)) content.Add(Caption(F("related")));
        }
        if (item.State != "confirmed") buttons.Children.Add(CommandButton("save", () => Save(item.State)));
        if (item.Kind == "task" && item.State != "candidate")
        {
            buttons.Children.Add(item.State == "open" ? CommandButton("complete", () => Save("done"), true) : CommandButton("reopen", () => Save("open")));
            if (item.State == "open") buttons.Children.Add(CommandButton("cancel", () => Save("cancelled")));
        }
        content.Add(buttons);
        if (item.State == "confirmed" && !item.Superseded && item.Replaces == null)
        {
            var prior = Notebook.FollowUps().Where(i => i.State == "confirmed" && !i.Superseded && i.Id != item.Id && i.Made <= item.Made
                && (i.MeetingId == item.MeetingId || item.Series.Length > 0 && i.Series == item.Series)).ToArray();
            if (prior.Length > 0)
            {
                var chooser = new ComboBox { ItemsSource = prior.Select(i => new Choice(i.Id, $"{i.Made.LocalDateTime:d} · {i.Title}")).ToList() };
                content.Add(Caption(F("supersede")));
                content.Add(chooser);
                content.Add(CommandButton("supersede", () =>
                {
                    if (chooser.SelectedItem is not Choice old || !Confirm(old.Label + " → " + item.Title)) return;
                    Notebook.Supersede(item.Id, old.Key);
                    RefreshTasks(item.Id);
                }));
            }
        }
        if (item.Sources.Count == 0) return;
        var missing = item.Sources.Any(s => s.RowId == null);
        content.Add(Caption(missing ? F("missing") : F("source"), true));
        foreach (var s in item.Sources) content.Add(Caption($"{(int)s.Start/60:00}:{(int)s.Start%60:00} · {s.Track}  {s.Quote}"));
        content.Add(CommandButton(missing ? "relink" : "source", () => Jump(item, missing)));
    }

    private void OnReviewMeeting(object sender, RoutedEventArgs e)
    {
        if (_selectedSessionId is not { } meeting) return;
        SwitchSection("tasks");
        OpenFollowUps("candidates", meeting);
    }
    private void ReviewCommands(string meeting)
    {
        var tools = new WrapPanel();
        tools.Children.Add(CommandButton("marked", () =>
        {
            foreach (var draft in FollowUpExtraction.Marked(Notebook.FetchTranscriptLines(meeting, int.MaxValue)))
                Notebook.AddFollowUp(meeting, draft, candidate: true);
            RefreshTasks();
        }));
        tools.Children.Add(CommandButton("extract", async () =>
        {
            if (!Confirm(F("scope"))) return;
            tools.IsEnabled = false;
            try
            {
                await _listenEngine.ExtractFollowUpsAsync(meeting);
                if (Filter(TaskMeetingFilter) == meeting) RefreshTasks();
            }
            catch (Exception ex) { MessageBox.Show(this, ex is InvalidOperationException ? ex.Message : T("unavailable"), F("extract")); }
            finally { tools.IsEnabled = true; }
        }, true));
        tools.Children.Add(CommandButton("acceptAll", () =>
        {
            if (!Confirm(F("acceptAll") + " · " + Notebook.ListSessions(1, id: meeting).Single().WindowTitle)) return;
            Notebook.AcceptAll(meeting);
            RefreshTasks();
        }));
        TaskRows.Items.Add(new ListBoxItem { Content = tools, Focusable = false });
    }
    private void OnBrief(object sender, RoutedEventArgs e)
    {
        if (_selectedSessionId is not { } meeting) return;
        SwitchSection("tasks");
        OpenFollowUps("brief", meeting);
    }
    private void ShowBrief(string id)
    {
        if (id.Length == 0) { TaskDetails.Children.Add(Caption(F("meeting"), true)); return; }
        var meeting = Notebook.ListSessions(1, id: id).Single();
        var context = Notebook.FollowUpContext(id);
        var settings = new StackPanel { Margin = new Thickness(8,6,8,6) };
        settings.Children.Add(Caption(F("series"), true));
        var other = Notebook.ListSessions(int.MaxValue).Where(s => s.Id != id).ToList();
        var existing = other.Select(s => new Choice(Notebook.FollowUpContext(s.Id).Series, MeetingLabel(s)))
            .Where(c => c.Key.Length > 0).DistinctBy(c => c.Key).ToList();
        var series = new ComboBox { ItemsSource = existing, IsEditable = true, Text = context.Series, ToolTip = F("newSeries"), IsTextSearchEnabled = false };
        settings.Children.Add(series);
        settings.Children.Add(Caption(F("project")));
        var project = Input(meeting.FolderPath);
        settings.Children.Add(project);
        var controls = new WrapPanel();
        controls.Children.Add(CommandButton("save", () =>
        {
            var name = series.SelectedItem is Choice chosen && chosen.Label == series.Text ? chosen.Key : series.Text.Trim();
            Notebook.SetSeries(id, name);
            Notebook.UpdateSessionFields(id, folderPath: project.Text.Trim());
            OpenFollowUps("brief", id);
        }, true));
        controls.Children.Add(CommandButton("unlink", () => { Notebook.SetSeries(id, ""); RefreshTasks(); }));
        settings.Children.Add(controls);
        TaskRows.Items.Add(new ListBoxItem { Content = settings, Focusable = false });
        var details = TaskDetails.Children;
        details.Add(Caption(F("next") + " · " + meeting.WindowTitle, true));
        if (context.Series.Length == 0) { details.Add(Caption(F("newSeries"))); return; }
        var brief = Notebook.Brief(id);
        var entries = new List<(CheckBox Check, string Text)>();
        void Entry(string text, FollowUp item)
        {
            var row = new DockPanel();
            var source = CommandButton("source", () => Jump(item, item.Sources.Any(s => s.RowId == null)));
            DockPanel.SetDock(source, Dock.Right);
            row.Children.Add(source);
            var check = new CheckBox { Content = Caption(text), VerticalAlignment = VerticalAlignment.Center };
            entries.Add((check, text));
            row.Children.Add(check);
            details.Add(row);
        }
        details.Add(Caption(F("last"), true));
        foreach (var d in brief.Decisions) Entry(d.Title, d);
        details.Add(Caption(F("pending"), true));
        foreach (var t in brief.Open) Entry($"{t.Title} {t.Owner} {t.Due:yyyy-MM-dd}".Trim(), t);
        details.Add(Caption(F("questions"), true));
        foreach (var t in brief.Open) Entry($"{t.Title} · {F("followQuestion")}?", t);
        if (entries.Count == 0) { details.Add(Caption(F("empty"))); return; }
        var preview = Input("");
        preview.IsReadOnly = true;
        preview.Visibility = Visibility.Collapsed;
        details.Add(CommandButton("polish", async () =>
        {
            if (!Confirm(F("scopeBrief"))) return;
            try
            {
                preview.Text = await _listenEngine.PolishBriefAsync(string.Join("\n", entries.Select(x => x.Text)));
                preview.Visibility = Visibility.Visible;
            }
            catch (Exception ex) { MessageBox.Show(this, ex is InvalidOperationException ? ex.Message : T("unavailable"), F("polish")); }
        }));
        details.Add(preview);
        details.Add(CommandButton("agenda", () =>
        {
            var selected = entries.Where(e => e.Check.IsChecked == true).Select(e => "- " + e.Text).ToList();
            if (selected.Count == 0) return;
            var current = Notebook.ListSessions(1, id: id).Single();
            var memo = (current.PreMeetingMemo + "\n" + string.Join("\n", selected)).Trim();
            Notebook.UpdateSessionFields(id, preMeetingMemo: memo);
            RefreshTasks();
        }, true));
        if (meeting.PreMeetingMemo.Length > 0) details.Add(Caption(meeting.PreMeetingMemo));
    }

    private void OnTrash(object sender, RoutedEventArgs e)
    {
        TaskRows.Items.Clear();
        TaskDetails.Children.Clear();
        TaskDetails.Children.Add(Caption(F("trash"), true));
        foreach (var s in Notebook.ListSessions(int.MaxValue, includeDeleted: true).Where(s => s.DeletedAtUtc != null))
        {
            var block = new StackPanel();
            block.Children.Add(Caption(MeetingLabel(s)));
            var keep = new CheckBox { Content = F("keep") };
            block.Children.Add(keep);
            var actions = new WrapPanel();
            actions.Children.Add(CommandButton("restore", () => { Notebook.RestoreSession(s.Id); OnTrash(sender, e); }));
            actions.Children.Add(CommandButton("delete", () =>
            {
                if (_listenEngine.Busy && s.Id == _listenEngine.CurrentSessionId) return;
                if (!Confirm(F("delete") + " · " + MeetingLabel(s))) return;
                if (s.AudioFilePath.Length > 0 && File.Exists(s.AudioFilePath))
                {
                    var folder = Path.GetFullPath(ListenEngine.RecordingsDirectory());
                    if (Path.GetDirectoryName(Path.GetFullPath(s.AudioFilePath)) == folder && Path.GetFileName(s.AudioFilePath) == s.Id + ".wav")
                    {
                        try { File.Delete(s.AudioFilePath); }
                        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { MessageBox.Show(this, ex.Message); return; }
                    }
                }
                Notebook.PurgeMeeting(s.Id, keep.IsChecked == true);
                if (_pendingUndoDeletedId == s.Id) { _pendingUndoDeletedId = null; UndoDeleteBar.Visibility = Visibility.Collapsed; }
                OnTrash(sender, e);
            }));
            block.Children.Add(actions);
            TaskDetails.Children.Add(block);
        }
    }
}
