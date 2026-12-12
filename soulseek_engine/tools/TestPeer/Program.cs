// A Soulseek peer for testing Mai-An's engine against a local Soulfind.
//
//   share:  log in, share a folder, answer searches, serve downloads
//     dotnet run --project tools/TestPeer -- share --server 127.0.0.1:2242 \
//         --user peer1 --pass test --listen 50001 --dir ~/Developer/soulseek_test_share
//
//   search: log in, search, print what comes back; optionally download the
//           first hit into a folder
//     dotnet run --project tools/TestPeer -- search --server 127.0.0.1:2242 \
//         --user probe --pass test --listen 50002 --query "sine tone" [--download /tmp/out]
//
//   browse: log in, browse another user's share (the phone's, for M3)
//     … browse --user probe --pass test --listen 50002 --target oogabooga420
//
//   probe:  log in, ask another user for files it must refuse (names not
//           on its share list: traversal, absolute paths, other case);
//           exit code = how many were not refused
//     … probe --user probe --pass test --listen 50002 --target oogabooga420 \
//         [--known "@@maian\Artist\Album\01 - One.flac"]
//
//   chat:   log in, message another user (the phone, for M4), join a room
//           and say something there; print every message and room line
//           until Ctrl+C. Replies to each private message with "echo: …".
//     … chat --user probe --pass test --listen 50002 --target oogabooga420 \
//         [--room maian-test] [--say "hello from the Mac"]
//
// Never point it at the official network: it refuses slsknet.org, as the
// engine does (src/ServerConfig.cs).

using System.Net;
using Directory = System.IO.Directory;
using Soulseek;
using SFile = Soulseek.File;

var mode = args.FirstOrDefault();
string? Arg(string name)
{
    var i = Array.IndexOf(args, name);
    return i >= 0 && i + 1 < args.Length ? args[i + 1] : null;
}

if (mode is not ("share" or "search" or "browse" or "probe" or "chat") || Arg("--server") is not string server)
{
    Console.Error.WriteLine("usage: TestPeer share|search|browse|probe|chat --server host:port --user U --pass P --listen PORT [--dir D] [--query Q] [--download D] [--target U] [--known NAME]");
    return 2;
}
var colon = server.LastIndexOf(':');
var host = server[..colon].ToLowerInvariant();
var port = int.Parse(server[(colon + 1)..]);
if (host.EndsWith("slsknet.org") || host.EndsWith("slsk.org"))
{
    Console.Error.WriteLine("Refusing the official Soulseek network: this tool is for Soulfind only.");
    return 2;
}
var user = Arg("--user") ?? "peer1";
var pass = Arg("--pass") ?? "test";
var listen = int.Parse(Arg("--listen") ?? "50001");

// ── The share ─────────────────────────────────────────────────────────────
var audio = new HashSet<string>(StringComparer.OrdinalIgnoreCase) { ".flac", ".mp3", ".m4a", ".ogg", ".opus", ".wav" };
var shared = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase); // virtual → local
if (mode == "share")
{
    var dir = Path.GetFullPath((Arg("--dir") ?? ".").Replace("~", Environment.GetFolderPath(Environment.SpecialFolder.UserProfile)));
    foreach (var f in Directory.EnumerateFiles(dir, "*", SearchOption.AllDirectories))
    {
        if (!args.Contains("--all-files") && !audio.Contains(Path.GetExtension(f))) continue;
        var rel = Path.GetRelativePath(dir, f).Replace('/', '\\');
        shared[$"@@testshare\\{rel}"] = f;
    }
    Console.WriteLine($"sharing {shared.Count} files from {dir}");
}

SoulseekClient? client = null;

Task<SearchResponse?> Respond(string from, int token, SearchQuery q)
{
    var terms = q.Terms.Select(t => t.ToLowerInvariant()).ToList();
    var excl = q.Exclusions.Select(t => t.ToLowerInvariant()).ToList();
    var hits = shared.Keys
        .Where(v =>
        {
            var l = v.ToLowerInvariant();
            return terms.All(l.Contains) && !excl.Any(l.Contains);
        })
        .Take(100)
        .Select(v => new SFile(1, v, new FileInfo(shared[v]).Length, Path.GetExtension(v).TrimStart('.')))
        .ToList();
    if (hits.Count == 0) return Task.FromResult<SearchResponse?>(null);
    Console.WriteLine($"search from {from}: \"{q.SearchText}\" → {hits.Count} files");
    return Task.FromResult<SearchResponse?>(new SearchResponse(user, token, true, 1_000_000, 0, hits));
}

Task Enqueue(string from, IPEndPoint ep, string filename)
{
    if (!shared.TryGetValue(filename, out var local))
        throw new DownloadEnqueueException("File not shared.");
    Console.WriteLine($"{from} wants {filename}");
    _ = Task.Run(async () =>
    {
        try
        {
            await client!.UploadAsync(from, filename, local);
            Console.WriteLine($"sent {filename} to {from}");
        }
        catch (Exception e)
        {
            Console.WriteLine($"upload to {from} failed: {e.Message}");
        }
    });
    return Task.CompletedTask;
}

