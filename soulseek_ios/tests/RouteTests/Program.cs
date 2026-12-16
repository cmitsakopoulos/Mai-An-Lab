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
    Check(RouteGuard.Tunnel(view, probes, out _, out why, out var cause) == null && why == RouteGuard.CouldNotVerify && cause == "boundProbe",
        "Tunnel whose bound route fails: refused (cause boundProbe)");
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
    var (guard, why) = await RouteGuard.OpenAsync(view, "127.0.0.1", (c, m, _) => lost.Add(c), CancellationToken.None,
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
    var (guard, _) = await RouteGuard.OpenAsync(view, "127.0.0.1", (c, m, _) => lost.Add(c), CancellationToken.None);
    view.Route = _ => other;
    guard!.Recheck();
    Check(lost.SequenceEqual(["vpnChanged"]), "Default route moved to another tunnel (reconnect or server switch): vpnChanged");
    guard.Dispose();
}
{
    var view = new FakeView([wifi, vpn], _ => vpn);
    var lost = new List<string>();
    var (guard, _) = await RouteGuard.OpenAsync(view, "127.0.0.1", (c, m, _) => lost.Add(c), CancellationToken.None);
    view.Route = _ => wifi;
    guard!.Recheck();
    guard.Recheck();
    Check(lost.SequenceEqual(["vpnUnverified"]), "Default route moved to Wi-Fi with the tunnel still listed: vpnUnverified, once");
    guard.Dispose();
}
{
    var view = new FakeView([wifi, vpn], d => d.Equals(IPAddress.Parse("203.0.113.7")) ? wifi : vpn);
    var (guard, why) = await RouteGuard.OpenAsync(view, "203.0.113.7", (_, _, _) => { }, CancellationToken.None);
    Check(guard == null && why!.Contains("split tunnel"), "Server address routed outside the tunnel: refused before login");
}

