using System.Collections;
using System.ComponentModel;
using System.Windows.Data;
using System.Windows.Threading;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Animation;
using StickyNoteWPF.Models;
using StickyNoteWPF.Services;
using Control = System.Windows.Controls.Control;
using Button = System.Windows.Controls.Button;
using HorizontalAlignment = System.Windows.HorizontalAlignment;

namespace StickyNoteWPF;

public partial class MainWindow : Window
{
    private bool _showTasks;
    private bool _showArchive;
    private ListCollectionView? _noteView;
    private ListCollectionView? _taskView;
    private readonly DispatcherTimer _searchTimer = new() { Interval = TimeSpan.FromMilliseconds(180) };
    private bool _refreshing;

    // ===== 便利贴 / 任务清单 各自独立的浏览状态（与「默认外观」一致，互不影响）=====
    private bool _rowViewNotes;                 // 便利贴页视图：false=卡片, true=列表
    private bool _rowViewTasks;                 // 任务清单页视图：false=卡片, true=列表
    private string _searchNoteText = "";        // 便利贴页搜索关键字
    private string _searchTaskText = "";        // 任务清单页搜索关键字
    private string _sortNoteTag = "none";       // 便利贴页排序 none | titleAsc | titleDesc
    private string _sortTaskTag = "none";       // 任务清单页排序 none | titleAsc | titleDesc

    // 当前标签页对应读取的那一套状态
    private bool CurrentRowView => _showTasks ? _rowViewTasks : _rowViewNotes;
    private string CurrentSearchText => _showTasks ? _searchTaskText : _searchNoteText;
    private string CurrentSortTag => _showTasks ? _sortTaskTag : _sortNoteTag;

    public MainWindow()
    {
        InitializeComponent();
        ApplySidebarState();
        _noteView = new ListCollectionView((IList)App.Current.Notes);
        _taskView = new ListCollectionView((IList)App.Current.TaskLists);
        _noteView.Filter = item => item is StickyNoteModel note && note.IsArchived == _showArchive &&
            (string.IsNullOrWhiteSpace(_searchNoteText) || ContainsIgnoreCase(note.Title, _searchNoteText.Trim())
                || ContainsIgnoreCase(note.Text, _searchNoteText.Trim()));
        _taskView.Filter = item => item is TaskListModel list && list.IsArchived == _showArchive &&
            (string.IsNullOrWhiteSpace(_searchTaskText) || TaskMatches(list, _searchTaskText.Trim()));
        NoteList.ItemsSource = _noteView;
        TaskListBox.ItemsSource = _taskView;
        _searchTimer.Tick += SearchTimer_Tick;
        AddNoteButton.Click += (_, _) =>
        {
            if (_showTasks)
                App.Current.CreateTaskList();
            else
                App.Current.CreateNote();
        };
        ShowWindowsButton.Click += (_, _) => App.Current.ShowAllWindows();
        DefaultAppearanceButton.Click += (_, _) => App.Current.OpenDefaultAppearance(_showTasks);
        SettingsButton.Click += (_, _) => App.Current.OpenSettings();
        MinButton.Click += (_, _) => WindowState = WindowState.Minimized;
        CloseButton.Click += (_, _) => Close();
        TitleBar.MouseLeftButtonDown += (_, e) =>
        {
            if (e.LeftButton == MouseButtonState.Pressed)
                DragMove();
        };
        NoteList.MouseDoubleClick += (_, _) =>
        {
            if (NoteList.SelectedItem is StickyNoteModel note)
                App.Current.OpenNote(note);
        };
        TaskListBox.MouseDoubleClick += (_, _) =>
        {
            if (TaskListBox.SelectedItem is TaskListModel list)
                App.Current.OpenTaskList(list);
        };
        Loaded += (_, _) =>
        {
            Width = Math.Min(Width, SystemParameters.WorkArea.Width);
            Height = Math.Min(Height, SystemParameters.WorkArea.Height);
            RefreshLists();
            UpdateNavVisuals();
            UpdateViewButtons();
            UpdateSortCheck();
            var source = HwndSource.FromHwnd(new WindowInteropHelper(this).Handle);
            source.AddHook(WndProc);
        };
    }

