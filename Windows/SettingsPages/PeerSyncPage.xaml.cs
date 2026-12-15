using System.Windows.Controls;
using System.Net;
using System.Windows;
using System.Windows.Threading;
using StickyNoteWPF.Sync;
using StickyNoteWPF.Services;

namespace StickyNoteWPF;

public partial class PeerSyncPage : System.Windows.Controls.UserControl
{
    private PeerSyncHost? _host;
    private bool _busy, _receiving, _stopping;
    private bool _firewallBusy;
    private readonly DispatcherTimer _timer = new() { Interval = TimeSpan.FromSeconds(1) };

    public PeerSyncPage()
    {
        InitializeComponent();
        AddressBox.ItemsSource = PeerInvitation.LocalAddresses();
        AddressBox.SelectedIndex = 0;
        AddressBox.SelectionChanged += (_, _) => InvalidateFirewallStatus();
        PortBox.TextChanged += (_, _) => InvalidateFirewallStatus();
        _host = App.Current.PeerHost;
        if (_host?.IsActive == true)
        {
            HostSetup.IsEnabled = ConnectPanel.IsEnabled = false;
            CopyButton.IsEnabled = StopButton.IsEnabled = true;
            InvitationBox.Text = _host.Invitation.ExpiresAt > DateTimeOffset.UtcNow ? _host.Invitation.Encode() : string.Empty;
            _timer.Start();
        }
        _timer.Tick += async (_, _) =>
        {
            if (_host is null || _stopping) return;
            if (!_host.IsActive) { await StopHostAsync(); HostStatus.Text = "配对已过期，接收已停止。"; }
            else HostStatus.Text = _host.HasPairedDevices ? "设备已配对，自动同步接收中。关闭设置后仍继续，停止接收将撤销所有会话。"
                : $"正在等待配对，配对码有效至 {_host.Invitation.ExpiresAt.ToLocalTime():HH:mm:ss}";
            if (_host?.Invitation.ExpiresAt <= DateTimeOffset.UtcNow) { InvitationBox.Clear(); CopyButton.IsEnabled = false; }
        };
    }

    public bool IsBusy => _busy || _receiving || _stopping || _firewallBusy;
    public Task ClosePageAsync()
    {
        if (_host?.HasPairedDevices == true) { _timer.Stop(); return Task.CompletedTask; }
        return StopHostAsync();
    }

    private void Start_Click(object sender, RoutedEventArgs e)
    {
        if (IsBusy || _host is not null) return;
        try
        {
            if (!int.TryParse(PortBox.Text, out var port) || port is < 1024 or > 65535)
                throw new InvalidOperationException("请输入 1024–65535 之间的端口。");
            if (AddressBox.SelectedItem is not string address) throw new InvalidOperationException("请选择本机网络地址。");
            _host = new PeerSyncHost(IPAddress.Parse(address), port,
                ct => Dispatcher.InvokeAsync(() =>
                {
                    ct.ThrowIfCancellationRequested();
                    return PeerWire.Snapshot(App.Current.CaptureDurablePeerData());
                }, DispatcherPriority.Normal, ct).Task,
                (data, expected, ct) => Dispatcher.InvokeAsync(() => Receive(data, expected, ct), DispatcherPriority.Normal, ct).Task,
                approveAutoPair: ct => Dispatcher.InvokeAsync(() =>
                {
                    ct.ThrowIfCancellationRequested();
                    var answer = System.Windows.MessageBox.Show(
                        "允许持有此配对码的设备开启持续双向自动同步吗？\n\n配对后，已保存的修改自动合并；同一处冲突由手机提示选择。接收将备份本机内容，不再逐次弹窗。关闭设置后仍接收，停止接收或退出应用会撤销配对。",
                        "配对并开启自动同步", MessageBoxButton.YesNo, MessageBoxImage.Question, MessageBoxResult.No);
                    ct.ThrowIfCancellationRequested();
                    return answer == MessageBoxResult.Yes;
                }, DispatcherPriority.Normal, ct).Task,
                autoWrite: (data, expected, ct) => Dispatcher.InvokeAsync(() => Receive(data, expected, ct, true), DispatcherPriority.Normal, ct).Task);
            App.Current.PeerHost = _host;
            InvitationBox.Text = _host.Invitation.Encode();
            HostSetup.IsEnabled = ConnectPanel.IsEnabled = false;
            CopyButton.IsEnabled = StopButton.IsEnabled = true;
            HostStatus.Text = "正在接收，请把配对码传给另一台设备。";
            _timer.Start();
        }
        catch (Exception ex) { StatusText.Text = "无法开启接收：" + PeerFirewall.ConnectionFailure(ex, false); }
    }