// ── Indeterminate samples: re-sampled, traffic closed, then decided ────
// Build 36 on the handset: online 22:55:18, ended 15.7 s later by one
// polling sample "no route to the internet" (no source address, or a
// source no interface listed). These model such gaps with the same policy.
RouteGuard.SettleDelay = TimeSpan.FromMilliseconds(40);
async Task<(RouteGuard Guard, List<string> Lost, List<string> Why, FakeView View)> Open()
{
    var view = new FakeView([wifi, vpn], _ => vpn);
    var lost = new List<string>();
    var whys = new List<string>();
    var (guard, _) = await RouteGuard.OpenAsync(view, "127.0.0.1", (c, m, _) => { lost.Add(c); whys.Add(m); },
        CancellationToken.None);
    view.Samples = 0;
    return (guard!, lost, whys, view);
}
{
    // Baseline (build 36 policy, one sample): a two-sample gap ends the session.
    RouteGuard.SettleSamples = 0;
    var (guard, lost, whys, view) = await Open();
    view.NoRoute = 2;
    guard.Recheck();
    Check(lost.SequenceEqual(["vpnUnverified"]) && whys[0] == RouteGuard.CouldNotVerify && guard.LostCheck?["samples"]?.GetValue<int>() == 1,
        "Baseline one-sample policy: a two-sample route gap ends a verified session (the false negative)");
    guard.Dispose();
    RouteGuard.SettleSamples = 3;
}
{
    var (guard, lost, _, view) = await Open();
    view.NoRoute = 2;
    var bindDuring = false;
    view.OnSource = () =>
    {
        if (!guard.Settling || view.SawSettling) return;
        view.SawSettling = true;
        bindDuring = Throws<SocketException>(() => guard.Bind(new Socket(AddressFamily.InterNetwork, SocketType.Stream, ProtocolType.Tcp)));
    };
    Check(guard.Recheck() == null && lost.Count == 0 && view.Samples == 3, $"Two-sample no-route gap that recovers: session kept ({view.Samples} samples)");
    Check(view.SawSettling && bindDuring, "While re-sampling, new sockets are refused before connect");
    Check(!guard.Settling, "Settled again once the route is verified");
    guard.Dispose();
}
{
    var (guard, lost, whys, view) = await Open();
    view.NoRoute = 1000;
    var t0 = DateTime.UtcNow;
    guard.Recheck();
    guard.Recheck();
    Check(lost.SequenceEqual(["vpnUnverified"]) && whys[0] == RouteGuard.CouldNotVerify &&
          (string?)guard.LostCheck?["cause"] == "noSource" && guard.LostCheck?["samples"]?.GetValue<int>() == 4,
        $"Persistent no-route: vpnUnverified once after 4 samples; the user is told what is known and what to do ({whys.FirstOrDefault()}); diagnostics {guard.LostCheck?.ToJsonString()}");
    Check(DateTime.UtcNow - t0 < TimeSpan.FromSeconds(1), "Decided within a second");
    Check(Throws<SocketException>(() => guard.Bind(new Socket(AddressFamily.InterNetwork, SocketType.Stream, ProtocolType.Tcp))),
        "After a persistent gap every new socket is refused");
    guard.Dispose();
}
{
    var (guard, lost, whys, view) = await Open();
    view.Unowned = 2;
    Check(guard.Recheck() == null && lost.Count == 0, "Source address not yet in the interface list, then listed: session kept");
    view.Unowned = 1000;
    guard.Recheck();
    Check(lost.SequenceEqual(["vpnUnverified"]) && whys[0] == RouteGuard.CouldNotVerify &&
          (string?)guard.LostCheck?["cause"] == "unlistedSource",
        $"Persistent unlisted source: same user text, its own cause in diagnostics ({guard.LostCheck?.ToJsonString()})");
    guard.Dispose();
}
{
    var (guard, lost, _, view) = await Open();
    view.BoundGap = 2;
    Check(guard.Recheck() == null && lost.Count == 0, "Bound probe failing for two samples, then answering: session kept");
    guard.Dispose();
}
{
    // Determinate ends are not delayed by re-sampling.
    var (guard, lost, whys, view) = await Open();
    view.Route = _ => wifi;
    var t0 = DateTime.UtcNow;
    guard.Recheck();
    Check(lost.SequenceEqual(["vpnUnverified"]) && DateTime.UtcNow - t0 < RouteGuard.SettleDelay && view.Samples == 1,
        "Route on Wi-Fi with the tunnel still listed: fires on the first sample");
    guard.Dispose();
    (guard, lost, whys, view) = await Open();
    view.List = [wifi];
    guard.Recheck();
    Check(lost.SequenceEqual(["vpnLost"]) && whys[0].StartsWith("The VPN dropped, so Mai-An disconnected at once."),
        $"Tunnel removed: vpnLost at once, without album wording ({whys[0]})");
    guard.Dispose();
}

