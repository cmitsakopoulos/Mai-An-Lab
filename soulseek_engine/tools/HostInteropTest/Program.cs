// Drives the host engine (host/) over its local socket against fixtures on
// this computer only: tools/FixtureServer (127.0.0.1) and an in-process
// fixture peer sharing generated files. No real network, no real accounts.
//
//   dotnet run --project tools/HostInteropTest -- --engine PATH [--port 22420]
//
// PATH is the host engine built with -p:SoulseekServer=127.0.0.1:<port>: a
// published executable, or the framework-dependent .dll (run with `dotnet`).
// tools/host-interop.sh builds it and runs this. Exit code = failed checks.

using System.Diagnostics;
using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Threading.Channels;
using MaiAn.Fixtures;
using Soulseek;
using SFile = Soulseek.File;
using Directory = System.IO.Directory;

string? Arg(string name)
{
    var i = Array.IndexOf(args, name);
    return i >= 0 && i + 1 < args.Length ? args[i + 1] : null;
}

var enginePath = Arg("--engine") ?? throw new ArgumentException("--engine PATH");
var port = int.Parse(Arg("--port") ?? "22420");
var failures = 0;
void Check(bool ok, string what)
{
    Console.WriteLine($"{(ok ? "ok  " : "FAIL")} {what}");
    if (!ok) failures++;
}

var work = Directory.CreateTempSubdirectory("maian-host-interop-");
Console.WriteLine($"work folder {work.FullName}");

// ── Fixture files ─────────────────────────────────────────────────────────
var peerDir = Directory.CreateDirectory(Path.Combine(work.FullName, "peer-share")).FullName;
byte[] Bytes(int seed, int length)
{
    var b = new byte[length];
    new Random(seed).NextBytes(b);
    return b;
}
var shared = new Dictionary<string, (string Local, bool Slow)>(StringComparer.Ordinal);
void Share(string virtualPath, int seed, int length, bool slow = false)
{
    var local = Path.Combine(peerDir, $"f{shared.Count}.bin");
    System.IO.File.WriteAllBytes(local, Bytes(seed, length));
    shared[virtualPath] = (local, slow);
}
const string Album = @"@@fixture\Fixture Artist - Sine Album\";
var fileA = Album + "01 - Sine 440.flac";
var fileB = Album + "02 - Sine 880.flac";
var cover = Album + "cover.jpg";
var trav = @"@@fixture\..\..\Evil\..\03 - Sine trav.flac";
var slow = @"@@fixture\Slow Sine\04 - Sine slow.flac";
Share(fileA, 1, 300_000);
Share(fileB, 2, 1_500_000);
Share(cover, 3, 20_000);
Share(trav, 4, 50_000);
Share(slow, 5, 8_000_000, slow: true);
long SizeOf(string v) => new FileInfo(shared[v].Local).Length;
string HashOf(string path) => Convert.ToHexString(SHA256.HashData(System.IO.File.ReadAllBytes(path)));

// ── Fixture server and peer ───────────────────────────────────────────────
using var server = new FixtureServer(port, m => Console.WriteLine($"     {m}"));
server.Start();
var peerPort = FreePort();
SoulseekClient? peer = null;
peer = new SoulseekClient(7602, new SoulseekClientOptions(
    enableListener: true,
    listenIPAddress: IPAddress.Loopback,
    listenPort: peerPort,
    enableDistributedNetwork: false,
    searchResponseResolver: (from, token, q) =>
    {
        var terms = q.Terms.Select(t => t.ToLowerInvariant()).ToList();
        var hits = shared.Keys
            .Where(v => terms.All(v.ToLowerInvariant().Contains))
            .Select(v => new SFile(1, v, SizeOf(v), Path.GetExtension(v).TrimStart('.')))
            .ToList();
        return Task.FromResult(hits.Count == 0 ? null! : new SearchResponse("fixturepeer", token, true, 1_000_000, 0, hits));
    },
    enqueueDownload: (from, ep, filename) =>
    {
        if (!shared.TryGetValue(filename, out var f)) throw new DownloadEnqueueException("File not shared.");
        _ = Task.Run(async () =>
        {
            try
            {
                await peer!.UploadAsync(from, filename, new FileInfo(f.Local).Length,
                    _ => Task.FromResult<Stream>(f.Slow ? new SlowStream(f.Local) : System.IO.File.OpenRead(f.Local)));
            }
            catch (Exception e) { Console.WriteLine($"     fixture peer: upload of {filename} ended: {e.Message}"); }
        });
        return Task.CompletedTask;
    }));
