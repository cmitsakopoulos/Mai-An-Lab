// Host fixture run of the iPhone engine's album queue. Drives DirectSession
// through its JSON commands against loopback Soulfind (37652), the album
// peer (37657) and a loopback resolver (37653). The route guard binds every
// socket to loopback with IP_BOUND_IF; a control file simulates VPN loss.
// Usage (the patched Soulseek.NET source as prepared by build.sh):
//   dotnet build -p:DirectProtocolSource=UPSTREAM/src
//   dotnet bin/Debug/net11.0/QueueHost.dll WORKDIR continueOverVpn|disconnect
// with Soulfind on 38652, the album peer on 38657 (its "fast" switch read
// from WORKDIR) and the resolver on 38653, and an 8 MB authorized FLAC.
using System.Diagnostics;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Nodes;
using MaiAn.SoulseekEngine;

var work = Path.GetFullPath(args[0]);
var policy = args[1];
var user = $"AQ52_{policy[..4]}_{DateTime.UtcNow:HHmmss}";
var root = Path.Combine(work, user);
var queueRoot = Path.Combine(root, "Library/Application Support/Soulseek Queue");
var music = Path.Combine(root, "Documents/Music");
var downloads = Path.Combine(root, "Documents/Downloads");
Directory.CreateDirectory(queueRoot);
Directory.CreateDirectory(music);
const string Sha = "8d2110392019793e3d250df7ced518cc6071f3ecd00e3e19f1be7694dd2cdfe8";
var clock = Stopwatch.StartNew();
File.Delete(Path.Combine(work, "fast"));

void Log(string stage, object? value = null) => Console.WriteLine(new JsonObject
{
    ["t"] = Math.Round(clock.Elapsed.TotalSeconds, 2), ["stage"] = stage,
    ["value"] = value == null ? null : JsonSerializer.SerializeToNode(value, JsonContext.Default.Object),
}.ToJsonString());

JsonElement Json(object o) => JsonDocument.Parse(JsonSerializer.Serialize(o, JsonContext.Default.Object)).RootElement;
var handle = 0;
DirectSession? session = null;
JsonObject? queue = null;
var ended = new List<string>();
var found = new List<JsonObject>();

JsonNode? Setup(string method, object? a = null) =>
    session!.Command("setup", Json(new Dictionary<string, object?> { ["method"] = method,
        ["args"] = JsonSerializer.Serialize(a ?? new Dictionary<string, object?>(), JsonContext.Default.Object) }));

void Drain()
{
    if (session == null) return;
    while (session.Command("poll", Json(new Dictionary<string, object?>())) is JsonArray { Count: > 0 } batch)
        foreach (var e in batch)
        {
            var kind = (string)e!["kind"]!;
            if (kind == "event" && (string)e["type"]! == "queue") queue = JsonNode.Parse((string)e["json"]!)!.AsObject();
            else if (kind == "event" && (string)e["type"]! == "route") Log("route-event", JsonNode.Parse((string)e["json"]!));
            else if (kind == "ended") { ended.Add((string)e["message"]!); Log("ended", (string)e["message"]!); }
            else if (kind == "searchResponse")
            {
                var r = JsonNode.Parse((string)e["json"]!)!;
                if ((string)r["username"]! == "AlbumPeer") found.AddRange(r["files"]!.AsArray().Select(f => f!.AsObject()));
            }
        }
}

async Task<string?> Connect()
{
    session = new DirectSession(++handle);
    ended.Clear();
    queue = null;
    Setup("setClientVersion", new Dictionary<string, object?> { ["version"] = 20261201 });
    try
    {
        await Task.Run(() => session.Command("connect", Json(new Dictionary<string, object?>
        {
            ["username"] = user, ["password"] = "fixture-only", ["listenPort"] = 38655,
            ["fixtureHost"] = "127.0.0.1", ["fixturePort"] = 38652, ["fixtureDnsPort"] = 38653,
            ["fixtureName"] = "server.fixture.test", ["routePolicy"] = policy,
            ["music"] = music, ["queueRoot"] = queueRoot, ["downloadsRoot"] = downloads,
        })));
        return null;
    }
    catch (Exception e) { return e.GetBaseException().Message; }
}

JsonObject Status() => Setup("queueStatus")!.AsObject();
Dictionary<string, JsonObject> Items(JsonObject? q = null) => (q ?? queue ?? Status())["items"]!.AsArray()
    .Select(i => i!.AsObject()).ToDictionary(i => Path.GetFileName(((string)i["filename"]!).Replace('\\', '/'))[..2]);
