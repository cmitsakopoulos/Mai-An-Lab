using System.Diagnostics;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Text.Json;

namespace MaiAn.SoulseekEngine;

/// <summary>
/// The engine checks and binds to the VPN interface selected by the
/// Companion. The Companion checks public routes and DNS with O3, resolves
/// the server with its bound resolver, and renews a lease while the job runs.
/// Either side can revoke the lease. Revocation lasts for the process.
/// </summary>
sealed class GuardedVpn : IHostVpn
{
    public static readonly TimeSpan LeaseTimeout = TimeSpan.FromSeconds(15);
    static readonly TimeSpan RecheckEvery = TimeSpan.FromMilliseconds(250);
    const string LeaseExpired = "This computer's VPN check stopped answering, so the engine went offline.";

    readonly object _lock = new();
    Watcher? _watch;
    string? _failed;
    long? _renewedAt;

    public string Name => "guarded";

    public void Verdict(bool ok, string? message)
    {
        if (!ok)
        {
            Revoke(string.IsNullOrWhiteSpace(message) ? "This computer's VPN check failed." : message);
            return;
        }
        lock (_lock)
        {
            if (_failed != null) return;
            if (_renewedAt is not long previous || Stopwatch.GetElapsedTime(previous) < LeaseTimeout)
            {
                _renewedAt = Stopwatch.GetTimestamp();
                return;
            }
        }
        Revoke(LeaseExpired);
    }

    public void Revoke(string why) => Revoke(why, expected: null);

    void Revoke(string why, Watcher? expected)
    {
        Watcher? watch;
        lock (_lock)
        {
            if (expected != null && _watch != expected) return;
            _failed ??= why;
            why = _failed;
            watch = _watch;
        }
        watch?.Fire(why);
    }

    string? LeaseProblem()
    {
        lock (_lock)
        {
            if (_failed != null) return _failed;
            if (_renewedAt is not long at) return "The Companion must check the VPN before connecting.";
            return Stopwatch.GetElapsedTime(at) >= LeaseTimeout ? LeaseExpired : null;
        }
    }

    public HostVpnLink? Check(string networkId, bool needDns, out string? why)
    {
        why = LeaseProblem();
        if (why != null) return null;
        if (needDns)
        {
            why = "This computer's Soulseek engine needs the server's address checked through the VPN.";
            return null;
        }
        var slash = networkId.IndexOf('/');
        if (slash <= 0 || !IPAddress.TryParse(networkId[(slash + 1)..], out var address) ||
            address.AddressFamily != AddressFamily.InterNetwork)
        {
            why = "The VPN check didn't say which interface and address to use.";
            return null;
        }
        var link = ReadLink(networkId, networkId[..slash], address, out why);
        if (link != null && !FixtureInterface(link) && !IsTunnel(link.InterfaceName))
        {
            why = $"{link.InterfaceName} is not a supported VPN interface.";
            return null;
        }
        return link;
    }

    internal static HostVpnLink? ReadLink(string networkId, string name, IPAddress address, out string? why)
    {
        why = null;
        try
        {
            var nic = NetworkInterface.GetAllNetworkInterfaces().FirstOrDefault(n => n.Name == name);
            // Some tunnels report Unknown while up.
            if (nic == null || nic.OperationalStatus is not (OperationalStatus.Up or OperationalStatus.Unknown))
            {
                why = $"The VPN ({name}) isn't up.";
                return null;
            }
            var props = nic.GetIPProperties();
            if (!props.UnicastAddresses.Any(a => a.Address.Equals(address)))
            {
                why = $"The VPN ({name}) no longer has the address the check found.";
                return null;
            }
            var index = props.GetIPv4Properties().Index;
            return new HostVpnLink(networkId, name, address, InterfaceIndex: index);
        }
        catch (Exception e)
        {
            Log.Warn($"reading interface {name}: {e.Message}");
            why = $"Couldn't verify the VPN interface ({name}).";
            return null;
        }
    }

    // The production server name admits only actual VPN interface kinds.
    // These two fixture builds exercise the production binding path without
    // requiring a VPN or using any public server.
    static bool FixtureInterface(HostVpnLink link) =>
        ServerConfig.Resolve(out _) is var (host, _) &&
        (IPAddress.TryParse(host, out var ip) && IPAddress.IsLoopback(ip) && IPAddress.IsLoopback(link.Address)
            || host == "fixture.test" && OperatingSystem.IsLinux() && link.InterfaceName == "eth0");