    private TransportSnapshot Receive(SyncData data, string expected, CancellationToken ct, bool automatic = false)
    {
        ct.ThrowIfCancellationRequested();
        if (_receiving || _stopping || _firewallBusy) throw new PeerSyncException("本机正在处理另一次同步或权限操作，请稍后再试。");
        _receiving = true;
        try
        {
            if (SnapshotTools.Hash(App.Current.CaptureSyncData()) != expected)
                throw new PeerSyncException("接收设备的数据已变化，请重新读取后再同步。");
            if (!automatic)
            {
            var answer = System.Windows.MessageBox.Show(
                $"已配对设备请求用 {data.Notes.Count} 张便签、{data.TaskLists.Count} 个清单替换本机完整同步数据。\n\n替换前会备份本机数据。是否接收？",
                "接收设备数据", MessageBoxButton.YesNo, MessageBoxImage.Question, MessageBoxResult.No);
            ct.ThrowIfCancellationRequested();
            if (answer != MessageBoxResult.Yes) throw new PeerSyncException("对方取消了接收，本次同步未执行。");
            }
            if (SnapshotTools.Hash(App.Current.CaptureSyncData()) != expected)
                throw new PeerSyncException("确认期间本机数据已变化，请重新同步。");
            App.Current.ApplySyncData(data, automatic);
            StatusText.Text = automatic ? "已自动合并配对设备的修改，本机原数据已备份。" : "已接收另一台设备的数据，本机原数据已备份。";
            return PeerWire.Snapshot(App.Current.CaptureSyncData());
        }
        finally { _receiving = false; }
    }

    private async void Sync_Click(object sender, RoutedEventArgs e)
    {
        if (IsBusy || _host is not null) return;
        _busy = true;
        HostSetup.IsEnabled = ConnectPanel.IsEnabled = false;
        StatusText.Text = "正在连接对方设备…";
        var connected = false;
        try
        {
            using ISyncTransport transport = new PeerSyncClient(PairingBox.Text);
            var local = PeerWire.Snapshot(App.Current.CaptureSyncData());
            var remote = await transport.ReadAsync();
            connected = true;
            if (SnapshotTools.Hash(App.Current.CaptureSyncData()) != local.Version)
                throw new PeerSyncException("连接期间本机内容已修改，请重新同步。");
            if (local.Version == remote.Version) { StatusText.Text = "两台设备的数据已经一致。"; return; }
            var answer = System.Windows.MessageBox.Show(Window.GetWindow(this)!,
                $"本机：{local.Data.Notes.Count} 张便签、{local.Data.TaskLists.Count} 个清单。\n对方：{remote.Data.Notes.Count} 张便签、{remote.Data.TaskLists.Count} 个清单。\n\n请选择保留哪一端的完整同步数据（不会合并）：\n\n“是”：发送本机数据，对方确认后替换。\n“否”：接收对方数据，备份后替换本机。\n“取消”：不做修改。",
                "选择设备同步方向", MessageBoxButton.YesNoCancel, MessageBoxImage.Question, MessageBoxResult.Cancel);
            if (answer == MessageBoxResult.Cancel) { StatusText.Text = "已取消，两台设备的数据未替换。"; return; }
            if (SnapshotTools.Hash(App.Current.CaptureSyncData()) != local.Version)
                throw new PeerSyncException("选择期间本机数据已变化，请重新同步。");
            if (answer == MessageBoxResult.Yes)
            {
                StatusText.Text = "等待对方确认接收，请在另一台电脑上确认…";
                await transport.WriteAsync(local.Data, remote.Version);
                StatusText.Text = "对方已确认接收本次发送的数据。";
            }
            else
            {
                App.Current.ApplySyncData(remote.Data);
                StatusText.Text = "已接收对方的数据，本机原数据已备份。";
            }
        }
        catch (Exception ex)
        {
            StatusText.Text = "同步未确认完成：" + PeerFirewall.ConnectionFailure(ex, connected);
        }
        finally { _busy = false; HostSetup.IsEnabled = ConnectPanel.IsEnabled = true; }
    }

    private void InvalidateFirewallStatus()
    {
        AllowFirewallButton.IsEnabled = RemoveFirewallButton.IsEnabled = false;
        FirewallStatus.Text = "地址或端口已改变，请重新检查防火墙状态。";
    }