    private void SidebarToggle_Click(object sender, RoutedEventArgs e)
    {
        App.Current.Settings.SidebarCollapsed = !App.Current.Settings.SidebarCollapsed;
        ApplySidebarState();
        App.Current.Settings.Save();
    }

    private void ApplySidebarState()
    {
        var collapsed = App.Current.Settings.SidebarCollapsed;
        SidebarColumn.Width = new GridLength(collapsed ? 64 : 148);
        SetNavigationMode(NavNotes, NotesNavIcon, NotesNavLabel, false);
        SetNavigationMode(NavTasks, TasksNavIcon, TasksNavLabel, false);
        SetNavigationMode(NavArchive, ArchiveNavIcon, ArchiveNavLabel, false);
        SetNavigationMode(SettingsButton, SettingsNavIcon, SettingsNavLabel, true);
        SidebarToggleLabel.Visibility = collapsed ? Visibility.Collapsed : Visibility.Visible;
        SidebarToggleIcon.Margin = collapsed ? new Thickness(0) : new Thickness(0, 0, 8, 0);
        SidebarToggleIcon.SetResourceReference(VectorIcon.DataProperty,
            collapsed ? "UiSidebarExpandGeometry" : "UiSidebarCollapseGeometry");
        SidebarToggleButton.HorizontalContentAlignment = collapsed ? HorizontalAlignment.Center : HorizontalAlignment.Left;
        SidebarToggleButton.Padding = collapsed ? new Thickness(0, 7, 0, 7) : new Thickness(12, 7, 12, 7);
        System.Windows.Automation.AutomationProperties.SetName(SidebarToggleButton, collapsed ? "展开侧栏" : "收起侧栏");

        void SetNavigationMode(Button button, VectorIcon icon, TextBlock label, bool settings)
        {
            label.Visibility = collapsed ? Visibility.Collapsed : Visibility.Visible;
            icon.Margin = collapsed ? new Thickness(0) : new Thickness(0, 0, settings ? 10 : 8, 0);
            button.HorizontalContentAlignment = collapsed ? HorizontalAlignment.Center : HorizontalAlignment.Left;
            button.Padding = collapsed ? new Thickness(0, 11, 0, 11)
                : settings ? new Thickness(12, 10, 12, 10) : new Thickness(16, 11, 16, 11);
            button.MinHeight = 42;
        }
    }

    private IntPtr WndProc(IntPtr hwnd, int msg, IntPtr wParam, IntPtr lParam, ref bool handled)
    {
        if (msg == App.ActivateMessage)
        {
            App.Current.ActivateFromOtherInstance();
            handled = true;
        }
        else if (msg == App.ShutdownMessage)
        {
            // 新实例请求接管：正常退出并存盘（释放互斥锁），由新实例启动
            Logger.Log("MainWindow.WndProc: 收到 ShutdownMessage，准备退出存盘");
            App.Current.ExitApp();
            handled = true;
        }
        return IntPtr.Zero;
    }

    private void NavNotes_Click(object sender, RoutedEventArgs e) => SwitchTab(false);
    private void NavTasks_Click(object sender, RoutedEventArgs e) => SwitchTab(true);
    private void NavArchive_Click(object sender, RoutedEventArgs e) => SwitchTab(_showTasks, true);

    private void ArchiveKind_Changed(object sender, SelectionChangedEventArgs e)
    {
        if (_showArchive && _noteView is not null && _showTasks != (ArchiveKindBox.SelectedIndex == 1))
            SwitchTab(ArchiveKindBox.SelectedIndex == 1, true);
    }

