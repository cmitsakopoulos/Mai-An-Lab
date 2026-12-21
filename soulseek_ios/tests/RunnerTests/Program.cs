// Deterministic tests of the iPhone album queue runner. The peer transfer
// is replaced by a scripted fetch, so the ordering of pause, resume and a
// slow socket teardown is controlled exactly. No network or fixture.
// Usage: dotnet build -p:DirectProtocolSource=UPSTREAM/src && dotnet bin/Debug/net11.0/RunnerTests.dll
using System.Net.Sockets;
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
// Window events may be shared by simultaneous searches. The finished window
// must not consume the other one's counters or leak them to a later login.
{
    var counters = new SearchWindows();
    counters.Count(Soulseek.SearchSignal.ServerFrame);
    var a = counters.Begin();
    foreach (var signal in Enum.GetValues<Soulseek.SearchSignal>()) counters.Count(signal);
    var b = counters.Begin();
    Parallel.For(0, 4096, _ => counters.Count(Soulseek.SearchSignal.ReplyFrame));
    var second = counters.End(b);
    var first = counters.End(a);
    Check((bool)first["overlap"]! && (bool)second["overlap"]! &&
        (int)first["replyFrames"]! == 4097 && (int)second["replyFrames"]! == 4096 &&
        (int)first["serverFrames"]! == 1 && (int)second["serverFrames"]! == 0,
        "overlap in both directions, independent baselines and concurrent increments");
    Check(first.Count == 1 + Enum.GetValues<Soulseek.SearchSignal>().Length &&
        first.Where(kv => kv.Key is not ("overlap" or "replyFrames")).All(kv => (int)kv.Value! == 1),
        "each protocol signal has one numeric field");
    var next = counters.End(counters.Begin());
    Check(!(bool)next["overlap"]! && next.Where(kv => kv.Key != "overlap").All(kv => (int)kv.Value! == 0),
        "quiet window resets all activity without retaining search state");
}

// No socket connects. A stale result may be displaced, while current
// replies, reused Browse/chat channels and asked-for sockets must survive.
{
    var sockets = new PeerSockets();
    sockets.Limit(80); // 16 ordinary slots, 32 for requests, 32 never lent
    sockets.NewSearch();
    var all = Enumerable.Range(0, 50).Select(_ => new Socket(SocketType.Stream, ProtocolType.Tcp)).ToList();
    try
    {
        bool Admit(int i) => sockets.Admit(all[i], () => []);
        for (int i = 0; i < 16; i++) Admit(i);
        sockets.Observe(all[0], true);
        sockets.Observe(all[0], false);
        sockets.Observe(all[1], false);
        sockets.Observe(all[1], null);
        sockets.Observe(all[2], false);
        Check(Admit(16) && !Admit(17) && all[2].SafeHandle.IsClosed &&
            !all[0].SafeHandle.IsClosed && !all[1].SafeHandle.IsClosed,
            "Late token makes room without evicting a live reply or a reused connection");
        PeerSockets.Asked.Value = true;
        Check(Enumerable.Range(17,32).All(Admit) && !Admit(49) && sockets.Live == 48,
            "A request can borrow only half the descriptor reserve");
        PeerSockets.Asked.Value = false;
        sockets.NewSearch();
        Check(!Admit(49) && !all[1].SafeHandle.IsClosed && !all[17].SafeHandle.IsClosed,
            "A search never borrows the reserve or reclaims an active request");
    }
    finally
    {
        PeerSockets.Asked.Value = false;
        foreach (var socket in all) socket.Dispose();
    }
}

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
{
    var why = await DeadWorker();
    Check(why == null, "A worker that hits an unexpected error pauses the album with the reason and Resume restarts it, instead of leaving a running queue with no worker" + (why == null ? "" : ": " + why));
}
foreach (var outcome in new[] { "refused", "failed", "interrupted", "undo", "completed" })
    await SwitchSource(outcome);

