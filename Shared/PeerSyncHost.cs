using System.Collections.Concurrent;
using System.Net;
using System.Net.Security;
using System.Net.Sockets;
using System.Security.Authentication;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;

namespace StickyNoteWPF.Sync;

// 临时设备端点：没有账号数据库，也不依赖单独安装的 ASP.NET Core 服务。
public sealed class PeerSyncHost : IAsyncDisposable
{
    private readonly TcpListener _listener;
    private readonly X509Certificate2 _certificate;
    private readonly CancellationTokenSource _stop = new();
    private readonly Func<CancellationToken, Task<TransportSnapshot>> _read;
    private readonly Func<SyncData, string, CancellationToken, Task<TransportSnapshot>> _write;
    private readonly ConcurrentDictionary<int, Task> _connections = new();
    private readonly SemaphoreSlim _slots = new(4);
    private readonly Task _acceptLoop;
    private readonly Task _invitationExpiry;
    private readonly ConcurrentDictionary<string, byte> _sessions = new();
    private readonly Func<CancellationToken, Task<bool>>? _approveAutoPair;
    private readonly Func<SyncData, string, CancellationToken, Task<TransportSnapshot>>? _autoWrite;
    private readonly SemaphoreSlim _pairGate = new(1);
    private readonly object _disposeGate = new();
    private Task? _disposeTask;
    private int _nextConnection;
    public PeerInvitation Invitation { get; }
    public bool IsActive => !_stop.IsCancellationRequested && !_acceptLoop.IsCompleted;
    public bool HasPairedDevices => !_sessions.IsEmpty;

