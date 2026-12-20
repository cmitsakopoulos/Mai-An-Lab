// Deterministic tests of the iPhone album queue runner. The peer transfer
// is replaced by a scripted fetch, so the ordering of pause, resume and a
// slow socket teardown is controlled exactly. No network or fixture.
// Usage: dotnet build -p:DirectProtocolSource=UPSTREAM/src && dotnet bin/Debug/net11.0/RunnerTests.dll
using System.Text.Json;
using System.Text.Json.Nodes;
using MaiAn.SoulseekEngine;

var failures = 0;
void Check(bool ok, string what)
{
    Console.WriteLine($"{(ok ? "PASS" : "FAIL")} {what}");
    if (!ok) failures++;
}

// Exercise the actual event producers without opening a client or a socket.
foreach (var reason in new[] { "disconnected", "kicked", "network", "vpnChanged", "background", "stop" })
{
    var direct = new DirectSession(1);
    switch (reason)
    {
        case "disconnected": direct.OnDisconnected(new IOException("fixture")); break;
        case "kicked": direct.OnDisconnected(new Soulseek.KickedFromServerException()); break;
        case "network": direct.OnRouteLost(AlbumQueue.Reasons.VpnLost, "fixture"); break;
        case "vpnChanged": direct.OnRouteLost(AlbumQueue.Reasons.VpnChanged, "fixture"); break;
        case "background": direct.Visibility(true); break;
        case "stop": await direct.Stop(); direct.OnDisconnected(null); break;
    }
    var events = direct.Command("poll", default)!.AsArray().Where(e => (string?)e!["kind"] == "ended").ToArray();
    Check(reason == "stop" ? events.Length == 0 : events.Length == 1 && (string?)events[0]!["reason"] == reason,
        $"Direct end reason: {reason}");
    await direct.Stop();
}

