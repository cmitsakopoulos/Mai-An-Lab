// Local Soulfind only. All Soulseek traffic, including sockets created inside
// the library, is constrained by a process-lifetime kernel policy before login.
using System.Collections.Concurrent;
using System.Net;
using System.Runtime.InteropServices;
using System.Text.Json;
using MaiAn.SoulseekEngine;
using Soulseek;
using IOFile = System.IO.File;
using PeerFile = Soulseek.File;

if (!OperatingSystem.IsMacOS() || args.Length != 2)
    throw new InvalidOperationException("Run the Mac fixture with an explicit staged share.");
using (var policy = new StreamReader(typeof(Program).Assembly.GetManifestResourceStream("engine.sb")!))
    if (Sandbox.Init(policy.ReadToEnd(), 0, out _) != 0)
        throw new InvalidOperationException("Unable to enforce the loopback fixture policy.");

const int limit = 4 * 1024 * 1024;
const string peer = "maian_lab_peer";
const string user = "maian_lab_engine";
var share = new Dictionary<string, byte[]>();
foreach (var entry in new DirectoryInfo(args[0]).EnumerateFiles().Take(16))
{
    if (entry.LinkTarget != null || !entry.Extension.Equals(".wav", StringComparison.OrdinalIgnoreCase) ||
        entry.Length < 1 || entry.Length > limit || entry.Name.Contains('\\')) continue;
    share[@"@@maian\Test\" + entry.Name] = IOFile.ReadAllBytes(entry.FullName);
}
if (share.Count == 0) throw new InvalidOperationException("Select at least one test WAV.");
void Send(object value) => Console.WriteLine(JsonSerializer.Serialize(value));
SoulseekClient? client = null;
Task<SearchResponse?> Respond(string from, int token, SearchQuery query)
{
    var hits = share.Where(kv => query.Terms.All(t => kv.Key.Contains(t, StringComparison.OrdinalIgnoreCase)))
        .Select(kv => new PeerFile(1, kv.Key, kv.Value.Length, "wav")).ToList();
    return Task.FromResult<SearchResponse?>(from == peer && hits.Count > 0
        ? new SearchResponse(user, token, true, 131072, 0, hits) : null);
}
Task Enqueue(string from, IPEndPoint endpoint, string filename)
{
    if (from != peer || !IPAddress.IsLoopback(endpoint.Address) || !share.TryGetValue(filename, out var contents))
        throw new DownloadEnqueueException("Outside this test share.");
    _ = Task.Run(async () => {
        try {
            await client!.UploadAsync(from, filename, contents.Length,
                offset => Task.FromResult<Stream>(new MemoryStream(contents, false) { Position = offset }));
        } catch (Exception) { /* Session closed or peer cancelled. */ }
    });
    return Task.CompletedTask;
}
// Pin this engine process to the current tunnel generation. A replacement
// proxy at the same port rejects this credential, even before TCP reports loss.
var generation = IOFile.ReadAllText(args[1]).Trim();
if (generation.Length < 32) throw new InvalidOperationException("Missing WireGuard fixture.");
var viaTunnel = new ConnectionOptions(proxyOptions: new ProxyOptions("127.0.0.1", 47367, "fixture", generation));
client = new SoulseekClient(20261210, new SoulseekClientOptions(
    listenIPAddress: IPAddress.Loopback, listenPort: 47363, enableDistributedNetwork: false,
    serverConnectionOptions: viaTunnel, peerConnectionOptions: viaTunnel,
    transferConnectionOptions: viaTunnel, distributedConnectionOptions: viaTunnel,
    maximumConcurrentDownloads: 1, maximumDownloadSpeed: 128,
    searchResponseResolver: Respond, enqueueDownload: Enqueue));
client.Disconnected += (_, _) => {
    Send(new { kind = "ended", reason = "network", message = "Local Soulfind connection ended. Start a new session." });
    Environment.Exit(0);
};
await client.ConnectAsync("127.0.0.1", 47361, user, "local-fixture-only");
Send(new { kind = "ready", apiVersion = 2 });
var phoneDownloads = new PhoneDownloads(Send);
var offers = new ConcurrentDictionary<string, long>();
var jobs = new ConcurrentDictionary<int, CancellationTokenSource>();
async Task Run(string method, int id, JsonElement args, CancellationTokenSource stop)
{
    try {
        if (method == "search") {
            var query = args.GetProperty("query").GetString();
            if (string.IsNullOrWhiteSpace(query) || query.Length > 100) throw new ArgumentException();
            await client.SearchAsync(SearchQuery.FromText(query), response => {
                if (response.Username != peer) return;
                var files = response.Files.Where(f => f.Size >= 0 && f.Filename.Length is > 0 and <= 1024)
                    .Take(Json.MaxFilesPerResponse).ToList();
                foreach (var f in files) offers[f.Filename] = f.Size;
                foreach (var json in Json.Responses(peer, true, response.UploadSpeed, response.QueueLength, files, null))
                    Send(new { kind = "searchResponse", id, json });
            }, options: new SearchOptions(searchTimeout: 3000), cancellationToken: stop.Token);
            Send(new { kind = "searchDone", id });
        } else {
            var name = args.GetProperty("filename").GetString()!;
            if (args.GetProperty("username").GetString() != peer || !offers.TryGetValue(name, out var size) ||
                size != args.GetProperty("size").GetInt64()) throw new ArgumentException();
            await phoneDownloads.Receive(client, peer, name, size, id, args, stop.Token);
        }
    } catch (Exception e) {
        if (method == "search") Send(new { kind = "searchDone", id, error = "Local search ended." });
        else Send(new { kind = "transfer", id, json = Json.Transfer(
            e is OperationCanceledException ? "cancelled" : "failed", 0, message: "Local transfer ended.") });
    } finally { jobs.TryRemove(id, out _); stop.Dispose(); }
}
while (await Console.In.ReadLineAsync() is string line)
{
    using var doc = JsonDocument.Parse(line);
    var request = doc.RootElement;
    var method = request.GetProperty("method").GetString()!;
    var id = request.GetProperty("id").GetInt32();
    if (method == "download" && phoneDownloads.HandleAcknowledgement(id, request)) continue;
    if (method == "cancel") {
        if (jobs.TryGetValue(id, out var old)) try { old.Cancel(); } catch (ObjectDisposedException) { }
    } else if (method is "search" or "download" && jobs.Count < 4) {
        var stop = new CancellationTokenSource();
        if (!jobs.TryAdd(id, stop)) throw new InvalidOperationException("Duplicate request.");
        _ = Run(method, id, request.Clone(), stop);
    } else throw new InvalidOperationException("Unsupported or busy.");
}
static class Sandbox {
    [DllImport("/usr/lib/libsandbox.dylib", EntryPoint = "sandbox_init")]
    internal static extern int Init(string profile, ulong flags, out IntPtr error);
}