    static bool IsTunnel(string name)
    {
        if (OperatingSystem.IsMacOS())
            return name.StartsWith("utun", StringComparison.Ordinal) &&
                name.Length > 4 && name.AsSpan(4).IndexOfAnyExceptInRange('0', '9') < 0;
        if (!OperatingSystem.IsLinux()) return false;
        // Same interface kinds and iproute2 dependency as the O3 verifier.
        var ip = new[] { "/usr/sbin/ip", "/sbin/ip", "/usr/bin/ip" }.FirstOrDefault(File.Exists);
        if (ip == null) return false;
        try
        {
            var start = new ProcessStartInfo(ip) { RedirectStandardOutput = true, UseShellExecute = false };
            foreach (var arg in new[] { "-j", "-d", "link", "show", "dev", name }) start.ArgumentList.Add(arg);
            using var proc = Process.Start(start)!;
            var json = proc.StandardOutput.ReadToEndAsync();
            if (!proc.WaitForExit(2000))
            {
                proc.Kill();
                return false;
            }
            if (proc.ExitCode != 0) return false;
            using var doc = JsonDocument.Parse(json.GetAwaiter().GetResult());
            var device = doc.RootElement[0];
            if (!device.GetProperty("flags").EnumerateArray().Any(f => f.GetString() == "UP")) return false;
            var info = device.GetProperty("linkinfo");
            var kind = info.GetProperty("info_kind").GetString();
            return kind == "wireguard" || (kind == "tun" && info.GetProperty("info_data").GetProperty("type").GetString() == "tun");
        }
        catch (Exception e)
        {
            Log.Warn($"checking VPN interface type: {e.Message}");
            return false;
        }
    }

    public void Bind(Socket socket, HostVpnLink link)
    {
        if (LeaseProblem() is string why)
        {
            Log.Warn(why);
            throw new SocketException((int)SocketError.NetworkUnreachable);
        }
        SocketBinding.Bind(socket, link.InterfaceName, link.InterfaceIndex);
        Log.Info($"bound {SocketBinding.Describe(socket)} socket to {link.InterfaceName} (read back {SocketBinding.BoundTo(socket)})");
    }

    public IDisposable Watch(HostVpnLink link, bool needDns, Action<string> lost)
    {
        var watcher = new Watcher(this, link, lost);
        lock (_lock) _watch = watcher;
        watcher.Start();
        return watcher;
    }

    void Ended(Watcher watcher)
    {
        lock (_lock) if (_watch == watcher) _watch = null;
    }

    sealed class Watcher(GuardedVpn vpn, HostVpnLink link, Action<string> lost) : IDisposable
    {
        readonly object _lock = new();
        Timer? _timer;
        bool _stopped;
        int _checking;

        public void Start()
        {
            lock (_lock)
            {
                if (_stopped) return;
                // The Companion already watches Linux netlink route and
                // address notifications. Poll independently here so loss of
                // that subscription cannot stall the engine watchdog.
                if (OperatingSystem.IsMacOS()) NetworkChange.NetworkAddressChanged += OnChanged;
                _timer = new Timer(_ => Recheck(), null, RecheckEvery, RecheckEvery);
            }
        }

        // Never unsubscribe or query interfaces on the OS notification thread.
        void OnChanged(object? sender, EventArgs e) =>
            ThreadPool.QueueUserWorkItem(_ => Recheck());

        void Recheck()
        {
            if (vpn.LeaseProblem() is string lease)
            {
                vpn.Revoke(lease, this);
                return;
            }
            // Check this even while a previous full interface read is busy.
            if ((OperatingSystem.IsLinux() && !File.Exists($"/sys/class/net/{link.InterfaceName}/ifindex")) ||
                !SocketBinding.InterfaceMatches(link.InterfaceName, link.InterfaceIndex))
            {
                vpn.Revoke($"The VPN ({link.InterfaceName}) changed.", this);
                return;
            }
            if (Interlocked.Exchange(ref _checking, 1) != 0) return;
            try
            {
                var current = ReadLink(link.NetworkId, link.InterfaceName, link.Address, out var why);
                if (current != link)
                    vpn.Revoke(why ?? $"The VPN ({link.InterfaceName}) changed.", this);
            }
            finally
            {
                Interlocked.Exchange(ref _checking, 0);
            }
        }

        public void Fire(string why)
        {
            if (!Stop()) return;
            Log.Warn($"VPN lost: {why}");
            lost(why);
        }

        bool Stop()
        {
            lock (_lock)
            {
                if (_stopped) return false;
                _stopped = true;
                if (OperatingSystem.IsMacOS()) NetworkChange.NetworkAddressChanged -= OnChanged;
                _timer?.Dispose();
            }
            vpn.Ended(this);
            return true;
        }

        public void Dispose() => Stop();
    }
}