// A completion that reached disk after the sheet was painted was never
// selected by Clear finished. The partial must survive with its exact offset.
var temp = Directory.CreateTempSubdirectory();
try
{
    var root = Path.Combine(temp.FullName, "queue");
    var music = Path.Combine(temp.FullName, "Music");
    var files = Path.Combine(temp.FullName, "Downloads");
    var journal = new DownloadJournal(Path.Combine(root, DownloadJournal.Key("host", "user")), music, files);
    var album = AlbumQueue.Load(journal, journal.Root);
    DownloadJournal.Entry Track(string name) => journal.Open("peer", $@"Music\Album\{name}.flac", false, 4, true);
    var first = Track("first");
    var late = Track("late");
    var partial = Track("partial");
    album.Append([first, late, partial], "disconnect");
    foreach (var entry in new[] { first, late })
    {
        File.WriteAllBytes(entry.Partial, [1, 2, 3, 4]);
        entry.MarkImported(entry.Publish());
        album.Set(album.Next()!, AlbumQueue.States.Completed);
    }
    File.WriteAllBytes(partial.Partial, [1, 2]);
    album.Pause("user", "Paused");
    var key = Path.GetFileNameWithoutExtension(first.Metadata);
    var targets = new JsonObject { [key] = 1, [Path.GetFileNameWithoutExtension(partial.Metadata)] = 1 };
    var session = new DirectSession(1);
    session.OpenForTest(journal, "disconnect");
    JsonNode Setup(string method, string args = "{}") => session.Command("setup",
        JsonDocument.Parse(new JsonObject { ["method"] = method, ["args"] = args }.ToJsonString()).RootElement)!;
    Setup("queueClearFinished", new JsonObject { ["targets"] = targets }.ToJsonString());
    var peek = Exports.InspectForHost(root, "host", "user", music, files);
    Check(peek["items"]!.AsArray().Count == 2 && (long)peek["bytesDone"]! == 6 &&
        (long)peek["bytesTotal"]! == 8 && partial.Bytes == 2, "Clear selects only displayed terminal rows and preserves partials");
    session.OpenForTest(journal, "disconnect");
    var saved = Setup("savedDownloads")["rows"]!.AsArray();
    Check(saved.Count == 2 && saved.All(r => (string?)r!["filename"] != @"Music\Album\first.flac") &&
        journal.List().Count == 3 && File.ReadAllBytes((string)first.View()["localPath"]!).SequenceEqual(new byte[] { 1, 2, 3, 4 }),
        "Cleared receipt stays out of login restore, preserving private receipts and music");
    var again = AlbumQueue.Load(journal, journal.Root);
    Check(again.Append([Track("first")], "disconnect") == 1, "The same file can be confirmed in a later batch");
    again.Set(again.Find(key)!, AlbumQueue.States.Completed);
    again.Pause("user", "Paused");
    var legacy = Track("legacy");
    legacy.Prepare();
    legacy.Fail("Refused");
    var offline = new JsonObject { [key] = 1, [Path.GetFileNameWithoutExtension(late.Metadata)] = 1,
        [Path.GetFileNameWithoutExtension(legacy.Metadata)] = null };
    var cleared = Exports.InspectForHost(root, "host", "user", music, files,
        JsonDocument.Parse(offline.ToJsonString()).RootElement);
    var restart = Exports.InspectForHost(root, "host", "user", music, files);
    var restored = AlbumQueue.Load(journal, journal.Root);
    Check((long)peek["snapshotId"]! < (long)cleared["snapshotId"]! &&
        (long)cleared["snapshotId"]! < (long)restart["snapshotId"]! &&
        restart["items"]!.AsArray().Count == 2 && (int)restored.Find(key)!["batch"]! == 2 &&
        restored.Find(Path.GetFileNameWithoutExtension(late.Metadata)) == null && partial.Bytes == 2 &&
        restored.SavedDownloads().Count == 2 && journal.List().Count == 4,
        "Offline clear survives restart and leaves the newer batch and paused partial visible");
    Check((string?)Exports.InspectForHost(root, "host", "other", music, files)["state"] == "none",
        "Offline clear stays within the saved account");

    var pending = Track("pending");
    restored.Append([pending], "disconnect");
    restored.Set(restored.Next()!, AlbumQueue.States.Active);
    var mixed = new JsonObject { [key] = 2, [Path.GetFileNameWithoutExtension(partial.Metadata)] = 1,
        [Path.GetFileNameWithoutExtension(pending.Metadata)] = 3 };
    restored.ClearTerminal(JsonDocument.Parse(mixed.ToJsonString()).RootElement);
    Check(restored.State == "running" && restored.Active is { } active && restored.Next() is { } next &&
        restored.EntryOf(active).Metadata == partial.Metadata && partial.Bytes == 2 &&
        restored.EntryOf(next).Metadata == pending.Metadata && restored.Find(key) == null,
        "Clear during transfer leaves the active file, offset, and next queued file intact");
}
finally { temp.Delete(true); }

const int Rounds = 25;
foreach (var releaseBeforeResume in new[] { false, true })
{
    var ok = 0;
    string? first = null;
    for (var round = 0; round < Rounds; round++)
    {
        var why = await PauseThenResume(releaseBeforeResume);
        if (why == null) ok++;
        else first ??= why;
    }
    Check(ok == Rounds, (releaseBeforeResume
        ? "Pause, the old transfer closes, then Resume"
        : "Pause and immediate Resume while the old transfer is still closing") +
        $": the track is requested again and never re-paused as a connection failure ({ok}/{Rounds}){(first == null ? "" : " first failure: " + first)}");
}
Console.WriteLine(failures == 0 ? "ALL PASS" : $"{failures} FAILED");
return failures == 0 ? 0 : 1;

