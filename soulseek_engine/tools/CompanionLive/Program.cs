using System.Collections.Concurrent;
using System.Net;
using System.Runtime.InteropServices;
using System.Text.Json;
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
static class MusicSink
{
    public static bool IsAudioName(string name) =>
        Path.GetExtension(name).ToLowerInvariant() is ".wav" or ".mp3" or ".flac" or ".ogg" or ".m4a" or ".opus";
}

sealed partial class Session
{
    const int MaxFilenameLength = 1024, MaxUsernameLength = 64;
    const int MediaLimit = 4 * 1024 * 1024;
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
    void EmitEvent(string type, string json) => Send(new { kind = "event", type, json });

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
        var pcm = System.IO.File.ReadAllBytes(Calls.Str(cfg, "generatedShare"));
        if (pcm.Length is < 44 or > MediaLimit || ServerConfig.ShareRequirement(server.Host, 1) != null)
            throw new InvalidOperationException();
        var link = new ConnectionOptions(proxyOptions: new ProxyOptions("127.0.0.1", 47387, "live", Calls.Str(cfg, "generation")));
        var sharedPath = Folder + "\\" + FileName;
        PeerFile Entry(string name) => new(1, name, pcm.Length, "wav");
        var directory = new Soulseek.Directory(Folder, [Entry(FileName)]);
        bool Listed() => !_excluded.Any(t => sharedPath.Contains(t, StringComparison.OrdinalIgnoreCase));
        using var client = _client = new SoulseekClient(ServerConfig.DefaultClientVersion, new SoulseekClientOptions(
            enableListener: port != 0, listenIPAddress: IPAddress.Loopback, listenPort: port == 0 ? 50000 : port,
            enableDistributedNetwork: true, acceptDistributedChildren: false, distributedChildLimit: 0,
            autoAcknowledgePrivateMessages: false, acceptPrivateRoomInvitations: false,
            maximumConcurrentUploads: 1, maximumConcurrentDownloads: 1,
            serverConnectionOptions: link, peerConnectionOptions: link,
            distributedConnectionOptions: link, transferConnectionOptions: link,
            searchResponseResolver: (_, token, q) => Task.FromResult(!Listed() || !q.Terms.Any() ||
                !q.Terms.All(t => sharedPath.Contains(t, StringComparison.OrdinalIgnoreCase)) ||
                q.Exclusions.Any(t => sharedPath.Contains(t, StringComparison.OrdinalIgnoreCase)) ? null! :
                new SearchResponse(user, token, uploadSlot.CurrentCount > 0, 0, 0, [Entry(sharedPath)])),
            browseResponseResolver: (_, _) => Task.FromResult(new BrowseResponse(Listed() ? [directory] : [])),
            directoryContentsResolver: (_, _, _, folder) => Task.FromResult<IEnumerable<Soulseek.Directory>>(
                Listed() && folder == Folder ? [directory] : []),
            userInfoResolver: (_, _) => Task.FromResult(new UserInfo("Mai An for Mac", uploadSlots: 1, queueLength: 0,
                hasFreeUploadSlot: uploadSlot.CurrentCount > 0)),
            enqueueDownload: (peer, endpoint, file) => {
                if (!Listed() || file != sharedPath || !uploadSlot.Wait(0)) throw new DownloadEnqueueException("Unavailable.");
                _ = Upload(peer, file, pcm);
                return Task.CompletedTask;
            }));
        client.ExcludedSearchPhrasesReceived += (_, p) => _excluded = p.Where(t => t.Length > 0).ToArray();
        client.PrivilegedUserListReceived += (_, p) => _privileged = new(p, StringComparer.Ordinal);
        client.Disconnected += (_, _) => Environment.Exit(1);
        HookChatEvents(client);
        await client.ConnectAsync(address.ToString(), server.Port, user, password);
        await client.SetSharedCountsAsync(1, 1);
        _online = true;
        StartChat(client);
        Send(new { kind = "ready", apiVersion = 2, network = "public" });
        var chat = ChatCalls.ToDictionary();
        while (await Console.In.ReadLineAsync() is string line)
        {
            using var doc = JsonDocument.Parse(line);
            var cmd = doc.RootElement;
            var method = Calls.Str(cmd, "method", 64);
            var id = (int)Calls.Num(cmd, "id", 0, int.MaxValue);
            if (method == "download" && phoneDownloads.HandleAcknowledgement(id, cmd)) continue;
            if (method == "call")
            {
                var result = Calls.Dispatch(chat, Calls.Str(cmd, "name", 64), cmd.GetProperty("args").GetRawText());
                Send(new { kind = "reply", id, json = result });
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
        StopChat();
    }

    async Task Upload(string peer, string file, byte[] media)
    {
        try
        {
            await _client!.UploadAsync(peer, file, media.Length,
                offset => Task.FromResult<Stream>(new MemoryStream(media, false) { Position = offset }));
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
                    lock (offers)
                    {
                        foreach (var f in files)
                        {
                            var key = (response.Username, f.Filename);
                            if (!offers.ContainsKey(key))
                            {
                                if (offerOrder.Count == MaxOffers) offers.Remove(offerOrder.Dequeue());
                                offerOrder.Enqueue(key);
                            }
                            offers[key] = f.Size;
                        }
                    }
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