await peer.ConnectAsync("127.0.0.1", port, "fixturepeer", "fixture");
Check(server.IsOnline("fixturepeer"), "fixture peer logged in to the fixture server");

// ── Engine start-up checks ────────────────────────────────────────────────
{
    var ver = Run(enginePath, "--version");
    var v = JsonNode.Parse(ver.Out)!;
    Check(ver.Code == 0 && (int)v["apiVersion"]! == 2, $"--version: {ver.Out.Trim()}");
    Check((string?)v["server"] == $"127.0.0.1:{port}", "--version names the fixture server");

    var usage = Run(enginePath, "--socket", "relative.sock", "--downloads", "/tmp/x");
    Check(usage.Code == 2, "a relative socket path is refused (exit 2)");

    var open = Directory.CreateDirectory(Path.Combine(work.FullName, "open-dir"));
    System.IO.File.SetUnixFileMode(open.FullName, (UnixFileMode)0b111_101_101);
    var notPrivate = Run(enginePath, "--socket", Path.Combine(open.FullName, "e.sock"), "--downloads", Path.Combine(work.FullName, "dl0"));
    Check(notPrivate.Code == 2 && notPrivate.Err.Contains("private"), "a socket folder others can read is refused (exit 2)");

    var lonely = await EngineProcess.Start(enginePath, work.FullName, "lonely", "loopback-test", acceptTimeout: 1, connect: false);
    var lonelyCode = await lonely.WaitExit(TimeSpan.FromSeconds(10));
    Check(lonelyCode == 3, $"nobody connects: exits 3 (got {lonelyCode})");
    Check(!System.IO.File.Exists(lonely.SocketPath), "and removes its socket");
}

// ── Without O3, no session ────────────────────────────────────────────────
{
    await using var e = await EngineProcess.Start(enginePath, work.FullName, "novpn", "vpn");
    Check(e.Ready?["network"]?.GetValue<string>() == "none", "default network check is 'none' until O3");
    var r = await e.Call("connect", new { username = "hostjob", password = "fixture", listenPort = FreePort(), networkId = "utun4" });
    Check(Err(r)?.Contains("can't check its VPN") == true, $"--network vpn without O3 refuses connect: {Err(r)}");
    Check(!server.Logins.ContainsKey("hostjob"), "and never reached the server");
}

// ── The session ───────────────────────────────────────────────────────────
var hostShare = Directory.CreateDirectory(Path.Combine(work.FullName, "host-share", "Host Album")).FullName;
var hostFile = Path.Combine(hostShare, "01 - Host tone.flac");
System.IO.File.WriteAllBytes(hostFile, Bytes(9, 120_000));