async Task SwitchSource(string outcome)
{
    var temp = Directory.CreateTempSubdirectory();
    var session = new DirectSession(1);
    try
    {
        var journal = new DownloadJournal(Path.Combine(temp.FullName, "q"), Path.Combine(temp.FullName, "Music"),
            Path.Combine(temp.FullName, "Downloads"));
        const string track = @"Music\Album\01 - First.flac", second = @"Music\Album\02 - Next.flac";
        var old = journal.Open("first", track, false, 1000L, true, "flac_16");
        var next = journal.Open("second", track, false, 1000L, true, "flac_16");
        var later = journal.Open("first", second, false, 1000L, true, "flac_16");
        var q = AlbumQueue.Load(journal, journal.Root);
        q.Append([old, later], "disconnect");
        q.Set(q.Next()!, AlbumQueue.States.Active);
        var key = (string)q.Active!["key"]!;
        byte[] prefix = [1, 3, 5, 7];
        var alternative = Enumerable.Repeat((byte)42, 1000).ToArray();
        string? published = null;
        System.IO.File.WriteAllBytes(old.Partial, prefix);
        session.OpenForTest(journal, "disconnect"); // relaunch with saved bytes
        var waiting = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var switched = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var calls = new List<string>();
        session.FetchForTest = async (file, entry, ct) =>
        {
            var peer = (string)file["username"]!;
            calls.Add(peer);
            if (calls.Count == 1)
            {
                waiting.SetResult();
                await Task.Delay(Timeout.Infinite, ct);
            }
            if (peer == "second")
            {
                Check(entry.Bytes == 0 && entry.Partial != old.Partial && old.Bytes == prefix.Length,
                    $"The {outcome} alternative gets its own empty receipt");
                System.IO.File.WriteAllBytes(entry.Partial, [9, 8]);
                if (outcome == "undo")
                {
                    switched.SetResult();
                    await Task.Delay(Timeout.Infinite, ct);
                }
                if (outcome == "completed")
                {
                    System.IO.File.WriteAllBytes(entry.Partial, alternative);
                    published = entry.Publish();
                }
                return (outcome, outcome == "completed" ? null : "Peer unavailable");
            }
            return ("completed", null);
        };

        JsonElement Args(object o) => JsonDocument.Parse(JsonSerializer.Serialize(o, Ctx.Default.Object)).RootElement;
        JsonNode Setup(string method, string args = "{}") => session.Command("setup", Args(new Dictionary<string, object?> { ["method"] = method, ["args"] = args }))!;
        string Offer(string name) => new JsonObject { ["key"] = key, ["file"] = new JsonObject {
            ["username"] = name, ["filename"] = track, ["size"] = 1000L, ["musicFile"] = true, ["requestedTier"] = "flac_16",
        }}.ToJsonString();
        Setup("queueResume");
        await waiting.Task.WaitAsync(TimeSpan.FromSeconds(5));
        var blocked = AlbumQueue.FileIn(journal.Root) + ".new";
        Directory.CreateDirectory(blocked);
        try { Setup("queueReplace", Offer("second")); throw new Exception("Write unexpectedly succeeded"); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) {}
        Directory.Delete(blocked);
        Check((string)Setup("queueStatus")["items"]![0]!["queueState"]! == "active" && old.Bytes == prefix.Length && calls.Count == 1,
            "A failed queue write leaves the old socket, slot and partial intact");
        Setup("queueReplace", Offer("second"));
        if (outcome == "undo")
        {
            await switched.Task.WaitAsync(TimeSpan.FromSeconds(5));
            var inProgress = AlbumQueue.Load(journal, journal.Root, persist: false);
            Check(inProgress.IsReserved(key) && inProgress.Next()!["saved"] != null,
                "A relaunch during a replacement retains the original without appending another track");
            Setup("queueCancel", new JsonObject { ["key"] = Path.GetFileNameWithoutExtension(next.Metadata), ["by"] = "restore" }.ToJsonString());
            for (var i = 0; i < 200 && System.IO.File.Exists(next.Partial); i++) await Task.Delay(20);
        }
        for (var i = 0; i < 200 && (string)Setup("queueStatus")["state"]! == "running"; i++) await Task.Delay(20);
        var result = Setup("queueStatus");
        var row = result["items"]![0]!;
        var completed = outcome == "completed";
        Check((string)result["state"]! == (completed ? "finished" : "paused")
            && (string)row["username"]! == (completed ? "second" : "first") && (int)row["batch"]! == 1
            && (string)row["requestedTier"]! == "flac_16"
            && (string)result["items"]![1]!["filename"]! == second && result["items"]!.AsArray().Count == 2
            && string.Join(",", calls) == (completed ? "first,second,first" : "first,second"),
            $"Switch {outcome} keeps the album order and does not retry in the background");
        var restored = AlbumQueue.Load(journal, journal.Root);
        if (!completed)
        {
            Check(System.IO.File.ReadAllBytes(old.Partial).SequenceEqual(prefix) && !System.IO.File.Exists(next.Partial)
                && (string)restored.Next()!["key"]! == key && restored.Next()!["triedPeers"]!.AsArray().Count == 2,
                $"After {outcome} the original can resume from the same bytes after relaunch");
            Setup("queueResume");
            for (var i = 0; i < 200 && (string)Setup("queueStatus")["state"]! == "running"; i++) await Task.Delay(20);
            Check(string.Join(",", calls) == "first,second,first,first", "Only explicit Resume continues the original and album");
        }
        else Check(!System.IO.File.Exists(old.Partial) && published != null
            && System.IO.File.ReadAllBytes(published).SequenceEqual(alternative),
            "Only success releases the saved partial, and the saved file contains only the new peer's bytes");
    }
    finally { await session.Stop(); temp.Delete(true); }
}

