// The production host engine in its guarded VPN mode (--network vpn; HOST.md
// §4, O10/O13), against fixtures only. The "VPN" is an interface the test
// names; the test plays the Companion's O3 guard (vpnGuard verdicts).
//
//   local:  fixtures in this process on 127.0.0.1, the engine bound to the
//           loopback interface (allowed only for a 127.x server build)
//     HostGuardTest --scenario local --vpn-if lo0 --engine PATH [--port 22420]
//   remote: fixtures in another container (FixtureServer --bind auto --with-peer);
//           the engine bound to eth0, given the server's numeric address. It
//           prints READY_FOR_LOSS, and whoever runs it then takes eth0 away
//           (docker network disconnect); the session must end at once.
//     HostGuardTest --scenario remote --vpn-if eth0 --fixtures IP --engine PATH
//
// Exit code = failed checks.
#pragma warning disable CA1416
using System.Diagnostics;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text.Json.Nodes;
using MaiAn.Fixtures;

string? Arg(string n) { var i = Array.IndexOf(args, n); return i >= 0 && i + 1 < args.Length ? args[i + 1] : null; }
var scenario = Arg("--scenario") ?? "local";
var enginePath = Arg("--engine") ?? throw new ArgumentException("--engine PATH");
var vpnIf = Arg("--vpn-if") ?? throw new ArgumentException("--vpn-if NAME");
var port = int.Parse(Arg("--port") ?? "22420");
var remote = scenario == "remote";
var fixturesIp = remote ? IPAddress.Parse(Arg("--fixtures") ?? throw new ArgumentException("--fixtures IP")) : IPAddress.Loopback;

var failures = 0;
void Check(bool ok, string what)
{
    Console.WriteLine($"{(ok ? "ok  " : "FAIL")} {what}");
    if (!ok) failures++;
}
static string? Err(JsonNode? n) => (string?)n?["error"];
static string? State(JsonNode? t) => (string?)t?["json"]?["state"];
static string? Local(JsonNode? t) => (string?)t?["json"]?["localPath"];
static int FreePort()
{
    using var l = new TcpListener(IPAddress.Loopback, 0);
    l.Start();
    return ((IPEndPoint)l.LocalEndpoint).Port;
}

var nic = NetworkInterface.GetAllNetworkInterfaces().First(n => n.Name == vpnIf);
var vpnIp = nic.GetIPProperties().UnicastAddresses.Select(a => a.Address)
    .First(a => a.AddressFamily == AddressFamily.InterNetwork);
var vpnIndex = nic.GetIPProperties().GetIPv4Properties().Index;
var networkId = $"{vpnIf}/{vpnIp}";
var readBack = OperatingSystem.IsLinux() ? vpnIf : vpnIndex.ToString();
Console.WriteLine($"{scenario}: {Environment.OSVersion}, guarded interface {networkId} (index {vpnIndex}), fixtures {fixturesIp}:{port}");

var work = Directory.CreateTempSubdirectory("maian-guard-");
FixtureServer? server = null;
FixturePeer? peer = null;
if (!remote)
{
    server = new FixtureServer(port, m => Console.WriteLine($"     {m}"));
    server.Start();
    peer = new FixturePeer(Path.Combine(work.FullName, "peer"), IPAddress.Loopback, FreePort());
    await peer.Connect("127.0.0.1", port);
}

// The Companion's guard: "still good" every 3 s until told to stop.
CancellationTokenSource Renew(EngineProcess e)
{
    var stop = new CancellationTokenSource();
    _ = Task.Run(async () =>
    {
        while (!stop.IsCancellationRequested)
        {
            try { await e.Call("vpnGuard", new { ok = true }); } catch (Exception) { return; }
            try { await Task.Delay(3000, stop.Token); } catch (OperationCanceledException) { return; }
        }
    });
    return stop;
}

object Connect(string? serverAddress = null, string? net = null, string user = "hostjob") => new
{
    username = user, password = "fixture", listenPort = FreePort(), networkId = net ?? networkId,
    serverAddress = serverAddress ?? (remote ? fixturesIp.ToString() : null),
};

string EngineLog(string name) => File.ReadAllText(Path.Combine(work.FullName, $"engine-{name}.log"));