// ── Concurrent checks: one at a time, ordered, published once ──────────
RouteGuard.SettleDelay = TimeSpan.FromMilliseconds(150);
{
    // A (timer) is between samples of a gap; B (path change) and C (gate
    // holder) arrive. B waits and adopts A's later sample; C answers at once.
    var (guard, lost, _, view) = await Open();
    view.NoRoute = 1;
    var paused = new ManualResetEventSlim();
    var release = new ManualResetEventSlim();
    guard.AfterSampleForTest = n => { if (n == 1) { paused.Set(); release.Wait(); } };
    var a = Task.Run(() => guard.Recheck());
    paused.Wait();
    var samplesBefore = view.Samples;
    var b = Task.Run(() => guard.Recheck());
    await Task.Delay(100);
    var t0 = DateTime.UtcNow;
    var c = guard.CheckNow();
    var cMs = (DateTime.UtcNow - t0).TotalMilliseconds;
    Check(!b.IsCompleted && view.Samples == samplesBefore, "A second check waits instead of sampling alongside the first");
    Check(c == RouteGuard.CouldNotVerify && cMs < 20 && view.Samples == samplesBefore,
        $"CheckNow under the gate: not verified yet, answered in {cMs:0.0} ms without sampling or ending anything");
    guard.AfterSampleForTest = null;
    release.Set();
    var ra = await a; var rb = await b;
    Check(ra == null && rb == null && lost.Count == 0 && view.Samples == samplesBefore + 1 && !guard.Settling,
        $"The first check's later sample verified the route; the waiter took it ({view.Samples - samplesBefore} more sample)");
    guard.Dispose();
}
{
    // B asks after A's last sample: B samples again instead of taking A's older answer.
    var (guard, lost, _, view) = await Open();
    var paused = new ManualResetEventSlim();
    var release = new ManualResetEventSlim();
    guard.AfterSampleForTest = n => { paused.Set(); release.Wait(); };
    var a = Task.Run(() => guard.Recheck());
    paused.Wait();
    var b = Task.Run(() => { guard.AfterSampleForTest = null; return guard.Recheck(); });
    await Task.Delay(50);
    view.List = [wifi]; // the tunnel goes after A's sample was taken
    release.Set();
    var ra = await a; var rb = await b;
    Check(ra == null && rb != null && lost.SequenceEqual(["vpnLost"]),
        "A change after the running check's last sample is not hidden by its older answer");
    guard.Dispose();
}
{
    // Two checks of a persistent gap at once: one decision, one callback.
    var (guard, lost, _, view) = await Open();
    view.NoRoute = 1000;
    var r = await Task.WhenAll(Task.Run(() => guard.Recheck()), Task.Run(() => guard.Recheck()), Task.Run(() => guard.Recheck()));
    Check(lost.Count == 1 && r.All(x => x == RouteGuard.CouldNotVerify), $"Three concurrent checks of a persistent gap: {lost.Count} callback");
    guard.Dispose();
}
{
    // The callback takes the session gate (as OnRouteLost does) while a
    // caller holds the gate and asks CheckNow: no lock inversion.
    var gate = new object();
    var view = new FakeView([wifi, vpn], _ => vpn);
    var lost = new List<string>();
    var (guard, _) = await RouteGuard.OpenAsync(view, "127.0.0.1", (c, m, _) => { lock (gate) lost.Add(c); },
        CancellationToken.None);
    var holding = new ManualResetEventSlim();
    var holder = Task.Run(() =>
    {
        lock (gate)
        {
            holding.Set();
            for (var i = 0; i < 20; i++) { guard!.CheckNow(); Thread.Sleep(10); }
        }
    });
    holding.Wait();
    view.Route = _ => wifi;
    var firing = Task.Run(() => guard!.Recheck());
    await Task.WhenAny(Task.WhenAll(holder, firing), Task.Delay(3000));
    Check(holder.IsCompleted && firing.IsCompleted && lost.SequenceEqual(["vpnUnverified"]),
        $"Gate holder and a firing check: both finish, one callback ({string.Join(',', lost)})");
    guard!.Dispose();
}
{
    // Disposal while a check sleeps between samples: it ends at once, quietly.
    var (guard, lost, _, view) = await Open();
    view.NoRoute = 1000;
    var a = Task.Run(() => guard.Recheck());
    while (!guard.Settling) await Task.Delay(5);
    var t0 = DateTime.UtcNow;
    guard.Dispose();
    await a;
    var ms = (DateTime.UtcNow - t0).TotalMilliseconds;
    Check(ms < 100 && lost.Count == 0, $"Disposed mid-check: returned in {ms:0} ms, no callback after disposal");
}
{
    // CheckNow alone: an indeterminate sample ends nothing; a definite loss fires once.
    var (guard, lost, _, view) = await Open();
    view.NoRoute = 1;
    Check(guard.CheckNow() == RouteGuard.CouldNotVerify && lost.Count == 0 && guard.LostWhy == null,
        "CheckNow with no source: not verified now, session not ended (the timer decides)");
    view.Route = _ => wifi;
    Check(guard.CheckNow() != null && lost.SequenceEqual(["vpnUnverified"]), "CheckNow with the route on Wi-Fi: ends at once");
    guard.Dispose();
}
{
    // NWPathMonitor's Poke returns at once; the check runs on a pool thread.
    var (guard, lost, _, view) = await Open();
    view.List = [wifi];
    var t0 = DateTime.UtcNow;
    guard.Poke();
    var ms = (DateTime.UtcNow - t0).TotalMilliseconds;
    for (var i = 0; i < 100 && lost.Count == 0; i++) await Task.Delay(10);
    Check(ms < 20 && lost.SequenceEqual(["vpnLost"]), $"Poke returned in {ms:0.0} ms; the pool check found the tunnel gone");
    guard.Dispose();
}
RouteGuard.SettleDelay = TimeSpan.FromMilliseconds(40);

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

    // The polling lookup's lifetime on the real kernel: 2,000 samples (a
    // session's checks for over an hour), no failure, no descriptor growth.
    {
        int Fds() => Directory.GetFiles("/dev/fd").Length;
        var before = Fds();
        var nulls = 0;
        var family = true;
        for (var i = 0; i < 2000; i++)
        {
            var src = system.Source(probes[i % probes.Length], 0);
            if (src == null) nulls++;
            else if (src.AddressFamily != AddressFamily.InterNetwork) family = false;
        }
        var after = Fds();
        Check(nulls == 0 && family && after - before <= 2,
            $"2,000 kernel source lookups: {nulls} without a source, IPv4 only {family}, descriptors {before}->{after}");
    }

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