    public PeerSyncHost(IPAddress address, int port,
        Func<CancellationToken, Task<TransportSnapshot>> read,
        Func<SyncData, string, CancellationToken, Task<TransportSnapshot>> write,
        TimeSpan? lifetime = null,
        Func<CancellationToken, Task<bool>>? approveAutoPair = null,
        Func<SyncData, string, CancellationToken, Task<TransportSnapshot>>? autoWrite = null)
    {
        if (!PeerInvitation.IsLocalAddress(address)) throw new PeerSyncException("设备直连仅支持局域网 IPv4 地址。");
        var duration = lifetime ?? TimeSpan.FromMinutes(10);
        if (duration <= TimeSpan.Zero || duration > TimeSpan.FromMinutes(10)) throw new ArgumentOutOfRangeException(nameof(lifetime));
        using var rsa = RSA.Create(2048);
        var request = new CertificateRequest("CN=StickyNote-Peer", rsa, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
        using var generated = request.CreateSelfSigned(DateTimeOffset.UtcNow.AddMinutes(-5), DateTimeOffset.UtcNow.AddDays(1));
        // 导入临时私钥，兼容 Windows 的 TLS 实现；关闭后释放，不安装信任证书。
        _certificate = X509CertificateLoader.LoadPkcs12(generated.Export(X509ContentType.Pfx), null);
        _read = read; _write = write;
        _approveAutoPair = approveAutoPair; _autoWrite = autoWrite;
        _listener = new TcpListener(address, port);
        try { _listener.Start(8); }
        catch { _certificate.Dispose(); _stop.Dispose(); _slots.Dispose(); throw; }
        Invitation = new(1, address.ToString(), ((IPEndPoint)_listener.LocalEndpoint).Port,
            Convert.ToHexString(RandomNumberGenerator.GetBytes(32)),
            _certificate.GetCertHashString(HashAlgorithmName.SHA256), DateTimeOffset.UtcNow.Add(duration));
        _acceptLoop = AcceptAsync();
        _invitationExpiry = ExpireInvitationAsync(duration);
    }

    private async Task ExpireInvitationAsync(TimeSpan duration)
    {
        try
        {
            await Task.Delay(duration, _stop.Token);
            // Pairing closes after ten minutes; established sessions live until explicitly stopped.
            await _pairGate.WaitAsync(_stop.Token);
            try { if (_sessions.IsEmpty) _stop.Cancel(); }
            finally { _pairGate.Release(); }
        }
        catch (OperationCanceledException) { }
    }

    private async Task AcceptAsync()
    {
        try
        {
            while (!_stop.IsCancellationRequested)
            {
                var tcp = await _listener.AcceptTcpClientAsync(_stop.Token);
                if (!_slots.Wait(0)) { tcp.Dispose(); continue; }
                var id = Interlocked.Increment(ref _nextConnection);
                var job = HandleAsync(tcp);
                _connections[id] = job;
                _ = job.ContinueWith(_ => _connections.TryRemove(id, out var ignored), TaskScheduler.Default);
            }
        }
        catch (Exception ex) when (ex is OperationCanceledException or SocketException or ObjectDisposedException) { }
        finally { _listener.Stop(); }
    }

    private async Task HandleAsync(TcpClient tcp)
    {
        using (tcp)
        using (var timeout = CancellationTokenSource.CreateLinkedTokenSource(_stop.Token))
        {
            timeout.CancelAfter(TimeSpan.FromSeconds(55));
            var ct = timeout.Token;
            try
            {
                using var tls = new SslStream(tcp.GetStream(), false);
                await tls.AuthenticateAsServerAsync(new SslServerAuthenticationOptions
                {
                    ServerCertificate = _certificate, EnabledSslProtocols = SslProtocols.Tls12 | SslProtocols.Tls13
                }, ct);
                var request = await PeerWire.ReadAsync<PeerRequest>(tls, ct);
                PeerResponse response;
                var automatic = _sessions.Keys.Any(key => PeerWire.SecretEquals(key, request.Key));
                var invitation = DateTimeOffset.UtcNow < Invitation.ExpiresAt && PeerWire.SecretEquals(Invitation.Key, request.Key);
                if (request.Protocol != 1 || !(automatic || invitation))
                    response = new("unauthorized", "配对密钥无效。");
                else if (request.Operation == "pair")
                {
                    if (!invitation || _approveAutoPair is null || _autoWrite is null)
                        response = new("unsupported", "电脑未开启自动同步配对。");
                    else
                    {
                        await _pairGate.WaitAsync(ct);
                        try
                        {
                            if (_sessions.Count >= 8 || !await _approveAutoPair(ct)) response = new("rejected");
                            else
                            {
                                ct.ThrowIfCancellationRequested();
                                if (DateTimeOffset.UtcNow >= Invitation.ExpiresAt) response = new("unauthorized");
                                else
                                {
                                    var key = Convert.ToHexString(RandomNumberGenerator.GetBytes(32));
                                    var snapshot = await _read(ct);
                                    _sessions[key] = 0;
                                    response = new("ok", Snapshot: snapshot, SessionKey: key);
                                }
                            }
                        }
                        finally { _pairGate.Release(); }
                    }
                }
                else
                {
                    try
                    {
                        ct.ThrowIfCancellationRequested();
                        if (request.Operation == "read") response = new("ok", Snapshot: await _read(ct));
                        else if (request.Operation == "write" && request.ExpectedVersion is { Length: > 0 and <= 128 })
                        {
                            var error = SnapshotTools.Validate(request.Data);
                            response = error is not null ? new("invalid", error)
                                : new("ok", Snapshot: await (automatic ? _autoWrite! : _write)(request.Data!, request.ExpectedVersion, ct));
                        }
                        else response = new("invalid", "设备同步请求无效。");
                    }
                    catch (PeerSyncException ex) { response = new("rejected", ex.Message); }
                    catch (OperationCanceledException) { return; }
                    catch { response = new("error", "对方设备无法保存或读取数据，本次同步未确认。"); }
                }
                await PeerWire.WriteAsync(tls, response, ct);
            }
            catch (Exception ex) when (ex is System.IO.IOException or SocketException or AuthenticationException
                or OperationCanceledException or System.Text.Json.JsonException or PeerSyncException) { }
            finally { _slots.Release(); }
        }
    }

    public ValueTask DisposeAsync()
    {
        lock (_disposeGate) return new ValueTask(_disposeTask ??= DisposeCoreAsync());
    }

    private async Task DisposeCoreAsync()
    {
        _stop.Cancel();
        _listener.Stop();
        await _acceptLoop;
        await _invitationExpiry;
        await Task.WhenAll(_connections.Values);
        _sessions.Clear();
        _certificate.Dispose(); _stop.Dispose(); _slots.Dispose(); _pairGate.Dispose();
    }
}