    private void ArchiveItem_Click(object sender, RoutedEventArgs e)
    {
        switch ((sender as FrameworkElement)?.DataContext)
        {
            case StickyNoteModel note: App.Current.SetArchived(note, !note.IsArchived); break;
            case TaskListModel list: App.Current.SetArchived(list, !list.IsArchived); break;
        }
        RefreshLists();
        e.Handled = true;
    }

    // 标题文本框会处理鼠标事件，先在容器的隧道阶段选中卡片，再保留正常编辑行为。
    private void Card_PreviewMouseDown(object sender, MouseButtonEventArgs e)
    {
        if (e.ChangedButton == MouseButton.Left && sender is ListBoxItem item)
            item.IsSelected = true;
    }

    private void Card_GotKeyboardFocus(object sender, KeyboardFocusChangedEventArgs e)
    {
        if (sender is ListBoxItem item) item.IsSelected = true;
    }

    private void SwitchTab(bool showTasks, bool archived = false)
    {
        _showTasks = showTasks;
        _showArchive = archived;
        ArchiveKindBox.Visibility = archived ? Visibility.Visible : Visibility.Collapsed;
        ArchiveKindBox.SelectedIndex = showTasks ? 1 : 0;
        AddNoteButton.Visibility = archived ? Visibility.Collapsed : Visibility.Visible;
        DefaultAppearanceButton.Visibility = archived ? Visibility.Collapsed : Visibility.Visible;
        ShowWindowsButton.Visibility = archived ? Visibility.Collapsed : Visibility.Visible;
        NoteList.Visibility = showTasks ? Visibility.Collapsed : Visibility.Visible;
        TaskListBox.Visibility = showTasks ? Visibility.Visible : Visibility.Collapsed;
        AddNoteButton.ToolTip = showTasks ? "新建任务清单" : "新建便利贴";

        UpdateNavVisuals();
        ApplyCurrentView();             // 应用该类目记忆的卡片/列表视图
        SearchBox.Text = CurrentSearchText;  // 搜索框恢复为该类目自己的关键字
        UpdateSortCheck();              // 排序菜单勾选为该类目自己的排序方式
        RefreshLists();                 // 兜底刷新（SearchBox 文字未变化时不会触发 TextChanged）
    }

    // 左侧导航选中态：淡灰底色、加深文字。
    private void UpdateNavVisuals()
    {
        PageTitle.Text = _showArchive ? "归档" : _showTasks ? "任务清单" : "便利贴";
        NavNotes.SetResourceReference(Control.ForegroundProperty, !_showArchive && !_showTasks ? "UiText" : "UiMuted");
        NavNotes.FontWeight = !_showArchive && !_showTasks ? FontWeights.SemiBold : FontWeights.Normal;
        NavTasks.SetResourceReference(Control.ForegroundProperty, !_showArchive && _showTasks ? "UiText" : "UiMuted");
        NavTasks.FontWeight = !_showArchive && _showTasks ? FontWeights.SemiBold : FontWeights.Normal;
        NavArchive.SetResourceReference(Control.ForegroundProperty, _showArchive ? "UiText" : "UiMuted");
        NavArchive.FontWeight = _showArchive ? FontWeights.SemiBold : FontWeights.Normal;
        NavIndicatorNotes.Opacity = !_showArchive && !_showTasks ? 1 : 0;
        NavIndicatorTasks.Opacity = !_showArchive && _showTasks ? 1 : 0;
        NavIndicatorArchive.Opacity = _showArchive ? 1 : 0;
        DefaultAppearanceButton.ToolTip = _showTasks
            ? "默认外观：设置新建任务清单的默认样式（不影响便利贴与已创建的任务清单）"
            : "默认外观：设置新建便利贴的默认样式（不影响任务清单与已创建的便利贴）";
    }

    private void DeleteNoteButton_Click(object sender, RoutedEventArgs e)
    {
        if (sender is System.Windows.Controls.Button { DataContext: StickyNoteModel note })
        {
            Logger.Log($"主窗口点击删除便签：标题=\"{note.Title}\" Id={note.Id}");
            App.Current.DeleteNote(note);
        }
        else
        {
            Logger.Log($"主窗口删除便签按钮点击但未识别数据上下文（sender 类型={sender?.GetType().Name}）");
        }
    }

