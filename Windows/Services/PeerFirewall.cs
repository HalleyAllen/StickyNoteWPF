using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Net;
using System.Net.NetworkInformation;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Security.Principal;
using System.Text;
using StickyNoteWPF.Sync;

namespace StickyNoteWPF.Services;

public enum PeerNetworkKind { Unknown, Public, Private, Domain, Loopback }
public record PeerFirewallStatus(string Message, bool CanAllow, bool CanRemove);

public sealed record PeerFirewallRule(string Program, string Address, int Port)
{
    public string Name => "StickyNoteWPF.PeerSync." + Convert.ToHexString(SHA256.HashData(
        Encoding.UTF8.GetBytes(Path.GetFullPath(Program).ToUpperInvariant())))[..20];
    public string Ports => Port.ToString(System.Globalization.CultureInfo.InvariantCulture);
    public const string Group = "StickyNoteWPF Device Sync";
    public const int PrivateProfile = 2, TcpProtocol = 6, Inbound = 1, Allow = 1;
    public const string RemoteScope = "LocalSubnet";
    public void Validate()
    {
        if (!Path.IsPathFullyQualified(Program) || !Program.EndsWith(".exe", StringComparison.OrdinalIgnoreCase)
            || Port is < 1024 or > 65535 || !IPAddress.TryParse(Address, out var ip)
            || !PeerInvitation.IsLocalAddress(ip) || IPAddress.IsLoopback(ip))
            throw new InvalidOperationException("请选择有效的本机局域网地址和 1024–65535 端口；回环测试不需要防火墙规则。");
    }
}

public static class PeerFirewall
{
    // GUID return values cannot be marshalled through IDispatch.Invoke reliably.
    // Use the native dual-interface vtable for this call (netlistmgr.h order).
    [ComImport, Guid("DCB00005-570F-4A9B-8D69-199FDBA5723B"), InterfaceType(ComInterfaceType.InterfaceIsDual)]
    private interface INetworkConnection
    {
        [return: MarshalAs(UnmanagedType.Interface)] object GetNetwork();
        [return: MarshalAs(UnmanagedType.VariantBool)] bool GetIsConnectedToInternet();
        [return: MarshalAs(UnmanagedType.VariantBool)] bool GetIsConnected();
        int GetConnectivity();
        Guid GetConnectionId();
        Guid GetAdapterId();
    }
    public const string Command = "--peer-firewall";
    private static object CreateCom(string name) => Activator.CreateInstance(Type.GetTypeFromProgID(name, throwOnError: true)!)!;
    private static void Release(object? value) { if (value is not null && Marshal.IsComObject(value)) Marshal.FinalReleaseComObject(value); }

    // 只允许生产应用自身提权；预览器、dotnet.exe 和测试宿主不能被开放入站访问。
    public static string ApplicationPath()
    {
        if (Assembly.GetEntryAssembly() != typeof(App).Assembly || Environment.ProcessPath is not { } path
            || !path.EndsWith(".exe", StringComparison.OrdinalIgnoreCase)
            || Path.GetFileName(path).Equals("dotnet.exe", StringComparison.OrdinalIgnoreCase))
            throw new InvalidOperationException("请从 StickyNote.exe 打开的设备直连页面管理规则；预览或 dotnet 测试宿主不支持此操作。");
        return Path.GetFullPath(path);
    }

    public static PeerNetworkKind NetworkKind(string address)
    {
        if (IPAddress.TryParse(address, out var ip) && IPAddress.IsLoopback(ip)) return PeerNetworkKind.Loopback;
        var adapter = NetworkInterface.GetAllNetworkInterfaces().FirstOrDefault(n => n.OperationalStatus == OperationalStatus.Up
            && n.GetIPProperties().UnicastAddresses.Any(a => a.Address.ToString() == address));
        if (adapter is null) return PeerNetworkKind.Unknown;
        object? manager = null, networks = null;
        try
        {
            manager = Activator.CreateInstance(Type.GetTypeFromCLSID(new Guid("DCB00C01-570F-4A9B-8D69-199FDBA5723B"), true)!)!;
            networks = ((dynamic)manager).GetNetworks(1);
            foreach (object network in (System.Collections.IEnumerable)networks)
            {
                object? connections = null;
                try
                {
                    connections = ((dynamic)network).GetNetworkConnections();
                    foreach (object connection in (System.Collections.IEnumerable)connections)
                    {
                        try
                        {
                            if (Guid.Parse(adapter.Id) == ((INetworkConnection)connection).GetAdapterId())
                                return (int)((dynamic)network).GetCategory() switch
                                { 0 => PeerNetworkKind.Public, 1 => PeerNetworkKind.Private, 2 => PeerNetworkKind.Domain, _ => PeerNetworkKind.Unknown };
                        }
                        finally { Release(connection); }
                    }
                }
                finally { Release(connections); Release(network); }
            }
            return PeerNetworkKind.Unknown;
        }
        finally { Release(networks); Release(manager); }
    }

