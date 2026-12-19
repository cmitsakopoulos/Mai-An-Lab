// Host tests for the iPhone VPN route guard and album queue. The kernel
// checks use this Mac's own XNU socket options (IP_BOUND_IF, IPV6_BOUND_IF),
// the same ones iOS provides. They read routes and never change them.
using System.Buffers.Binary;
using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text.Json.Nodes;
using MaiAn.SoulseekEngine;

var live = args.Contains("--live-dns");
var failures = 0;
void Check(bool ok, string what)
{
    Console.WriteLine($"{(ok ? "PASS" : "FAIL")} {what}");
    if (!ok) failures++;
}

var vpn = new NetInterface("utun9", 90, NetInterface.Up | NetInterface.Running | NetInterface.PointToPoint, [IPAddress.Parse("10.8.0.2")]);
var other = new NetInterface("utun10", 91, NetInterface.Up | NetInterface.Running | NetInterface.PointToPoint, [IPAddress.Parse("10.9.0.2")]);
var wifi = new NetInterface("en0", 14, NetInterface.Up | NetInterface.Running | 0x2 | 0x8000, [IPAddress.Parse("192.168.1.60")]);
var linkLocal = new NetInterface("utun0", 18, NetInterface.Up | NetInterface.Running | NetInterface.PointToPoint, [IPAddress.Parse("fe80::1")]);
var probes = RouteGuard.Probes;

// ── Policy ─────────────────────────────────────────────────────────────
{
    var view = new FakeView([wifi, vpn], _ => wifi);
    Check(RouteGuard.Tunnel(view, probes, out _, out var why) == null && why!.Contains("does not go through a VPN"),
        "No tunnel on the default route: refused (" + why + ")");
}
{
    var view = new FakeView([wifi, vpn], d => d.GetAddressBytes()[0] < 128 ? vpn : wifi);
    Check(RouteGuard.Tunnel(view, probes, out _, out var why) == null && why!.Contains("split tunnel"),
        "Split tunnel covering half of IPv4: refused");
}
{
    var view = new FakeView([wifi, vpn, linkLocal], _ => vpn);
    var tunnel = RouteGuard.Tunnel(view, probes, out var local, out var why);
    Check(tunnel?.Index == 90 && local!.ToString() == "10.8.0.2" && why == null, "Full tunnel: verified by route and source address");
    view.BoundRefused = true;
    Check(RouteGuard.Tunnel(view, probes, out _, out why) == null && why!.Contains("refused a bound"),
        "Tunnel whose bound route fails: refused");
}
{
    var name = new NetInterface("utun4", 30, NetInterface.Up | NetInterface.Running | 0x2, [IPAddress.Parse("10.5.0.2")]);
    var view = new FakeView([wifi, name], _ => name);
    Check(RouteGuard.Tunnel(view, probes, out _, out _) == null, "An interface named utun without point-to-point flags is not evidence");
}

// ── Bound DNS against a local resolver on loopback ─────────────────────
var lo = new SystemNetView().Interfaces().Single(i => i.Name == "lo0");
using var dns = new FakeDns();
{
    var view = new LoopbackView(dns.EndPoint);
    var resolved = await RouteGuard.ResolveAsync(view, lo.Index, "server.fixture.test", CancellationToken.None);
    Check(resolved.Addresses.SequenceEqual([IPAddress.Parse("127.0.0.1")]) && resolved.Server!.Equals(dns.EndPoint),
        $"Bound DNS query answered: {string.Join(',', resolved.Addresses.Select(a => a.ToString()))} from {resolved.Server}");
    Check(dns.LastBoundIndex == lo.Index, $"DNS socket readback IP_BOUND_IF={dns.LastBoundIndex} (lo0={lo.Index})");
    dns.Mode = "nxdomain";
    resolved = await RouteGuard.ResolveAsync(view, lo.Index, "server.fixture.test", CancellationToken.None);
    Check(resolved.Addresses.Length == 0 && resolved.Why!.Contains("did not answer DNS"), "Negative DNS answer: refused");
    dns.Mode = "wrong-id";
    resolved = await RouteGuard.ResolveAsync(view, lo.Index, "server.fixture.test", CancellationToken.None);
    Check(resolved.Addresses.Length == 0, "Spoofed reply with another query id: ignored, then refused on timeout");
    dns.Mode = "ok";
}

