using System.Net;
using System.Net.Sockets;
using Android.Content;
using Android.Net;
using Network = Android.Net.Network;

namespace MaiAn.SoulseekEngine;

/// <summary>
/// The engine's own VPN lock (SOULSEEK_INVESTIGATION.md §1). Mai-An checks
/// the VPN too, but the engine is a different app (its own UID, which a
/// VPN's split tunnelling can treat differently) and Mai-An can be frozen,
/// so the engine holds the line itself:
/// <list type="number">
/// <item>Its own default network must be a VPN with internet, with the exact
/// handle Mai-An checked, whose routes carry all public IPv4 traffic
/// (<see cref="VpnRoutes"/>: a bound socket still falls through to Wi-Fi
/// for addresses a split-route VPN doesn't cover).</item>
/// <item>The process is bound to that Network, and so is every socket, so a
/// dropped VPN fails the sockets instead of falling back to Wi-Fi or mobile
/// data.</item>
/// <item>It watches the default network and calls its <c>lost</c> action the
/// moment it stops being that VPN, or its routes stop covering everything.
/// A new VPN Network (a reconnect or server switch) counts as lost: nothing
/// re-binds by itself.</item>
/// </list>
/// There is no code path that connects without a bound VPN.
/// </summary>
sealed class VpnGate : ConnectivityManager.NetworkCallback, INetworkGate
{
    readonly ConnectivityManager _cm;
    readonly Action<string> _lost;
    // Written on a binder thread, read on ConnectivityThread.
    volatile Network? _vpn;
    long _vpnHandle;
    bool _needDns;
    bool _registered;
    int _fired;
    volatile string? _lostWhy;

    VpnGate(ConnectivityManager cm, Action<string> lost)
    {
        _cm = cm;
        _lost = lost;
    }

    /// <summary>The VPN Network everything is bound to.</summary>
    public Network Vpn => _vpn!;

    /// <summary>Why the VPN was lost, once it has been (even before anyone listened).</summary>
    public string? LostWhy => _lostWhy;

    /// <summary>The VPN interface's IPv4 address: the only one the engine listens on.</summary>
    public IPAddress? ListenAddress { get; private set; }

    /// <summary>
    /// Checks the default network is the VPN <paramref name="networkId"/>,
    /// starts watching it, then binds the process to it. Null and a reason
    /// when it can't; nothing stays bound or registered then.
    /// <paramref name="lost"/> runs at most once, on a binder or network
    /// thread. <paramref name="needDns"/>: the server is a name, so the
    /// VPN's DNS servers must be inside it too.
    /// </summary>
    public static VpnGate? Open(Context ctx, string networkId, bool needDns, Action<string> lost, out string? why)
    {
        why = null;
        var cm = (ConnectivityManager)ctx.GetSystemService(Context.ConnectivityService)!;
        var gate = new VpnGate(cm, lost) { _needDns = needDns };
        // Watch first, then look: a change between the two would otherwise go unseen.
        cm.RegisterDefaultNetworkCallback(gate);
        gate._registered = true;
        why = gate.Check(networkId);
        if (why != null)
        {
            gate.Close();
            return null;
        }
        return gate;
    }

    string? Check(string networkId)
    {
        var net = _cm.ActiveNetwork;
        var caps = net == null ? null : _cm.GetNetworkCapabilities(net);
        if (net == null || caps == null || !caps.HasTransport(TransportType.Vpn))
            return "The Soulseek engine isn't on a VPN. If your VPN app excludes some apps, " +
                   "include Mai-An's Soulseek engine.";
        if (!caps.HasCapability(NetCapability.Internet))
            return "The VPN has no internet connection.";
        if (net.NetworkHandle.ToString() != networkId)
            return "The VPN changed while connecting. Try again.";

        // Watched from here on: a loss after this line fires, even mid-check.
        _vpnHandle = net.NetworkHandle;
        _vpn = net;

        var props = _cm.GetLinkProperties(net);
        if (VpnRoutes.Leak(props, _needDns) is string leak) return leak;
        var v4 = props?.LinkAddresses
            .Select(a => a.Address)
            .OfType<Java.Net.Inet4Address>()
            .FirstOrDefault();
        if (v4?.HostAddress is not string host || !IPAddress.TryParse(host, out var ip))
            return "The VPN has no IPv4 address, which Soulseek needs.";

        if (!_cm.BindProcessToNetwork(net))
            return "Android wouldn't tie the Soulseek engine to the VPN.";
        ListenAddress = ip;
        // Closes the gap between reading the default network and binding.
        if (_cm.ActiveNetwork?.NetworkHandle != _vpnHandle || _lostWhy != null)
            return "The VPN changed while connecting. Try again.";
        return null;
    }