    private void DeleteTaskListButton_Click(object sender, RoutedEventArgs e)
    {
        if (sender is System.Windows.Controls.Button { DataContext: TaskListModel list })
        {
            Logger.Log($"主窗口点击删除任务清单：标题=\"{list.Title}\" Id={list.Id}");
            App.Current.DeleteTaskList(list);
        }
        else
        {
            Logger.Log($"主窗口删除清单按钮点击但未识别数据上下文（sender 类型={sender?.GetType().Name}）");
        }
    }

    private void TitleTextBox_TextChanged(object sender, TextChangedEventArgs e)
    {
        if (!_refreshing && sender is System.Windows.Controls.TextBox { IsKeyboardFocusWithin: true } box && box.DataContext is StickyNoteModel note)
            App.Current.RefreshNote(note, titleOnly: true);
    }

    private void TaskTitleTextBox_TextChanged(object sender, TextChangedEventArgs e)
    {
        if (!_refreshing && sender is System.Windows.Controls.TextBox { IsKeyboardFocusWithin: true } box && box.DataContext is TaskListModel list)
            App.Current.RefreshTaskList(list, titleOnly: true);
    }

    public void ScheduleRefresh()
    {
        _searchTimer.Stop();
        _searchTimer.Start();
    }

    private void SearchTimer_Tick(object? sender, EventArgs e)
    {
        _searchTimer.Stop();
        RefreshLists();
    }

    public void RefreshLists()
    {
        if (_noteView == null || _taskView == null || _refreshing) return;
        _searchTimer.Stop();
        _refreshing = true;
        try
        {
            var view = _showTasks ? _taskView : _noteView;
            using (view.DeferRefresh())
            {
                string sortTag = CurrentSortTag;
                view.CustomSort = sortTag == "none" ? null : Comparer<object>.Create((a, b) =>
                {
                    string? left = a is StickyNoteModel note ? note.Title : ((TaskListModel)a).Title;
                    string? right = b is StickyNoteModel other ? other.Title : ((TaskListModel)b).Title;
                    int comparison = StringComparer.OrdinalIgnoreCase.Compare(left, right);
                    return sortTag == "titleDesc" ? -comparison : comparison;
                });
                // CustomSort marks the view for refresh, including when set to null.
                // DeferRefresh performs that refresh once when this scope ends.
            }
            bool totalEmpty = _showTasks ? !App.Current.TaskLists.Any(list => list.IsArchived == _showArchive)
                : !App.Current.Notes.Any(note => note.IsArchived == _showArchive);
            EmptyHint.Visibility = view.IsEmpty ? Visibility.Visible : Visibility.Collapsed;
            EmptyHint.Text = _showArchive
                ? totalEmpty ? "暂无归档，日常列表中的「归档」按钮可将内容收起。" : "没有找到匹配的归档内容"
                : _showTasks
                ? totalEmpty ? "还没有任务清单，点击右上角「＋ 新建」创建第一个吧。" : "没有找到匹配的任务清单"
                : totalEmpty ? "还没有便利贴，点击右上角「＋ 新建」创建第一张吧。" : "没有找到匹配的便利贴";
        }
        finally { _refreshing = false; }
    }

    // ====== 搜索 / 排序 ======

    private void SearchBox_TextChanged(object sender, TextChangedEventArgs e)
    {
        // 只写入当前标签页的搜索关键字，切换标签后另一类目不会被此关键字过滤
        if (_showTasks) _searchTaskText = SearchBox.Text;
        else _searchNoteText = SearchBox.Text;
        ScheduleRefresh();
    }