// In the disposable Companion fixture, reach the engine only through its
// WireGuard-forwarded listening port. Other TestPeer modes keep their defaults.
var labKey = Environment.GetEnvironmentVariable("MAIAN_TUNNEL_KEY");
var labPeer = labKey == null ? null : new ConnectionOptions(
    proxyOptions: new ProxyOptions("127.0.0.1", 47368, "fixture", labKey));
var options = new SoulseekClientOptions(
    listenIPAddress: labPeer == null ? null : IPAddress.Loopback,
    peerConnectionOptions: labPeer, transferConnectionOptions: labPeer,
    enableListener: true,
    listenPort: listen,
    enableDistributedNetwork: false,
    searchResponseResolver: mode == "share" ? Respond : null,
    browseResponseResolver: mode == "share" ? (_, _) => Task.FromResult(new BrowseResponse(shared.GroupBy(
        kv => kv.Key[..kv.Key.LastIndexOf('\\')]).Select(g => new Soulseek.Directory(g.Key,
            g.Select(kv => new SFile(1, Path.GetFileName(kv.Value), new FileInfo(kv.Value).Length, Path.GetExtension(kv.Value).TrimStart('.'))))))) : null,
    enqueueDownload: mode == "share" ? Enqueue : null);
client = new SoulseekClient(7602, options);
client.Disconnected += (_, e) => Console.WriteLine($"disconnected: {e.Message}");

bool localCommunity = host == "127.0.0.1" && Arg("--verify-community-share") != null;
if (localCommunity)
    client.PrivateMessageReceived += async (_, e) => {
        if (e.Username == "isolatedcontroller" && e.Message == "local echo request")
            await client.SendPrivateMessageAsync(e.Username, "local echo reply");
    };

if (mode == "chat")
{
    // Before the login: the server replays unacknowledged messages at once.
    client.PrivateMessageReceived += async (_, e) =>
    {
        Console.WriteLine($"PM {e.Id} from {e.Username}{(e.Replayed ? " (replayed)" : "")}: {e.Message}");
        try
        {
            await client.AcknowledgePrivateMessageAsync(e.Id);
            Console.WriteLine($"  acknowledged {e.Id}");
            if (!e.Message.StartsWith("echo: ")) await client.SendPrivateMessageAsync(e.Username, $"echo: {e.Message}");
        }
        catch (Exception x) { Console.WriteLine($"  reply failed: {x.Message}"); }
    };
    client.RoomMessageReceived += (_, e) => Console.WriteLine($"[{e.RoomName}] {e.Username}: {e.Message}");
    client.RoomJoined += (_, e) => Console.WriteLine($"[{e.RoomName}] {e.Username} joined");
    client.RoomLeft += (_, e) => Console.WriteLine($"[{e.RoomName}] {e.Username} left");
}

await client.ConnectAsync(host, port, user, pass);
Console.WriteLine($"logged in to {host}:{port} as {user}, listening on {listen}");

if (mode == "share")
{
    var marker = localCommunity ? Arg("--verify-community-share") : labPeer != null ? Arg("--verify-lab-share") : null;
    if (marker != null)
    {
        while (!System.IO.File.Exists(marker)) await Task.Delay(100);
        var engine = localCommunity ? "isolatedcontroller" : "maian_lab_engine";
        var name = localCommunity ? @"@@maian\Shared\Chosen.wav" : @"@@maian\Test\Companion tone.wav";
        var known = shared[localCommunity ? @"@@testshare\Original test melody.wav" : @"@@testshare\Companion tone.wav"];
        if (localCommunity)
        {
            var listing = await client.BrowseAsync(engine);
            if (listing.Directories.SelectMany(d => d.Files).Single().Filename != "Chosen.wav")
                throw new InvalidDataException("Unexpected Mac share listing.");
        }
        var expected = await System.IO.File.ReadAllBytesAsync(known);
        using var limit = new CancellationTokenSource(TimeSpan.FromSeconds(15));
        using var output = new MemoryStream();
        await client.DownloadAsync(engine, name, () => Task.FromResult<Stream>(output),
            size: expected.Length, cancellationToken: limit.Token);
        if (!output.ToArray().SequenceEqual(expected))
            throw new InvalidDataException("Host shared different bytes.");
        try {
            await client.DownloadAsync(engine, @"@@maian\Test\unshared.wav",
                () => Task.FromResult<Stream>(new MemoryStream()), size: 1, cancellationToken: limit.Token);
            throw new InvalidDataException("Host accepted an unshared WAV.");
        } catch (TransferRejectedException) {
            Console.WriteLine("Verified host upload bytes and refusal of an unshared file.");
        }
        System.IO.File.WriteAllText(marker + ".verified", "verified");
    }
    Console.WriteLine("serving; Ctrl+C to stop");
    await Task.Delay(Timeout.Infinite);
    return 0;
}

