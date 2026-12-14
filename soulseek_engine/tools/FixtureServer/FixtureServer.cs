using System.Buffers.Binary;
using System.Collections.Concurrent;
using System.Net;
using System.Net.Sockets;
using System.Text;

namespace MaiAn.Fixtures;

/// <summary>
/// A Soulseek server for tests: just enough of the server protocol for
/// login, search and downloads between clients on this computer (127.0.0.1,
/// the default: loopback clients only) or, for the host engine's container
/// tests, on one private test network (<c>bind</c> = that address).
/// Accounts are made on first login (like Soulfind) and live in memory; a
/// second login with the same name kicks the first (code 41), as the real
/// server does. Peers are given each other's real addresses.
///
/// Handles: Login (1), SetListenPort (2), GetPeerAddress (3),
/// ConnectToPeer (18, relayed), FileSearch (26, sent to every other user).
/// Everything else is read and ignored.
/// </summary>
sealed class FixtureServer : IDisposable
{
    readonly TcpListener _listener;
    readonly ConcurrentDictionary<string, User> _online = new(StringComparer.Ordinal);
    readonly ConcurrentDictionary<string, string> _passwords = new(StringComparer.Ordinal);
    readonly CancellationTokenSource _stop = new();
    readonly Action<string> _log;

    sealed class User(string name, TcpClient tcp)
    {
        public string Name { get; } = name;
        public TcpClient Tcp { get; } = tcp;
        public IPAddress Address { get; } = ((IPEndPoint)tcp.Client.RemoteEndPoint!).Address.MapToIPv4();
        public int ListenPort;
        public readonly SemaphoreSlim WriteLock = new(1, 1);
    }

    readonly bool _loopbackOnly;

    public FixtureServer(int port, Action<string>? log = null, IPAddress? bind = null)
    {
        _log = log ?? (_ => { });
        bind ??= IPAddress.Loopback;
        // Any: inside a throwaway container on an internal network; clients are still checked below.
        if (!IPAddress.IsLoopback(bind) && !IsPrivate(bind) && !bind.Equals(IPAddress.Any))
            throw new ArgumentException("A fixture server listens on loopback or a private test network only.");
        _loopbackOnly = IPAddress.IsLoopback(bind);
        _listener = new TcpListener(bind, port);
    }

    /// <summary>RFC 1918: a container network, never the internet.</summary>
    static bool IsPrivate(IPAddress ip)
    {
        var b = ip.MapToIPv4().GetAddressBytes();
        return b[0] == 10 || (b[0] == 172 && b[1] is >= 16 and <= 31) || (b[0] == 192 && b[1] == 168);
    }

    public int Port => ((IPEndPoint)_listener.LocalEndpoint).Port;

    /// <summary>Logins seen, by name (tests check who logged in, and how often).</summary>
    public ConcurrentDictionary<string, int> Logins { get; } = new(StringComparer.Ordinal);

    /// <summary>Searches seen: (from, query).</summary>
    public ConcurrentQueue<(string From, string Query)> Searches { get; } = new();

    public bool IsOnline(string name) => _online.ContainsKey(name);

    public void Start()
    {
        _listener.Start();
        _ = Task.Run(AcceptLoop);
    }

    async Task AcceptLoop()
    {
        while (!_stop.IsCancellationRequested)
        {
            TcpClient tcp;
            try { tcp = await _listener.AcceptTcpClientAsync(_stop.Token); }
            catch (Exception) { return; }
            if (tcp.Client.RemoteEndPoint is not IPEndPoint { } ep ||
                !(IPAddress.IsLoopback(ep.Address) || (!_loopbackOnly && IsPrivate(ep.Address))))
            {
                tcp.Dispose();
                continue;
            }
            _ = Task.Run(() => Serve(tcp));
        }
    }

