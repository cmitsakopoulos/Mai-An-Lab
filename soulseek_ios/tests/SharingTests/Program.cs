using System.Text.Json;
using System.Text.Json.Nodes;
using MaiAn.SoulseekEngine;
using Soulseek;
using Directory = System.IO.Directory;
using File = System.IO.File;

// iPhone sharing against a disposable loopback Soulfind and an independent
// Soulseek.NET peer. Generated audio only; never a hostname or real account.
int port = int.Parse(args[0]);
using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(150));
var ct = timeout.Token;
var root = Directory.CreateTempSubdirectory("iphone-sharing-").FullName;
const string user = "iphonesharer", peer = "sharepeer";
var passed = new List<string>();
void Pass(string what) { passed.Add(what); Console.WriteLine($"PASS {what}"); }
void Check(bool ok, string what) { if (!ok) throw new Exception($"FAIL {what}"); }

// A valid 16-bit mono PCM WAV with a deterministic, file-specific body.
byte[] Wav(int seconds, int seed)
{
    const int rate = 8000;
    var data = new byte[rate * 2 * seconds];
    var rng = new Random(seed);
    rng.NextBytes(data);
    using var ms = new MemoryStream();
    using var w = new BinaryWriter(ms);
    w.Write("RIFF"u8); w.Write(36 + data.Length); w.Write("WAVE"u8);
    w.Write("fmt "u8); w.Write(16); w.Write((short)1); w.Write((short)1); w.Write(rate); w.Write(rate * 2);
    w.Write((short)2); w.Write((short)16); w.Write("data"u8); w.Write(data.Length); w.Write(data);
    w.Flush();
    return ms.ToArray();
}

var share = Directory.CreateDirectory(Path.Combine(root, "Music")).FullName;
var album = Directory.CreateDirectory(Path.Combine(share, "Synthetic Artist", "Generated Album")).FullName;
string Put(string name, byte[] bytes) { var p = Path.Combine(album, name); File.WriteAllBytes(p, bytes); return p; }
var a = Put("01 - Alpha.wav", Wav(1, 1));
var b = Put("02 - Beta.wav", Wav(1, 2));
var slow = Put("03 - Long.wav", Wav(240, 3));      // ~3.8 MB, read slowly by the peer
var queued = Put("04 - Queued.wav", Wav(120, 4));  // ~1.9 MB
var later = Put("05 - Later.wav", Wav(1, 5));      // added after opt-in
var outside = Path.Combine(root, "outside.wav");
File.WriteAllBytes(outside, Wav(1, 6));
var link = Path.Combine(album, "06 - Link.wav");
File.CreateSymbolicLink(link, outside);
string V(string path) => @"@@maian\Music\Synthetic Artist\Generated Album\" + Path.GetFileName(path);

var direct = new DirectSession(1);
JsonElement Arg(object o) => JsonSerializer.SerializeToElement(o);
JsonNode? Call(string name, object data)
{
    var result = direct.Command("setup", Arg(new { method = name, args = JsonSerializer.Serialize(data) }));
    if (result?["error"] is {} e) throw new Exception(e.ToString());
    return result;
}
object Entry(string path) => new { virtualPath = V(path), path, size = new FileInfo(path).Length };
void Share(params string[] paths) =>
    Call("setShares", new { part = 0, parts = 1, root = share, files = paths.Select(Entry).ToArray() });
var uploadEvents = new List<JsonNode>();
async Task<JsonNode> Upload(string file, Func<JsonNode, bool> done)
{
    while (true)
    {
        var batch = (JsonArray)direct.Command("poll", Arg(new {}))!;
        foreach (var e in batch)
        {
            if (e?["type"]?.GetValue<string>() != "upload") continue;
            var json = e["json"] is JsonValue text ? JsonNode.Parse(text.GetValue<string>())! : e["json"]!.DeepClone();
            uploadEvents.Add(json);
        }
        var hit = uploadEvents.LastOrDefault(u => u["filename"]!.GetValue<string>() == V(file) && done(u));
        if (hit != null) return hit;
        await Task.Delay(30, ct);
    }
}
bool Terminal(JsonNode u) => u["state"]!.GetValue<string>() is "completed" or "cancelled" or "failed";

using var remote = new SoulseekClient(7602, new SoulseekClientOptions(enableDistributedNetwork: false,
    listenIPAddress: System.Net.IPAddress.Loopback, listenPort: port + 1));