Dictionary<string, long> Partials() => Directory.EnumerateFiles(queueRoot, "*.part", SearchOption.AllDirectories)
    .ToDictionary(p => Path.GetFileName(p)[..8], p => new FileInfo(p).Length);
string States(JsonObject? q = null) => string.Join(" ", Items(q).OrderBy(k => k.Key).Select(k => $"{k.Key}:{k.Value["queueState"]}{(k.Value["transfer"] is JsonNode t ? "/" + t : "")}"));
async Task Until(Func<bool> ok, int seconds, string what)
{
    var end = clock.Elapsed + TimeSpan.FromSeconds(seconds);
    while (clock.Elapsed < end)
    {
        Drain();
        if (ok()) return;
        await Task.Delay(250);
    }
    throw new TimeoutException($"{what}: {States()} {queue?["pause"]?.ToJsonString()}");
}
async Task Sample(string stage, params int[] seconds)
{
    var start = clock.Elapsed;
    foreach (var s in seconds)
    {
        var wait = start + TimeSpan.FromSeconds(s) - clock.Elapsed;
        if (wait > TimeSpan.Zero) await Task.Delay(wait);
        Drain();
        Log(stage, new Dictionary<string, object?> { ["seconds"] = s, ["partials"] = Partials(), ["queue"] = (string?)queue?["state"],
            ["pause"] = (string?)queue?["pause"]?["reason"], ["states"] = States() });
    }
}
void Route(string? state)
{
    var path = Path.Combine(queueRoot, "fixture-route");
    if (state == null) File.Delete(path); else File.WriteAllText(path, state);
    Log("fixture-route", state ?? "cleared");
}

// ── 1. Login over the verified (loopback) route, search, confirm 7 tracks ──
var refused = await Connect();
if (refused != null) throw new Exception(refused);
Log("route", Setup("routeStatus"));
session!.Command("search", Json(new Dictionary<string, object?> { ["id"] = 1, ["query"] = "interop album" }));
await Until(() => found.Count >= 7, 30, "search");
var files = found.OrderBy(f => (string)f["filename"]!).Select(f => (object?)new Dictionary<string, object?>
{
    ["username"] = "AlbumPeer", ["filename"] = (string)f["filename"]!, ["size"] = (long)f["size"]!,
    ["latin1Filename"] = false, ["musicFile"] = true,
}).ToList();
var added = session.Command("queueAdd", Json(new Dictionary<string, object?> { ["files"] = files }))!;
Log("confirmed", new Dictionary<string, object?> { ["added"] = (int)added["added"]!, ["states"] = States(added.AsObject()) });
// A late duplicate confirmation adds nothing.
Log("reconfirm", (int)session.Command("queueAdd", Json(new Dictionary<string, object?> { ["files"] = files.Take(3).ToList() }))!["added"]!);
await Until(() => Items().GetValueOrDefault("02")?["queueState"]?.ToString() == "refused", 60, "01 done, 02 refused");
Log("first-two", States());
var cancelKey = (string)Items()["07"]["key"]!;
Setup("queueCancel", new Dictionary<string, object?> { ["key"] = cancelKey });
Drain();
Log("cancel-pending-07", States());
await Until(() => Partials().Values.DefaultIfEmpty().Max() > 1_000_000, 90, "03 over 1 MB after its drop and retry");

// ── 2. Leaving ──
if (policy == "disconnect")
{
    session.Visibility(true);
    await Sample("left-app", 0, 5, 10);
    Log("after-leaving", new Dictionary<string, object?> { ["ended"] = ended.ToArray(), ["states"] = States() });
}
else
{
    session.Visibility(true);
    await Sample("left-app-continuing", 0, 5, 10);
    // UIKit's grant runs out: SceneDelegate calls maian_direct_pause_queue.
    session.PauseForExecution();
    await Sample("execution-expired", 0, 5, 10);
}
await session.Stop();

// ── 3. Relaunch: a new session object reads the saved queue ──
var peek = Exports.InspectForHost(queueRoot, "127.0.0.1", user, music, downloads);
Log("relaunch-inspect", new Dictionary<string, object?> { ["state"] = (string?)peek["state"], ["pause"] = (string?)peek["pause"]?["reason"],
    ["states"] = States(peek), ["partials"] = Partials() });
refused = await Connect();
if (refused != null) throw new Exception(refused);
Log("resume", States(Setup("queueResume")!.AsObject()));
var before = Partials();
await Until(() => Partials().Any(p => before.TryGetValue(p.Key, out var b) && p.Value > b + 200_000), 60, "growth after resume");
Log("resumed-growth", new Dictionary<string, object?> { ["before"] = before, ["after"] = Partials() });