    async Task Serve(TcpClient tcp)
    {
        User? me = null;
        var stream = tcp.GetStream();
        try
        {
            while (!_stop.IsCancellationRequested)
            {
                var head = new byte[4];
                await stream.ReadExactlyAsync(head, _stop.Token);
                var len = BinaryPrimitives.ReadInt32LittleEndian(head);
                if (len is < 4 or > 4 << 20) return;
                var body = new byte[len];
                await stream.ReadExactlyAsync(body, _stop.Token);
                var r = new Reader(body);
                var code = r.Int();
                switch (code)
                {
                    case 1: // Login
                    {
                        var name = r.Str();
                        var pass = r.Str();
                        if (me != null) break;
                        var known = _passwords.GetOrAdd(name, pass);
                        if (known != pass || name.Length == 0)
                        {
                            await Send(tcp, null, w => w.Int(1).Byte(0).Str("INVALIDPASS"));
                            return;
                        }
                        me = new User(name, tcp);
                        if (_online.TryGetValue(name, out var old) && old.Tcp != tcp)
                        {
                            // Relogged elsewhere: the server kicks the older session.
                            _log($"fixture server: {name} logged in again, kicking the old session");
                            try { await Send(old.Tcp, old, w => w.Int(41)); } catch (Exception) { }
                            old.Tcp.Dispose();
                        }
                        _online[name] = me;
                        Logins.AddOrUpdate(name, 1, (_, n) => n + 1);
                        _log($"fixture server: {name} logged in");
                        await Send(tcp, me, w => w.Int(1).Byte(1).Str("Welcome to the fixture server")
                            .Ip(me.Address).Str(Md5(pass)).Byte(0));
                        break;
                    }
                    case 2: // SetListenPort
                        if (me != null) me.ListenPort = r.Int();
                        break;
                    case 3: // GetPeerAddress
                    {
                        var name = r.Str();
                        var port = _online.TryGetValue(name, out var u) ? u.ListenPort : 0;
                        var ip = port > 0 ? u!.Address : IPAddress.Any;
                        await Send(tcp, me, w => w.Int(3).Str(name).Ip(ip).Int(port));
                        break;
                    }
                    case 18: // ConnectToPeer: relay to the target as a request to connect back
                    {
                        if (me == null) break;
                        var token = r.Int();
                        var name = r.Str();
                        var type = r.Str();
                        if (_online.TryGetValue(name, out var target))
                            await Send(target.Tcp, target, w => w.Int(18).Str(me.Name).Str(type)
                                .Ip(me.Address).Int(me.ListenPort).Int(token).Byte(0));
                        break;
                    }
                    case 26: // FileSearch: to every other user, as the server does
                    {
                        if (me == null) break;
                        var token = r.Int();
                        var query = r.Str();
                        Searches.Enqueue((me.Name, query));
                        foreach (var u in _online.Values.Where(u => u != me))
                        {
                            try { await Send(u.Tcp, u, w => w.Int(26).Str(me.Name).Int(token).Str(query)); }
                            catch (Exception) { }
                        }
                        break;
                    }
                }
            }
        }
        catch (Exception) { }
        finally
        {
            if (me != null && _online.TryGetValue(me.Name, out var cur) && cur == me) _online.TryRemove(me.Name, out _);
            tcp.Dispose();
        }
    }

    static async Task Send(TcpClient tcp, User? user, Action<Writer> body)
    {
        var w = new Writer();
        body(w);
        var payload = w.ToArray();
        var msg = new byte[payload.Length + 4];
        BinaryPrimitives.WriteInt32LittleEndian(msg, payload.Length);
        payload.CopyTo(msg, 4);
        var gate = user?.WriteLock;
        if (gate != null) await gate.WaitAsync();
        try { await tcp.GetStream().WriteAsync(msg); }
        finally { gate?.Release(); }
    }

    static string Md5(string s) =>
        Convert.ToHexString(System.Security.Cryptography.MD5.HashData(Encoding.UTF8.GetBytes(s))).ToLowerInvariant();

    public void Dispose()
    {
        _stop.Cancel();
        _listener.Stop();
        foreach (var u in _online.Values) u.Tcp.Dispose();
    }

    sealed class Reader(byte[] b)
    {
        int _at;
        public int Int() { var v = BinaryPrimitives.ReadInt32LittleEndian(b.AsSpan(_at)); _at += 4; return v; }
        public string Str() { var n = Int(); var s = Encoding.UTF8.GetString(b, _at, n); _at += n; return s; }
    }

    sealed class Writer
    {
        readonly MemoryStream _ms = new();
        public Writer Int(int v) { Span<byte> s = stackalloc byte[4]; BinaryPrimitives.WriteInt32LittleEndian(s, v); _ms.Write(s); return this; }
        public Writer Byte(byte v) { _ms.WriteByte(v); return this; }
        public Writer Str(string v) { var b = Encoding.UTF8.GetBytes(v); Int(b.Length); _ms.Write(b); return this; }
        // Soulseek sends IPv4 addresses as a little-endian integer: the bytes reversed.
        public Writer Ip(IPAddress ip) { var b = ip.GetAddressBytes(); Array.Reverse(b); _ms.Write(b); return this; }
        public byte[] ToArray() => _ms.ToArray();
    }
}
