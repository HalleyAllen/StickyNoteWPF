using System.Diagnostics;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using StickyNoteWPF;
using StickyNoteWPF.Models;
using StickyNoteWPF.Services;
using Application = System.Windows.Application;

internal static class Program
{
    private static string _phase = "initialization";

    private sealed class SmokeSettings : AppSettings
    {
        public override bool Save() => true;
    }

    // Application queues OnStartup on its dispatcher even when the test never calls Run().
    // Exercise real controls without loading user data, acquiring the single-instance mutex
    // or installing the production persistence/exit handlers in the test host.
    private sealed class SmokeApp : App
    {
        public SmokeApp() => typeof(App).GetProperty(nameof(Settings))!.SetValue(this, new SmokeSettings());
        public Func<string, bool> SnapshotWriter { get; set; } = _ => true;
        public Func<bool> RetryDecision { get; set; } = () => throw new Exception("Unexpected save failure.");
        public bool ExitCompleted { get; private set; }
        public int SaveWarnings { get; private set; }
        protected override void ShowSaveError() => SaveWarnings++;
        public bool CancelSessionEnding()
        {
            var args = (SessionEndingCancelEventArgs)Activator.CreateInstance(
                typeof(SessionEndingCancelEventArgs), BindingFlags.Instance | BindingFlags.NonPublic,
                binder: null, args: new object[] { ReasonSessionEnding.Logoff }, culture: null)!;
            base.OnSessionEnding(args);
            return args.Cancel;
        }
        protected override bool WriteSnapshot(string json) => SnapshotWriter(json);
        protected override bool ConfirmSaveRetry() => RetryDecision();
        protected override void ShutdownAfterSave() => ExitCompleted = true;
        protected override void OnStartup(StartupEventArgs e) { }
        protected override void OnExit(ExitEventArgs e) { }
    }

    [STAThread]
    private static int Main(string[] args)
    {
        using var watchdog = new System.Threading.Timer(_ =>
        {
            Console.WriteLine("::error::Windows smoke timed out during " + Volatile.Read(ref _phase));
            Environment.Exit(1);
        }, null, TimeSpan.FromSeconds(120), Timeout.InfiniteTimeSpan);
        try
        {
            var app = new SmokeApp { ShutdownMode = ShutdownMode.OnExplicitShutdown };
            app.Resources.MergedDictionaries.Add(new ResourceDictionary { Source = new Uri("/StickyNote;component/Themes/Controls.xaml", UriKind.Relative) });
            SynchronizationContext.SetSynchronizationContext(new DispatcherSynchronizationContext(app.Dispatcher));
            app.Resources.MergedDictionaries.Add(new ResourceDictionary
            {
                Source = new Uri("/StickyNote;component/Resources/TextBoxStyles.xaml", UriKind.Relative)
            });
            app.DispatcherUnhandledException += (_, e) => ReportError(e.Exception);
            RunCheck("templates and opacity", () => CheckTemplatesAndOpacity(app));
            RunCheck("vector icon states", CheckVectorIconStates);
            RunCheck("collapsible sidebar", () => CheckSidebar(app));
            RunCheck("show restores preferences", () => CheckShowRestoresPreferences(app));
            RunCheck("modeless settings", () => CheckModelessSettings(app));
            RunCheck("peer firewall guidance", PeerFirewallChecks.Run);
            RunCheck("archive lifecycle", () => CheckArchiveLifecycle(app));
            RunCheck("home completion filter", () => CheckHomeCompletionFilter(app));
            RunCheck("hover timers", CheckHoverTimers);
            RunCheck("image cache", CheckImageCache);
            RunCheck("async image presentation", CheckAsyncImagePresentation);
            RunCheck("hotkey replacement", CheckHotKeyReplacement);
            RunCheck("manager virtualization", () => CheckManagerVirtualization(app));
            RunCheck("locked task editing", CheckLockedTaskEditing);
            RunCheck("task depth limit", CheckTaskDepthLimit);
            RunCheck("settings validation", () => CheckSettingsValidation(app));
            RunCheck("save failure exit protection", () => CheckExitProtection(app));
            if (args.Length == 1) RunCheck("published application", () => CheckPublishedApplication(args[0]));
            Console.WriteLine("PASS: Windows WPF smoke checks completed.");
            return 0;
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine(ex);
            ReportError(ex);
            return 1;
        }
        finally { Application.Current?.Shutdown(); }
    }

    private static void ReportError(Exception ex)
    {
        if (Environment.GetEnvironmentVariable("GITHUB_ACTIONS") == "true")
            Console.WriteLine("::error::" + ex.ToString().Replace("%", "%25")
                .Replace("\r", "%0D").Replace("\n", "%0A"));
    }

    private static void RunCheck(string phase, Action check)
    {
        Volatile.Write(ref _phase, phase);
        Console.WriteLine("::notice::Starting " + phase);
        check();
        Console.WriteLine("::notice::Passed " + phase);
    }

    private static void CheckTemplatesAndOpacity(App app)
    {
        var note = new StickyNoteWindow(new StickyNoteModel { Opacity = 0.25 });
        var tasks = new TaskListWindow(new TaskListModel { Opacity = 0.25 });
        try
        {
            note.Show();
            tasks.Show();
            var textbox = (TextBox)note.FindName("NoteTextBox");
            var template = textbox.Template;
            textbox.Text = "first line\nsecond line";
            textbox.CaretIndex = 5;
            note.RefreshFromModel();
            Check(ReferenceEquals(template, textbox.Template), "The text template was recreated.");
            Check(textbox.CaretIndex == 5, "Refreshing the theme moved the caret.");
            note.ApplyOpacity(0);
            tasks.ApplyOpacity(0);
            Check(BackgroundAlpha(note) == 0 && BackgroundAlpha(tasks) == 0, "Zero opacity did not clear backgrounds.");
            note.ApplyOpacity(0.25);
            tasks.ApplyOpacity(0.25);
            Check(BackgroundAlpha(note) == 63 && BackgroundAlpha(tasks) == 63, "Opacity adjustment was ignored.");
            textbox.Clear();
            foreach (var window in new Window[] { note, tasks })
            {
                Check(window.AllowsTransparency && ((SolidColorBrush)window.Background).Color.A == 0,
                    "An opaque window background covers the desktop.");
                window.UpdateLayout();
                var content = (FrameworkElement)window.Content;
                var bitmap = new RenderTargetBitmap((int)content.ActualWidth, (int)content.ActualHeight,
                    96, 96, PixelFormats.Pbgra32);
                bitmap.Render(content);
                var pixel = new byte[4];
                bitmap.CopyPixels(new Int32Rect(bitmap.PixelWidth / 2, bitmap.PixelHeight / 2, 1, 1), pixel, 4, 0);
                Check(pixel[3] > 0 && pixel[3] < 180, $"Rendered {window.GetType().Name} has opaque content: alpha={pixel[3]}.");
            }
        }
        finally { note.Close(); tasks.Close(); }
        Console.WriteLine("PASS: opacity edits, transparent rendered pixels and caret preservation.");
    }

