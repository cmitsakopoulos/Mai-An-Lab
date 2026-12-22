// Resume-stall probe of the iPhone engine. Drives DirectSession through its
// JSON commands against loopback Soulfind (39652), a synthetic peer (39657)
// and a loopback resolver (39653), with the route guard bound to loopback
// and a control file standing in for route changes. It prints every raw
// native event the app would receive, so the Dart decoding can be checked
// against exactly what the engine sends.
//
//   dotnet build -p:DirectProtocolSource=UPSTREAM/src
//   dotnet bin/Debug/net11.0/StallProbe.dll WORKDIR stall|transition|kick
//
// stall:      the peer answers every request with "Queued" and never sends
//             (PEER_MODE=stall). Shows what a legitimate peer wait looks like.
// transition: Wi-Fi to cellular: the default route leaves the tunnel for a
//             moment and comes back, then one Resume (PEER_MODE=album).
// kick:       a second login with the same account (PEER_MODE=album).
using System.Diagnostics;
using System.Text.Json;
using System.Text.Json.Nodes;
using MaiAn.SoulseekEngine;

var work = Path.GetFullPath(args[0]);
var scenario = args[1];
var user = $"Stall_{scenario[..4]}_{DateTime.UtcNow:HHmmss}";
var root = Path.Combine(work, user);
var queueRoot = Path.Combine(root, "Library/Application Support/Soulseek Queue");
var music = Path.Combine(root, "Documents/Music");
var downloads = Path.Combine(root, "Documents/Downloads");
Directory.CreateDirectory(queueRoot);
Directory.CreateDirectory(music);
var clock = Stopwatch.StartNew();
File.Delete(Path.Combine(work, "fast"));
var failures = 0;

void Log(string stage, JsonNode? value = null) => Console.WriteLine(new JsonObject
{
    ["t"] = Math.Round(clock.Elapsed.TotalSeconds, 2), ["stage"] = stage, ["value"] = value,
}.ToJsonString());
void Check(bool ok, string what)
{
    Log(ok ? "PASS" : "FAIL", what);
    if (!ok) failures++;
}

JsonElement Args(JsonObject o) => JsonDocument.Parse(o.ToJsonString()).RootElement;
var handle = 0;
var found = new List<JsonObject>();
var native = new List<JsonObject>();

JsonNode? Setup(DirectSession s, string method, JsonObject? a = null) =>
    s.Command("setup", Args(new JsonObject { ["method"] = method, ["args"] = (a ?? new JsonObject()).ToJsonString() }));

JsonObject? lastQueue = null;
void Drain(DirectSession s, string who = "A")
{
    while (s.Command("poll", Args(new JsonObject())) is JsonArray { Count: > 0 } batch)
        foreach (var node in batch)
        {
            var e = node!.AsObject();
            var kind = (string)e["kind"]!;
            if (kind == "searchResponse")
            {
                var r = JsonNode.Parse((string)e["json"]!)!;
                if ((string)r["username"]! == "AlbumPeer") found.AddRange(r["files"]!.AsArray().Select(f => f!.AsObject()));
                continue;
            }
            if (kind == "event" && (string)e["type"]! == "queue")
            {
                lastQueue = JsonNode.Parse((string)e["json"]!)!.AsObject();
                continue;
            }
            if (kind is "ended" || kind == "event" && (string)e["type"]! == "route")
            {
                native.Add(e.DeepClone().AsObject());
                Log($"native-{kind}-{who}", e.DeepClone());
            }
        }
}

DirectSession Open(string policy = "disconnect")
{
    var s = new DirectSession(++handle);
    Setup(s, "setClientVersion", new JsonObject { ["version"] = 20261201 });
    s.Command("connect", Args(new JsonObject
    {
        ["username"] = user, ["password"] = "fixture-only", ["listenPort"] = 39660 + handle,
        ["fixtureHost"] = "127.0.0.1", ["fixturePort"] = 39652, ["fixtureDnsPort"] = 39653,
        ["fixtureName"] = "server.fixture.test", ["routePolicy"] = policy,
        ["music"] = music, ["queueRoot"] = queueRoot, ["downloadsRoot"] = downloads,
    }));
    return s;
}

static bool Audio(string name) => Path.GetExtension(name).ToLowerInvariant() is ".flac" or ".mp3" or ".m4a" or ".wav";

async Task Until(DirectSession s, Func<bool> ok, int seconds, string what)
{
    var end = clock.Elapsed + TimeSpan.FromSeconds(seconds);
    while (clock.Elapsed < end)
    {
        Drain(s);
        if (ok()) return;
        await Task.Delay(200);
    }
    throw new TimeoutException(what + " " + lastQueue?.ToJsonString());
}

JsonObject Summary(JsonObject q) => new()
{
    ["state"] = q["state"]?.DeepClone(),
    ["pause"] = q["pause"]?.DeepClone(),
    ["worker"] = q["worker"]?.DeepClone(),
    ["items"] = new JsonArray(q["items"]!.AsArray().Select(i => (JsonNode?)new JsonObject
    {
        ["name"] = Path.GetFileName(((string)i!["filename"]!).Replace('\\', '/')),
        ["music"] = i["music"]?.DeepClone(),
        ["queueState"] = i["queueState"]?.DeepClone(),
        ["transfer"] = i["transfer"]?.DeepClone(),
        ["wait"] = i["wait"]?.DeepClone(),
        ["message"] = i["queueMessage"]?.DeepClone(),
        ["bytes"] = i["bytes"]?.DeepClone(),
    }).ToArray()),
};