// ── Guard lifecycle: lost, changed and unverified fire once ────────────
{
    var view = new FakeView([wifi, vpn], _ => vpn) { Dns = dns.EndPoint };
    var lost = new List<string>();
    var (guard, why) = await RouteGuard.OpenAsync(view, "127.0.0.1", (c, m) => lost.Add(c), CancellationToken.None,
        every: TimeSpan.FromMilliseconds(50));
    Check(guard != null && why == null && guard.Recheck() == null, "Guard opened over the verified tunnel");
    view.List = [wifi];
    await Task.Delay(300);
    Check(lost.SequenceEqual(["vpnLost"]), $"Tunnel removed during work: vpnLost fired once by the monitor ({string.Join(',', lost)})");
    Check(Throws<SocketException>(() => guard!.Bind(new Socket(AddressFamily.InterNetwork, SocketType.Stream, ProtocolType.Tcp))),
        "After loss every new socket is refused before connect");
    guard!.Dispose();
}
{
    var view = new FakeView([wifi, vpn, other], _ => vpn);
    var lost = new List<string>();
    var (guard, _) = await RouteGuard.OpenAsync(view, "127.0.0.1", (c, m) => lost.Add(c), CancellationToken.None);
    view.Route = _ => other;
    guard!.Poke();
    Check(lost.SequenceEqual(["vpnChanged"]), "Default route moved to another tunnel (reconnect or server switch): vpnChanged");
    guard.Dispose();
}
{
    var view = new FakeView([wifi, vpn], _ => vpn);
    var lost = new List<string>();
    var (guard, _) = await RouteGuard.OpenAsync(view, "127.0.0.1", (c, m) => lost.Add(c), CancellationToken.None);
    view.Route = _ => wifi;
    guard!.Poke();
    guard.Poke();
    Check(lost.SequenceEqual(["vpnUnverified"]), "Default route moved to Wi-Fi with the tunnel still listed: vpnUnverified, once");
    guard.Dispose();
}
{
    var view = new FakeView([wifi, vpn], d => d.Equals(IPAddress.Parse("203.0.113.7")) ? wifi : vpn);
    var (guard, why) = await RouteGuard.OpenAsync(view, "203.0.113.7", (_, _) => { }, CancellationToken.None);
    Check(guard == null && why!.Contains("split tunnel"), "Server address routed outside the tunnel: refused before login");
}

// ── Kernel: binding is enforced by XNU, not by Mai-An ──────────────────
{
    var system = new SystemNetView();
    using var udp = new Socket(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp);
    RouteGuard.BindTo(udp, lo.Index);
    Check(RouteGuard.BoundIndex(udp) == lo.Index, "IPv4 socket bound: readback matches");
    Check(Throws<SocketException>(() => udp.Connect(IPAddress.Parse("1.1.1.1"), 9)),
        "Socket bound to an interface without a public route: ENETUNREACH, no fallback to Wi-Fi");
    var dead = system.Interfaces().FirstOrDefault(i => (i.Flags & NetInterface.PointToPoint) != 0 &&
        i.Addresses.Count > 0 && i.Addresses.All(a => a.IsIPv6LinkLocal));
    if (dead != null)
        Check(system.Source(IPAddress.Parse("1.1.1.1"), dead.Index) == null,
            $"Bound to {dead.Name} (point-to-point, link-local only): no route, fails closed");

    // Soulseek.NET creates its sockets with new TcpClient(): a dual-mode IPv6 socket.
    using var listener = new TcpListener(IPAddress.Loopback, 0);
    listener.Start();
    var client = new TcpClient();
    RouteGuard.BindTo(client.Client, lo.Index);
    Check(client.Client.AddressFamily == AddressFamily.InterNetworkV6 && RouteGuard.BoundIndex(client.Client) == lo.Index,
        "Dual-mode TcpClient socket: IPV6_BOUND_IF readback matches");
    await client.ConnectAsync(IPAddress.Loopback, ((IPEndPoint)listener.LocalEndpoint).Port);
    Check(client.Connected, "Bound dual-mode socket reaches a destination inside the bound interface");
    client.Dispose();
    var leaking = new TcpClient();
    RouteGuard.BindTo(leaking.Client, lo.Index);
    var started = DateTime.UtcNow;
    var refused = false;
    try { await leaking.ConnectAsync(IPAddress.Parse("1.1.1.1"), 2271).WaitAsync(TimeSpan.FromSeconds(5)); }
    catch (SocketException e) { refused = e.SocketErrorCode is SocketError.NetworkUnreachable or SocketError.HostUnreachable; }
    catch (TimeoutException) { }
    Check(refused && DateTime.UtcNow - started < TimeSpan.FromSeconds(2),
        "Bound dual-mode TCP to a public IPv4 address outside the interface: refused immediately by the kernel");
    leaking.Dispose();
    listener.Stop();

    // Read-only look at this Mac's live route (the simulator shares it).
    var tunnel = RouteGuard.Tunnel(system, probes, out var local, out var why);
    Console.WriteLine(tunnel == null
        ? $"INFO host route: unverified ({why})"
        : $"INFO host route: verified tunnel {tunnel.Name} index {tunnel.Index} source {local} flags 0x{tunnel.Flags:x}");
    Console.WriteLine($"INFO host resolvers: {string.Join(", ", system.Resolvers())}");
    if (live && tunnel != null)
    {
        var resolved = await RouteGuard.ResolveAsync(system, tunnel.Index, "server.slsknet.org", CancellationToken.None);
        Console.WriteLine($"INFO live bound DNS through {tunnel.Name}: {string.Join(',', resolved.Addresses.Select(a => a.ToString()))} from {resolved.Server} {resolved.Why}");
    }
}