    public static PeerFirewallStatus Summarize(PeerNetworkKind kind, bool exists, bool matches, bool policyRestricted)
    {
        var suffix = exists ? "可移除本应用创建的旧规则。" : "";
        if (kind == PeerNetworkKind.Loopback) return new("当前为本机回环测试，无需开放防火墙。" + suffix, false, exists);
        if (kind == PeerNetworkKind.Public) return new("所选网络为公用网络，不会为其开放入站访问。仅在信任此局域网时，自行在网络设置中改为专用网络。" + suffix, false, exists);
        if (kind == PeerNetworkKind.Domain) return new("所选网络由域管理，请联系管理员配置访问；应用不修改域策略。" + suffix, false, exists);
        if (kind == PeerNetworkKind.Unknown) return new("无法确认所选网卡的网络类型，请检查地址及网络设置。" + suffix, false, exists);
        if (policyRestricted) return new("本机规则受组织策略限制，添加规则可能不生效，请联系管理员。" + suffix, false, exists);
        return matches
            ? new("所选网络为专用网络，已有匹配本程序、地址和端口的局域网入站规则。仍可能受阻止规则、其他安全软件或路由器隔离影响。", true, exists)
            : new("所选网络为专用网络，尚无匹配的本应用入站规则。可授权为当前程序、地址及 TCP 端口添加规则。", true, exists);
    }

    public static PeerFirewallStatus Inspect(string address, int port, string? program = null)
    {
        object? policy = null, rules = null, existing = null;
        try
        {
            program ??= ApplicationPath();
            policy = CreateCom("HNetCfg.FwPolicy2"); rules = ((dynamic)policy).Rules;
            var spec = new PeerFirewallRule(program, address, port);
            existing = FindOwned(rules, spec);
            var kind = NetworkKind(address);
            var matches = false;
            if (existing is not null && kind != PeerNetworkKind.Loopback)
            {
                dynamic r = existing;
                matches = r.Enabled && r.Direction == PeerFirewallRule.Inbound && r.Action == PeerFirewallRule.Allow
                    && r.Protocol == PeerFirewallRule.TcpProtocol && r.Profiles == PeerFirewallRule.PrivateProfile
                    && r.LocalPorts == spec.Ports && r.LocalAddresses == address
                    && string.Equals((string)r.RemoteAddresses, PeerFirewallRule.RemoteScope, StringComparison.OrdinalIgnoreCase)
                    && !r.EdgeTraversal;
            }
            return Summarize(kind, existing is not null, matches, (int)((dynamic)policy).LocalPolicyModifyState != 0);
        }
        catch (Exception ex) { return new("无法检查 Windows 防火墙：" + ex.Message + "。可在 Windows 安全中心检查应用权限。", false, false); }
        finally { Release(existing); Release(rules); Release(policy); }
    }

    private static object? FindOwned(object rules, PeerFirewallRule spec)
    {
        object? rule;
        try { rule = ((dynamic)rules).Item(spec.Name); }
        // IDispatch may translate ERROR_FILE_NOT_FOUND into FileNotFoundException,
        // not COMException. A missing app rule is a normal first-run condition.
        catch (Exception ex) when ((uint)ex.HResult == 0x80070002) { return null; }
        dynamic r = rule;
        if (!string.Equals((string)r.ApplicationName, spec.Program, StringComparison.OrdinalIgnoreCase)
            || (string)r.Grouping != PeerFirewallRule.Group)
        { Release(rule); throw new InvalidOperationException("存在同名非本应用规则，未做修改。"); }
        return rule;
    }