if (policy == "continueOverVpn")
{
    // ── 4. VPN loss during work ──
    Route("lost");
    var lostAt = clock.Elapsed;
    await Until(() => (string?)queue?["pause"]?["reason"] == "vpnLost" && ended.Count > 0, 10, "vpnLost");
    Log("vpn-lost", new Dictionary<string, object?> { ["seconds"] = Math.Round((clock.Elapsed - lostAt).TotalSeconds, 2), ["partials"] = Partials() });
    await Sample("vpn-lost", 2, 6);
    await session.Stop();
    Log("restart-while-lost", await Connect() ?? "connected (unexpected)");
    await session.Stop();
    Route(null);
    refused = await Connect();
    if (refused != null) throw new Exception(refused);
    Log("resume-after-vpn", States(Setup("queueResume")!.AsObject()));
}

// ── 5. Finish; a remote queue holds 06 until the route changes ──
File.WriteAllText(Path.Combine(work, "fast"), "");
await Until(() => Items().GetValueOrDefault("06")?["transfer"]?.ToString() == "queuedRemotely" ||
    Items().Values.Count(i => (string)i["queueState"]! == "completed") == 5, 240, "06 queued or done");
if (Items()["06"]["transfer"]?.ToString() == "queuedRemotely")
{
    Log("peer-queued-06", States());
    if (policy == "continueOverVpn")
    {
        Route("wifi");
        await Until(() => (string?)queue?["pause"]?["reason"] == "vpnUnverified", 10, "route left the tunnel");
        Log("route-changed", (string?)queue!["pause"]!["message"]);
        await session.Stop();
        Route(null);
        refused = await Connect();
        if (refused != null) throw new Exception(refused);
    }
    else
    {
        Setup("queuePause");
        Drain();
        Log("user-pause", (string?)queue?["pause"]?["reason"]);
    }
    Log("resume-06", States(Setup("queueResume")!.AsObject()));
}
await Until(() => (string?)queue?["state"] == "finished", 240, "finished");
var final = Status();
Log("final", States(final));
foreach (var item in final["items"]!.AsArray())
{
    if ((string)item!["queueState"]! != "completed") continue;
    var path = (string)item["localPath"]!;
    var digest = Convert.ToHexString(SHA256.HashData(File.ReadAllBytes(path))).ToLowerInvariant();
    var decode = Process.Start(new ProcessStartInfo("ffmpeg", ["-v", "error", "-i", path, "-f", "null", "-"]) { RedirectStandardError = true })!;
    var errors = decode.StandardError.ReadToEnd().Trim();
    decode.WaitForExit();
    Log("file", new Dictionary<string, object?> { ["name"] = Path.GetFileName(path), ["size"] = new FileInfo(path).Length,
        ["sha256"] = digest, ["decodeErrors"] = errors.Length == 0 ? null : errors, ["decodeExit"] = decode.ExitCode });
    if (digest != Sha || errors.Length != 0) throw new Exception("integrity");
}
var outcome = Items(final).ToDictionary(k => k.Key, k => (string)k.Value["queueState"]!);
if (outcome["02"] != "refused" || outcome["07"] != "cancelled" || outcome.Values.Count(v => v == "completed") != 5)
    throw new Exception("outcome " + string.Join(",", outcome));
Log("PASS", outcome);
await session.Stop();

[System.Text.Json.Serialization.JsonSerializable(typeof(object))]
[System.Text.Json.Serialization.JsonSerializable(typeof(Dictionary<string, object?>))]
[System.Text.Json.Serialization.JsonSerializable(typeof(Dictionary<string, long>))]
[System.Text.Json.Serialization.JsonSerializable(typeof(Dictionary<string, string>))]
[System.Text.Json.Serialization.JsonSerializable(typeof(List<object?>))]
[System.Text.Json.Serialization.JsonSerializable(typeof(string[]))]
[System.Text.Json.Serialization.JsonSerializable(typeof(JsonNode))]
[System.Text.Json.Serialization.JsonSerializable(typeof(int))]
[System.Text.Json.Serialization.JsonSerializable(typeof(bool))]
[System.Text.Json.Serialization.JsonSerializable(typeof(long))]
[System.Text.Json.Serialization.JsonSerializable(typeof(JsonObject))]
[System.Text.Json.Serialization.JsonSerializable(typeof(JsonArray))]
[System.Text.Json.Serialization.JsonSerializable(typeof(Dictionary<string, JsonObject>))]
[System.Text.Json.Serialization.JsonSerializable(typeof(double))]
[System.Text.Json.Serialization.JsonSerializable(typeof(string))]
partial class JsonContext : System.Text.Json.Serialization.JsonSerializerContext;
