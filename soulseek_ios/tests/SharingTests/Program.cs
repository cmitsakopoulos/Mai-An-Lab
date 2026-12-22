using System.Security.Cryptography;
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
async Task<byte[]> Fetch(string path, Stream? sink = null, long offset = 0)
{
    var output = sink ?? new MemoryStream();
    await remote.DownloadAsync(user, V(path), () => Task.FromResult(output), size: new FileInfo(path).Length, startOffset: offset,
        options: new TransferOptions(disposeOutputStreamOnCompletion: false), cancellationToken: ct);
    return ((MemoryStream)output).ToArray();
}
async Task<bool> Refused(string virtualPath, long size)
{
    using var output = new MemoryStream();
    try
    {
        using var quick = CancellationTokenSource.CreateLinkedTokenSource(ct);
        quick.CancelAfter(TimeSpan.FromSeconds(15));
        await remote.DownloadAsync(user, virtualPath, () => Task.FromResult<Stream>(output), size: size,
            options: new TransferOptions(disposeOutputStreamOnCompletion: false), cancellationToken: quick.Token);
        return false;
    }
    catch (TransferRejectedException)
    {
        return output.Length == 0;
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

    // ── Content-identity pinning: equal-length A -> B replacement tests ──
    var bytesA = Wav(1, 701);
    var bytesB = Wav(1, 702);
    Check(bytesA.Length == bytesB.Length && !bytesA.SequenceEqual(bytesB), "A and B have equal length and distinct bytes");
    var pinPath = Path.Combine(album, "07 - PinnedTrack.wav");
    var fixedMtime = new DateTime(2026, 1, 1, 12, 0, 0, DateTimeKind.Utc);
    void WriteWithMtime(string p, byte[] data)
    {
        File.WriteAllBytes(p, data);
        File.SetLastWriteTimeUtc(p, fixedMtime);
    }
    void AtomicReplaceWithMtime(string target, byte[] data)
    {
        var staged = Path.Combine(root, $"staged-{Guid.NewGuid():N}.wav");
        WriteWithMtime(staged, data);
        File.Move(staged, target, overwrite: true);
    }
    void InPlaceRewriteWithMtime(string target, byte[] data)
    {
        using (var fs = new FileStream(target, FileMode.Open, FileAccess.Write, FileShare.None))
        {
            fs.Write(data, 0, data.Length);
            fs.Flush(true);
        }
        File.SetLastWriteTimeUtc(target, fixedMtime);
    }
    string HexSha256(byte[] data) => Convert.ToHexString(SHA256.HashData(data)).ToLowerInvariant();
    object PinnedEntry(string path, string sha256Hex)
    {
        var fi = new FileInfo(path);
        return new
        {
            virtualPath = V(path),
            path,
            size = fi.Length,
            sha256 = sha256Hex,
        };
    }
    async Task<bool> SearchHits(string queryText, string fileNameSuffix)
    {
        var (_, responses) = await remote.SearchAsync(SearchQuery.FromText(queryText),
            options: new SearchOptions(searchTimeout: 1500), cancellationToken: ct);
        return responses.SelectMany(r => r.Files).Any(f => f.Filename.EndsWith(fileNameSuffix));
    }

    var shaA = HexSha256(bytesA);
    var shaB = HexSha256(bytesB);
    // Restart: a new engine session with a fresh explicit selection.
    await direct.Stop();
    second = new DirectSession(1);
    direct = second;
    // Simulate a stale pre-login list approved for A while B is on disk.
    WriteWithMtime(pinPath, bytesB);
    Call("setReviewedShares", new { part = 0, parts = 2, root = share, files = new[] { PinnedEntry(pinPath, shaA) } });
    Call("setShares", new { part = 1, parts = 2, root = share, files = new[] { Entry(b) } });
    Call("setClientVersion", new { version = 7602 });
    Call("setUploadLimits", new { wifi = 1, cellular = 1 });
    await Task.Delay(1500, ct);
    direct.Command("connect", Arg(ConnectArgs(port + 3)));
    seen = await BrowseNames();
    Check(seen.Count == 1 && seen[0].Name.EndsWith("02 - Beta.wav"), "after restart only the new selection is visible");
    Check((await Fetch(b)).SequenceEqual(File.ReadAllBytes(b)), "byte-exact after restart");
    Check(await Refused(V(a), new FileInfo(a).Length), "old selection refused after restart");
    Check(await Refused(V(pinPath), bytesB.Length), "cold stale A pin refuses B on restart");
    Pass("restart: new selection transfers, stale A pin in multipart setup hides and refuses B");

    WriteWithMtime(pinPath, bytesA);
    Call("setReviewedShares", new { part = 0, parts = 1, root = share, files = new[] { Entry(slow), PinnedEntry(pinPath, shaA) } });

    // Control: unchanged pinned A is browsable, searchable, and transfers byte-exact.
    uploadEvents.Clear();
    seen = await BrowseNames();
    Check(seen.Any(s => s.Name.EndsWith("07 - PinnedTrack.wav")), "unchanged pinned A is browsable");
    Check(await SearchHits("PinnedTrack", "07 - PinnedTrack.wav"), "unchanged pinned A hits search");
    Check((await Fetch(pinPath)).SequenceEqual(bytesA), "unchanged pinned A transfers byte-exact");
    await Upload(pinPath, Terminal);
    uploadEvents.Clear();
    using var partial = new MemoryStream();
    partial.Write(bytesA, 0, 1001);
    Check((await Fetch(pinPath, partial, offset: 1001)).SequenceEqual(bytesA), "resumed A returns its exact suffix");
    await Upload(pinPath, Terminal);
    Pass("unchanged A is browsable, searchable and transfers byte-exact, including resume at byte 1001");

    // Malformed sha256 in setShares is rejected without disturbing current shares.
    try
    {
        Call("setReviewedShares", new { part = 0, parts = 1, root = share, files = new[] { new { virtualPath = V(pinPath), path = pinPath, size = bytesA.Length, sha256 = "not-valid-hex" } } });
        throw new Exception("FAIL malformed sha256 accepted");
    }
    catch (Exception e) when (!e.Message.StartsWith("FAIL")) { }
    Check(Call("shareStatus", new {})!["files"]!.GetValue<int>() == 2, "rejected malformed digest keeps previous shares");

    async Task<bool> FolderListsTrack()
    {
        var directory = V(pinPath)[..V(pinPath).LastIndexOf('\\')];
        var folders = await remote.GetDirectoryContentsAsync(user, directory, cancellationToken: ct);
        return folders.SelectMany(d => d.Files).Any(f => f.Filename.EndsWith(Path.GetFileName(pinPath)));
    }
    Check(await FolderListsTrack(), "folder shows A");
    foreach (var (kind, replace) in new (string, Action<string, byte[]>)[] {
        ("atomic rename", AtomicReplaceWithMtime), ("in-place rewrite", InPlaceRewriteWithMtime)
    })
    {
        // Warm cached A. Preserve both size and modification time on B.
        WriteWithMtime(pinPath, bytesA);
        Check((await BrowseNames()).Any(x => x.Name == V(pinPath)), "restored A visible");
        replace(pinPath, bytesB);
        Check(File.GetLastWriteTimeUtc(pinPath) == fixedMtime, $"{kind} preserved mtime");
        Check((await BrowseNames()).All(x => x.Name != V(pinPath)), $"{kind} hidden on browse");
        Check(!await FolderListsTrack(), $"{kind} hidden in directory");
        Check(!await SearchHits("PinnedTrack", "07 - PinnedTrack.wav"), $"{kind} hidden in search");
        Check(await Refused(V(pinPath), bytesB.Length), $"{kind} direct request explicitly refused");
        Check(Call("shareStatus", new {})!["files"]!.GetValue<int>() == 1, $"{kind} absent from status");
        Pass($"{kind} A->B with preserved mtime: browse, directory, search, direct rejection and status before rescan");

        // Queue behind a slow real upload. No browse or rescan intervenes.
        WriteWithMtime(pinPath, bytesA);
        uploadEvents.Clear();
        var busyRun = Fetch(slow, new SlowSink(25));
        var busy = await Upload(slow, u => u["state"]!.GetValue<string>() == "transferring");
        using var sink = new MemoryStream();
        var waiting = Fetch(pinPath, sink);
        await Upload(pinPath, u => u["state"]!.GetValue<string>() == "queued");
        replace(pinPath, bytesB);
        Check(File.GetLastWriteTimeUtc(pinPath) == fixedMtime, "queued replacement preserved mtime");
        Call("cancelUpload", new { id = busy["id"]!.GetValue<int>() });
        try { await busyRun; } catch (SoulseekClientException) { }
        var result = await Upload(pinPath, Terminal);
        Check(result["state"]!.GetValue<string>() == "cancelled" && result["reason"]?.GetValue<string>() == "revoked",
            $"queued {kind} revoked at open");
        try { await waiting; throw new Exception($"FAIL queued {kind} completed"); }
        catch (SoulseekClientException) { }
        Check(sink.Length == 0 && result["bytes"]!.GetValue<long>() == 0, "no queued replacement bytes");
        Pass($"queued {kind} A->B: revoked at point of use, 0 bytes sent and received");
    }

    // Control: deliberately reviewing and pinning B makes B browsable, searchable and transferable byte-exact.
    uploadEvents.Clear();
    Call("setReviewedShares", new { part = 0, parts = 1, root = share, files = new[] { Entry(slow), PinnedEntry(pinPath, shaB) } });
    seen = await BrowseNames();
    Check(seen.Any(s => s.Name.EndsWith("07 - PinnedTrack.wav")), "deliberately reviewed B is browsable");
    Check(await SearchHits("PinnedTrack", "07 - PinnedTrack.wav"), "deliberately reviewed B hits search");
    Check((await Fetch(pinPath)).SequenceEqual(bytesB), "deliberately reviewed B transfers byte-exact");
    await Upload(pinPath, Terminal);
    Pass("deliberately reviewing B pins sha256(B) and makes B browsable, searchable and transferable byte-exact");

    // Changing live bytes cannot splice B into an already verified upload.
    var longA = Wav(240, 3);
    var longB = Wav(240, 4);
    WriteWithMtime(slow, longA);
    void ShareLong(byte[] reviewed) => Call("setReviewedShares", new { part = 0, parts = 1, root = share,
        files = new[] { PinnedEntry(slow, HexSha256(reviewed)) } });
    ShareLong(longA);
    uploadEvents.Clear();
    var active = Fetch(slow, new SlowSink(5));
    await Upload(slow, u => u["state"]!.GetValue<string>() == "transferring");
    InPlaceRewriteWithMtime(slow, longB);
    Check((await BrowseNames()).Count == 0, "new requests cannot see B while A is sending");
    Check((await active).SequenceEqual(longA), "in-flight A cannot be spliced with B");
    await Upload(slow, Terminal);
    Pass("live in-place rewrite: peer received only the approved 3,840,044 bytes of A");

    ShareLong(longB);
    uploadEvents.Clear();
    var stopSink = new SlowSink(25);
    var stopRun = Fetch(slow, stopSink);
    await Upload(slow, u => u["state"]!.GetValue<string>() == "transferring");
    ShareLong(longA); // same path and length, changed grant
    var stopped = await Upload(slow, Terminal);
    Check(stopped["state"]!.GetValue<string>() == "cancelled" && stopped["reason"]?.GetValue<string>() == "revoked",
        "replacing a pin cancels active upload");
    try { await stopRun; throw new Exception("FAIL revoked snapshot completed"); }
    catch (SoulseekClientException) { }
    Check(stopSink.Length < longB.Length, "active cancellation reached peer");
    Pass($"replacing a grant cancels the live snapshot upload, peer stopped at {stopSink.Length} bytes");

    Share(pinPath);
    AtomicReplaceWithMtime(pinPath, bytesA);
    Check((await Fetch(pinPath)).SequenceEqual(bytesA), "explicit unpinned folder remains dynamic");
    Pass("dynamic folder continues serving intentionally replaced content");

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
