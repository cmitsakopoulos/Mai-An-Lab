// Build 38 on the handset: Direct stays online and the first regular Search
// answers, then later searches show nobody sharing. The journal had the
// descriptor table full (4096 of 4096) two minutes after login.
//
// This drives DirectSession through its JSON commands, as the app does,
// against loopback Soulfind, a loopback resolver and peers.py (hundreds of
// synthetic peers answering any query containing "interop"), with this
// process's descriptor limit lowered so a high-volume first search fills
// the table as the handset's did. Then, before the peers' 15 s idle
// timeout: three distinct searches, each shared by its own group of peers
// (so each needs new connections), the first query again, a rapid change
// (a search cancelled after 300 ms, then another group's), a delayed retry
// and a query nobody shares. Each step logs answers per search, answers
// from peers outside the query's group (late replies of earlier searches
// must never count), the engine's per-search counts, peak descriptors and
// the route's state. Counts and codes only.
//
// Usage (the patched Soulseek.NET source as prepared by build.sh):
//   dotnet build -p:DirectProtocolSource=UPSTREAM/src
//   dotnet bin/Debug/net11.0/SearchPressure.dll WORKDIR SOULFIND_PORT DNS_PORT FD_LIMIT [EXPECT]
// EXPECT=answers fails the run when a search gets less than half its group,
// a reply from outside its group, or the empty query anything.
using System.Diagnostics;
using System.Net;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Text.Json;
using System.Text.Json.Nodes;
using MaiAn.SoulseekEngine;

var work = Path.GetFullPath(args[0]);
var soulfind = int.Parse(args[1]);
var dnsPort = int.Parse(args[2]);
var fdLimit = ulong.Parse(args[3]);
var expect = args.Length > 4 ? args[4] : "";
var user = $"SP_{DateTime.UtcNow:HHmmss}";
var root = Path.Combine(work, user);
var queueRoot = Path.Combine(root, "Library/Application Support/Soulseek Queue");
var music = Path.Combine(root, "Documents/Music");
var downloads = Path.Combine(root, "Documents/Downloads");
Directory.CreateDirectory(queueRoot);
Directory.CreateDirectory(music);
var clock = Stopwatch.StartNew();

void Log(string stage, JsonNode? value = null) => Console.WriteLine(new JsonObject
{
    ["t"] = Math.Round(clock.Elapsed.TotalSeconds, 2), ["stage"] = stage, ["value"] = value,
}.ToJsonString());

int Fds()
{
    try { return Directory.GetFiles("/dev/fd").Length; }
    catch (IOException) { return -1; }
    catch (UnauthorizedAccessException) { return -1; }
}
// The fixture's groups (peers.py GROUPS), in eighths of the peers.
var peerCount = int.Parse(Environment.GetEnvironmentVariable("PEERS") ?? "0");
var groups = new Dictionary<string, (int Lo, int Hi)>
{
    ["alpha"] = (0, 4), ["beta"] = (4, 5), ["gamma"] = (5, 6), ["delta"] = (6, 7), ["epsilon"] = (7, 8),
};
(int Lo, int Hi) Group(string query)
{
    if (expect == "recovery") return query switch
    {
        "interop alpha" => (0, 28), "interop beta" => (400, 437), "interop gamma" => (500, 516),
        "interop delta" => (600, 686), "old wave" => (800, 802), "fresh blocked" => (2100, 2112),
        "unpolled" => (19000, 19028), "locked" => (3000, 3003), "chunks" => (4000, 4028),
        "file cap" => (22000, 22006), "backlog" => (23000,23003), _ => (0, 0),
    };
    if (query.Contains("crowded"))
    {
        var c = (Environment.GetEnvironmentVariable("CROWD") ?? "0,0").Split(',').Select(int.Parse).ToArray();
        return (peerCount + c[0], peerCount + c[0] + c[1]);
    }
    foreach (var (word, g) in groups)
        if (query.Contains(word)) return (peerCount * g.Lo / 8, peerCount * g.Hi / 8);
    return query.StartsWith("interop") ? (0, peerCount) : (0, 0);
}