await using (var e = await EngineProcess.Start(enginePath, work.FullName, "job", "loopback-test"))
{
    var api = await e.Call("apiVersion", new { });
    Check((int?)api["apiVersion"] == 2 && (long?)api["engineVersion"] > 0, $"apiVersion: {api.ToJsonString()}");
    var methods = await e.Call("methods", new { });
    var names = methods["methods"]!.AsArray().Select(n => (string)n!).ToHashSet();
    Check(new[] { "setShares", "setWishlist", "browse", "userInfo", "setClientVersion" }.All(names.Contains),
        $"API v2 call methods answered: {names.Count}");

    e.SendRaw("this is not json");
    var bad = await e.NextReplyWithNullSeq();
    Check(Err(bad) == "The request isn't JSON.", "a line that isn't JSON gets an error reply");
    Check(Err(await e.Call("noSuchMethod", new { }))?.StartsWith("Unknown call") == true, "an unknown method is an error");
    var wrongType = Err(await e.Call("search", new { id = "x" }));
    Check(wrongType == "Missing whole-number argument \"id\".", $"a wrong-typed argument is an error: {wrongType}");

    await e.Call("download", new { id = 900, username = "fixturepeer", filename = fileA, size = SizeOf(fileA) });
    var notConnected = await e.WaitTransferFinal(900);
    Check(Msg(notConnected) == "Not connected to Soulseek.", "download before connect fails: not connected");

    Check(Err(await e.Call("connect", new { username = "hostjob", password = "fixture", listenPort = 80, networkId = "loopback-test" }))
        ?.Contains("1024") == true, "connect with a privileged listen port is refused");
    Check(Err(await e.Call("connect", new { username = "hostjob", password = "fixture", listenPort = FreePort(), networkId = "wg0" }))
        ?.Contains("loopback test network") == true, "connect naming another network is refused");

    // Shares before connect, as Mai-An does (O12 later shares on a host job).
    var setShares = await e.Call("setShares", new
    {
        part = 0, parts = 1, root = Path.GetDirectoryName(hostShare),
        files = new[] { new { virtualPath = @"@@maian\Host Album\01 - Host tone.flac", path = hostFile, size = new FileInfo(hostFile).Length } },
    });
    Check((int?)setShares["files"] == 1, $"setShares: {setShares.ToJsonString()}");
    var storage = await e.Call("storageAccess", new { });
    Check((bool?)storage["granted"] == true, "storageAccess: the share root is readable");

    var listen = FreePort();
    var c = await e.Call("connect", new { username = "hostjob", password = "fixture", listenPort = listen, networkId = "loopback-test" });
    Check(Err(c) == null, $"connect over loopback-test: {c.ToJsonString()}");
    Check(server.IsOnline("hostjob"), "the engine is logged in to the fixture server");

    // Search: the peer's answer, audio only.
    await e.Call("search", new { id = 1, query = "sine" });
    var resp = await e.WaitCallback(n => (string?)n["cb"] == "onSearchResponse" && (int?)n["id"] == 1, TimeSpan.FromSeconds(20));
    var files = resp?["json"]?["files"]?.AsArray().Select(f => (string)f!["filename"]!).ToList() ?? new();
    Check(resp?["json"]?["username"]?.GetValue<string>() == "fixturepeer", "search: the fixture peer answers");
    Check(files.Contains(fileA) && files.Contains(fileB) && files.Contains(slow), $"search: its audio files ({files.Count})");
    Check(!files.Contains(cover), "search: the non-audio file is left out");
    await e.Call("cancelSearch", new { id = 1 });

    // Downloads land byte-for-byte in the downloads folder.
    var dl = e.Downloads;
    await e.Call("download", new { id = 1, username = "fixturepeer", filename = fileA, size = SizeOf(fileA) });
    await e.Call("download", new { id = 2, username = "fixturepeer", filename = fileB, size = SizeOf(fileB) });
    var a = await e.WaitTransferFinal(1);
    var b = await e.WaitTransferFinal(2);
    var expectA = Path.Combine(dl, "Fixture Artist - Sine Album", "01 - Sine 440.flac");
    var expectB = Path.Combine(dl, "Fixture Artist - Sine Album", "02 - Sine 880.flac");
    Check(State(a) == "completed" && Local(a) == expectA, $"download 1 completed at {Local(a)}");
    Check(State(b) == "completed" && Local(b) == expectB, $"download 2 completed at {Local(b)}");
    Check(System.IO.File.Exists(expectA) && HashOf(expectA) == HashOf(shared[fileA].Local), "download 1 is byte-for-byte the peer's file");
    Check(System.IO.File.Exists(expectB) && HashOf(expectB) == HashOf(shared[fileB].Local), "download 2 is byte-for-byte the peer's file");
    Check((long?)b?["json"]?["bytes"] == SizeOf(fileB), "download 2 reports every byte");
    Check(e.Transfers(2).Any(t => t == "transferring"), $"download 2 went through transferring ({string.Join(",", e.Transfers(2))})");

    // The peer's side of download 1 must have closed before asking again.
    await Task.Delay(2000);
    await e.Call("download", new { id = 3, username = "fixturepeer", filename = fileA, size = SizeOf(fileA) });
    var again = await e.WaitTransferFinal(3);
    Check(Local(again) == Path.Combine(dl, "Fixture Artist - Sine Album", "01 - Sine 440 (1).flac"),
        $"the same file again doesn't overwrite: {Local(again)}");

    await e.Call("download", new { id = 4, username = "fixturepeer", filename = trav, size = SizeOf(trav) });
    var t = await e.WaitTransferFinal(4);
    var tl = Local(t);
    Check(State(t) == "completed" && tl != null && tl.StartsWith(dl + "/") && !tl.Contains("..") && Path.GetFileName(tl) == "03 - Sine trav.flac",
        $"a hostile path stays inside the downloads folder: {tl}");

    await e.Call("download", new { id = 5, username = "fixturepeer", filename = fileB, size = SizeOf(fileB) + 1 });
    var mismatch = await e.WaitTransferFinal(5);
    Check(State(mismatch) == "failed" && Msg(mismatch) == "The peer's file isn't the size it said.", $"a size mismatch fails: {Msg(mismatch)}");

    await e.Call("download", new { id = 6, username = "fixturepeer", filename = cover, size = SizeOf(cover) });
    Check(Msg(await e.WaitTransferFinal(6)) == "Only audio files can be downloaded.", "a non-audio file is refused");

    await e.Call("download", new { id = 7, username = "nobody", filename = fileA, size = 1000 });
    Check(Msg(await e.WaitTransferFinal(7)) == "The peer is offline.", "a user who isn't online: the peer is offline");

    await e.Call("download", new { id = 8, username = "fixturepeer", filename = fileA, size = 5L << 30 });
    Check(Msg(await e.WaitTransferFinal(8))?.Contains("4 GB") == true, "a file over 4 GB is refused");

    // Cancel mid-transfer: nothing is left behind.
    await e.Call("download", new { id = 9, username = "fixturepeer", filename = slow, size = SizeOf(slow) });
    var moving = await e.WaitCallback(n => (string?)n["cb"] == "onTransfer" && (int?)n["id"] == 9 &&
                                           (long?)n["json"]?["bytes"] > 0, TimeSpan.FromSeconds(30));
    Check(moving != null, "the slow download starts moving bytes");
    await e.Call("cancelDownload", new { id = 9 });
    await Task.Delay(1500);
    var slowDir = Path.Combine(dl, "Slow Sine");
    var leftovers = Directory.Exists(slowDir) ? Directory.GetFileSystemEntries(slowDir) : Array.Empty<string>();
    Check(leftovers.Length == 0, $"cancelled: no partial file left ({string.Join(", ", leftovers.Select(Path.GetFileName))})");
    Check(!Directory.EnumerateFiles(dl, ".maian-*", SearchOption.AllDirectories).Any(), "no .part file anywhere in the downloads folder");

    // The host shares while logged in: the peer downloads from it.
    var fromHost = Path.Combine(work.FullName, "from-host.flac");
    var up = await peer.DownloadAsync("hostjob", @"@@maian\Host Album\01 - Host tone.flac", fromHost,
        size: new FileInfo(hostFile).Length, cancellationToken: new CancellationTokenSource(TimeSpan.FromSeconds(30)).Token);
    Check(HashOf(fromHost) == HashOf(hostFile), "the peer downloads the host's shared file byte-for-byte");
    var upload = await e.WaitCallback(n => (string?)n["cb"] == "onEvent" && (string?)n["type"] == "upload" &&
                                           (string?)n["json"]?["state"] == "completed", TimeSpan.FromSeconds(10));
    Check(upload != null, "an upload event reports it completed");
    try
    {
        await peer.DownloadAsync("hostjob", @"@@maian\..\..\etc\passwd", Path.Combine(work.FullName, "nope"),
            cancellationToken: new CancellationTokenSource(TimeSpan.FromSeconds(15)).Token);
        Check(false, "a name off the share list is refused");
    }
    catch (Exception x)
    {
        Check(x is TransferRejectedException || x.InnerException is TransferRejectedException || x is SoulseekClientException,
            $"a name off the share list is refused ({x.GetType().Name})");
    }

    // Draining with nothing moving ends the session from the engine's side.
    await e.Call("setDraining", new { on = true });
    var drained = await e.WaitCallback(n => (string?)n["cb"] == "onEnded", TimeSpan.FromSeconds(10));
    Check((string?)drained?["reason"] == "drained", $"draining with nothing moving: onEnded {drained?["reason"]}");
    await WaitUntil(() => !server.IsOnline("hostjob"), TimeSpan.FromSeconds(5));
    Check(!server.IsOnline("hostjob"), "and the engine logged out");

    // A second login in the same process, then kicked by a login elsewhere.
    c = await e.Call("connect", new { username = "hostjob", password = "fixture", listenPort = FreePort(), networkId = "loopback-test" });
    Check(Err(c) == null, "connect again after the drain");
    var other = new SoulseekClient(7602, new SoulseekClientOptions(enableListener: false, enableDistributedNetwork: false));
    await other.ConnectAsync("127.0.0.1", port, "hostjob", "fixture");
    var kicked = await e.WaitCallback(n => (string?)n["cb"] == "onEnded" && (string?)n["reason"] == "kicked", TimeSpan.FromSeconds(10));
    Check(kicked != null, $"a login elsewhere ends the session: kicked ({kicked?["message"]})");
    other.Dispose();

    // Disconnect sends the finals.
    c = await e.Call("connect", new { username = "hostjob", password = "fixture", listenPort = FreePort(), networkId = "loopback-test" });
    Check(Err(c) == null, "connect a third time");
    Check(Err(await e.Call("connect", new { username = "hostjob", password = "wrong", listenPort = FreePort(), networkId = "loopback-test" }))
        ?.Contains("refused the login") == true, "a wrong password is refused by the server");
    c = await e.Call("connect", new { username = "hostjob", password = "fixture", listenPort = FreePort(), networkId = "loopback-test" });
    await e.Call("search", new { id = 50, query = "sine" });
    await e.Call("download", new { id = 51, username = "fixturepeer", filename = slow, size = SizeOf(slow) });
    await e.WaitCallback(n => (string?)n["cb"] == "onTransfer" && (int?)n["id"] == 51 && (long?)n["json"]?["bytes"] > 0, TimeSpan.FromSeconds(30));
    await e.Call("disconnect", new { });
    var done50 = await e.WaitCallback(n => (string?)n["cb"] == "onSearchDone" && (int?)n["id"] == 50, TimeSpan.FromSeconds(5));
    var final51 = await e.WaitTransferFinal(51, TimeSpan.FromSeconds(5));
    Check(done50 != null, "disconnect ends the running search (onSearchDone)");
    Check(State(final51) == "cancelled", $"disconnect cancels the running download ({State(final51)})");
    await WaitUntil(() => !server.IsOnline("hostjob"), TimeSpan.FromSeconds(5));
    Check(!server.IsOnline("hostjob"), "disconnect logs out");
    await Task.Delay(1000);
    Check(!Directory.EnumerateFiles(dl, ".maian-*", SearchOption.AllDirectories).Any(), "no .part file after disconnect");

    // No linger: the caller goes, the session ends and the process exits.
    c = await e.Call("connect", new { username = "hostjob", password = "fixture", listenPort = FreePort(), networkId = "loopback-test" });
    Check(server.IsOnline("hostjob"), "online again before the caller leaves");
    e.CloseSocket();
    var code = await e.WaitExit(TimeSpan.FromSeconds(10));
    Check(code == 0, $"caller gone: the engine exits 0 (got {code})");
    await WaitUntil(() => !server.IsOnline("hostjob"), TimeSpan.FromSeconds(5));
    Check(!server.IsOnline("hostjob"), "caller gone: the engine logged out");
}