    /// <summary>
    /// For Soulseek.NET's <c>configureSocket</c>: ties one socket to the VPN
    /// as well as the process. Outgoing sockets that can't be bound are
    /// refused (the throw aborts that connection).
    /// </summary>
    public void BindSocket(Socket socket, bool strict)
    {
        if (socket.Connected)
        {
            // Accepted by our listener: Soulseek.NET hands inbound sockets
            // to the peer and transfer options too. A connected socket
            // can't be bound any more (EISCONN), and doesn't need to be:
            // it arrived at the VPN's own address, and Android routes an
            // accepted socket's replies back through the network the
            // connection came in on. Anything else is refused.
            var local = (socket.LocalEndPoint as IPEndPoint)?.Address;
            if (local is { IsIPv4MappedToIPv6: true }) local = local.MapToIPv4();
            if (local == null || ListenAddress == null || !local.Equals(ListenAddress))
            {
                Log.Warn($"connected socket not on the VPN's address ({local}), refusing it");
                throw new SocketException((int)SocketError.NetworkUnreachable);
            }
            return;
        }
        try
        {
            var vpn = _vpn ?? throw new InvalidOperationException("no VPN");
            var fd = (int)socket.SafeHandle.DangerousGetHandle();
            // A dup of the same socket: the binding is on the socket, not the fd.
            // The dup must be closed on the Java side: disposing the .NET
            // wrapper only drops the reference and leaks one fd per socket.
            var pfd = Android.OS.ParcelFileDescriptor.FromFd(fd)!;
            try
            {
                using var jfd = pfd.FileDescriptor!;
                vpn.BindSocket(jfd);
            }
            finally
            {
                pfd.Close();
                pfd.Dispose();
            }
        }
        catch (Exception e)
        {
            if (strict)
            {
                Log.Warn($"socket not bound to the VPN, refusing it: {e.Message}");
                throw new SocketException((int)SocketError.NetworkUnreachable);
            }
        }
    }

    /// <summary>Does the VPN run over mobile data? (<see cref="INetworkGate"/>.)</summary>
    public bool OverCellular => CarriedBy(TransportType.Cellular);

    /// <summary>Does the VPN run over this kind of network (Wi-Fi, mobile data)?</summary>
    public bool CarriedBy(TransportType transport)
    {
        var vpn = _vpn;
        if (vpn == null) return false;
        try
        {
            return _cm.GetNetworkCapabilities(vpn)?.HasTransport(transport) == true;
        }
        catch (Exception)
        {
            return false;
        }
    }

    bool IsOurs(Network network) => _vpn != null && network.NetworkHandle == _vpnHandle;

    public override void OnAvailable(Network network)
    {
        if (_vpn != null && !IsOurs(network))
            Fire("Your phone's connection stopped going through the VPN.");
    }

    public override void OnLost(Network network)
    {
        if (IsOurs(network)) Fire("The VPN dropped.");
    }

    public override void OnCapabilitiesChanged(Network network, NetworkCapabilities caps)
    {
        if (IsOurs(network) && (!caps.HasTransport(TransportType.Vpn) ||
                                !caps.HasCapability(NetCapability.Internet)))
            Fire("The connection is no longer a VPN with internet.");
    }

    public override void OnLinkPropertiesChanged(Network network, LinkProperties props)
    {
        // A VPN can change its routes without a new Network (split tunnelling
        // switched on, an exit node dropped).
        if (IsOurs(network) && VpnRoutes.Leak(props, _needDns) is string leak) Fire(leak);
    }

    public override void OnBlockedStatusChanged(Network network, bool blocked)
    {
        if (blocked && IsOurs(network))
            Fire("Android blocked the VPN for the Soulseek engine.");
    }

    void Fire(string why)
    {
        if (Interlocked.Exchange(ref _fired, 1) != 0) return;
        _lostWhy = why;
        _lost(why);
    }

    /// <summary>
    /// Stops watching. The process stays bound to the (now unused) VPN
    /// Network, so if anything did try to connect it would fail, not leak.
    /// </summary>
    public void Close()
    {
        Interlocked.Exchange(ref _fired, 1);
        if (!_registered) return;
        _registered = false;
        try { _cm.UnregisterNetworkCallback(this); }
        catch (Exception e) { Log.Warn($"unregister network callback: {e.Message}"); }
    }
}