// The runtime on the handset kept running with the table full; on the Mac a
// thread pool that must start a thread then fails. Start them first.
ThreadPool.SetMinThreads(96, 96);
var warm = Enumerable.Range(0, 96).Select(_ => Task.Run(() => Thread.Sleep(200))).ToArray();
Task.WaitAll(warm);
ThreadPool.SetMaxThreads(96, 96);
Limits.Set(fdLimit);
Log("limits", new JsonObject { ["soft"] = Limits.Soft(), ["hard"] = Limits.Hard(), ["fds"] = Fds() });
using var dns = new LoopbackDns(dnsPort);

JsonElement Json(JsonObject o) => JsonDocument.Parse(o.ToJsonString()).RootElement;
var session = new DirectSession(1);
var handle = 1;
JsonNode? Setup(string method) =>
    session.Command("setup", Json(new JsonObject { ["method"] = method, ["args"] = "{}" }));

var trace = new List<string>();
var answers = new Dictionary<int, HashSet<string>>();
var done = new Dictionary<int, string?>();
var stats = new Dictionary<int, JsonNode?>();
var peakFds = 0;
var full = 0;
var routeEvents = new JsonArray();
JsonObject? queue = null;
var queueStates = new List<string>();
var browsed = new List<JsonNode>();
TimeSpan? browsedAt = null;
var ended = new List<string>();
void Drain()
{
    while (session.Command("poll", Json(new JsonObject())) is JsonArray { Count: > 0 } batch)
        foreach (var e in batch)
        {
            var kind = (string)e!["kind"]!;
            if (expect == "recovery" && (kind is "searchResponse" or "searchDone" ||
                kind == "event" && (string)e["type"]! == "searchStats")) trace.Add(e.ToJsonString());
            if (kind == "searchResponse")
            {
                var id = (int)e["id"]!;
                var r = JsonNode.Parse((string)e["json"]!)!;
                (answers.TryGetValue(id, out var s) ? s : answers[id] = []).Add((string)r["username"]!);
            }
            else if (kind == "event" && (string)e["type"]! == "browse")
            {
                browsed.Add(JsonNode.Parse((string)e["json"]!)!);
                browsedAt ??= clock.Elapsed;
            }
            else if (kind == "event" && (string)e["type"]! == "queue")
            {
                queue = JsonNode.Parse((string)e["json"]!)!.AsObject();
                var line = string.Join(" ", queue["items"]!.AsArray().Select(i =>
                    $"{i!["queueState"]}{(i["transfer"] is JsonNode t ? "/" + t : "")}"));
                if (queueStates.Count == 0 || queueStates[^1] != line) queueStates.Add(line);
            }
            else if (kind == "searchDone")
            {
                done[(int)e["id"]!] = (string?)e["error"];
                stats[(int)e["id"]!] = e["stats"]?.DeepClone();
            }
            else if (kind == "event" && (string)e["type"]! is "route" or "routeCheck")
                routeEvents.Add(new JsonObject { ["t"] = Math.Round(clock.Elapsed.TotalSeconds, 2),
                    ["type"] = (string)e["type"]!, ["json"] = JsonNode.Parse((string)e["json"]!) });
            else if (kind == "ended") { ended.Add((string?)e["message"] ?? ""); Log("ended", e.DeepClone()); }
        }
}

async Task Connect()
{
    session.Command("setup", Json(new JsonObject { ["method"] = "setClientVersion",
        ["args"] = new JsonObject { ["version"] = 20261201 }.ToJsonString() }));
    await Task.Run(() => session.Command("connect", Json(new JsonObject
    {
        ["username"] = user, ["password"] = "fixture-only",
        ["listenPort"] = expect is "recovery" or "correlation" ? 0 : soulfind + 3,
        ["fixtureHost"] = "127.0.0.1", ["fixturePort"] = soulfind, ["fixtureDnsPort"] = dnsPort,
        ["fixtureName"] = "server.fixture.test", ["routePolicy"] = "disconnect",
        ["music"] = music, ["queueRoot"] = queueRoot, ["downloadsRoot"] = downloads,
    })));
}