peer.Dispose();
Console.WriteLine(failures == 0 ? "all passed" : $"{failures} FAILED (logs in {work.FullName})");
if (failures == 0) try { work.Delete(recursive: true); } catch (Exception) { }
return failures;

// ── Helpers ───────────────────────────────────────────────────────────────

static string? Err(JsonNode? n) => (string?)n?["error"];
static string? State(JsonNode? t) => (string?)t?["json"]?["state"];
static string? Msg(JsonNode? t) => (string?)t?["json"]?["message"];
static string? Local(JsonNode? t) => (string?)t?["json"]?["localPath"];

static int FreePort()
{
    using var l = new TcpListener(IPAddress.Loopback, 0);
    l.Start();
    return ((IPEndPoint)l.LocalEndpoint).Port;
}

static async Task WaitUntil(Func<bool> cond, TimeSpan timeout)
{
    var sw = Stopwatch.StartNew();
    while (!cond() && sw.Elapsed < timeout) await Task.Delay(100);
}

static (int Code, string Out, string Err) Run(string engine, params string[] a)
{
    var psi = EngineProcess.Info(engine, a);
    using var p = Process.Start(psi)!;
    var o = p.StandardOutput.ReadToEndAsync();
    var e = p.StandardError.ReadToEndAsync();
    p.WaitForExit(30_000);
    return (p.ExitCode, o.Result, e.Result);
}

