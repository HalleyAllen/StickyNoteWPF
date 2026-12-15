using System.Windows;
using System.Windows.Automation;
using System.Windows.Automation.Peers;
using System.Windows.Automation.Provider;
using System.Windows.Controls;
using System.Windows.Threading;
using StickyNoteWPF;

internal static class WorkspaceChecks
{
    public static void Run(SettingsWindow settings, Action<Window, string> render)
    {
        var toggle = (CheckBox)settings.FindName("DarkModeCheck");
        var original = App.Current.Settings.DarkMode;
        var peer = new CheckBoxAutomationPeer(toggle);
        var provider = (IToggleProvider)peer.GetPattern(PatternInterface.Toggle);
        provider.Toggle();
        if (App.Current.Settings.DarkMode == original)
            throw new InvalidOperationException("设置开关必须通过标准自动化操作更新真实主题。");
        provider.Toggle();
        if (App.Current.Settings.DarkMode != original)
            throw new InvalidOperationException("关闭主题开关必须恢复原主题。");
        if (AutomationProperties.GetName(toggle) != "深色模式")
            throw new InvalidOperationException("设置开关缺少辅助功能名称。");

        var width = settings.Width;
        var height = settings.Height;
        try
        {
            settings.Width = settings.MinWidth;
            settings.Height = settings.MinHeight;
            settings.SelectSection(SettingsSection.General);
            settings.Dispatcher.Invoke(() => { }, DispatcherPriority.ApplicationIdle);
            settings.UpdateLayout();
            var tabs = (TabControl)settings.FindName("SettingsTabs");
            foreach (TabItem item in tabs.Items)
            {
                var position = item.TranslatePoint(new Point(), settings);
                if (position.X < 0 || position.X + item.ActualWidth > settings.ActualWidth
                    || item.ActualWidth < 80 || item.ActualHeight < 36)
                    throw new InvalidOperationException("最小设置窗口的标签入口被截断或不可用。");
            }
            render(settings, "settings-general-small");
            var scroll = (ScrollViewer)((TabItem)tabs.Items[0]).Content;
            scroll.ScrollToBottom();
            settings.UpdateLayout();
            render(settings, "settings-general-small-bottom");
        }
        finally { settings.Width = width; settings.Height = height; }
        Console.WriteLine("PASS: settings switches retain native automation behavior; all sections fit the minimum window.");
    }
}