// Hundreds of fixture peers may still be logging in: up to three tries.
for (var attempt = 1; ; attempt++)
{
    try
    {
        await Connect();
        break;
    }
    catch (InvalidOperationException e) when (attempt < 3)
    {
        Log("login-retry", e.Message);
        await session.Stop();
        await Task.Delay(3000);
        session = new DirectSession(++handle);
    }
}
Drain();
Log("online", new JsonObject { ["fds"] = Fds(), ["limits"] = new JsonArray(Limits.Soft(), Limits.Hard()) });

var nextId = 100;
var results = new JsonArray();
int Start(string query)
{
    var id = ++nextId;
    try { session.Command("search", Json(new JsonObject { ["id"] = id, ["query"] = query })); }
    catch (Exception e) { done[id] = "refused: " + e.GetBaseException().Message; }
    return id;
}
async Task<JsonObject> Finish(string step, string query, int id, int waitSeconds = 25)
{
    var end = clock.Elapsed + TimeSpan.FromSeconds(waitSeconds);
    peakFds = 0;
    full = 0;
    while (clock.Elapsed < end && !done.ContainsKey(id) && ended.Count == 0)
    {
        Drain();
        var n = Fds();
        if (n < 0) full++;
        else peakFds = Math.Max(peakFds, n);
        await Task.Delay(200);
    }
    Drain();
    var who = answers.TryGetValue(id, out var s) ? s : [];
    var (lo, hi) = Group(query);
    // The slow album peer shares every interop query (peers.py groups do not apply).
    var foreign = who.Count(u => u != "MaiAn_Exact_Peer" &&
        (!int.TryParse(u.Replace("ManyPeer", ""), out var i) || i < lo || i >= hi));
    var row = new JsonObject
    {
        ["step"] = step, ["query"] = query, ["id"] = id, ["group"] = hi - lo,
        ["peers"] = who.Count, ["foreign"] = foreign,
        ["done"] = done.ContainsKey(id), ["error"] = done.GetValueOrDefault(id),
        ["engine"] = stats.GetValueOrDefault(id)?.DeepClone(),
        ["peakFds"] = peakFds, ["fullSamples"] = full,
        ["fds"] = Fds(), ["route"] = Setup("routeStatus")?.DeepClone(), ["ended"] = ended.Count,
    };
    Log("search", row);
    results.Add(row.DeepClone());
    return row;
}

// A responder to the first login can finish its lookup after we reconnect.
// The new search must see the fresh answer only, even with the same account.
if (expect == "correlation")
{
    async Task<int> Collect(string query, int expectedSockets)
    {
        var id = Start(query);
        var until = clock.Elapsed + TimeSpan.FromSeconds(5);
        while (answers.GetValueOrDefault(id)?.Contains("ManyPeer001") != true && clock.Elapsed < until)
        {
            Drain();
            await Task.Delay(20);
        }
        session.Command("cancel", Json(new JsonObject { ["id"] = id, ["reason"] = "stop" }));
        while (!done.ContainsKey(id) && clock.Elapsed < until) { Drain(); await Task.Delay(20); }
        return stats.GetValueOrDefault(id) is JsonNode summary &&
            (string?)summary["phase"] == "written" && summary["window"] is JsonNode window &&
            (int)window["unmatched"]! == expectedSockets - 1 && (int)window["delivered"]! == 1 &&
            (int)summary["peak"]! == expectedSockets && (string?)summary["reason"] == "stop" &&
            answers.TryGetValue(id, out var users) && users.Contains("ManyPeer001") ? users.Count : -1;
    }
    var initial = await Collect("first login", 1);
    await session.Stop();
    session = new DirectSession(++handle);
    await Connect();
    var next = await Collect("new login", 2);
    await session.Stop();
    var pass = initial == 1 && next == 1;
    Log(pass ? "PASS" : "FAIL", new JsonArray(initial, next));
    return pass ? 0 : 1;
}