/// <summary>One engine process and the socket to it.</summary>
sealed class EngineProcess : IAsyncDisposable
{
    readonly Process _p;
    Socket? _socket;
    NetworkStream? _stream;
    long _seq;
    readonly Dictionary<long, TaskCompletionSource<JsonNode>> _replies = new();
    readonly Channel<JsonNode> _nullSeq = Channel.CreateUnbounded<JsonNode>();
    readonly List<JsonNode> _callbacks = new();
    readonly SemaphoreSlim _arrived = new(0);
    readonly StreamWriter _log;

    public string SocketPath { get; }
    public string Downloads { get; }
    public JsonNode? Ready { get; private set; }

    EngineProcess(Process p, string socketPath, string downloads, StreamWriter log)
    {
        _p = p;
        SocketPath = socketPath;
        Downloads = downloads;
        _log = log;
    }

    public static ProcessStartInfo Info(string engine, IEnumerable<string> a)
    {
        var psi = engine.EndsWith(".dll") ? new ProcessStartInfo("dotnet") : new ProcessStartInfo(engine);
        if (engine.EndsWith(".dll")) psi.ArgumentList.Add(engine);
        foreach (var x in a) psi.ArgumentList.Add(x);
        psi.RedirectStandardOutput = true;
        psi.RedirectStandardError = true;
        psi.Environment["DOTNET_ROLL_FORWARD"] = "Major";
        return psi;
    }