    private void SortButton_Click(object sender, RoutedEventArgs e)
    {
        if (SortButton.ContextMenu is System.Windows.Controls.ContextMenu menu)
        {
            menu.PlacementTarget = SortButton;
            menu.IsOpen = true;
        }
    }

    private void SortMenuItem_Click(object sender, RoutedEventArgs e)
    {
        if (sender is System.Windows.Controls.MenuItem mi && mi.Tag is string tag)
        {
            // 只修改当前标签页的排序方式，两类目互不影响
            if (_showTasks) _sortTaskTag = tag;
            else _sortNoteTag = tag;
            RefreshLists();
            UpdateSortCheck();
        }
    }

    private void UpdateSortCheck()
    {
        if (SortButton.ContextMenu is not System.Windows.Controls.ContextMenu menu) return;
        foreach (var item in menu.Items)
            if (item is System.Windows.Controls.MenuItem mi)
                mi.IsChecked = string.Equals(mi.Tag as string, CurrentSortTag, StringComparison.Ordinal);
        SortButton.ToolTip = CurrentSortTag switch
        {
            "titleAsc" => "排序方式：按标题 A→Z",
            "titleDesc" => "排序方式：按标题 Z→A",
            _ => "排序方式：默认排序"
        };
    }

    private static bool TaskMatches(TaskListModel list, string kw)
        => ContainsIgnoreCase(list.Title, kw) || TaskItemsMatch(list.Items, kw);

    private static bool TaskItemsMatch(IEnumerable<TaskItem> items, string kw)
    {
        foreach (var item in items)
            if (ContainsIgnoreCase(item.Text, kw) || TaskItemsMatch(item.SubItems, kw))
                return true;
        return false;
    }

    private static bool ContainsIgnoreCase(string? text, string kw)
        => !string.IsNullOrEmpty(text) && text.Contains(kw, StringComparison.OrdinalIgnoreCase);

    // ====== 卡片 / 列表视图切换 ======

    private void CardViewButton_Click(object sender, RoutedEventArgs e) => SetViewMode(false);
    private void RowViewButton_Click(object sender, RoutedEventArgs e) => SetViewMode(true);

    // 只修改当前标签页的视图模式，两类目各自的卡片/列表选择互不影响
    private void SetViewMode(bool rowView)
    {
        if (CurrentRowView == rowView) return;
        if (_showTasks) _rowViewTasks = rowView;
        else _rowViewNotes = rowView;
        ApplyCurrentView();
    }

    // 把当前标签页记忆的视图模式应用到当前可见的列表上
    private void ApplyCurrentView()
    {
        bool row = CurrentRowView;
        if (_showTasks)
        {
            TaskListBox.ItemTemplate = (DataTemplate)FindResource(row ? "TaskRowTemplate" : "TaskCardTemplate");
            TaskListBox.ItemsPanel = (ItemsPanelTemplate)FindResource(row ? "RowViewPanel" : "CardViewPanel");
        }
        else
        {
            NoteList.ItemTemplate = (DataTemplate)FindResource(row ? "NoteRowTemplate" : "NoteCardTemplate");
            NoteList.ItemsPanel = (ItemsPanelTemplate)FindResource(row ? "RowViewPanel" : "CardViewPanel");
        }
        UpdateViewButtons();
    }

    protected override void OnClosed(EventArgs e)
    {
        _searchTimer.Stop();
        _searchTimer.Tick -= SearchTimer_Tick;
        base.OnClosed(e);
    }

    private void UpdateViewButtons()
    {
        var activeBg = System.Windows.Media.Brushes.Transparent;
        var idleBg = System.Windows.Media.Brushes.Transparent;

        bool row = CurrentRowView;
        CardViewButton.Background = row ? idleBg : activeBg;
        CardViewButton.SetResourceReference(Control.ForegroundProperty, row ? "UiMuted" : "UiText");
        RowViewButton.Background = row ? activeBg : idleBg;
        RowViewButton.SetResourceReference(Control.ForegroundProperty, row ? "UiText" : "UiMuted");
    }
}