// Run via recovery.py. Only generated loopback fixtures are written to disk.
if (expect == "recovery")
{
    var failures = new List<string>();
    // Check the pre-poll conditions themselves. A fixed sleep can stop before
    // the first frame arrives or start draining a still-growing backlog.
    var events = (System.Collections.Concurrent.ConcurrentQueue<JsonObject>)typeof(DirectSession)
        .GetField("events", System.Reflection.BindingFlags.NonPublic | System.Reflection.BindingFlags.Instance)!
        .GetValue(session)!;
    async Task WaitQueued(int id, string kind, int count)
    {
        var until = clock.Elapsed + TimeSpan.FromSeconds(12);
        while (clock.Elapsed < until)
        {
            if (events.Count(e => (string?)e["kind"] == kind && (int?)e["id"] == id) >= count) return;
            await Task.Delay(10);
        }
        failures.Add("queue timeout");
    }
    async Task Check(string q, int count, string reason, int stopMs = 0, string? step = null)
    {
        trace.Clear();
        var id = Start(q);
        if (stopMs > 0 || q == "unpolled")
        {
            if (q == "unpolled") await WaitQueued(id, "searchResponse", count);
            else await Task.Delay(stopMs);
            // Deliberately do not poll until Stop has reached the native job.
            session.Command("cancel", Json(new JsonObject { ["id"] = id, ["reason"] = reason }));
        }
        if (q == "backlog") await WaitQueued(id, "searchDone", 1);
        var row = await Finish(step ?? q, q, id);
        File.WriteAllLines(Path.Combine(work, (step ?? q) + ".jsonl"), trace);
        var summary = row["engine"];
        var fileCount = trace.Take(Math.Max(0, trace.Count - 2)).Sum(line =>
            JsonNode.Parse((string)JsonNode.Parse(line)!["json"]!)!["files"]!.AsArray().Count);
        if (summary == null || summary["window"] is not JsonNode window || (bool)window["overlap"]! ||
            (string?)summary["phase"] != (q == "a" ? "pending" : "written") ||
            (q == "unpolled" && (int)window["delivered"]! != 28) ||
            (q == "fresh blocked" && step == null && (int)window["unmatched"]! < 3500) ||
            (q == "no matches" && (int)window["replyFrames"]! != 0) ||
            (int)summary["files"]! != fileCount ||
            (int)summary["chunks"]! != trace.Count - 2 || (int)row["peers"]! != count || (int)row["foreign"]! != 0 ||
            (string?)summary["reason"] != reason || (int)summary["routeRefused"]! != 0 ||
            (int)summary["bound"]! != 3584 || (int)summary["peak"]! > 3584 ||
            (int)row["fullSamples"]! != 0 || ended.Count != 0 ||
            trace.Count < 2 || !trace[^2].Contains("searchStats") || !trace[^1].Contains("searchDone") ||
            (q == "interop alpha" && (int)summary["refused"]! == 0) ||
            (q == "fresh blocked" && step == null && (int)summary["lateReclaimed"]! < 12) ||
            (q == "backlog" && (int)summary["chunks"]! != 512) ||
            (q == "a" && (string?)row["error"] != "Search needs at least one word with two or more characters.") ||
            (q == "locked" && ((int)summary["locked"]! != 3 || (int)summary["files"]! != 0)) ||
            (q == "chunks" && ((int)summary["chunks"]! != 280 || (int)summary["users"]! != 28 ||
                (int)summary["files"]! != 19600)) ||
            (q == "file cap" && (int)summary["files"]! != 25000)) failures.Add(step ?? q);
    }
    await Check("interop alpha", 28, "stop", 8500);
    await Check("interop beta", 37, "stop", 650);
    await Check("interop gamma", 16, "stop", 650);
    await Check("interop delta", 86, "stop", 800);
    await Check("old wave", 2, "replaced", 350);
    await Check("fresh blocked", 12, "completed");
    await Check("fresh blocked", 12, "completed", step: "fresh retry");
    await Check("no matches", 0, "completed");
    await Check("unpolled", 28, "stop");
    await Check("locked", 3, "stop", 700);
    await Check("chunks", 28, "completed");
    await Check("file cap", 5, "cap");
    await Check("backlog", 2, "cap");
    await Check("a", 0, "failed", step: "invalid");
    await session.Stop();
    if (failures.Count == 0) Log("PASS");
    else Log("FAIL", string.Join(", ", failures));
    return failures.Count == 0 ? 0 : 1;
}