async Task<List<(string Name, long Size)>> BrowseNames()
{
    var r = await remote.BrowseAsync(user, cancellationToken: ct);
    return r.Directories.SelectMany(d => d.Files.Select(f => ($"{d.Name}\\{f.Filename}", f.Size))).OrderBy(x => x.Item1).ToList();
}
async Task<byte[]> Fetch(string path, Stream? sink = null)
{
    var output = sink ?? new MemoryStream();
    await remote.DownloadAsync(user, V(path), () => Task.FromResult(output), size: new FileInfo(path).Length,
        options: new TransferOptions(disposeOutputStreamOnCompletion: false), cancellationToken: ct);
    return ((MemoryStream)output).ToArray();
}
async Task<bool> Refused(string virtualPath, long size)
{
    try
    {
        using var output = new MemoryStream();
        using var quick = CancellationTokenSource.CreateLinkedTokenSource(ct);
        quick.CancelAfter(TimeSpan.FromSeconds(15));
        await remote.DownloadAsync(user, virtualPath, () => Task.FromResult<Stream>(output), size: size,
            options: new TransferOptions(disposeOutputStreamOnCompletion: false), cancellationToken: quick.Token);
        return false;
    }
    catch (Exception e) when (e is TransferRejectedException or TransferException or OperationCanceledException or SoulseekClientException)
    {
        return true;
    }
}
DirectSession? second = null;
try
{
    await remote.ConnectAsync("127.0.0.1", port, peer, "local-test", ct);
    // Initial explicit selection: two of the album's tracks.
    Share(a, b);
    Call("setClientVersion", new { version = 7602 });
    Call("setUploadLimits", new { wifi = 1, cellular = 1 });
    object ConnectArgs(int listen) => new { fixtureHost = "127.0.0.1", fixturePort = port, listenPort = listen,
        username = user, password = "local-test", music = share, downloadsRoot = Path.Combine(root, "Downloads"),
        queueRoot = Path.Combine(root, "queue") };
    direct.Command("connect", Arg(ConnectArgs(port + 2)));

    var status = Call("shareStatus", new {})!;
    Check(status["files"]!.GetValue<int>() == 2 && status["bytes"]!.GetValue<long>() == new FileInfo(a).Length + new FileInfo(b).Length,
        "shareStatus counts the two selected files and their exact bytes");
    Pass("shareStatus reports 2 files and exact total size");

    var seen = await BrowseNames();
    Check(seen.Count == 2 && seen[0].Size == new FileInfo(a).Length && seen[1].Size == new FileInfo(b).Length,
        $"peer browse sees only the selection ({seen.Count})");
    Pass("peer browse lists exactly the selected files with exact sizes");

    Check((await Fetch(a)).SequenceEqual(File.ReadAllBytes(a)), "byte-exact transfer of a selected file");
    var done = await Upload(a, Terminal);
    Check(done["state"]!.GetValue<string>() == "completed" && done["bytes"]!.GetValue<long>() == new FileInfo(a).Length,
        "upload event reports completed with all bytes");
    Pass("byte-exact upload of a selected file, with completed upload event");

    Check(await Refused(V(queued), new FileInfo(queued).Length), "unselected file in the same folder is refused");
    Check(await Refused(@"@@maian\outside.wav", new FileInfo(outside).Length), "file outside the root is refused");
    Check(await Refused(@"@@maian\Music\..\outside.wav", new FileInfo(outside).Length), "traversal name is refused");
    Pass("denials for an unselected sibling, an outside file and a traversal name");

    // The engine itself refuses an index entry outside the root.
    try { Call("setShares", new { part = 0, parts = 1, root = share, files = new[] { new { virtualPath = @"@@maian\x\outside.wav", path = outside, size = new FileInfo(outside).Length } } }); throw new Exception("FAIL outside entry accepted"); }
    catch (Exception e) when (!e.Message.StartsWith("FAIL")) { }
    Check(Call("shareStatus", new {})!["files"]!.GetValue<int>() == 2, "a refused list leaves the previous share");
    Pass("an index entry outside the share root is rejected; previous share kept");

    // A symlink listed inside the root is never offered or served.
    Share(a, b, link);
    seen = await BrowseNames();
    Check(seen.Count == 2 && seen.All(s => !s.Name.EndsWith("06 - Link.wav")), "symlink is not browsable");
    Check(await Refused(V(link), new FileInfo(outside).Length), "symlink download refused");
    Pass("a symlink inside the root is neither browsable nor downloadable");

    // Opt-in grows the scope: existing and new tracks.
    Share(a, b, slow, queued, later);
    seen = await BrowseNames();
    Check(seen.Count == 5, $"opt-in expands the browse to 5 files ({seen.Count})");
    Check((await Fetch(later)).SequenceEqual(File.ReadAllBytes(later)), "newly added track transfers byte-exact");
    await Upload(later, Terminal);
    status = Call("shareStatus", new {})!;
    Check(status["files"]!.GetValue<int>() == 5 &&
          status["bytes"]!.GetValue<long>() == new[] { a, b, slow, queued, later }.Sum(p => new FileInfo(p).Length),
        "shareStatus follows the larger scope exactly");
    Pass("expanded scope: 5 files browsable, new track byte-exact, status count and size exact");

    // A deleted file disappears from browse and is refused, before any rescan.
    var bBytes = File.ReadAllBytes(b);
    File.Delete(b);
    seen = await BrowseNames();
    Check(seen.Count == 4 && seen.All(s => !s.Name.EndsWith("02 - Beta.wav")), "deleted file left the browse");
    Check(await Refused(V(b), bBytes.Length), "deleted file refused");
    File.WriteAllBytes(b, bBytes);
    Pass("a deleted file is dropped from browse and refused before a rescan");

    // Revoke one queued upload while another is in flight (one slot).
    var slowSink = new SlowSink(25);
    var slowRun = Fetch(slow, slowSink);
    await Upload(slow, u => u["state"]!.GetValue<string>() == "transferring");
    var queuedRun = Fetch(queued);
    await Upload(queued, u => u["state"]!.GetValue<string>() == "queued");
    Share(a, b, slow, later); // queued track revoked
    var revokedQueued = await Upload(queued, Terminal);
    Check(revokedQueued["state"]!.GetValue<string>() == "cancelled" && revokedQueued["reason"]?.GetValue<string>() == "revoked",
        "revoking a queued upload cancels it with reason revoked");
    try { await queuedRun; throw new Exception("FAIL queued transfer completed after revocation"); }
    catch (Exception e) when (!e.Message.StartsWith("FAIL")) { }
    Pass("a queued upload is cancelled when its file leaves the share (reason revoked)");

    // Stop sharing: the in-flight upload stops, browse is empty.
    var before = slowSink.Length;
    Call("setShares", new { part = 0, parts = 1, root = share, files = Array.Empty<object>() });
    var revokedActive = await Upload(slow, Terminal);
    Check(revokedActive["state"]!.GetValue<string>() == "cancelled" && revokedActive["reason"]?.GetValue<string>() == "revoked",
        "stop sharing cancels the active upload with reason revoked");
    Check(revokedActive["bytes"]!.GetValue<long>() < new FileInfo(slow).Length, "active upload stopped before completion");
    try { await slowRun; throw new Exception("FAIL active transfer completed after revocation"); }
    catch (Exception e) when (!e.Message.StartsWith("FAIL")) { }
    Check((await BrowseNames()).Count == 0, "browse empty after stop sharing");
    Check(await Refused(V(a), new FileInfo(a).Length), "previously shared file refused after stop sharing");
    Check(Call("shareStatus", new {})!["files"]!.GetValue<int>() == 0, "shareStatus 0 after stop");
    Pass($"stop sharing cancels the active upload mid-transfer (peer had {before} bytes), empties browse and refuses files");

    // Restart: a new engine session with a fresh explicit selection.
    await direct.Stop();
    second = new DirectSession(1);
    direct = second;
    Share(b);
    Call("setClientVersion", new { version = 7602 });
    Call("setUploadLimits", new { wifi = 1, cellular = 1 });
    await Task.Delay(1500, ct);
    direct.Command("connect", Arg(ConnectArgs(port + 3)));
    seen = await BrowseNames();
    Check(seen.Count == 1 && seen[0].Name.EndsWith("02 - Beta.wav"), "after restart only the new selection is visible");
    Check((await Fetch(b)).SequenceEqual(File.ReadAllBytes(b)), "byte-exact after restart");
    Check(await Refused(V(a), new FileInfo(a).Length), "old selection refused after restart");
    Pass("restart: only the new selection is browsable and transferable");

    Console.WriteLine($"SharingTests: {passed.Count} checks passed.");
}
finally
{
    await direct.Stop();
    Directory.Delete(root, true);
}

/// The peer's sink: slow enough to keep an upload in flight.
sealed class SlowSink(int delayMs) : MemoryStream
{
    public override async Task WriteAsync(byte[] buffer, int offset, int count, CancellationToken token)
    {
        await Task.Delay(delayMs, token);
        await base.WriteAsync(buffer, offset, count, token);
    }
    public override async ValueTask WriteAsync(ReadOnlyMemory<byte> buffer, CancellationToken token = default)
    {
        await Task.Delay(delayMs, token);
        await base.WriteAsync(buffer, token);
    }
    public override void Write(byte[] buffer, int offset, int count) { Thread.Sleep(delayMs); base.Write(buffer, offset, count); }
}