    public static async Task<EngineProcess> Start(string engine, string work, string name, string network,
        int acceptTimeout = 30, bool connect = true)
    {
        var dir = Directory.CreateDirectory(Path.Combine(work, $"sock-{name}"));
        System.IO.File.SetUnixFileMode(dir.FullName, UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute);
        var socketPath = Path.Combine(dir.FullName, "engine.sock");
        var downloads = Path.Combine(work, $"downloads-{name}");
        var p = Process.Start(Info(engine, new[]
        {
            "--socket", socketPath, "--downloads", downloads, "--network", network,
            "--accept-timeout", acceptTimeout.ToString(),
        }))!;
        var log = new StreamWriter(Path.Combine(work, $"engine-{name}.log")) { AutoFlush = true };
        _ = Task.Run(async () =>
        {
            string? line;
            while ((line = await p.StandardError.ReadLineAsync()) != null) log.WriteLine(line);
        });
        var e = new EngineProcess(p, socketPath, Path.GetFullPath(downloads), log);
        var readyLine = await p.StandardOutput.ReadLineAsync().WaitAsync(TimeSpan.FromSeconds(30));
        e.Ready = JsonNode.Parse(readyLine ?? "{}")?["ready"];
        if (e.Ready == null) throw new Exception($"engine {name} not ready: {readyLine}");
        if (connect)
        {
            e._socket = new Socket(AddressFamily.Unix, SocketType.Stream, ProtocolType.Unspecified);
            await e._socket.ConnectAsync(new UnixDomainSocketEndPoint(socketPath));
            e._stream = new NetworkStream(e._socket, ownsSocket: true);
            _ = Task.Run(e.ReadLoop);
        }
        return e;
    }

    async Task ReadLoop()
    {
        using var reader = new StreamReader(_stream!, Encoding.UTF8);
        string? line;
        try
        {
            while ((line = await reader.ReadLineAsync()) != null)
            {
                var n = JsonNode.Parse(line)!;
                if (n["cb"] != null)
                {
                    lock (_callbacks) _callbacks.Add(n);
                    _arrived.Release();
                }
                else if (n["seq"] is JsonNode s)
                {
                    TaskCompletionSource<JsonNode>? tcs;
                    lock (_replies) _replies.Remove((long)s, out tcs);
                    tcs?.TrySetResult(n["result"]!);
                }
                else _nullSeq.Writer.TryWrite(n["result"]!);
            }
        }
        catch (Exception) { }
    }

