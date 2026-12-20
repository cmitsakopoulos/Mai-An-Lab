using System.Collections.Concurrent;
using System.Net;
using System.Runtime.InteropServices;
using System.Text.Json;
using System.Threading.Channels;
using Soulseek;
using PeerFile = Soulseek.File;

namespace MaiAn.SoulseekEngine;

static class ServerBuild { public const string Value = "server.slsknet.org:2271"; }
static class Log
{
    // Diagnostics can contain private messages and account or peer names.
    public static void Info(string message) { }
    public static void Warn(string message) { }
}
sealed class MusicSink
{
    public bool IsAudioName(string name) =>
        Path.GetExtension(name).ToLowerInvariant() is ".wav" or ".mp3" or ".flac" or ".ogg" or ".m4a" or ".opus";
}

sealed partial class Session
{
    readonly MusicSink _platform = new();
    const int MaxFilenameLength = 1024, MaxUsernameLength = 64;
    const string Folder = @"@@maian\Original";
    const string FileName = "Mai An original preview tone.wav";
    readonly object _lock = new();
    volatile bool _online;
    SoulseekClient? _client;
    volatile HashSet<string> _privileged = new(StringComparer.Ordinal);
    volatile string[] _excluded = [];
    readonly ConcurrentDictionary<int, CancellationTokenSource> jobs = new();
    const int MaxOffers = 25000;
    readonly Dictionary<(string User, string File), long> offers = new();
    readonly Queue<(string User, string File)> offerOrder = new();
    readonly PhoneDownloads phoneDownloads = new(Send);
    readonly SemaphoreSlim uploadSlot = new(1);
    static void Send(object value) => Console.WriteLine(JsonSerializer.Serialize(value));
    void EmitEvent(string type, string json)
    {
        if (type is "browse" or "wishlistResult")
        {
            using var response = JsonDocument.Parse(json);
            var item = response.RootElement;
            var peer = item.GetProperty("username").GetString()!;
            foreach (var f in item.GetProperty("files").EnumerateArray())
                RememberOffer(peer, f.GetProperty("filename").GetString()!, f.GetProperty("size").GetInt64());
        }
        Send(new { kind = "event", type, json });
    }

    void RememberOffer(string peer, string filename, long size)
    {
        lock (offers)
        {
            var key = (peer, filename);
            if (!offers.ContainsKey(key))
            {
                if (offerOrder.Count == MaxOffers) offers.Remove(offerOrder.Dequeue());
                offerOrder.Enqueue(key);
            }
            offers[key] = size;
        }
    }

    [DllImport("/usr/lib/libsandbox.dylib", EntryPoint = "sandbox_init")]
    static extern int Sandbox(string profile, ulong flags, out IntPtr error);

    static async Task<int> Main()
    {
        try
        {
            using var config = JsonDocument.Parse(await Console.In.ReadLineAsync() ?? "");
            await new Session().Start(config.RootElement);
            return 0;
        }
        catch (LoginRejectedException)
        {
            Send(new { kind = "ended", reason = "login", message = "Soulseek rejected the account entered on the Mac." });
            return 1;
        }
        catch (Exception)
        {
            Send(new { kind = "ended", reason = "network", message = "The Mac could not start or keep its protected Soulseek session." });
            return 1;
        }
    }