    private static byte BackgroundAlpha(Window window)
        => ((SolidColorBrush)((Border)window.FindName("RootBorder")).Background).Color.A;

    private static void CheckShowRestoresPreferences(App app)
    {
        var manager = new MainWindow();
        var noteModel = new StickyNoteModel { Opacity = 0.25, HoverToShow = true };
        var taskModel = new TaskListModel { Opacity = 0.25, HoverToShow = true };
        app.OpenNote(noteModel);
        app.OpenTaskList(taskModel);
        var note = app.Windows.OfType<StickyNoteWindow>().Single(window => window.Note == noteModel);
        var tasks = app.Windows.OfType<TaskListWindow>().Single(window => window.List == taskModel);
        try
        {
            var legacy = AppSettings.Parse("""{"ForceShowAll":true,"WindowOpacity":0.35,"DefaultAppearanceVersion":1}""");
            Check(legacy.WindowOpacity == 0.35, "Legacy settings changed the saved opacity.");
            manager.Show();
            note.Hide(); tasks.Hide();
            var show = (Button)manager.FindName("ShowWindowsButton");
            show.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            show.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            foreach (var window in new Window[] { note, tasks })
            {
                Check(window.IsVisible && BackgroundAlpha(window) == 63 && window.Opacity == 0 && !window.IsHitTestVisible
                    && HoverTimer(window)?.IsEnabled == true,
                    "Repeated Show clicks did not restore transparency and auto-hide.");
            }
            Check(noteModel.Opacity == 0.25 && taskModel.Opacity == 0.25
                && noteModel.HoverToShow && taskModel.HoverToShow,
                "Showing windows overwrote per-window settings.");
        }
        finally
        {
            note.Close(); tasks.Close(); manager.Close();
        }
        Console.WriteLine("PASS: Show clicks restore windows without disabling transparency or auto-hide.");
    }

    private static void CheckModelessSettings(App app)
    {
        var managerField = typeof(App).GetField("_manager", BindingFlags.Instance | BindingFlags.NonPublic)!;
        var previousManager = managerField.GetValue(app);
        var manager = new MainWindow();
        var noteModel = new StickyNoteModel { Opacity = 0.4 };
        var task = new TaskItem { Text = "editable task" };
        var taskModel = new TaskListModel { Opacity = 0.6, Items = { task } };
        app.OpenNote(noteModel);
        app.OpenTaskList(taskModel);
        var note = app.Windows.OfType<StickyNoteWindow>().Single(window => window.Note == noteModel);
        var tasks = app.Windows.OfType<TaskListWindow>().Single(window => window.List == taskModel);
        try
        {
            managerField.SetValue(app, manager);
            manager.Show();
            app.OpenSettings();
            app.OpenNoteSettings(note);
            app.OpenTaskListSettings(tasks);
            var general = app.Windows.OfType<SettingsWindow>().Single();
            var noteSettings = app.Windows.OfType<StickyNoteSettingsWindow>().Single();
            var taskSettings = app.Windows.OfType<TaskListSettingsWindow>().Single();
            foreach (Window window in new Window[] { manager, note, tasks })
                Check(IsWindowEnabled(new WindowInteropHelper(window).Handle),
                    "Opening settings disabled another window.");

            ((TextBox)note.FindName("NoteTextBox")).Text = "edited with settings open";
            tasks.UpdateLayout();
            var taskText = VisualDescendants(tasks).OfType<TextBox>().Single(box => box.DataContext == task);
            taskText.Text = "updated with settings open";
            VisualDescendants(tasks).OfType<CheckBox>().Single(box => box.DataContext == task).IsChecked = true;
            Check(noteModel.Text == "edited with settings open" && task.Text == "updated with settings open" && task.IsDone,
                "Settings prevented editing notes or completing tasks.");
            ((Slider)noteSettings.FindName("OpacitySlider")).Value = 0.3;
            ((Slider)taskSettings.FindName("OpacitySlider")).Value = 0.5;
            Check(BackgroundAlpha(note) == 76 && BackgroundAlpha(tasks) == 127,
                "Modeless settings stopped applying appearance changes live.");

            general.WindowState = WindowState.Minimized;
            noteSettings.WindowState = WindowState.Minimized;
            taskSettings.WindowState = WindowState.Minimized;
            app.OpenSettings(SettingsSection.TaskAppearance);
            app.OpenNoteSettings(note);
            app.OpenTaskListSettings(tasks);
            Check(app.Windows.OfType<SettingsWindow>().Single() == general
                && app.Windows.OfType<StickyNoteSettingsWindow>().Single() == noteSettings
                && app.Windows.OfType<TaskListSettingsWindow>().Single() == taskSettings
                && general.WindowState == WindowState.Normal && noteSettings.WindowState == WindowState.Normal
                && taskSettings.WindowState == WindowState.Normal,
                "Repeated settings opens duplicated windows or failed to restore them.");
            noteSettings.Close();
            app.OpenNoteSettings(note);
            Check(app.Windows.OfType<StickyNoteSettingsWindow>().Single() != noteSettings,
                "Closing settings did not release the cached window.");
            note.Close(); tasks.Close();
            Check(!app.Windows.OfType<StickyNoteSettingsWindow>().Any()
                && !app.Windows.OfType<TaskListSettingsWindow>().Any(),
                "Closing an owner left orphan settings windows.");
            general.Close();
            app.OpenSettings();
            Check(app.Windows.OfType<SettingsWindow>().Single() != general,
                "Global settings could not reopen after closing.");
        }
        finally
        {
            foreach (Window window in app.Windows.Cast<Window>().Where(window =>
                window is SettingsWindow or StickyNoteSettingsWindow or TaskListSettingsWindow).ToArray()) window.Close();
            note.Close(); tasks.Close(); manager.Close();
            managerField.SetValue(app, previousManager);
        }
        Console.WriteLine("PASS: modeless settings preserve enabled windows, editing, live appearance, reuse and owner cleanup.");
    }

