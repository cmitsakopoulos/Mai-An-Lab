using System.Net;
using System.Net.Sockets;

namespace MaiAn.SoulseekEngine;

/// <summary>The VPN a host session runs behind, as the host's check (O3) found it.</summary>
/// <param name="NetworkId">The id the Companion passed to <c>connect</c> (O3's name for this VPN).</param>
/// <param name="InterfaceName">The VPN interface, for example <c>utun4</c> or <c>wg0</c>.</param>
/// <param name="Address">The interface's IPv4 address: the engine listens only there.</param>
/// <param name="OverCellular">Does the VPN run over mobile data? Picks the upload limit.</param>
/// <param name="InterfaceIndex">The interface's index (macOS binds sockets by index).</param>
sealed record HostVpnLink(string NetworkId, string InterfaceName, IPAddress Address, bool OverCellular = false,
    int InterfaceIndex = 0);

/// <summary>
/// The host's VPN check: plan O3 (D11, rule 1), the contract between O9 (this
/// engine) and O3. The host uses the VPN it already runs; the engine never
/// configures one. The engine calls, in order:
/// <list type="number">
/// <item><see cref="Check"/> before logging in,</item>
/// <item><see cref="Watch"/> right after, then <see cref="Check"/> once more
/// (closing the gap between the two),</item>
/// <item><see cref="Bind"/> before any socket connects or starts listening,</item>
/// <item>the watch's <c>Dispose</c> when the session ends.</item>
/// </list>
/// Everything fails closed: a throw from <see cref="Bind"/> aborts that
/// connection, a <c>lost</c> call ends the session at once with
/// <c>onEnded("network", why)</c>. Nothing here ever reconnects.
/// </summary>
interface IHostVpn
{
    /// <summary>For the log: which check this is.</summary>
    string Name { get; }

    /// <summary>
    /// Checks now that <paramref name="networkId"/> is an up VPN interface
    /// with an IPv4 address and that the Companion's VPN verdict is current.
    /// Hosts refuse <paramref name="needDns"/> because the Companion does DNS.
    /// Returns the link or a user-facing reason.
    /// </summary>
    HostVpnLink? Check(string networkId, bool needDns, out string? why);

    /// <summary>
    /// Ties one unconnected socket to the link's interface: macOS
    /// <c>IP_BOUND_IF</c>, Linux <c>SO_BINDTODEVICE</c>. Throws when it can't.
    /// </summary>
    void Bind(Socket socket, HostVpnLink link);

    /// <summary>
    /// Watches the interface and the Companion's VPN verdict.
    /// Calls <paramref name="lost"/> at most once, from any thread, on the
    /// first failure. Dispose stops watching.
    /// </summary>
    IDisposable Watch(HostVpnLink link, bool needDns, Action<string> lost);
}

/// <summary>
/// Fixtures only (tools/HostInteropTest): a session on this computer's
/// loopback, with no VPN. Refused unless the build's server is a loopback
/// IPv4 address and <c>connect</c> names <see cref="NetworkId"/>; every
/// socket is bound to 127.0.0.1, so nothing can leave the computer. A
/// release build (the official server) can never pass it.
/// </summary>
sealed class LoopbackTestVpn : IHostVpn
{
    public const string NetworkId = "loopback-test";

    public string Name => "loopback-test";

    public HostVpnLink? Check(string networkId, bool needDns, out string? why)
    {
        why = null;
        if (networkId != NetworkId)
        {
            why = $"The loopback test network is \"{NetworkId}\".";
            return null;
        }
        if (ServerConfig.Resolve(out var serverWhy) is not var (host, _))
        {
            why = serverWhy;
            return null;
        }
        if (needDns || !IPAddress.TryParse(host, out var ip) || !IPAddress.IsLoopback(ip) ||
            ip.AddressFamily != AddressFamily.InterNetwork)
        {
            why = "The loopback test network only reaches a test server on this computer's 127.0.0.1.";
            return null;
        }
        return GuardedVpn.ReadLink(NetworkId, OperatingSystem.IsMacOS() ? "lo0" : "lo", IPAddress.Loopback, out why);
    }