    public static void Apply(string program, string address, int port, bool remove)
    {
        var spec = new PeerFirewallRule(program, address, port);
        if (!remove)
        {
            spec.Validate();
            if (NetworkKind(address) != PeerNetworkKind.Private) throw new InvalidOperationException("只能为当前已连接的专用网络创建规则。");
        }
        object? policy = null, rules = null, existing = null, created = null;
        try
        {
            policy = CreateCom("HNetCfg.FwPolicy2"); rules = ((dynamic)policy).Rules;
            existing = FindOwned(rules, spec);
            if (remove) { if (existing is not null) ((dynamic)rules).Remove(spec.Name); return; }
            if ((int)((dynamic)policy).LocalPolicyModifyState != 0) throw new InvalidOperationException("规则受组织策略限制。");
            dynamic rule = existing ?? (created = CreateCom("HNetCfg.FWRule"));
            rule.Enabled = false;
            rule.Name = spec.Name;
            rule.Description = "StickyNote 设备直连；仅本程序、指定本机地址和 TCP 端口，专用网络的本地子网。可在应用中移除。";
            rule.Grouping = PeerFirewallRule.Group;
            rule.ApplicationName = program;
            rule.Protocol = PeerFirewallRule.TcpProtocol;
            rule.LocalPorts = spec.Ports;
            rule.RemotePorts = "*";
            rule.LocalAddresses = address;
            rule.RemoteAddresses = PeerFirewallRule.RemoteScope;
            rule.Direction = PeerFirewallRule.Inbound;
            rule.Profiles = PeerFirewallRule.PrivateProfile;
            rule.InterfaceTypes = "All";
            rule.EdgeTraversal = false;
            rule.Action = PeerFirewallRule.Allow;
            rule.Enabled = true;
            if (existing is null) ((dynamic)rules).Add(rule);
        }
        finally { Release(created); Release(existing); Release(rules); Release(policy); }
    }

    public static bool TryHandleCommand(string[] args, out int exitCode)
    {
        exitCode = 0;
        if (args.FirstOrDefault() != Command) return false;
        try
        {
            if (!new WindowsPrincipal(WindowsIdentity.GetCurrent()).IsInRole(WindowsBuiltInRole.Administrator))
                throw new InvalidOperationException("需要管理员授权。");
            var remove = args.Length == 2 && args[1] == "remove";
            if (!remove && (args.Length != 4 || args[1] != "allow" || !int.TryParse(args[3], out _)))
                throw new InvalidOperationException("防火墙命令参数无效。");
            Apply(ApplicationPath(), remove ? "127.0.0.1" : args[2], remove ? 47831 : int.Parse(args[3]), remove);
        }
        catch (Exception ex)
        {
            exitCode = 1;
            System.Windows.MessageBox.Show("防火墙规则未更新：" + ex.Message, "设备直连", System.Windows.MessageBoxButton.OK, System.Windows.MessageBoxImage.Warning);
        }
        return true;
    }

    public static async Task<int> RequestChangeAsync(string address, int port, bool remove)
    {
        var start = new ProcessStartInfo(ApplicationPath()) { UseShellExecute = true, Verb = "runas", WindowStyle = ProcessWindowStyle.Hidden };
        start.ArgumentList.Add(Command); start.ArgumentList.Add(remove ? "remove" : "allow");
        if (!remove) { new PeerFirewallRule(start.FileName, address, port).Validate(); start.ArgumentList.Add(address); start.ArgumentList.Add(port.ToString()); }
        using var process = Process.Start(start) ?? throw new InvalidOperationException("无法启动授权进程。");
        await process.WaitForExitAsync();
        return process.ExitCode;
    }

    public static string ConnectionFailure(Exception error, bool connected)
    {
        if (error is OperationCanceledException) return connected
            ? "等待对方确认超时，请先检查对方数据，勿直接重复发送。"
            : "连接超时。请确认对方正在接收、端口正确，并让接收方在设备直连页检查防火墙；访客 Wi-Fi、VPN 或热点隔离也可能阻止连接。";
        if (error.GetBaseException() is System.Net.Sockets.SocketException socket)
            return socket.SocketErrorCode switch
            {
                System.Net.Sockets.SocketError.ConnectionRefused => "对方拒绝连接，请确认接收已开启、配对码未过期且端口一致；仍失败时检查接收方防火墙。",
                System.Net.Sockets.SocketError.AddressAlreadyInUse => "端口已被其他程序占用，请更换端口。",
                System.Net.Sockets.SocketError.AccessDenied => "系统拒绝使用此端口，请检查端口保留和安全软件策略；不要关闭整个防火墙。",
                System.Net.Sockets.SocketError.NetworkUnreachable or System.Net.Sockets.SocketError.HostUnreachable => "无法到达对方设备，请检查同一局域网、网卡地址及 VPN/访客网络隔离。",
                _ => "网络连接失败：" + socket.Message + "。可让接收方检查防火墙与网络隔离。"
            };
        return error.Message;
    }
}