    private static void CheckArchiveLifecycle(App app)
    {
        var managerField = typeof(App).GetField("_manager", BindingFlags.Instance | BindingFlags.NonPublic)!;
        var previousManager = managerField.GetValue(app);
        var notes = (System.Collections.ObjectModel.ObservableCollection<StickyNoteModel>)app.Notes;
        var lists = (System.Collections.ObjectModel.ObservableCollection<TaskListModel>)app.TaskLists;
        var note = new StickyNoteModel { Title = "archive note", Text = "preserved content" };
        var done = new TaskItem { Text = "finished root", IsDone = true, SubItems = { new TaskItem { Text = "finished child", IsDone = true } } };
        var list = new TaskListModel { Title = "archive tasks", ShowCompleted = false, Items = { done, new TaskItem { Text = "pending" } } };
        notes.Add(note); lists.Add(list);
        var manager = new MainWindow();
        try
        {
            managerField.SetValue(app, manager);
            manager.Show();
            app.OpenNote(note); app.OpenTaskList(list);
            var desktopList = app.Windows.OfType<TaskListWindow>().Single(window => window.List == list);
            Check(((ListBox)desktopList.FindName("TaskList")).Items.Count == 1, "The active list did not hide completed tasks.");
            manager.UpdateLayout();
            VisualDescendants(manager).OfType<Button>().Single(button => button.DataContext == note && button.Content?.ToString() == "归档")
                .RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            app.SetArchived(list, true);
            Check(note.IsArchived && list.IsArchived && !note.IsOpen && !list.IsOpen
                && !app.Windows.OfType<StickyNoteWindow>().Any(window => window.Note == note)
                && !app.Windows.OfType<TaskListWindow>().Any(window => window.List == list),
                "Archiving did not close desktop windows and preserve records.");
            app.ShowAllWindows();
            Check(!((ListBox)manager.FindName("NoteList")).Items.Contains(note), "Archived note remains in the daily list.");
            ((Button)manager.FindName("NavArchive")).RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            Check(((ListBox)manager.FindName("NoteList")).Items.Contains(note), "Archived note is missing from archive.");
            app.OpenNote(note);
            var viewer = app.Windows.OfType<ArchiveViewerWindow>().Single();
            Check(((TextBox)viewer.FindName("NoteBody")).IsReadOnly
                && ((TextBox)viewer.FindName("NoteBody")).Text == "preserved content" && !note.IsOpen,
                "Opening an archive reopened the desktop or lost its text.");
            viewer.Close();
            ((ComboBox)manager.FindName("ArchiveKindBox")).SelectedIndex = 1;
            var archivedList = (ListBox)manager.FindName("TaskListBox");
            manager.UpdateLayout();
            Check(archivedList.Items.Contains(list), "Archived task list is missing.");
            var cardPreview = VisualDescendants(manager).OfType<ItemsControl>()
                .First(control => control.DataContext == list && control is not ListBox && control.ItemsSource is not null);
            Check(cardPreview.Items.Count == 2, "Archived preview hid completed root tasks.");
            ((TextBox)manager.FindName("SearchBox")).Text = "finished child";
            manager.RefreshLists();
            Check(archivedList.Items.Contains(list), "Archive search did not find a completed child.");
            app.OpenTaskList(list);
            viewer = app.Windows.OfType<ArchiveViewerWindow>().Single();
            app.OpenTaskList(list);
            Check(app.Windows.OfType<ArchiveViewerWindow>().Count() == 1, "Archive detail windows were duplicated.");
            var tree = (TreeView)viewer.FindName("ArchivedTaskTree");
            viewer.UpdateLayout();
            Check(tree.Items.Count == 2 && VisualDescendants(tree).OfType<TextBlock>().Any(text => text.Text == "finished child"),
                "Archive details hid completed tasks or children.");
            Check(!list.ShowCompleted, "Archive viewing overwrote the daily completion preference.");
            ((Button)viewer.FindName("RestoreButton")).RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            Check(!list.IsArchived && !list.IsOpen && !list.ShowCompleted && done.IsDone && done.SubItems[0].IsDone,
                "Restore changed task contents, completion or preferences.");
            ((Button)manager.FindName("NavTasks")).RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            ((TextBox)manager.FindName("SearchBox")).Clear();
            manager.RefreshLists();
            Check(archivedList.Items.Contains(list), "Restoring did not return tasks to the daily list.");
            app.OpenTaskList(list);
            desktopList = app.Windows.OfType<TaskListWindow>().Single(window => window.List == list);
            Check(((ListBox)desktopList.FindName("TaskList")).Items.Count == 1, "Restored desktop lost the original completed-task filter.");
            app.SetArchived(note, false);
        }
        finally
        {
            app.DeleteNote(note); app.DeleteTaskList(list);
            manager.Close();
            managerField.SetValue(app, previousManager);
        }
        Console.WriteLine("PASS: archive/restore, desktop isolation, search, read-only details and completed-task visibility.");
    }

    private static void CheckHomeCompletionFilter(App app)
    {
        // Simulate a freshly loaded list: no desktop window has initialized a view.
        var loaded = StoreDataCodec.Parse("""{"TaskLists":[{"ShowCompleted":false,"Items":[{"Text":"done","IsDone":true},{"Text":"pending","IsDone":false}]}]}""");
        var model = loaded.TaskLists[0];
        var lists = (System.Collections.ObjectModel.ObservableCollection<TaskListModel>)app.TaskLists;
        lists.Add(model);
        var manager = new MainWindow();
        TaskListWindow? desktop = null;
        try
        {
            manager.Show();
            ((Button)manager.FindName("NavTasks")).RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            manager.UpdateLayout();
            ItemsControl Preview() => VisualDescendants(manager).OfType<ItemsControl>()
                .First(control => control.DataContext == model && control is not ListBox && control.ItemsSource is not null);
            Check(Preview().Items.Count == 1 && !((TaskItem)Preview().Items[0]).IsDone,
                "Home preview showed completed items before the desktop was opened.");
            app.OpenTaskList(model);
            desktop = app.Windows.OfType<TaskListWindow>().Single(window => window.List == model);
            desktop.Close();
            Check(Preview().Items.Count == 1, "Closing the task window changed the home completion filter.");
            model.ShowCompleted = true;
            Check(AwaitOnDispatcher(WaitFor(() => Preview().Items.Count == 2)), "Home ignored ShowCompleted changes.");
            model.ShowCompleted = false;
            Check(AwaitOnDispatcher(WaitFor(() => Preview().Items.Count == 1)), "Home failed to hide completed items again.");
            model.Items[1].IsDone = true;
            Check(AwaitOnDispatcher(WaitFor(() => Preview().Items.Count == 0)), "Completing a task did not update the preview live.");
            model.Items[0].IsDone = false;
            Check(AwaitOnDispatcher(WaitFor(() => Preview().Items.Count == 1)), "Uncompleting a task did not restore it live.");
            model.Items.Add(new TaskItem { Text = "new completed", IsDone = true });
            Check(AwaitOnDispatcher(WaitFor(() => Preview().Items.Count == 1)), "A newly added completed item bypassed filtering.");
            app.SetArchived(model, true);
            ((Button)manager.FindName("NavArchive")).RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            manager.UpdateLayout();
            Check(Preview().Items.Count == 3 && !model.ShowCompleted, "Archive must show all tasks without changing the saved preference.");
        }
        finally
        {
            desktop?.Close();
            lists.Remove(model);
            manager.Close();
        }
        Console.WriteLine("PASS: home filters loaded tasks before opening, survives closing, updates live and keeps archives complete.");
    }