// ── Descriptor exhaustion versus an unavailable route (real kernel) ────
// Build 37 on the handset: noSource on 4 samples 12.6 s after login, Search
// empty. A search opens one socket per answering peer; a full descriptor
// table makes the route lookup's own socket fail, whatever the route is.
// Before the fix this ended the session as noSource (the handset's
// signature); now it is "busy": no evidence, new sockets held closed.
{
    Console.WriteLine($"INFO descriptors at start: {Descriptors.Json().ToJsonString()}");
    var temp = Directory.CreateTempSubdirectory();
    var fixture = new FixtureNetView(dns.EndPoint, temp.FullName);
    var lost = new List<string>();
    var notes = new List<JsonObject>();
    JsonObject? check = null;
    var (guard, why) = await RouteGuard.OpenAsync(fixture, "127.0.0.1", (c, m, k) => { lost.Add(c); check = k; },
        CancellationToken.None, probes: fixture.FixtureProbes, every: TimeSpan.FromHours(1), note: notes.Add);
    Check(guard != null && guard.Recheck() == null, $"Guard over lo0 with the real kernel ({why})");
    var (open0, _, _) = Descriptors.Snapshot();
    var saved = TestLimits.Soft();
    TestLimits.SetSoft((ulong)(open0 + 40));
    var held = new List<Socket>();
    try
    {
        // Peers answering a search: sockets until the table is full.
        while (true)
        {
            try { held.Add(new Socket(AddressFamily.InterNetwork, SocketType.Stream, ProtocolType.Tcp)); }
            catch (SocketException) { break; }
        }
        var system = new SystemNetView();
        var none = system.Source(IPAddress.Parse("1.1.1.1"), 0);
        var f = system.LastSourceFailure;
        Check(none == null && f?.Op == "socket" && f.Error == "TooManyOpenSockets",
            $"Full descriptor table: the lookup's own socket fails ({f?.Op} {f?.Error} errno {f?.Errno}) with {held.Count} peer sockets open");
        var result = guard!.Recheck();
        Check(result == RouteGuard.Busy && lost.Count == 0 && guard.Starved && guard.LostWhy == null,
            "Full table over an intact route: busy, the session is not ended");
        var note = notes.FirstOrDefault();
        var d = note?["detail"];
        Check((string?)note?["state"] == "busy" && (string?)d?["op"] == "socket" && (string?)d?["error"] == "TooManyOpenSockets" &&
              (string?)d?["dest"] == "probe0" && (long?)note?["fds"]?["open"] >= (long?)note?["fds"]?["soft"] - 2,
            $"First occurrence noted quietly: {note?.ToJsonString()}");
        Check(Throws<SocketException>(() => guard.Bind(held[0])), "While no check socket can be made, new sockets are refused");
        guard.Recheck();
        Check(notes.Count == 1, "Noted once per episode, not per sample");
    }
    finally
    {
        foreach (var h in held) h.Dispose();
        TestLimits.SetSoft(saved);
        guard?.Dispose();
    }
    // Recovery: a fresh guard, the table fills, then frees.
    {
        notes.Clear();
        var (g2, _) = await RouteGuard.OpenAsync(fixture, "127.0.0.1", (c, m, k) => lost.Add(c),
            CancellationToken.None, probes: fixture.FixtureProbes, every: TimeSpan.FromHours(1), note: notes.Add);
        var (o, _, _) = Descriptors.Snapshot();
        var saved2 = TestLimits.Soft();
        TestLimits.SetSoft((ulong)(o + 20));
        var held2 = new List<Socket>();
        try
        {
            while (true)
            {
                try { held2.Add(new Socket(AddressFamily.InterNetwork, SocketType.Stream, ProtocolType.Tcp)); }
                catch (SocketException) { break; }
            }
            g2!.Recheck();
            foreach (var h in held2.Take(10)) h.Dispose();
            Check(g2.Recheck() == null && !g2.Starved && (string?)notes.LastOrDefault()?["state"] == "checked" &&
                  (string?)notes.LastOrDefault()?["first"]?["error"] == "TooManyOpenSockets",
                $"Descriptors free again: verified, new sockets allowed, noted ({notes.LastOrDefault()?.ToJsonString()})");
        }
        finally
        {
            foreach (var h in held2) h.Dispose();
            TestLimits.SetSoft(saved2);
            g2?.Dispose();
        }
    }
    // A definite loss is still seen while starved: the interface list needs no socket.
    {
        var view = new FakeView([wifi, vpn], _ => vpn);
        var lostHere = new List<string>();
        var (g3, _) = await RouteGuard.OpenAsync(view, "127.0.0.1", (c, m, k) => lostHere.Add(c), CancellationToken.None);
        view.Starve = true;
        Check(g3!.Recheck() == RouteGuard.Busy && g3.Starved && lostHere.Count == 0, "Scripted full table: busy");
        view.List = [wifi];
        g3.Recheck();
        Check(lostHere.SequenceEqual(["vpnLost"]), "Tunnel removed while the table is full: vpnLost at once");
        g3.Dispose();
    }
    // A real routing failure is told apart: bound lookup with no route.
    {
        var system = new SystemNetView();
        var none = system.Source(IPAddress.Parse("1.1.1.1"), lo.Index);
        var f = system.LastSourceFailure;
        Check(none == null && f?.Op == "connect" && f.Errno is 51 or 65,
            $"No route through the bound interface: {f?.Op} {f?.Error} errno {f?.Errno}, not a descriptor error");
    }
    // The app's starting limit is raised before a session's first socket.
    {
        var saved3 = TestLimits.Soft();
        TestLimits.SetSoft(256);
        var (before, after) = Descriptors.EnsureSoftLimit(4096);
        Check(before == 256 && after == 4096 && (long)TestLimits.Soft() == 4096,
            $"Soft descriptor limit raised {before} -> {after}");
        TestLimits.SetSoft(saved3);
    }
    temp.Delete(true);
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
    /// <summary>The next N route samples (one per Recheck snapshot) see no route, an unlisted source, or a failing bound probe.</summary>
    public int NoRoute, Unowned, BoundGap;
    /// <summary>Every lookup fails to make its socket, as with a full descriptor table.</summary>
    public bool Starve;
    public SourceFailure? LastSourceFailure => Starve ? new SourceFailure("socket", "TooManyOpenSockets", 24) : null;
    public int Samples;
    public bool SawSettling;
    public Action? OnSource;
    bool fresh, gapThisSample, unownedThisSample, boundGapThisSample;
    public IReadOnlyList<NetInterface> Interfaces()
    {
        fresh = true;
        return List;
    }
    public IPAddress? Source(IPAddress d, uint index)
    {
        OnSource?.Invoke();
        if (fresh)
        {
            // One decision per sample: at its first route lookup.
            fresh = false;
            Samples++;
            gapThisSample = NoRoute-- > 0;
            unownedThisSample = !gapThisSample && Unowned-- > 0;
            boundGapThisSample = !gapThisSample && !unownedThisSample && BoundGap-- > 0;
        }
        if (Starve) return null;
        if (gapThisSample) return null;
        if (unownedThisSample && index == 0) return IPAddress.Parse("10.8.0.99");
        if (boundGapThisSample && index != 0) return null;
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

static class TestLimits
{
    [System.Runtime.InteropServices.StructLayout(System.Runtime.InteropServices.LayoutKind.Sequential)]
    struct RLimit { public ulong Cur, Max; }
    [System.Runtime.InteropServices.DllImport("/usr/lib/libSystem.B.dylib")] static extern int getrlimit(int r, out RLimit l);
    [System.Runtime.InteropServices.DllImport("/usr/lib/libSystem.B.dylib")] static extern int setrlimit(int r, ref RLimit l);
    public static ulong Soft() { getrlimit(8, out var l); return l.Cur; }
    public static void SetSoft(ulong cur) { getrlimit(8, out var l); l.Cur = cur; if (setrlimit(8, ref l) != 0) throw new InvalidOperationException("setrlimit"); }
}