// 0. With a slow peer (SLOW_SIZE): an album download that runs through every
// search below; its peer's connections must never be reclaimed.
var slowSize = long.Parse(Environment.GetEnvironmentVariable("SLOW_SIZE") ?? "0");
if (slowSize > 0)
{
    var added = session.Command("queueAdd", Json(new JsonObject
    {
        ["files"] = new JsonArray(new JsonObject
        {
            ["username"] = "MaiAn_Exact_Peer", ["filename"] = "Originals\\演奏\\Mai An Étude #1.flac",
            ["size"] = slowSize, ["latin1Filename"] = false, ["musicFile"] = true,
        }),
    }))!;
    Log("album-added", new JsonObject { ["added"] = added["added"]?.DeepClone() });
    var until = clock.Elapsed + TimeSpan.FromSeconds(20);
    while (clock.Elapsed < until && !queueStates.Any(q => q.Contains("active") || q.Contains("running") || q.Contains("transferring")))
    {
        Drain();
        await Task.Delay(200);
    }
    Log("album-started", new JsonArray(queueStates.Select(q => (JsonNode)q!).ToArray()));
}

// 1. A high-volume first search (half the peers answer).
await Finish("first", "interop alpha", Start("interop alpha"));
Drain();
Log("after-first", new JsonObject { ["fds"] = Fds() });
// 2-4. Distinct searches straight after, each its own group of peers,
// all within the first search's 15 s idle window.
await Finish("distinct-1", "interop beta", Start("interop beta"));
await Finish("distinct-2", "interop gamma", Start("interop gamma"));
await Finish("distinct-3", "interop delta", Start("interop delta"));
// 5. The first query again (the same peers, some still connected).
await Finish("repeat", "interop alpha", Start("interop alpha"));
// 6. A rapid change: a search cancelled after 300 ms, then another group's.
var rapid = Start("interop beta");
await Task.Delay(300);
session.Command("cancel", Json(new JsonObject { ["id"] = rapid }));
await Finish("rapid-cancelled", "interop beta", rapid, 5);
await Finish("rapid-next", "interop epsilon", Start("interop epsilon"));
// 6b. With CROWD=S,A: S peers fill the connections on the first "crowded"
// query and stay silent, A answer 2 s later. The first try must read as
// busy (no answer, connections turned away), a Browse asked for meanwhile
// must still answer, and the retry must be answered. A late peer may slip
// in as a silent one closes: then it is partial, still mostly turned away.
var crowd = (Environment.GetEnvironmentVariable("CROWD") ?? "0,0").Split(',').Select(int.Parse).ToArray();
if (crowd[0] > 0)
{
    var busy = Start("interop crowded");
    await Task.Delay(1000);
    var browseTarget = $"ManyPeer{peerCount * 4 / 8:000}";
    var browseAsked = clock.Elapsed;
    session.Command("setup", Json(new JsonObject { ["method"] = "browse",
        ["args"] = new JsonObject { ["username"] = browseTarget, ["id"] = 77 }.ToJsonString() }));
    var first = await Finish("crowded-first", "interop crowded", busy);
    var until = clock.Elapsed + TimeSpan.FromSeconds(10);
    while (clock.Elapsed < until && browsed.Count == 0) { Drain(); await Task.Delay(200); }
    Log("browse-under-pressure", new JsonObject
    {
        ["answered"] = browsed.Count > 0,
        ["files"] = browsed.FirstOrDefault()?["files"]?.AsArray().Count ?? 0,
        ["error"] = browsed.FirstOrDefault()?["error"]?.DeepClone(),
        ["seconds"] = browsedAt is { } at ? Math.Round((at - browseAsked).TotalSeconds, 1) : null,
    });
    results.Add(new JsonObject { ["step"] = "browse", ["query"] = "", ["group"] = 1,
        ["peers"] = browsed.Any(b => (b["files"]?.AsArray().Count ?? 0) > 0) ? 1 : 0, ["foreign"] = 0 });
    await Finish("crowded-retry", "interop crowded", Start("interop crowded"));
}