Console.WriteLine(failures == 0 ? "ALL PASS" : $"{failures} FAILED");
return failures == 0 ? 0 : 1;

// The second receipt is unreadable, so preparing it throws a JSON error
// that the worker does not expect. Before, the worker died and the queue
// stayed "running" with every remaining track "waiting" forever.
static async Task<string?> DeadWorker()
{
    var temp = Directory.CreateTempSubdirectory();
    try
    {
        var journal = new DownloadJournal(Path.Combine(temp.FullName, "q"), Path.Combine(temp.FullName, "Music"),
            Path.Combine(temp.FullName, "Downloads"));
        var session = new DirectSession(1);
        session.OpenForTest(journal, "disconnect");
        var first = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var release = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var fetched = new List<string>();
        session.FetchForTest = async (file, entry, ct) =>
        {
            lock (fetched) fetched.Add((string)file["filename"]!);
            if (fetched.Count == 1) { first.TrySetResult(); await release.Task; }
            return ("completed", null);
        };
        JsonElement Args(object o) => JsonDocument.Parse(JsonSerializer.Serialize(o, Ctx.Default.Object)).RootElement;
        JsonNode Setup(string method) => session.Command("setup", Args(new Dictionary<string, object?> { ["method"] = method, ["args"] = "{}" }))!;
        object File(string n) => new Dictionary<string, object?> { ["username"] = "AlbumPeer",
            ["filename"] = $@"Music\Album\{n} - Track.flac", ["size"] = 1000L, ["latin1Filename"] = false, ["musicFile"] = true };
        session.Command("queueAdd", Args(new Dictionary<string, object?> { ["files"] = new List<object?> { File("01"), File("02"), File("03") } }));
        await first.Task.WaitAsync(TimeSpan.FromSeconds(5));
        var second = Setup("queueStatus")["items"]!.AsArray()[1]!;
        var receipt = Path.Combine(journal.Root, (string)second["key"]! + ".json");
        System.IO.File.WriteAllText(receipt, "{ not json");
        release.SetResult();
        JsonNode status = Setup("queueStatus");
        for (var i = 0; i < 100 && (string)status["state"]! == "running"; i++)
        {
            await Task.Delay(20);
            status = Setup("queueStatus");
        }
        if ((string)status["state"]! != "paused" || (string?)status["pause"]?["reason"] != "engineError")
            return $"state {status["state"]} pause {status["pause"]?.ToJsonString()} worker {status["worker"]}";
        if ((bool?)status["worker"] != false) return "a paused queue still claims a worker";
        System.IO.File.Delete(receipt);
        Setup("queueResume");
        for (var i = 0; i < 100 && (string)Setup("queueStatus")["state"]! != "finished"; i++) await Task.Delay(20);
        var end = Setup("queueStatus");
        var states = string.Join(",", end["items"]!.AsArray().Select(r => (string)r!["queueState"]!));
        await session.Stop();
        return states == "completed,completed,completed" ? null : $"after Resume: {end["state"]} {states}";
    }
    finally { temp.Delete(true); }
}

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