    private static void CheckVectorIconStates()
    {
        foreach (var name in new[] { "Close", "Minimize", "Plus", "Trash", "Search", "Settings", "Eye", "EyeOff",
            "Lock", "Unlock", "Palette", "Grid", "List", "Tasks", "Note", "Archive", "Restore", "ChevronRight", "ChevronDown", "More", "Sort", "Pencil" })
        {
            var data = (Geometry)App.Current.FindResource("Ui" + name + "Geometry");
            var bounds = data.Bounds;
            Check(data.IsFrozen && !bounds.IsEmpty && bounds.Left >= 0 && bounds.Top >= 0 && bounds.Right <= 24 && bounds.Bottom <= 24,
                "Vector icon is mutable or extends beyond its shared canvas: " + name);
        }
        foreach (Window window in new Window[]
        {
            new StickyNoteWindow(new StickyNoteModel { TextColor = "#FFEEDDCC" }),
            new TaskListWindow(new TaskListModel { TextColor = "#FFEEDDCC" })
        })
        {
            try
            {
                window.Show(); window.UpdateLayout();
                var locked = (VectorIcon)window.FindName("LockIcon");
                var hover = (VectorIcon)window.FindName("HoverIcon");
                Check(locked.Data == App.Current.FindResource("UiUnlockGeometry") && hover.Data == App.Current.FindResource("UiEyeGeometry"),
                    "Initial icon states do not reflect the model.");
                Check(((SolidColorBrush)locked.Foreground).Color == Color.FromRgb(0xEE, 0xDD, 0xCC),
                    "Vector icon failed to inherit the button's custom text color.");
                var path = VisualDescendants(locked).OfType<System.Windows.Shapes.Path>().Single();
                Check(path.Data == locked.Data && path.ActualWidth > 0 && locked.ActualWidth == 18,
                    "The shared vector template failed to render.");
                ((Button)window.FindName("LockButton")).RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                ((Button)window.FindName("EyeButton")).RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                Check(locked.Data == App.Current.FindResource("UiLockGeometry") && hover.Data == App.Current.FindResource("UiEyeOffGeometry"),
                    "Lock or hover toggles replaced their icon controls or failed to update.");
                ((Button)window.FindName("LockButton")).RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                ((Button)window.FindName("EyeButton")).RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                Check(locked.Data == App.Current.FindResource("UiUnlockGeometry") && hover.Data == App.Current.FindResource("UiEyeGeometry"),
                    "Turning a state off failed to restore its icon.");
            }
            finally { window.Close(); }
        }
        Console.WriteLine("PASS: frozen icon canvas, rendered geometry, inherited color and lock/hover state transitions.");
    }

    private static void CheckSidebar(App app)
    {
        var original = app.Settings.SidebarCollapsed;
        var notes = (System.Collections.ObjectModel.ObservableCollection<StickyNoteModel>)app.Notes;
        var model = new StickyNoteModel { Title = "sidebar note", Text = "sidebar content" };
        notes.Add(model);
        app.Settings.SidebarCollapsed = false;
        var manager = new MainWindow();
        try
        {
            manager.Show(); manager.UpdateLayout();
            var toggle = (Button)manager.FindName("SidebarToggleButton");
            var column = (ColumnDefinition)manager.FindName("SidebarColumn");
            var list = (ListBox)manager.FindName("NoteList");
            var source = list.ItemsSource;
            ((TextBox)manager.FindName("SearchBox")).Text = "sidebar";
            manager.RefreshLists();
            list.SelectedItem = model;
            var originalWidth = list.ActualWidth;
            toggle.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            manager.UpdateLayout();
            Check(app.Settings.SidebarCollapsed && column.ActualWidth == 64 && list.ActualWidth > originalWidth
                && list.SelectedItem == model && ReferenceEquals(source, list.ItemsSource)
                && ((TextBox)manager.FindName("SearchBox")).Text == "sidebar",
                "Collapsing changed the selection/search or failed to reclaim content width.");
            foreach (var name in new[] { "Notes", "Tasks", "Archive", "Settings" })
            {
                Check(((TextBlock)manager.FindName(name + "NavLabel")).Visibility == Visibility.Collapsed,
                    "Collapsed sidebar retained its text label.");
                var icon = (VectorIcon)manager.FindName(name + "NavIcon");
                Check(Math.Abs(icon.ActualWidth - 18) < 1 && icon.Margin == new Thickness(0),
                    $"Collapsed navigation clipped or offset {name}: width={icon.ActualWidth}, margin={icon.Margin}.");
            }
            Check(System.Windows.Automation.AutomationProperties.GetName(toggle) == "展开侧栏", "Toggle has no state-specific accessible name.");
            Check(!AppSettings.Parse("{}").SidebarCollapsed
                && AppSettings.Parse(System.Text.Json.JsonSerializer.Serialize(app.Settings)).SidebarCollapsed,
                "Sidebar preference fails old-settings compatibility or round-trip storage.");
            var reopened = new MainWindow();
            try
            {
                reopened.Show(); reopened.UpdateLayout();
                Check(((ColumnDefinition)reopened.FindName("SidebarColumn")).ActualWidth == 64,
                    "A reopened manager did not restore the sidebar preference.");
            }
            finally { reopened.Close(); }
            manager.Width = manager.MinWidth;
            manager.Height = manager.MinHeight;
            foreach (var page in new[] { "NavTasks", "NavArchive", "NavNotes" })
            {
                ((Button)manager.FindName(page)).RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                manager.UpdateLayout();
                Check(column.ActualWidth == 64 && ((FrameworkElement)manager.FindName("SearchBox")).ActualWidth > 0,
                    "Navigation or small-window layout broke while the sidebar was collapsed.");
            }
            for (int i = 0; i < 6; i++) toggle.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            toggle.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            manager.UpdateLayout();
            Check(column.ActualWidth == 148 && !app.Settings.SidebarCollapsed
                && ((TextBlock)manager.FindName("NotesNavLabel")).Visibility == Visibility.Visible,
                "Repeated toggles failed to restore the original sidebar.");
        }
        finally { manager.Close(); notes.Remove(model); app.Settings.SidebarCollapsed = original; }
        Console.WriteLine("PASS: collapsible sidebar, retained navigation/search/selection, old/new settings and reopen state.");
    }