static async Task<string?> PauseThenResume(bool releaseBeforeResume)
{
    var temp = Directory.CreateTempSubdirectory();
    try
    {
        var journal = new DownloadJournal(Path.Combine(temp.FullName, "q"), Path.Combine(temp.FullName, "Music"),
            Path.Combine(temp.FullName, "Downloads"));
        var session = new DirectSession(1);
        session.OpenForTest(journal, "disconnect");
        var calls = new List<string>();
        var firstStarted = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var secondStarted = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var teardown = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        session.FetchForTest = async (file, entry, ct) =>
        {
            var name = (string)file["filename"]!;
            int n;
            lock (calls) { calls.Add(name); n = calls.Count; }
            if (n == 1)
            {
                // 06 queued by the peer: nothing arrives until the pause cancels it,
                // then the socket takes a while to close.
                firstStarted.SetResult();
                try { await Task.Delay(Timeout.Infinite, ct); } catch (OperationCanceledException) { }
                await teardown.Task;
                return ("interrupted", "Execution stopped. Paused at 0 bytes. Tap Resume to continue.");
            }
            if (n == 2) secondStarted.SetResult();
            return ("completed", null);
        };
        JsonElement Args(object o) => JsonDocument.Parse(JsonSerializer.Serialize(o, Ctx.Default.Object)).RootElement;
        JsonNode? Setup(string method) => session.Command("setup", Args(new Dictionary<string, object?> { ["method"] = method, ["args"] = "{}" }));
        object File(string n) => new Dictionary<string, object?> { ["username"] = "AlbumPeer",
            ["filename"] = $@"Music\Album\{n} - Track.flac", ["size"] = 1000L, ["latin1Filename"] = false, ["musicFile"] = true };
        var pauses = new List<string>();
        void Watch()
        {
            foreach (var e in session.Command("poll", Args(new Dictionary<string, object?>()))!.AsArray())
                if ((string)e!["kind"]! == "event" && (string)e["type"]! == "queue" &&
                    JsonNode.Parse((string)e["json"]!)!["pause"]?["reason"] is JsonNode r)
                    pauses.Add((string)r!);
        }

        session.Command("queueAdd", Args(new Dictionary<string, object?> { ["files"] = new List<object?> { File("06"), File("07") } }));
        await firstStarted.Task.WaitAsync(TimeSpan.FromSeconds(5));
        Setup("queuePause");
        if (releaseBeforeResume) { teardown.SetResult(); await Task.Delay(50); }
        var resumed = Setup("queueResume")!;
        if ((string)resumed["state"]! != "running") return "not running after Resume";
        if (!releaseBeforeResume) teardown.SetResult();
        try { await secondStarted.Task.WaitAsync(TimeSpan.FromSeconds(5)); }
        catch (TimeoutException) { Watch(); return $"no second request; pauses {string.Join(",", pauses)}; state {Setup("queueStatus")!["state"]}"; }
        for (var i = 0; i < 100 && (string)Setup("queueStatus")!["state"]! != "finished"; i++) await Task.Delay(20);
        Watch();
        var status = Setup("queueStatus")!;
        var states = string.Join(",", status["items"]!.AsArray().Select(r => (string)r!["queueState"]!));
        if ((string)status["state"]! != "finished" || states != "completed,completed") return $"ended {status["state"]} {states}";
        if (pauses.Any(p => p != "user")) return "re-paused: " + string.Join(",", pauses);
        if (calls.Count != 3 || calls[0] != calls[1]) return "requests " + string.Join(" | ", calls);
        await session.Stop();
        return null;
    }
    finally { temp.Delete(true); }
}

[System.Text.Json.Serialization.JsonSerializable(typeof(object))]
[System.Text.Json.Serialization.JsonSerializable(typeof(Dictionary<string, object?>))]
[System.Text.Json.Serialization.JsonSerializable(typeof(List<object?>))]
[System.Text.Json.Serialization.JsonSerializable(typeof(string))]
[System.Text.Json.Serialization.JsonSerializable(typeof(long))]
[System.Text.Json.Serialization.JsonSerializable(typeof(bool))]
partial class Ctx : System.Text.Json.Serialization.JsonSerializerContext;