async Task<DirectSession> StartAlbum(string query)
{
    var s = Open();
    s.Command("search", Args(new JsonObject { ["id"] = 1, ["query"] = query }));
    await Until(s, () => found.Count > 0 && clock.Elapsed.TotalSeconds > 3, 30, "search");
    var files = new JsonArray(found.OrderBy(f => (string)f["filename"]!).Select(f => (JsonNode?)new JsonObject
    {
        ["username"] = "AlbumPeer", ["filename"] = (string)f["filename"]!, ["size"] = (long)f["size"]!,
        ["latin1Filename"] = false, ["musicFile"] = Audio((string)f["filename"]!),
    }).ToArray());
    var added = s.Command("queueAdd", Args(new JsonObject { ["files"] = files }))!.AsObject();
    Log("confirmed", Summary(added));
    return s;
}

switch (scenario)
{
    case "stall":
    {
        var s = await StartAlbum("interop stall");
        for (var i = 0; i < 8; i++)
        {
            await Task.Delay(2500);
            Drain(s);
            Log("waiting", Summary(Setup(s, "queueStatus")!.AsObject()));
        }
        var q = Setup(s, "queueStatus")!.AsObject();
        var active = q["items"]!.AsArray().Single(i => (string)i!["queueState"]! == "active")!;
        Check((string?)active["transfer"] == "queuedRemotely", "The active file is in the peer's queue (a legitimate peer wait)");
        Check(q["items"]!.AsArray().Count(i => (string)i!["queueState"]! == "pending") == 9, "The other nine wait behind it, one active peer file");
        Check((string?)active["wait"]?["phase"] == "queuedRemotely" && active["wait"]?["since"] != null,
            "The snapshot says what the active file waits for and since when");
        Check((int?)active["wait"]?["placeInQueue"] == 3, "The peer's place in queue is reported (3)");
        Check((bool?)q["worker"] == true, "A running queue reports a live worker (a wait, not a dead queue)");
        var items = q["items"]!.AsArray();
        var cover = items.Single(i => ((string)i!["filename"]!).EndsWith("cover.jpg"))!;
        Check((bool?)cover["music"] == false, "The cover image is kept as a non-audio file of the album");
        string Key(int n) => (string)items[n]!["key"]!;
        Setup(s, "queueCancel", new JsonObject { ["key"] = Key(4), ["by"] = "user" });
        Setup(s, "queueCancel", new JsonObject { ["key"] = Key(5), ["by"] = "remote", ["detail"] = "Studio Mac" });
        var after = Setup(s, "queueCancel", new JsonObject { ["key"] = Key(6) })!.AsObject()["items"]!.AsArray();
        Log("cancel-provenance", new JsonArray(after.Skip(4).Take(3).Select(i => (JsonNode?)i!["queueMessage"]!.DeepClone()).ToArray()));
        Check((string?)after[4]!["queueMessage"] == "You stopped this track on this iPhone." &&
              (string?)after[5]!["queueMessage"] == "Stopped from Studio Mac." &&
              (string?)after[6]!["queueMessage"] == "Stopped (the app did not say why).",
            "Each cancellation records who initiated it");
        await s.Stop();
        break;
    }
    case "transition":
    {
        var s = await StartAlbum("interop album");
        await Until(s, () => lastQueue?["items"]!.AsArray().Any(i => (string?)i!["transfer"] == "transferring") == true, 60, "transferring");
        Log("before-transition", Summary(Setup(s, "queueStatus")!.AsObject()));
        // Wi-Fi to cellular: for a moment the default route leaves the tunnel.
        var control = Path.Combine(queueRoot, "fixture-route");
        File.WriteAllText(control, "wifi");
        var from = clock.Elapsed;
        await Until(s, () => native.Any(e => (string)e["kind"]! == "ended"), 15, "ended after the route left the tunnel");
        Log("route-left-tunnel", JsonValue.Create(Math.Round((clock.Elapsed - from).TotalSeconds, 2)));
        await Task.Delay(1500);
        File.Delete(control);
        Log("route-restored");
        var ended = native.Last(e => (string)e["kind"]! == "ended");
        Check(ended["reason"]?.ToString() == "network", $"Route loss is reported as a network end, not a kick (reason={ended["reason"]?.ToString() ?? "missing"})");
        await s.Stop();
        await Task.Delay(500);
        var again = Open();
        Drain(again);
        Log("after-restart", Summary(Setup(again, "queueStatus")!.AsObject()));
        var resumed = Setup(again, "queueResume")!.AsObject();
        Log("one-resume", Summary(resumed));
        await Until(again, () => lastQueue?["items"]!.AsArray().Any(i => (string?)i!["transfer"] == "transferring") == true, 60, "transferring after one Resume");
        Check(true, "One Resume after the route returned moved bytes again");
        await again.Stop();
        break;
    }
    case "kick":
    {
        var s = await StartAlbum("interop album");
        await Until(s, () => lastQueue?["items"]!.AsArray().Any(i => (string?)i!["transfer"] == "transferring") == true, 60, "transferring");
        var other = Open();
        await Until(s, () => native.Any(e => (string)e["kind"]! == "ended"), 20, "kicked");
        var ended = native.Last(e => (string)e["kind"]! == "ended");
        Check(ended["reason"]?.ToString() == "kicked", $"A real second login is reported as kicked (reason={ended["reason"]?.ToString() ?? "missing"})");
        Drain(s);
        Log("kicked-queue", Summary(Setup(s, "queueStatus")!.AsObject()));
        await other.Stop();
        await s.Stop();
        break;
    }
}
Log(failures == 0 ? "ALL PASS" : $"{failures} FAILED");
return failures == 0 ? 0 : 1;