    private static void CheckHoverTimers()
    {
        foreach (Window window in new Window[]
        {
            new StickyNoteWindow(new StickyNoteModel { HoverToShow = true }),
            new TaskListWindow(new TaskListModel { HoverToShow = true })
        })
        {
            window.Show();
            Check(HoverTimer(window)?.IsEnabled == true, "Visible hover window has no active timer.");
            window.Hide();
            Check(HoverTimer(window) == null, "Hidden window retained a hover timer.");
            window.Show();
            Check(HoverTimer(window)?.IsEnabled == true, "Hover timer did not resume.");
            window.Close();
            Check(HoverTimer(window) == null, "Closed window retained a hover timer.");
        }
        Console.WriteLine("PASS: hover timer hide, resume and close lifecycle.");
    }

    private static DispatcherTimer? HoverTimer(Window window)
        => (DispatcherTimer?)window.GetType().GetField("_hoverTimer", BindingFlags.Instance | BindingFlags.NonPublic)!.GetValue(window);

    private static void CheckImageCache()
    {
        string path = System.IO.Path.Combine(System.IO.Path.GetTempPath(), Guid.NewGuid() + ".png");
        try
        {
            var encoder = new PngBitmapEncoder();
            encoder.Frames.Add(BitmapFrame.Create(BitmapSource.Create(1, 1, 96, 96,
                PixelFormats.Bgra32, null, new byte[] { 0, 0, 255, 255 }, 4)));
            using (var stream = System.IO.File.Create(path)) encoder.Save(stream);
            var loader = new BackgroundImageLoader();
            var first = AwaitOnDispatcher(loader.LoadAsync(path, 64, 64));
            Check(first.IsFrozen && ReferenceEquals(first, AwaitOnDispatcher(loader.LoadAsync(path, 64, 64))), "Unchanged image was decoded again.");
            System.IO.File.SetLastWriteTimeUtc(path, DateTime.UtcNow.AddSeconds(10));
            Check(!ReferenceEquals(first, AwaitOnDispatcher(loader.LoadAsync(path, 64, 64))), "Changed image was not reloaded.");
            System.IO.File.Delete(path);
            Check(!System.IO.File.Exists(path), "Image loading left the source file locked.");
        }
        finally { if (System.IO.File.Exists(path)) System.IO.File.Delete(path); }
        Console.WriteLine("PASS: image reuse, invalidation and file handle release.");
    }

    private static void CheckAsyncImagePresentation()
    {
        string path = System.IO.Path.Combine(System.IO.Path.GetTempPath(), Guid.NewGuid() + ".png");
        WriteTestImage(path, 2048, 1024);
        var border = new Border();
        var window = new Window { Width = 256, Height = 128, Content = border };
        using var presenter = new WindowBackgroundImage(window, border);
        try
        {
            var loader = new BackgroundImageLoader();
            var small = AwaitOnDispatcher(loader.LoadAsync(path, 256, 128));
            Check(small.IsFrozen && small.PixelWidth == 256 && small.PixelHeight == 128,
                "A large image was not decoded to the requested size.");
            var bigger = AwaitOnDispatcher(loader.LoadAsync(path, 512, 256));
            Check(bigger.PixelWidth == 512 && !ReferenceEquals(small, bigger), "Resize reused an undersized image.");
            Check(ReferenceEquals(bigger, AwaitOnDispatcher(loader.LoadAsync(path, 512, 256))),
                "The resized image was not cached.");
            loader.Clear();
            Check(!ReferenceEquals(bigger, AwaitOnDispatcher(loader.LoadAsync(path, 512, 256))),
                "Clearing the cache retained its bitmap.");
            using var canceled = new CancellationTokenSource();
            canceled.Cancel();
            bool canceledLoad = false;
            try { AwaitOnDispatcher(loader.LoadAsync(path, 256, 128, canceled.Token)); }
            catch (OperationCanceledException) { canceledLoad = true; }
            Check(canceledLoad, "A canceled image request still loaded.");

            window.Show();
            presenter.Apply(path, "Fill", 0.4, Brushes.Blue);
            var old = presenter.Loading;
            // These synchronous UI edits happen before dispatcher continuations can apply the old result.
            presenter.Apply(null, "Fill", 1, Brushes.Red);
            AwaitOnDispatcher(Complete(old));
            Check(ReferenceEquals(border.Background, Brushes.Red), "A stale decode restored a cleared background.");
            presenter.Apply(path, "Fill", 0.4, Brushes.Blue);
            AwaitOnDispatcher(Complete(presenter.Loading));
            var brush = (ImageBrush)border.Background;
            int initialWidth = ((BitmapSource)brush.ImageSource).PixelWidth;
            Check(initialWidth < 2048 && brush.Opacity == 0.4, "Image presentation ignored size or opacity.");
            window.Width = 768;
            Check(AwaitOnDispatcher(WaitFor(() => border.Background is ImageBrush resized
                && ((BitmapSource)resized.ImageSource).PixelWidth > initialWidth)),
                "Resizing the window did not decode a sharper image.");
            presenter.Apply(path, "Center", 1, Brushes.Blue);
            AwaitOnDispatcher(Complete(presenter.Loading));
            brush = (ImageBrush)border.Background;
            Check(brush.Stretch == Stretch.None && ((BitmapSource)brush.ImageSource).PixelWidth == 2048,
                "Center mode changed the native image scale.");
            presenter.Apply(path, "Tile", 1, Brushes.Blue);
            AwaitOnDispatcher(Complete(presenter.Loading));
            Check(((ImageBrush)border.Background).TileMode == TileMode.Tile, "Tile mode was lost.");
            presenter.Apply(path + ".missing", "Fill", 1, Brushes.Blue);
            AwaitOnDispatcher(Complete(presenter.Loading));
            Check(ReferenceEquals(border.Background, Brushes.Blue), "Missing image did not restore the fallback.");
            presenter.Apply(path, "Fill", 1, Brushes.Blue);
            var pending = presenter.Loading;
            presenter.Dispose();
            border.Background = Brushes.Green;
            AwaitOnDispatcher(Complete(pending));
            Check(ReferenceEquals(border.Background, Brushes.Green), "A closed image presenter updated its target.");

            foreach (Window note in new Window[]
            {
                new StickyNoteWindow(new StickyNoteModel { BackgroundImagePath = path }),
                new TaskListWindow(new TaskListModel { BackgroundImagePath = path })
            })
            {
                try
                {
                    note.Show();
                    var target = (Border)note.FindName("RootBorder");
                    Check(AwaitOnDispatcher(WaitFor(() => target.Background is ImageBrush)),
                        "The note/task window did not display its asynchronous background.");
                }
                finally { note.Close(); }
            }
            System.IO.File.Delete(path);
            Check(!System.IO.File.Exists(path), "Async loading left the image file locked.");
        }
        finally { window.Close(); System.IO.File.Delete(path); }
    }