    private (string Address, int Port) FirewallEndpoint()
    {
        if (_host is not null) return (_host.Invitation.Address, _host.Invitation.Port);
        if (AddressBox.SelectedItem is not string address || !int.TryParse(PortBox.Text, out var port) || port is < 1024 or > 65535)
            throw new InvalidOperationException("请选择本机地址并输入 1024–65535 的端口。");
        return (address, port);
    }

    private async void CheckFirewall_Click(object sender, RoutedEventArgs e) => await ManageFirewallAsync(null);
    private async void AllowFirewall_Click(object sender, RoutedEventArgs e) => await ManageFirewallAsync(false);
    private async void RemoveFirewall_Click(object sender, RoutedEventArgs e) => await ManageFirewallAsync(true);

    private async Task ManageFirewallAsync(bool? remove)
    {
        if (IsBusy) return;
        _firewallBusy = true;
        StopButton.IsEnabled = false;
        CheckFirewallButton.IsEnabled = AllowFirewallButton.IsEnabled = RemoveFirewallButton.IsEnabled = false;
        HostSetup.IsEnabled = ConnectPanel.IsEnabled = false;
        var prefix = "";
        try
        {
            var (address, port) = FirewallEndpoint();
            if (remove is not null)
            {
                if (remove == false)
                {
                    var check = await Task.Run(() => PeerFirewall.Inspect(address, port));
                    if (!check.CanAllow) { FirewallStatus.Text = check.Message; return; }
                }
                var answer = System.Windows.MessageBox.Show(Window.GetWindow(this)!,
                    remove == true ? "移除本应用当前路径创建的设备直连规则？之后接收可能被防火墙阻止。"
                        : $"将为当前程序在 {address}:{port} 添加或更新 TCP 入站规则，仅允许专用网络中的本地子网访问。\n\n原有本应用规则将更新为此地址和端口；规则会保留到手动移除。是否继续管理员授权？",
                    "设备直连防火墙", MessageBoxButton.YesNo, MessageBoxImage.Question, MessageBoxResult.No);
                if (answer != MessageBoxResult.Yes) { prefix = "已取消，规则未修改。\n"; }
                else
                {
                    FirewallStatus.Text = "正在等待管理员授权…";
                    var code = await PeerFirewall.RequestChangeAsync(address, port, remove.Value);
                    prefix = code == 0 ? "规则操作已完成。\n" : "规则未更新，请查看授权窗口提示。\n";
                }
            }
            var state = await Task.Run(() => PeerFirewall.Inspect(address, port));
            FirewallStatus.Text = prefix + state.Message;
            AllowFirewallButton.IsEnabled = state.CanAllow;
            RemoveFirewallButton.IsEnabled = state.CanRemove;
        }
        catch (System.ComponentModel.Win32Exception ex) when (ex.NativeErrorCode == 1223)
        { FirewallStatus.Text = "已取消管理员授权；规则未修改。可以继续离线使用，或点击检查后重试。"; }
        catch (Exception ex) { FirewallStatus.Text = "操作未完成：" + ex.Message; }
        finally
        {
            _firewallBusy = false;
            CheckFirewallButton.IsEnabled = true;
            HostSetup.IsEnabled = ConnectPanel.IsEnabled = _host is null;
            StopButton.IsEnabled = _host is not null && !_stopping;
        }
    }

    private void NetworkSettings_Click(object sender, RoutedEventArgs e)
    {
        try { System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo("ms-settings:network-status") { UseShellExecute = true }); }
        catch (Exception ex) { FirewallStatus.Text = "无法打开网络设置：" + ex.Message; }
    }

    private void Copy_Click(object sender, RoutedEventArgs e)
    {
        try { System.Windows.Clipboard.SetText(InvitationBox.Text); StatusText.Text = "已复制配对码。"; }
        catch (Exception ex) { StatusText.Text = "复制失败，请手动选择配对码复制：" + ex.Message; }
    }

    private async void Stop_Click(object sender, RoutedEventArgs e) => await StopHostAsync();
    private async Task StopHostAsync()
    {
        if (_stopping) return;
        _stopping = true;
        _timer.Stop();
        StopButton.IsEnabled = CopyButton.IsEnabled = false;
        try
        {
            if (_host is not null) await _host.DisposeAsync();
        }
        finally
        {
            if (ReferenceEquals(App.Current.PeerHost, _host)) App.Current.PeerHost = null;
            _host = null; _stopping = false;
            InvitationBox.Clear();
            HostSetup.IsEnabled = ConnectPanel.IsEnabled = !_firewallBusy && !_busy;
            HostStatus.Text = "接收已停止，旧配对码已失效。";
        }
    }
}