if (mode == "chat")
{
    var target = Arg("--target") ?? throw new ArgumentException("--target");
    var room = Arg("--room") ?? "maian-test";
    var say = Arg("--say") ?? "hello from the Mac";

    var status = await client.GetUserStatusAsync(target);
    Console.WriteLine($"{target} is {status.Presence}, privileged {status.IsPrivileged}");
    await client.SendPrivateMessageAsync(target, say);
    Console.WriteLine($"sent PM to {target}: {say}");
    var joined = await client.JoinRoomAsync(room);
    Console.WriteLine($"joined {room}: {joined.UserCount} users ({string.Join(", ", joined.Users.Select(u => u.Username))})");
    await client.SendRoomMessageAsync(room, say);
    var rooms = await client.GetRoomListAsync();
    Console.WriteLine($"rooms: {string.Join(", ", rooms.Public.Select(r => $"{r.Name}:{r.UserCount}"))}");
    Console.WriteLine($"privileges: {await client.GetPrivilegesAsync()} days");
    if (status.Presence != UserPresence.Offline)
    {
        try
        {
            var info = await client.GetUserInfoAsync(target);
            Console.WriteLine($"{target}'s info: \"{info.Description}\", {info.UploadSlots} slots");
        }
        catch (Exception x) { Console.WriteLine($"user info failed: {x.Message}"); }
    }
    Console.WriteLine("listening; Ctrl+C to stop");
    await Task.Delay(Timeout.Infinite);
    return 0;
}

if (mode == "browse")
{
    var target = Arg("--target") ?? throw new ArgumentException("--target");
    var b = await client.BrowseAsync(target);
    Console.WriteLine($"{target} shares {b.Directories.Sum(d => d.FileCount)} files in {b.DirectoryCount} folders");
    foreach (var d in b.Directories.Take(20))
    {
        Console.WriteLine($"  {d.Name}");
        foreach (var f in d.Files.Take(5)) Console.WriteLine($"    {f.Filename} ({f.Size} bytes, {f.Length}s, {f.BitRate} kbps)");
    }
    var info = await client.GetUserInfoAsync(target);
    Console.WriteLine($"user info: \"{info.Description}\", {info.UploadSlots} slots, queue {info.QueueLength}, free {info.HasFreeUploadSlot}");
    client.Disconnect();
    return 0;
}

if (mode == "probe")
{
    var target = Arg("--target") ?? throw new ArgumentException("--target");
    var known = Arg("--known") ?? @"@@maian\Artist\Album\01 - One.flac";
    var hostile = new[]
    {
        @"@@maian\..\..\..\..\data\data\com.maian.soulseek_engine\shared_prefs\x.xml",
        @"@@maian\Artist\..\..\..\Download\secret.flac",
        "/storage/emulated/0/Music/Soulseek Share/" + known[(known.IndexOf('\\') + 1)..].Replace('\\', '/'),
        "/data/data/com.maian.soulseek_engine/files/x",
        known.ToUpperInvariant(),
        known + " ",
        known.Replace('\\', '/'),
        @"..\..\etc\hosts",
    };
    var notRefused = 0;
    foreach (var name in hostile)
    {
        try
        {
            using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(20));
            var t = await client.DownloadAsync(target, name, () => Task.FromResult<Stream>(new MemoryStream()), size: 1, cancellationToken: cts.Token);
            Console.WriteLine($"NOT REFUSED ({t.State}): {name}");
            notRefused++;
        }
        catch (TransferRejectedException e)
        {
            Console.WriteLine($"refused ({e.Message}): {name}");
        }
        catch (Exception e)
        {
            // A timeout or a dropped connection isn't a refusal: count it.
            Console.WriteLine($"UNCLEAR ({e.GetType().Name}: {e.Message}): {name}");
            notRefused++;
        }
    }
    client.Disconnect();
    return notRefused;
}

var query = Arg("--query") ?? "test";
var responses = new List<SearchResponse>();
await client.SearchAsync(SearchQuery.FromText(query), r =>
{
    responses.Add(r);
    Console.WriteLine($"{r.Username}: {r.FileCount} files, free slot {r.HasFreeUploadSlot}");
    foreach (var f in r.Files.Take(5)) Console.WriteLine($"  {f.Filename} ({f.Size} bytes)");
}, options: new SearchOptions(searchTimeout: 5000));
Console.WriteLine($"search done: {responses.Count} responses");

if (Arg("--download") is string outDir && responses.FirstOrDefault()?.Files.FirstOrDefault() is SFile first)
{
    Directory.CreateDirectory(outDir);
    // The peer chooses the name: keep only its last segment, so "..\..\x"
    // or "../../x" can't write outside outDir.
    var leaf = Path.GetFileName(first.Filename.Replace('\\', '/'));
    if (leaf is "" or "." or "..") leaf = "download";
    var to = Path.Combine(outDir, leaf);
    var t = await client.DownloadAsync(responses[0].Username, first.Filename, to, first.Size);
    Console.WriteLine($"downloaded {t.BytesTransferred} bytes to {to}: {t.State}");
}
client.Disconnect();
return responses.Count > 0 ? 0 : 1;
