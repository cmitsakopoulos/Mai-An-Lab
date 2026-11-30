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

if (mode is not ("share" or "search") || Arg("--server") is not string server)
{
    Console.Error.WriteLine("usage: TestPeer share|search --server host:port --user U --pass P --listen PORT [--dir D] [--query Q] [--download D]");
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
        if (!audio.Contains(Path.GetExtension(f))) continue;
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

var options = new SoulseekClientOptions(
    enableListener: true,
    listenPort: listen,
    enableDistributedNetwork: false,
    searchResponseResolver: mode == "share" ? Respond : null,
    enqueueDownload: mode == "share" ? Enqueue : null);
client = new SoulseekClient(7602, options);
client.Disconnected += (_, e) => Console.WriteLine($"disconnected: {e.Message}");

await client.ConnectAsync(host, port, user, pass);
Console.WriteLine($"logged in to {host}:{port} as {user}, listening on {listen}");

if (mode == "share")
{
    Console.WriteLine("serving; Ctrl+C to stop");
    await Task.Delay(Timeout.Infinite);
    return 0;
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