// 7. A delayed retry, past the peers' 15 s inactivity window.
await Task.Delay(30000);
Drain();
Log("before-delayed", new JsonObject { ["fds"] = Fds() });
await Finish("delayed", "interop gamma", Start("interop gamma"));
// 8. A query nobody shares.
await Finish("empty", "zz nothing shares this", Start("zz nothing shares this"));

if (slowSize > 0)
{
    var until = clock.Elapsed + TimeSpan.FromSeconds(90);
    while (clock.Elapsed < until && !(queueStates.LastOrDefault() ?? "").StartsWith("completed"))
    {
        Drain();
        await Task.Delay(500);
    }
    Log("album", new JsonArray(queueStates.Select(q => (JsonNode)q!).ToArray()));
}
Log("route-events", routeEvents);
Log("summary", results);
await session.Stop();
if (expect == "answers")
{
    var failed = new List<string>();
    foreach (var r in results.Select(r => r!.AsObject()))
    {
        var step = (string)r["step"]!;
        if ((int)r["foreign"]! > 0) failed.Add(step + ": foreign replies");
        if (step == "rapid-cancelled") continue;
        if (step == "crowded-first")
        {
            var refused = (int?)r["engine"]?["refused"] ?? 0;
            // Busy, or partial: most of its group turned away, and said so.
            if ((int)r["peers"]! * 2 >= (int)r["group"]! || refused == 0)
                failed.Add($"crowded-first: {r["peers"]} answers, {refused} refused");
            continue;
        }
        if (step == "empty" ? (int)r["peers"]! != 0 : (int)r["peers"]! * 2 < Math.Min((int)r["group"]!, 500))
            failed.Add(step + ": " + r["peers"] + " of " + r["group"]);
    }
    if (ended.Count > 0) failed.Add("session ended");
    if (slowSize > 0 && !(queueStates.LastOrDefault() ?? "").StartsWith("completed"))
        failed.Add("album: " + queueStates.LastOrDefault());
    if (queueStates.Any(q => q.Contains("failed") || q.Contains("paused") || q.Contains("interrupted")))
        failed.Add("album interrupted");
    if (failed.Count > 0) { Log("FAIL", new JsonArray(failed.Select(f => (JsonNode)f!).ToArray())); return 1; }
    Log("PASS");
}
return 0;

static class Limits
{
    [StructLayout(LayoutKind.Sequential)] struct RLimit { public ulong Cur, Max; }
    [DllImport("/usr/lib/libSystem.B.dylib")] static extern int getrlimit(int r, out RLimit l);
    [DllImport("/usr/lib/libSystem.B.dylib")] static extern int setrlimit(int r, ref RLimit l);
    public static long Soft() { getrlimit(8, out var l); return (long)l.Cur; }
    public static long Hard() { getrlimit(8, out var l); return l.Max > long.MaxValue ? -1 : (long)l.Max; }
    /// <summary>Soft and hard, as an iPhone app whose table cannot grow past it.</summary>
    public static void Set(ulong limit)
    {
        var l = new RLimit { Cur = limit, Max = limit };
        if (setrlimit(8, ref l) != 0) throw new InvalidOperationException("setrlimit");
    }
}

/// <summary>Answers every A query with 127.0.0.1 (the fixture's server name).</summary>
sealed class LoopbackDns : IDisposable
{
    readonly UdpClient udp;
    readonly CancellationTokenSource stop = new();
    public LoopbackDns(int port)
    {
        udp = new(new IPEndPoint(IPAddress.Loopback, port));
        _ = Serve();
    }
    async Task Serve()
    {
        while (!stop.IsCancellationRequested)
        {
            UdpReceiveResult r;
            try { r = await udp.ReceiveAsync(stop.Token); } catch { return; }
            var reply = new List<byte>(r.Buffer);
            reply[2] = 0x81; reply[3] = 0x80; reply[7] = 1;
            reply.AddRange([0xc0, 0x0c, 0, 1, 0, 1, 0, 0, 0, 30, 0, 4, 127, 0, 0, 1]);
            try { await udp.SendAsync(reply.ToArray(), r.RemoteEndPoint); } catch (SocketException) { }
        }
    }
    public void Dispose() { stop.Cancel(); udp.Dispose(); }
}