    private static void WriteTestImage(string path, int width, int height)
    {
        var encoder = new PngBitmapEncoder();
        encoder.Frames.Add(BitmapFrame.Create(BitmapSource.Create(width, height, 96, 96,
            PixelFormats.Bgra32, null, new byte[width * height * 4], width * 4)));
        using var stream = System.IO.File.Create(path);
        encoder.Save(stream);
    }

    private static async Task<bool> Complete(Task task) { await task; return true; }

    private static async Task<bool> WaitFor(Func<bool> condition)
    {
        var deadline = Stopwatch.StartNew();
        while (!condition())
        {
            if (deadline.Elapsed > TimeSpan.FromSeconds(5)) return false;
            await Task.Delay(20);
        }
        return true;
    }

    private static void CheckHotKeyReplacement()
    {
        using var current = new HotKeyService();
        using var blocker = new HotKeyService();
        int callbacks = 0;
        Check(current.Register("Ctrl+Alt+Shift+F10", () => callbacks++), "Initial smoke-test hotkey is unavailable.");
        Check(blocker.Register("Ctrl+Alt+Shift+F11", () => { }), "Conflict-test hotkey is unavailable.");
        var field = typeof(HotKeyService).GetField("_source", BindingFlags.Instance | BindingFlags.NonPublic)!;
        var original = (HwndSource)field.GetValue(current)!;
        Check(!current.Register("Ctrl+Alt+Shift+F11", () => throw new Exception("replacement callback")),
            "Conflicting hotkey unexpectedly registered.");
        Check(ReferenceEquals(original, field.GetValue(current)), "Failed replacement disposed the original hotkey.");
        SendMessage(original.Handle, 0x0312, (IntPtr)0x5A11, IntPtr.Zero);
        Check(callbacks == 1, "Original hotkey callback no longer works.");
        Console.WriteLine("PASS: failed hotkey replacement preserves the original registration and callback.");
    }

    private static void CheckManagerVirtualization(App app)
    {
        var notes = (System.Collections.ObjectModel.ObservableCollection<StickyNoteModel>)app.Notes;
        for (int i = 0; i < 500; i++) notes.Add(new StickyNoteModel { Title = "Note " + i });
        var manager = new MainWindow();
        try
        {
            manager.Show();
            var list = (ListBox)manager.FindName("NoteList");
            var source = list.ItemsSource;
            var button = (Button)manager.FindName("RowViewButton");
            button.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            manager.UpdateLayout();
            manager.RefreshLists();
            manager.UpdateLayout();
            Check(ReferenceEquals(source, list.ItemsSource), "Manager replaced its collection view.");
            int realized = Enumerable.Range(0, list.Items.Count).Count(i => list.ItemContainerGenerator.ContainerFromIndex(i) != null);
            Check(realized > 0 && realized < 100, $"Row virtualization failed: {realized} of {list.Items.Count} containers realized.");

            // Search-only changes must refresh even when CustomSort stays null.
            var search = (TextBox)manager.FindName("SearchBox");
            search.Text = "Note 499";
            manager.RefreshLists();
            Check(list.Items.Count == 1 && ((StickyNoteModel)list.Items[0]).Title == "Note 499",
                "Search did not refresh an unsorted view.");
            search.Text = "no-matching-note";
            manager.RefreshLists();
            Check(list.Items.Count == 0 && ((TextBlock)manager.FindName("EmptyHint")).Visibility == Visibility.Visible,
                "Empty search results did not update the view and hint.");
            search.Clear();
            manager.RefreshLists();
            Check(list.Items.Count == 500, "Clearing search did not restore the collection.");
            var sortMenu = ((Button)manager.FindName("SortButton")).ContextMenu;
            var descending = sortMenu.Items.OfType<MenuItem>().Single(item => (string)item.Tag == "titleDesc");
            descending.RaiseEvent(new RoutedEventArgs(MenuItem.ClickEvent));
            Check(((StickyNoteModel)list.Items[0]).Title == "Note 99", "Descending title sort did not refresh.");
            Check(ReferenceEquals(source, list.ItemsSource), "Filtering or sorting replaced the manager view.");
        }
        finally { manager.Close(); notes.Clear(); }
        Console.WriteLine("PASS: manager startup, repeated refresh, filtering, sorting and virtualized rows for 500 notes.");
    }

    private static void CheckSettingsValidation(App app)
    {
        var invalid = AppSettings.Parse("""
            {"DefaultFontSize":-20,"WindowOpacity":4,"TaskListFontSize":0,"TaskListOpacity":-1,
             "DefaultColor":null,"NoteTextColor":"bad color","TitleTextColor":"bad color",
             "ButtonColor":null,"TaskListColor":"bad color","TaskListTextColor":null,
             "ToggleWindowsHotKey":null,"RecentColors":[null,"bad color","#FF112233","#ff112233"],
             "NoteSettingsWidth":-1,"NoteSettingsHeight":1e300,"SettingsWindowWidth":0,"SettingsWindowHeight":-1}
            """);
        Check(invalid.DefaultFontSize == 14 && invalid.TaskListFontSize == 14 && invalid.WindowOpacity == 1
            && invalid.TaskListOpacity == 0, "Invalid font/opacity values survived validation.");
        Check(invalid.NoteSettingsWidth == 360 && invalid.NoteSettingsHeight == 4096
            && invalid.SettingsWindowWidth == 380 && invalid.SettingsWindowHeight == 470,
            "Invalid window dimensions survived validation.");
        Check(invalid.RecentColors.SequenceEqual(new[] { "#FF112233" }) && invalid.ToggleWindowsHotKey == "",
            "Null/invalid/duplicate palette or hotkey values survived validation.");
        foreach (var color in new[] { invalid.DefaultColor, invalid.NoteTextColor, invalid.TitleTextColor,
            invalid.ButtonColor, invalid.TaskListColor, invalid.TaskListTextColor })
            Check(AppearanceHelper.TryParseColor(color, out _), "An invalid color survived validation.");
        var legacy = AppSettings.Parse("""{"DefaultFontSize":24,"WindowOpacity":0.4,"DefaultColor":"#FF123456","RecentColors":null}""");
        Check(legacy.TaskListFontSize == 24 && legacy.TaskListOpacity == 0.4
            && legacy.TaskListColor == "#FF123456" && legacy.RecentColors.Count == AppearanceHelper.MaxRecentColors,
            "Legacy task defaults did not migrate from validated note defaults.");
        legacy.DefaultFontSize = 20;
        legacy.Normalize();
        Check(legacy.TaskListFontSize == 24, "Independent task defaults changed with note defaults.");
        invalid.DefaultFontSize = double.NaN;
        invalid.WindowOpacity = double.PositiveInfinity;
        invalid.NoteSettingsWidth = double.PositiveInfinity;
        invalid.Normalize();
        Check(invalid.DefaultFontSize == 14 && invalid.WindowOpacity == 1 && invalid.NoteSettingsWidth == 360,
            "Non-finite values survived validation.");
        var upper = AppSettings.Parse("""{"DefaultFontSize":1e300,"TaskListFontSize":0.1,"RecentColors":[]}""");
        Check(upper.DefaultFontSize == 48 && upper.TaskListFontSize == 8 && upper.RecentColors.Count > 0,
            "Extreme fonts or empty palettes survived validation.");

        // New notes use validated defaults directly. Exercise their real WPF font assignment.
        var note = new StickyNoteWindow(new StickyNoteModel { FontSize = invalid.DefaultFontSize,
            Color = invalid.DefaultColor, Opacity = invalid.WindowOpacity });
        try
        {
            note.Show();
            Check(((TextBox)note.FindName("NoteTextBox")).FontSize == 14, "Validated defaults could not create a note.");
        }
        finally { note.Close(); }
    }