    public async Task<JsonNode> Call(string method, object args, TimeSpan? timeout = null)
    {
        var seq = Interlocked.Increment(ref _seq);
        var tcs = new TaskCompletionSource<JsonNode>(TaskCreationOptions.RunContinuationsAsynchronously);
        lock (_replies) _replies[seq] = tcs;
        var line = JsonSerializer.Serialize(new { seq, method, args }) + "\n";
        await _stream!.WriteAsync(Encoding.UTF8.GetBytes(line));
        return await tcs.Task.WaitAsync(timeout ?? TimeSpan.FromSeconds(60));
    }

    public void SendRaw(string line) => _stream!.Write(Encoding.UTF8.GetBytes(line + "\n"));

    public async Task<JsonNode> NextReplyWithNullSeq() =>
        await _nullSeq.Reader.ReadAsync().AsTask().WaitAsync(TimeSpan.FromSeconds(10));

    /// <summary>The first callback (from the start) matching, waiting up to <paramref name="timeout"/>.</summary>
    public async Task<JsonNode?> WaitCallback(Func<JsonNode, bool> match, TimeSpan timeout, int from = 0)
    {
        var sw = Stopwatch.StartNew();
        while (true)
        {
            lock (_callbacks)
            {
                var hit = _callbacks.Skip(from).FirstOrDefault(match);
                if (hit != null) return hit;
            }
            var left = timeout - sw.Elapsed;
            if (left <= TimeSpan.Zero) return null;
            await _arrived.WaitAsync(left < TimeSpan.FromMilliseconds(200) ? left : TimeSpan.FromMilliseconds(200));
        }
    }

    static readonly HashSet<string> Finals = new() { "completed", "failed", "cancelled" };

    public Task<JsonNode?> WaitTransferFinal(int id, TimeSpan? timeout = null) =>
        WaitCallback(n => (string?)n["cb"] == "onTransfer" && (int?)n["id"] == id &&
                          Finals.Contains((string?)n["json"]?["state"] ?? ""), timeout ?? TimeSpan.FromSeconds(30));

    public List<string> Transfers(int id)
    {
        lock (_callbacks)
            return _callbacks.Where(n => (string?)n["cb"] == "onTransfer" && (int?)n["id"] == id)
                .Select(n => (string)n["json"]!["state"]!).ToList();
    }

    public void CloseSocket()
    {
        try { _stream?.Dispose(); } catch (Exception) { }
    }

    public async Task<int?> WaitExit(TimeSpan timeout)
    {
        try
        {
            await _p.WaitForExitAsync().WaitAsync(timeout);
            return _p.ExitCode;
        }
        catch (TimeoutException)
        {
            return null;
        }
    }

    public async ValueTask DisposeAsync()
    {
        CloseSocket();
        if (await WaitExit(TimeSpan.FromSeconds(10)) == null)
        {
            try { _p.Kill(); } catch (Exception) { }
        }
        await _log.DisposeAsync();
    }
}

/// <summary>A file read slowly (64 KB every 50 ms), so a download can be caught moving.</summary>
sealed class SlowStream(string path) : Stream
{
    readonly FileStream _f = System.IO.File.OpenRead(path);
    public override bool CanRead => true;
    public override bool CanSeek => _f.CanSeek;
    public override bool CanWrite => false;
    public override long Length => _f.Length;
    public override long Position { get => _f.Position; set => _f.Position = value; }
    public override void Flush() { }
    public override int Read(byte[] buffer, int offset, int count)
    {
        Thread.Sleep(50);
        return _f.Read(buffer, offset, Math.Min(count, 64 * 1024));
    }
    public override async Task<int> ReadAsync(byte[] buffer, int offset, int count, CancellationToken ct)
    {
        await Task.Delay(50, ct);
        return await _f.ReadAsync(buffer.AsMemory(offset, Math.Min(count, 64 * 1024)), ct);
    }
    public override async ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken ct = default)
    {
        await Task.Delay(50, ct);
        return await _f.ReadAsync(buffer[..Math.Min(buffer.Length, 64 * 1024)], ct);
    }
    public override long Seek(long offset, SeekOrigin origin) => _f.Seek(offset, origin);
    public override void SetLength(long value) => throw new NotSupportedException();
    public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
    protected override void Dispose(bool disposing)
    {
        if (disposing) _f.Dispose();
        base.Dispose(disposing);
    }
}