    public void Bind(Socket socket, HostVpnLink link) =>
        SocketBinding.Bind(socket, link.InterfaceName, link.InterfaceIndex);

    public IDisposable Watch(HostVpnLink link, bool needDns, Action<string> lost) => new Nothing();

    sealed class Nothing : IDisposable { public void Dispose() { } }
}

/// <summary>
/// <see cref="INetworkGate"/> over an <see cref="IHostVpn"/>: what
/// <c>VpnGate</c> is on Android. Listens only on the VPN's address, binds
/// every outgoing socket to it, refuses accepted sockets that arrived
/// elsewhere, and ends the session the moment the check fails.
/// </summary>
sealed class HostGate : INetworkGate
{
    readonly IHostVpn _vpn;
    readonly HostVpnLink _link;
    readonly Action<string> _lost;
    IDisposable? _watch;
    int _fired;
    volatile string? _lostWhy;

    HostGate(IHostVpn vpn, HostVpnLink link, Action<string> lost)
    {
        _vpn = vpn;
        _link = link;
        _lost = lost;
    }

    public IPAddress? ListenAddress => _link.Address;

    public string? LostWhy => _lostWhy;

    public bool OverCellular => _link.OverCellular;

    /// <summary>Null and why when the check fails; nothing is watched then.</summary>
    public static HostGate? Open(IHostVpn vpn, string networkId, bool needDns, Action<string> lost, out string? why)
    {
        var link = vpn.Check(networkId, needDns, out why);
        if (link == null) return null;
        if (link.Address.AddressFamily != AddressFamily.InterNetwork)
        {
            why = "The VPN has no IPv4 address, which Soulseek needs.";
            return null;
        }
        var gate = new HostGate(vpn, link, lost);
        try
        {
            gate._watch = vpn.Watch(link, needDns, gate.Fire);
        }
        catch (Exception e)
        {
            Log.Warn($"VPN watch ({vpn.Name}): {e.Message}");
            why = "This computer's VPN can't be watched, so the engine won't go online.";
            gate.Close();
            return null;
        }
        // Closes the gap between the first check and the watch.
        if (vpn.Check(networkId, needDns, out why) is not { } again || again != link)
        {
            why ??= "The VPN changed while connecting. Try again.";
            gate.Close();
            return null;
        }
        if (gate._lostWhy is string lostEarly)
        {
            why = lostEarly;
            gate.Close();
            return null;
        }
        Log.Info($"VPN gate open ({vpn.Name}): {link.InterfaceName} {link.Address}");
        return gate;
    }

    public void BindSocket(Socket socket, bool strict)
    {
        if (Volatile.Read(ref _fired) != 0)
            throw new SocketException((int)SocketError.NetworkUnreachable);

        if (!socket.Connected)
        {
            // The host builds also call this from Listener, before Start().
            _vpn.Bind(socket, _link);
            // Soulseek endpoints are IPv4. On dual-mode outgoing sockets
            // this binds an IPv4-mapped source and excludes native IPv6.
            // TcpListener binds its own IPv4 address and port in Start().
            if (strict) socket.Bind(new IPEndPoint(_link.Address, 0));
            return;
        }
        var local = (socket.LocalEndPoint as IPEndPoint)?.Address;
        if (local is { IsIPv4MappedToIPv6: true }) local = local.MapToIPv4();
        if (!Equals(local, _link.Address) ||
            !SocketBinding.IsBoundTo(socket, _link.InterfaceName, _link.InterfaceIndex))
        {
            Log.Warn($"accepted socket not on the VPN ({local}), refusing it");
            throw new SocketException((int)SocketError.NetworkUnreachable);
        }
    }

    void Fire(string why)
    {
        if (Interlocked.Exchange(ref _fired, 1) != 0) return;
        _lostWhy = why;
        _lost(why);
    }

    public void Close()
    {
        Interlocked.Exchange(ref _fired, 1);
        var w = Interlocked.Exchange(ref _watch, null);
        try { w?.Dispose(); }
        catch (Exception e) { Log.Warn($"VPN watch stop: {e.Message}"); }
    }
}