    private static void CheckTaskDepthLimit()
    {
        var model = new TaskListModel();
        var task = new TaskItem { IsExpanded = false };
        model.Items.Add(task);
        for (int i = 1; i < TaskTreeLimits.MaximumDepth; i++)
        {
            var child = new TaskItem { IsExpanded = false };
            task.SubItems.Add(child);
            task = child;
        }
        int warnings = 0;
        var window = new TaskListWindow(model, () => warnings++);
        try
        {
            typeof(TaskListWindow).GetMethod("AddSubTask", BindingFlags.Instance | BindingFlags.NonPublic)!
                .Invoke(window, new object[] { task });
            Check(task.SubItems.Count == 0 && warnings == 1,
                "Depth limit mutated the tree or failed to explain the limit.");
            var data = StoreDataCodec.Parse(StoreDataCodec.Serialize(new StoreData { TaskLists = [model] }));
            Check(data.TaskLists.Count == 1, "Depth-limited tree could not be saved and reopened.");
        }
        finally { window.Close(); }
    }

    private static void CheckLockedTaskEditing()
    {
        var root = new TaskItem { Text = "root", IsExpanded = true };
        var child = new TaskItem { Text = "child" };
        root.SubItems.Add(child);
        var model = new TaskListModel { IsLocked = true, ShowCompleted = true };
        model.Items.Add(root);
        var window = new TaskListWindow(model);
        try
        {
            window.Show();
            window.UpdateLayout();
            foreach (var item in new[] { root, child })
            {
                var textbox = (TextBox?)typeof(TaskListWindow)
                    .GetMethod("FindTextBoxForItem", BindingFlags.Instance | BindingFlags.NonPublic)!
                    .Invoke(window, new object[] { item });
                Check(textbox != null && textbox.IsReadOnly, "Locked task text was editable.");
                foreach (var key in new[] { Key.Enter, Key.Tab })
                {
                    var args = new KeyEventArgs(Keyboard.PrimaryDevice, PresentationSource.FromVisual(textbox!),
                        Environment.TickCount, key) { RoutedEvent = Keyboard.PreviewKeyDownEvent };
                    textbox!.RaiseEvent(args);
                }
            }
            // Also guard alternate UI entry points, including stale/previously queued clicks.
            ((Button)window.FindName("AddTaskButton")).RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            typeof(TaskListWindow).GetMethod("AddSubTask", BindingFlags.Instance | BindingFlags.NonPublic)!
                .Invoke(window, new object[] { root });
            VisualDescendants(window).OfType<Button>()
                .Single(button => button.DataContext == root && button.ToolTip?.ToString() == "删除任务")
                .RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            Check(model.Items.Count == 1 && root.SubItems.Count == 1 && child.SubItems.Count == 0,
                "Enter, Tab or an alternate command mutated a locked task tree.");

            var checkbox = VisualDescendants(window).OfType<CheckBox>().First(box => box.DataContext == root);
            checkbox.IsChecked = true;
            Check(root.IsDone, "Locking prevented marking a task complete.");
            checkbox.IsChecked = false;
            ((Button)window.FindName("LockButton")).RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            window.UpdateLayout();
            var editable = VisualDescendants(window).OfType<TextBox>().First(box => box.DataContext == root);
            Check(!model.IsLocked && !editable.IsReadOnly, "Unlocking did not restore editing.");
            foreach (var key in new[] { Key.Enter, Key.Tab })
                editable.RaiseEvent(new KeyEventArgs(Keyboard.PrimaryDevice, PresentationSource.FromVisual(editable),
                    Environment.TickCount, key) { RoutedEvent = Keyboard.PreviewKeyDownEvent });
            Check(model.Items.Count == 2 && root.SubItems.Count == 2,
                "Unlocking did not restore Enter and Tab task creation.");
        }
        finally { window.Close(); }
        Console.WriteLine("PASS: locked roots and children reject structural edits, completion remains available, and unlocking restores keyboard editing.");
    }

    private static IEnumerable<DependencyObject> VisualDescendants(DependencyObject parent)
    {
        for (int i = 0; i < VisualTreeHelper.GetChildrenCount(parent); i++)
        {
            var child = VisualTreeHelper.GetChild(parent, i);
            yield return child;
            foreach (var descendant in VisualDescendants(child)) yield return descendant;
        }
    }