// ── Album queue: order, relaunch, terminal states and adoption ─────────
{
    var temp = Directory.CreateTempSubdirectory();
    try
    {
        var dir = Path.Combine(temp.FullName, "q");
        DownloadJournal J() => new(dir, Path.Combine(temp.FullName, "Music"), Path.Combine(temp.FullName, "Downloads"));
        DownloadJournal.Entry E(int n) => J().Open("AlbumPeer", $@"Music\Album\{n:00} - Track.flac", false, 1000, true);
        var q = AlbumQueue.Load(J(), dir);
        Check(q.Append([E(1), E(2), E(3)], "continueOverVpn") == 3, "Confirmed batch of three appended");
        Check(q.Append([E(2), E(3)], "continueOverVpn") == 0, "Re-confirming queued tracks adds nothing");
        var first = q.Next()!;
        q.Set(first, AlbumQueue.States.Active);
        File.WriteAllBytes(q.EntryOf(first).Partial, new byte[400]);
        // Process death while the first file is active.
        var after = AlbumQueue.Load(J(), dir);
        var snap = after.Snapshot();
        Check(after.State == "paused" && after.PauseReason == "relaunch" &&
              (string)snap["items"]![0]!["queueState"]! == "pending" && (long)snap["items"]![0]!["bytes"]! == 400,
            "Relaunch: running queue comes back paused, active track pending with its 400-byte partial");
        Check((long)snap["bytesDone"]! == 400 && (long)snap["bytesTotal"]! == 3000, "Queue byte totals");
        var second = after.Find(Path.GetFileNameWithoutExtension(E(2).Metadata))!;
        after.Set(second, AlbumQueue.States.Refused, "AlbumPeer declined");
        var third = after.Find(Path.GetFileNameWithoutExtension(E(3).Metadata))!;
        after.Set(third, AlbumQueue.States.Cancelled, "You cancelled this track.");
        q.EntryOf(third).Discard();
        after.Run("disconnect");
        Check((string)after.Next()!["key"]! == (string)first["key"]!, "Resume: only the pending track is eligible; refused and cancelled are skipped");
        var reread = AlbumQueue.Load(J(), dir);
        Check(!File.Exists(reread.EntryOf(third).Metadata), "Cancelled track stays cancelled after reload (no receipt resurrected)");
        Check(reread.Append([E(3)], "disconnect") == 1, "Cancelled track explicitly confirmed again is a new request");
        Check(J().List().Count == 3, "Receipt listing ignores queue.json");
        var done = reread.Find(Path.GetFileNameWithoutExtension(E(1).Metadata))!;
        var downloaded = reread.EntryOf(done);
        downloaded.Prepare();
        File.WriteAllBytes(downloaded.Partial, new byte[1000]);
        var raw = downloaded.Publish();
        reread.Set(done, AlbumQueue.States.Completed);
        Check((string?)reread.Snapshot()["items"]![0]!["localPath"] == raw,
            "Frozen queue identity resolves the newly published peer file");
        var encoded = Path.ChangeExtension(raw, ".m4a");
        File.WriteAllBytes(encoded, new byte[260]);
        downloaded.MarkImported(raw, encoded);
        File.Delete(raw);
        var stored = AlbumQueue.Load(J(), dir, persist: false).Snapshot()["items"]![0]!;
        Check((string?)stored["localPath"] == encoded && (bool)stored["imported"]! &&
            (long)stored["bytes"]! == 1000 && (long)stored["storedBytes"]! == 260,
            "Queue relaunch retains the converted location and separates peer and stored byte counts");
        var peek = AlbumQueue.Load(J(), Path.Combine(temp.FullName, "missing"), persist: false);
        Check(peek.State == "finished" && !Directory.Exists(Path.Combine(temp.FullName, "missing")),
            "Inspecting an account without a queue writes nothing");
    }
    finally { temp.Delete(true); }
}

