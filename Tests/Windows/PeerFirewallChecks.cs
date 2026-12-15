using System.IO;
using System.Net.Sockets;
using StickyNoteWPF;
using StickyNoteWPF.Services;

internal static class PeerFirewallChecks
{
    public static void Run()
    {
        void Check(bool condition, string message) { if (!condition) throw new Exception(message); }
        var executable = Path.GetFullPath("StickyNote.exe");
        var spec = new PeerFirewallRule(executable, "192.168.1.2", 47831);
        spec.Validate();
        Check(spec.Name == new PeerFirewallRule(executable, "192.168.1.3", 50000).Name,
            "更换地址、端口应更新同一规则，不能遗留多个开放端口。");
        Check(spec.Name != new PeerFirewallRule(Path.GetFullPath("other/StickyNote.exe"), "192.168.1.2", 47831).Name,
            "不同程序路径的规则应隔离。");
        foreach (var invalid in new[] { spec with { Address = "8.8.8.8" }, spec with { Address = "127.0.0.1" },
            spec with { Address = "::1" }, spec with { Port = 0 }, spec with { Port = 65536 }, spec with { Program = "relative.exe" } })
        {
            try { invalid.Validate(); throw new Exception("无效规则参数被接受。"); }
            catch (InvalidOperationException) { }
        }
        foreach (var kind in new[] { PeerNetworkKind.Public, PeerNetworkKind.Domain, PeerNetworkKind.Unknown, PeerNetworkKind.Loopback })
        {
            var state = PeerFirewall.Summarize(kind, true, true, false);
            Check(!state.CanAllow && state.CanRemove, "非专用网络不得添加规则，但应允许移除旧规则。");
        }
        Check(!PeerFirewall.Summarize(PeerNetworkKind.Private, false, false, true).CanAllow, "组织策略限制时不能声称可以修复。");
        Check(PeerFirewall.Summarize(PeerNetworkKind.Private, false, false, false) is { CanAllow:true, CanRemove:false }, "专用网络应提供明确的添加入口。");
        Check(PeerFirewall.ConnectionFailure(new OperationCanceledException(), false).Contains("防火墙"), "连接超时需要网络排查说明。");
        Check(PeerFirewall.ConnectionFailure(new OperationCanceledException(), true).Contains("勿直接重复发送"), "等待确认超时不能引导直接重发。");
        Check(PeerFirewall.ConnectionFailure(new SocketException((int)SocketError.AddressAlreadyInUse), false).Contains("占用"), "端口占用不能误报成防火墙阻拦。");
        Check(!PeerFirewall.TryHandleCommand(Array.Empty<string>(), out _), "普通启动不能进入提权助手。");
        try { PeerFirewall.ApplicationPath(); throw new Exception("测试宿主不应被配置为允许入站程序。"); }
        catch (InvalidOperationException) { }
        // 仅查询 Windows COM 策略，不提权、不添加或移除任何真实规则。
        var stateRead = PeerFirewall.Inspect("127.0.0.1", 47831, executable);
        Console.WriteLine("READ ONLY: " + stateRead.Message);
        Check(!stateRead.CanAllow, "回环测试不应要求开放防火墙。");
        Check(stateRead.Message.Contains("回环"), "初次无本应用规则应正常返回检查结果，不能把规则不存在误报为检查失败。");
        foreach (var address in StickyNoteWPF.Sync.PeerInvitation.LocalAddresses().Where(a => a != "127.0.0.1"))
        {
            var kind = PeerFirewall.NetworkKind(address);
            Console.WriteLine("READ ONLY: selected adapter category = " + kind);
            Check(kind != PeerNetworkKind.Loopback, "局域网网卡不能误判为回环网络。");
        }
        Console.WriteLine("PASS: scoped rule validation, private/public/domain policy, stale-rule identity, safe host selection and connection guidance; no firewall writes.");
    }
}