    private static void CheckExitProtection(SmokeApp app)
    {
        var notes = (System.Collections.ObjectModel.ObservableCollection<StickyNoteModel>)app.Notes;
        var lists = (System.Collections.ObjectModel.ObservableCollection<TaskListModel>)app.TaskLists;
        var note = new StickyNoteModel { Text = "unsaved text" };
        var list = new TaskListModel();
        notes.Add(note);
        lists.Add(list);
        app.OpenNote(note);
        app.OpenTaskList(list);
        var windows = app.Windows.Cast<Window>().ToArray();
        try
        {
            int prompts = 0;
            app.SnapshotWriter = _ => false;
            Check(app.CancelSessionEnding() && app.SaveWarnings == 1 && windows.All(window => window.IsVisible),
                "A failed save allowed Windows logoff or closed editing windows.");
            app.RetryDecision = () =>
            {
                prompts++;
                Check(windows.All(window => window.IsVisible), "Windows closed before the retry/cancel decision.");
                return false;
            };
            Check(!AwaitOnDispatcher(app.RequestExitAsync()), "Failed write allowed exit.");
            Check(!app.ExitCompleted && prompts == 1 && windows.All(window => window.IsVisible),
                "Canceling exit discarded the open editing session.");
            Check(notes.Contains(note) && lists.Contains(list) && note.Text == "unsaved text",
                "Canceling exit discarded in-memory models.");

            app.SnapshotWriter = _ => true;
            note.FontSize = double.NaN; // Serialization failure must also prevent shutdown.
            Check(!AwaitOnDispatcher(app.RequestExitAsync()) && !app.ExitCompleted && prompts == 2,
                "Serialization failure allowed exit.");
            note.FontSize = 14;

            int writes = 0;
            var snapshots = new System.Collections.Concurrent.ConcurrentQueue<string>();
            using var started = new ManualResetEventSlim();
            using var release = new ManualResetEventSlim();
            app.SnapshotWriter = json =>
            {
                snapshots.Enqueue(json);
                int attempt = Interlocked.Increment(ref writes);
                if (attempt == 1)
                {
                    started.Set();
                    if (!release.Wait(TimeSpan.FromSeconds(10))) throw new TimeoutException();
                    return false;
                }
                return attempt > 2;
            };
            app.RetryDecision = () => { prompts++; return true; };
            var exit = app.RequestExitAsync();
            try
            {
                Check(started.Wait(TimeSpan.FromSeconds(10)), "Exit did not start saving.");
                Check(!AwaitOnDispatcher(app.RequestExitAsync()), "A second exit request was accepted while saving.");
                note.Text = "edited while saving";
                app.SaveAll();
            }
            finally { release.Set(); }
            Check(AwaitOnDispatcher(exit) && app.ExitCompleted, "Exit did not recover when saving became available.");
            var saved = StoreDataCodec.Parse(snapshots.Last());
            Check(AssertSingle(saved.Notes).Text == "edited while saving" && AssertSingle(saved.Notes).IsOpen,
                "Exit lost edits made during saving or the original open state.");
            Check(AssertSingle(saved.TaskLists).IsOpen && writes >= 3 && prompts == 3,
                "Retry did not save successfully or task list open state was lost.");
        }
        finally
        {
            foreach (var window in windows) window.Close();
            notes.Clear();
            lists.Clear();
        }
        Console.WriteLine("PASS: write/serialization failure cancels exit, preserves windows and models, and later saves include concurrent edits.");
    }

    private static T AssertSingle<T>(IEnumerable<T> items) => items.Single();

    private static T AwaitOnDispatcher<T>(Task<T> task)
    {
        if (!task.IsCompleted)
        {
            var frame = new DispatcherFrame();
            _ = task.ContinueWith(_ => Application.Current.Dispatcher.BeginInvoke(
                new Action(() => frame.Continue = false)), TaskScheduler.Default);
            Dispatcher.PushFrame(frame);
        }
        return task.GetAwaiter().GetResult();
    }

    private static void CheckPublishedApplication(string executable)
    {
        using var process = Process.Start(new ProcessStartInfo(executable)
        {
            UseShellExecute = false,
            WorkingDirectory = System.IO.Path.GetDirectoryName(executable)!,
            RedirectStandardOutput = true,
            RedirectStandardError = true
        })
            ?? throw new Exception("Published application did not start.");
        var output = process.StandardOutput.ReadToEndAsync();
        var errors = process.StandardError.ReadToEndAsync();
        try
        {
            // A tray/system-events thread can become idle before WPF's manager is ready.
            // Wait for the actual control instead of treating MainWindowHandle as readiness.
            AutomationElement? root = null;
            AutomationElement? create = null;
            var startup = Stopwatch.StartNew();
            while (startup.Elapsed < TimeSpan.FromSeconds(20))
            {
                Check(!process.HasExited, "Published application exited before displaying its manager.");
                var windows = AutomationElement.RootElement.FindAll(TreeScope.Children,
                    new PropertyCondition(AutomationElement.ProcessIdProperty, process.Id));
                foreach (AutomationElement window in windows)
                {
                    try
                    {
                        var button = window.FindFirst(TreeScope.Descendants,
                            new PropertyCondition(AutomationElement.AutomationIdProperty, "AddNoteButton"));
                        if (button == null) continue;
                        root = window;
                        create = button;
                        break;
                    }
                    catch (ElementNotAvailableException) { }
                }
                if (create != null) break;
                Thread.Sleep(100);
            }
            Check(create != null, "Published manager's New button did not become available within 20 seconds.");
            var managerHandle = (IntPtr)root!.Current.NativeWindowHandle;
            ((InvokePattern)create!.GetCurrentPattern(InvokePattern.Pattern)).Invoke();
            var deadline = Stopwatch.StartNew();
            bool noteOpened = false;
            while (deadline.Elapsed < TimeSpan.FromSeconds(10))
            {
                var windows = AutomationElement.RootElement.FindAll(TreeScope.Children,
                    new PropertyCondition(AutomationElement.ProcessIdProperty, process.Id));
                noteOpened = windows.Cast<AutomationElement>().Any(window => window.Current.Name == "便利贴");
                if (noteOpened) break;
                Thread.Sleep(100);
            }
            Check(noteOpened, "Published application did not create a note through its UI.");
            int shutdown = RegisterWindowMessage("StickyNoteWPF_Shutdown");
            PostMessage(managerHandle, shutdown, IntPtr.Zero, IntPtr.Zero);
            Check(process.WaitForExit(15000), "Published application did not exit and flush saves.");
            Check(process.ExitCode == 0, "Published application exited with an error.");
            string data = System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                "StickyNoteWPF", "notes.json");
            using var saved = System.Text.Json.JsonDocument.Parse(System.IO.File.ReadAllText(data));
            Check(saved.RootElement.GetProperty("Notes").GetArrayLength() > 0, "UI-created note was not persisted.");
        }
        catch (Exception ex)
        {
            if (!process.HasExited) process.Kill(entireProcessTree: true);
            process.WaitForExit(5000);
            string stdout = output.WaitAsync(TimeSpan.FromSeconds(2)).GetAwaiter().GetResult();
            string stderr = errors.WaitAsync(TimeSpan.FromSeconds(2)).GetAwaiter().GetResult();
            string log = System.IO.File.Exists(Logger.LogPath)
                ? string.Join("\n", System.IO.File.ReadLines(Logger.LogPath).TakeLast(30)) : "No application log was written.";
            throw new InvalidOperationException($"Published smoke failed: {ex.Message}\nstdout: {stdout}\nstderr: {stderr}\nlog: {log}", ex);
        }
        finally { if (!process.HasExited) process.Kill(entireProcessTree: true); }
        Console.WriteLine("PASS: published application starts, creates a note through UI automation and saves on exit.");
    }

    private static void Check(bool condition, string message)
    {
        if (!condition) throw new InvalidOperationException(message);
    }

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool IsWindowEnabled(IntPtr hwnd);

    [DllImport("user32.dll")]
    private static extern IntPtr SendMessage(IntPtr hwnd, int message, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern int RegisterWindowMessage(string name);
    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool PostMessage(IntPtr hwnd, int message, IntPtr wParam, IntPtr lParam);
}