    async Task Start(JsonElement cfg)
    {
        int port = cfg.GetProperty("port").GetInt32();
        if (!OperatingSystem.IsMacOS() || port != 0 && (port is < 1024 or > 65535 || port == 47387))
            throw new ArgumentException();
        var inbound = port == 0 ? "" : $"(allow network-inbound (local tcp \"localhost:{port}\"))";
        string policy = $"""
            (version 1)
            (allow default)
            (deny network*)
            (allow network-bind (local ip "*:*"))
            {inbound}
            (allow network-outbound (remote tcp "localhost:47387"))
            """;
        if (Sandbox(policy, 0, out _) != 0) throw new InvalidOperationException();
        var user = Calls.Str(cfg, "username", 64);
        var password = Calls.Str(cfg, "password", 256);
        if (string.IsNullOrWhiteSpace(user) || user.StartsWith("maian_lab_", StringComparison.OrdinalIgnoreCase)
            || user.StartsWith("maian_direct_", StringComparison.OrdinalIgnoreCase) || password.Length == 0 || password is "local-fixture-only" or "fixture-only") throw new ArgumentException();
        var address = IPAddress.Parse(Calls.Str(cfg, "serverAddress"));
        var server = ServerConfig.Resolve(out _) ?? throw new InvalidOperationException();
        // The local launcher creates a private snapshot of the selected folder.
        // The phone protocol never accepts a local path or a share-setting call.
        var files = new Dictionary<string, FileInfo>(StringComparer.Ordinal);
        if (cfg.TryGetProperty("stagedShare", out var selected))
        {
            var root = new DirectoryInfo(selected.GetString()!);
            foreach (var f in root.EnumerateFiles("*", SearchOption.AllDirectories))
            {
                var rel = Path.GetRelativePath(root.FullName, f.FullName);
                var virtualName = @"@@maian\Shared\" + rel.Replace('/', '\\');
                if (virtualName.Length <= MaxFilenameLength && !virtualName.Any(char.IsControl))
                    files.Add(virtualName, f);
            }
        }
        else files.Add(Folder + "\\" + FileName, new FileInfo(Calls.Str(cfg, "generatedShare")));
        if (files.Count == 0 || ServerConfig.ShareRequirement(server.Host, files.Count) != null)
            throw new InvalidOperationException();
        var link = new ConnectionOptions(proxyOptions: new ProxyOptions("127.0.0.1", 47387, "live", Calls.Str(cfg, "generation")));
        bool Listed(string name) => !_excluded.Any(t => name.Contains(t, StringComparison.OrdinalIgnoreCase));
        PeerFile Entry(string key, string name) => new(1, name, files[key].Length, files[key].Extension.TrimStart('.'));
        IEnumerable<Soulseek.Directory> Directories() => files.Keys.Where(Listed).GroupBy(k => k[..k.LastIndexOf('\\')])
            .Select(g => new Soulseek.Directory(g.Key, g.Select(k => Entry(k, k[(k.LastIndexOf('\\') + 1)..]))));
        using var client = _client = new SoulseekClient(ServerConfig.DefaultClientVersion, new SoulseekClientOptions(
            enableListener: port != 0, listenIPAddress: IPAddress.Loopback, listenPort: port == 0 ? 50000 : port,
            enableDistributedNetwork: true, acceptDistributedChildren: false, distributedChildLimit: 0,
            autoAcknowledgePrivateMessages: false, acceptPrivateRoomInvitations: false,
            maximumConcurrentUploads: 1, maximumConcurrentDownloads: 1,
            serverConnectionOptions: link, peerConnectionOptions: link,
            distributedConnectionOptions: link, transferConnectionOptions: link,
            searchResponseResolver: (_, token, q) => {
                var hits = files.Keys.Where(k => Listed(k) && q.Terms.Any() &&
                    q.Terms.All(t => k.Contains(t, StringComparison.OrdinalIgnoreCase)) &&
                    !q.Exclusions.Any(t => k.Contains(t, StringComparison.OrdinalIgnoreCase)))
                    .Take(Json.MaxFilesPerResponse).Select(k => Entry(k, k)).ToList();
                return Task.FromResult(hits.Count == 0 ? null! :
                    new SearchResponse(user, token, uploadSlot.CurrentCount > 0, 0, 0, hits));
            },
            browseResponseResolver: (_, _) => Task.FromResult(new BrowseResponse(Directories())),
            directoryContentsResolver: (_, _, _, folder) => Task.FromResult(Directories().Where(d => d.Name == folder)),
            userInfoResolver: (_, _) => Task.FromResult(new UserInfo("Mai An for Mac", uploadSlots: 1, queueLength: 0,
                hasFreeUploadSlot: uploadSlot.CurrentCount > 0)),
            enqueueDownload: (peer, endpoint, file) => {
                if (!Listed(file) || !files.TryGetValue(file, out var media) || !uploadSlot.Wait(0)) throw new DownloadEnqueueException("Unavailable.");
                _ = Upload(peer, file, media);
                return Task.CompletedTask;
            }));
        client.ExcludedSearchPhrasesReceived += (_, p) => _excluded = p.Where(t => t.Length > 0).ToArray();
        client.PrivilegedUserListReceived += (_, p) => _privileged = new(p, StringComparer.Ordinal);
        client.Disconnected += (_, e) => {
            if (_online)
            {
                var kicked = e.Exception is KickedFromServerException;
                Send(new { kind = "ended", reason = kicked ? "kicked" : "disconnected",
                    message = kicked ? "Another client signed in." : "The Mac lost its Soulseek connection." });
            }
            Environment.Exit(1);
        };
        HookChatEvents(client);
        await client.ConnectAsync(address.ToString(), server.Port, user, password);
        await client.SetSharedCountsAsync(Directories().Count(), files.Count);
        _online = true;
        StartChat(client);
        Send(new { kind = "ready", apiVersion = 2, network = "public", community = 1 });
        var chat = ChatCalls.ToDictionary();
        // A peer lookup must not stall the acknowledgements that drive file transfers.
        var calls = Channel.CreateBounded<(int Id, string Name, string Args)>(16);
        var worker = Task.Run(async () => {
            await foreach (var call in calls.Reader.ReadAllAsync())
                Send(new { kind = "reply", id = call.Id, json = Calls.Dispatch(chat, call.Name, call.Args) });
        });
        while (await Console.In.ReadLineAsync() is string line)
        {
            using var doc = JsonDocument.Parse(line);
            var cmd = doc.RootElement;
            var method = Calls.Str(cmd, "method", 64);
            var id = (int)Calls.Num(cmd, "id", 0, int.MaxValue);
            if (method == "download" && phoneDownloads.HandleAcknowledgement(id, cmd)) continue;
            if (method == "call")
            {
                if (!calls.Writer.TryWrite((id, Calls.Str(cmd, "name", 64), cmd.GetProperty("args").GetRawText())))
                    Send(new { kind = "reply", id, json = Calls.Error("Wait for the pending community requests.") });
            }
            else if (method == "cancel")
            {
                if (jobs.TryGetValue(id, out var job)) try { job.Cancel(); } catch (ObjectDisposedException) { }
            }
            else if (method is "search" or "download" && jobs.Count < 4)
            {
                var job = new CancellationTokenSource();
                if (!jobs.TryAdd(id, job)) throw new ArgumentException();
                _ = Run(method, id, cmd.Clone(), job);
            }
            else throw new ArgumentException();
        }
        calls.Writer.TryComplete();
        _online = false;
        StopChat();
        await worker;
    }