Console.WriteLine(failures == 0 ? "ALL PASS" : $"{failures} FAILED");
return failures == 0 ? 0 : 1;

static bool Throws<T>(Action a) where T : Exception
{
    try { a(); return false; }
    catch (T) { return true; }
}

sealed class FakeView(IReadOnlyList<NetInterface> list, Func<IPAddress, NetInterface> route) : INetView
{
    public IReadOnlyList<NetInterface> List = list;
    public Func<IPAddress, NetInterface> Route = route;
    public bool BoundRefused;
    public IPEndPoint Dns = new(IPAddress.Loopback, 53);
    public IReadOnlyList<NetInterface> Interfaces() => List;
    public IPAddress? Source(IPAddress d, uint index)
    {
        var via = Route(d);
        if (!List.Contains(via)) return null;
        if (index == 0) return via.Addresses[0];
        if (BoundRefused) return null;
        return List.FirstOrDefault(i => i.Index == index)?.Addresses[0];
    }
    public IReadOnlyList<IPEndPoint> Resolvers() => [Dns];
    public Socket BoundUdp(AddressFamily f, uint i) => new(f, SocketType.Dgram, ProtocolType.Udp);
}

sealed class LoopbackView(IPEndPoint dns) : INetView
{
    readonly SystemNetView system = new();
    public IReadOnlyList<NetInterface> Interfaces() => system.Interfaces();
    public IPAddress? Source(IPAddress d, uint i) => system.Source(d, i);
    public IReadOnlyList<IPEndPoint> Resolvers() => [dns];
    public Socket BoundUdp(AddressFamily f, uint i)
    {
        var s = system.BoundUdp(f, i);
        FakeDns.Bound = RouteGuard.BoundIndex(s);
        return s;
    }
}

/// <summary>A one-name resolver on loopback.</summary>
sealed class FakeDns : IDisposable
{
    public static uint Bound;
    readonly UdpClient udp = new(new IPEndPoint(IPAddress.Loopback, 0));
    readonly CancellationTokenSource stop = new();
    public string Mode = "ok";
    public uint LastBoundIndex => Bound;
    public IPEndPoint EndPoint => (IPEndPoint)udp.Client.LocalEndPoint!;
    public FakeDns() => _ = Serve();
    async Task Serve()
    {
        while (!stop.IsCancellationRequested)
        {
            UdpReceiveResult r;
            try { r = await udp.ReceiveAsync(stop.Token); } catch { return; }
            var q = r.Buffer;
            var reply = new List<byte>(q);
            reply[2] = 0x81; reply[3] = (byte)(Mode == "nxdomain" ? 0x83 : 0x80);
            if (Mode == "wrong-id") { reply[0] ^= 0xff; }
            if (Mode != "nxdomain")
            {
                reply[7] = 1; // ANCOUNT
                reply.AddRange([0xc0, 0x0c, 0, 1, 0, 1, 0, 0, 0, 30, 0, 4, 127, 0, 0, 1]);
            }
            await udp.SendAsync(reply.ToArray(), r.RemoteEndPoint);
        }
    }
    public void Dispose() { stop.Cancel(); udp.Dispose(); }
}