// ── 1. Online through the guarded interface only ──────────────────────────
await using (var e = await EngineProcess.Start(enginePath, work.FullName, "guarded", "vpn"))
{
    var unguarded = await e.Call("connect", Connect());
    Check(Err(unguarded)?.Contains("must check the VPN") == true, $"login requires a live guard: {Err(unguarded)}");
    await e.Call("vpnGuard", new { ok = true });
    var renew = Renew(e);
    var api = await e.Call("apiVersion", new { });
    Check((string?)api["network"] == "guarded" && (int?)api["guardLeaseSeconds"] == 15, $"apiVersion: {api.ToJsonString()}");
    var ipv6 = await e.Call("connect", Connect(serverAddress: "::1"));
    Check(Err(ipv6)?.Contains("IPv4 address") == true, $"a native IPv6 endpoint is refused: {Err(ipv6)}");

    if (remote)
    {
        var r = await e.Call("connect", new { username = "hostjob", password = "fixture", listenPort = FreePort(), networkId });
        Check(Err(r)?.Contains("checked through the VPN") == true, $"a server name without its checked address is refused: {Err(r)}");
    }
    else
    {
        var r = await e.Call("connect", Connect(serverAddress: "127.0.0.2"));
        Check(Err(r)?.Contains("isn't the address") == true, $"an address that isn't the build's server is refused: {Err(r)}");
    }
    var bad = await e.Call("connect", Connect(net: $"{vpnIf}/10.9.9.9"));
    Check(Err(bad)?.Contains("no longer has the address") == true, $"an address the interface doesn't have is refused: {Err(bad)}");

    var c = await e.Call("connect", Connect());
    Check(Err(c) == null, $"connect through {networkId}: {c.ToJsonString()}");

    // Confirm the VPN address has the only listener.
    var listenPort = FreePort();
    await e.Call("disconnect", new { });
    c = await e.Call("connect", new
    {
        username = "hostjob", password = "fixture", listenPort, networkId,
        serverAddress = remote ? fixturesIp.ToString() : null,
    });
    Check(Err(c) == null, "connect again with a known listen port");
    using (var probe = new TcpClient())
    {
        await probe.ConnectAsync(vpnIp, listenPort).WaitAsync(TimeSpan.FromSeconds(3));
        Check(probe.Connected, $"listener accepts on {vpnIp}:{listenPort}");
    }
    if (!vpnIp.Equals(IPAddress.Loopback))
    {
        using var outside = new TcpClient();
        try
        {
            await outside.ConnectAsync(IPAddress.Loopback, listenPort).WaitAsync(TimeSpan.FromSeconds(3));
            Check(false, "listener is also reachable off the VPN address");
        }
        catch (SocketException) { Check(true, "listener is unavailable off the VPN address"); }
    }

    // Search and download exercise the bound server, peer and transfer sockets.
    await e.Call("search", new { id = 1, query = "sine" });
    var resp = await e.WaitCallback(n => (string?)n["cb"] == "onSearchResponse" && (int?)n["id"] == 1, TimeSpan.FromSeconds(30));
    var files = resp?["json"]?["files"]?.AsArray().Select(f => (string)f!["filename"]!).ToList() ?? new();
    Check(files.Contains(FixturePeer.FileA), $"search answered by the fixture peer ({files.Count} files)");
    await e.Call("cancelSearch", new { id = 1 });
    await e.Call("download", new { id = 1, username = FixturePeer.Username, filename = FixturePeer.FileA, size = FixturePeer.SizeOf(FixturePeer.FileA) });
    await e.Call("download", new { id = 2, username = FixturePeer.Username, filename = FixturePeer.FileB, size = FixturePeer.SizeOf(FixturePeer.FileB) });
    foreach (var (id, v) in new[] { (1, FixturePeer.FileA), (2, FixturePeer.FileB) })
    {
        var t = await e.WaitTransferFinal(id, TimeSpan.FromSeconds(60));
        var path = Local(t);
        Check(State(t) == "completed" && path != null &&
              Convert.ToHexString(SHA256.HashData(File.ReadAllBytes(path))) == FixturePeer.HashOf(v),
            $"download {id} byte-for-byte through {vpnIf} ({State(t)} {(string?)t?["json"]?["message"]})");
    }

    var log = EngineLog("guarded");
    var binds = log.Split('\n').Where(l => l.Contains($"socket to {vpnIf} (read back {readBack})")).ToList();
    Check(binds.Count >= 3, $"engine log: {binds.Count} sockets bound to {vpnIf} and read back");
    Check(binds.All(l => l.Contains("AF_INET6 dual-mode") || l.Contains("AF_INET ")),
        $"families: {string.Join(", ", binds.Select(l => l[(l.IndexOf("bound ") + 6)..l.IndexOf(" socket")]).Distinct())}");
    Check(!log.Contains("refusing it"), "engine log: no socket refused or left unbound");

    if (remote)
    {
        // Pull the interface out from under a live session.
        await e.Call("download", new { id = 3, username = FixturePeer.Username, filename = FixturePeer.Slow, size = FixturePeer.SizeOf(FixturePeer.Slow) });
        await e.WaitCallback(n => (string?)n["cb"] == "onTransfer" && (int?)n["id"] == 3 && (long?)n["json"]?["bytes"] > 0, TimeSpan.FromSeconds(30));
        Console.WriteLine("READY_FOR_LOSS");
        var sw = Stopwatch.StartNew();
        var ended = await e.WaitCallback(n => (string?)n["cb"] == "onEnded", TimeSpan.FromSeconds(120));
        Check((string?)ended?["reason"] == "network", $"interface gone: onEnded network after {sw.Elapsed.TotalSeconds:0.0}s ({ended?["message"]})");
        var final3 = await e.WaitTransferFinal(3, TimeSpan.FromSeconds(2));
        Check(final3 == null, "no per-download final after an engine-side end (Mai-An pauses on onEnded)");
        await Task.Delay(1000);
        Check(!Directory.EnumerateFiles(e.Downloads, ".maian-*", SearchOption.AllDirectories).Any(), "the slow download's partial file is gone");
        var again = await e.Call("connect", Connect());
        Check(Err(again) != null, $"connect with the interface gone is refused: {Err(again)}");
    }
    else
    {
        // The guard says the VPN failed: offline at once, and for good in this process.
        await e.Call("download", new { id = 3, username = FixturePeer.Username, filename = FixturePeer.Slow, size = FixturePeer.SizeOf(FixturePeer.Slow) });
        await e.WaitCallback(n => (string?)n["cb"] == "onTransfer" && (int?)n["id"] == 3 && (long?)n["json"]?["bytes"] > 0, TimeSpan.FromSeconds(30));
        var sw = Stopwatch.StartNew();
        await e.Call("vpnGuard", new { ok = false, message = "Test: the VPN dropped." });
        var ended = await e.WaitCallback(n => (string?)n["cb"] == "onEnded", TimeSpan.FromSeconds(10));
        Check((string?)ended?["reason"] == "network" && (string?)ended?["message"] == "Test: the VPN dropped.",
            $"failed verdict: onEnded network in {sw.ElapsedMilliseconds} ms ({ended?["message"]})");
        await Task.Delay(500);
        Check(!server!.IsOnline("hostjob"), "and logged out of the server");
        Check(!Directory.EnumerateFiles(e.Downloads, ".maian-*", SearchOption.AllDirectories).Any(), "the slow download's partial file is gone");
        var again = await e.Call("connect", Connect());
        Check(Err(again) == "Test: the VPN dropped.", $"a failed verdict is final for the process: {Err(again)}");
    }
    renew.Cancel();
}