    async Task Upload(string peer, string file, FileInfo media)
    {
        try
        {
            await _client!.UploadAsync(peer, file, media.Length,
                offset => {
                    var stream = media.OpenRead();
                    stream.Position = offset;
                    return Task.FromResult<Stream>(stream);
                }, options: new TransferOptions(disposeInputStreamOnCompletion: true));
        }
        catch (Exception) { /* The requesting peer can cancel. */ }
        finally { uploadSlot.Release(); }
    }

    async Task Run(string method, int id, JsonElement cmd, CancellationTokenSource job)
    {
        try
        {
            if (method == "search")
            {
                var term = Calls.Str(cmd, "query", 100).Trim();
                if (term.Length == 0) throw new ArgumentException();
                await _client!.SearchAsync(SearchQuery.FromText(term), response => {
                    if (response.Username.Length is 0 or > MaxUsernameLength) return;
                    var files = response.Files.Where(f => f.Filename.Length is > 0 and <= MaxFilenameLength && f.Size >= 0).Take(Json.MaxFilesPerResponse).ToList();
                    foreach (var f in files) RememberOffer(response.Username, f.Filename, f.Size);
                    foreach (var json in Json.Responses(response.Username, response.HasFreeUploadSlot,
                        response.UploadSpeed, response.QueueLength, files, null))
                        Send(new { kind = "searchResponse", id, json });
                }, options: new SearchOptions(searchTimeout: 12000), cancellationToken: job.Token);
                Send(new { kind = "searchDone", id });
            }
            else
            {
                var peer = Calls.Str(cmd, "username", MaxUsernameLength);
                var file = Calls.Str(cmd, "filename", MaxFilenameLength);
                var size = Calls.Num(cmd, "size", 0, long.MaxValue);
                lock (offers)
                    if (!offers.TryGetValue((peer, file), out var offered) || offered != size)
                        throw new ArgumentException("Search for this file again.");
                await phoneDownloads.Receive(_client!, peer, file, size, id, cmd, job.Token);
            }
        }
        catch (Exception)
        {
            if (method == "search") Send(new { kind = "searchDone", id, error = "Search ended." });
            else Send(new { kind = "transfer", id, json = Json.Transfer(job.IsCancellationRequested ? "cancelled" : "failed", 0, message: "The file transfer ended before completion.") });
        }
        finally { jobs.TryRemove(id, out _); job.Dispose(); }
    }
}
