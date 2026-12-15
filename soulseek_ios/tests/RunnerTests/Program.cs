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