if (!remote)
{
    // ── 2. The guard goes quiet: offline when the lease runs out ─────────
    await using (var e = await EngineProcess.Start(enginePath, work.FullName, "lease", "vpn"))
    {
        await e.Call("vpnGuard", new { ok = true });
        var c = await e.Call("connect", Connect());
        Check(Err(c) == null, "connect, then the guard stops renewing");
        var sw = Stopwatch.StartNew();
        var ended = await e.WaitCallback(n => (string?)n["cb"] == "onEnded", TimeSpan.FromSeconds(30));
        Check((string?)ended?["reason"] == "network" && ((string?)ended?["message"])?.Contains("stopped answering") == true,
            $"lease expired: onEnded network after {sw.Elapsed.TotalSeconds:0.0}s ({ended?["message"]})");
        await Task.Delay(500);
        Check(!server!.IsOnline("hostjob"), "and logged out of the server");
        await e.Call("vpnGuard", new { ok = true });
        Check(Err(await e.Call("connect", Connect()))?.Contains("stopped answering") == true,
            "a late renewal cannot revive an expired lease");
    }

    // ── 3. The controller goes: the engine logs out and exits ───────────
    await using (var e = await EngineProcess.Start(enginePath, work.FullName, "controller", "vpn"))
    {
        await e.Call("vpnGuard", new { ok = true });
        var renew = Renew(e);
        var c = await e.Call("connect", Connect());
        Check(Err(c) == null && server!.IsOnline("hostjob"), "connect, then the controller's socket closes");
        await e.Call("download", new { id = 3, username = FixturePeer.Username, filename = FixturePeer.Slow, size = FixturePeer.SizeOf(FixturePeer.Slow) });
        var started = await e.WaitCallback(n => (string?)n["cb"] == "onTransfer" && (int?)n["id"] == 3 && (long?)n["json"]?["bytes"] > 0, TimeSpan.FromSeconds(30));
        Check(started != null, "a download is running before closing the controller socket");
        renew.Cancel();
        e.CloseSocket();
        var code = await e.WaitExit(TimeSpan.FromSeconds(10));
        await Task.Delay(500);
        Check(code == 0 && !server!.IsOnline("hostjob"), $"controller gone: exit {code}, logged out");
        Check(!Directory.EnumerateFiles(e.Downloads, ".maian-*", SearchOption.AllDirectories).Any(),
            "controller gone: the slow download's partial file is gone");
    }
}

peer?.Dispose();
server?.Dispose();
Console.WriteLine(failures == 0 ? "all passed" : $"{failures} FAILED (logs in {work.FullName})");
if (failures == 0) try { work.Delete(recursive: true); } catch (Exception) { }
return failures;
