using System.Net;
using System.Text.Json;
using Android.Content.PM;
using Android.Net;
using Soulseek;
using SDirectory = Soulseek.Directory;
using SFile = Soulseek.File;

namespace MaiAn.SoulseekEngine;

/// <summary>
/// M3 on the session: what it shares (Mai-An's <c>setShares</c>), how it
/// answers other users' searches and browses, and the upload queue
/// (SOULSEEK_M3_M4_PLAN.md). The share list lives in memory only; uploads
/// end with the session and never keep it alive (Q4: drain counts
/// downloads only).
/// </summary>
sealed partial class Session
{
    const string UserDescription = "Mai-An for Android";

    /// <summary>Upload progress goes to Mai-An at most this often per upload.</summary>
    static readonly TimeSpan UploadProgressEvery = TimeSpan.FromMilliseconds(250);

    ShareIndex _shares = ShareIndex.Empty;
    readonly ShareIndex.Builder _shareBuilder = new();

    /// <summary>The server's banned phrases (P8), replaced whole when it sends them.</summary>
    volatile string[] _excluded = Array.Empty<string>();

    /// <summary>Privileged users, from the server's list: they go first in our queue.</summary>
    volatile HashSet<string> _privileged = new(StringComparer.Ordinal);

    int _slotsWifi = 3;
    int _slotsCellular = 1;
    UploadSlots _slots = new(3);

    readonly Dictionary<int, Upload> _uploads = new();
    int _nextUploadId;

    sealed class Upload
    {
        public int Id;
        public string Username = "";
        public string Filename = "";
        public long Size;
        public readonly CancellationTokenSource Cts = new();
        public long Bytes;
        public string State = "queued";
        public DateTime LastEmit;
    }

    // ── Mai-An's calls ───────────────────────────────────────────────────

    string SetShares(JsonElement args)
    {
        ShareIndex? done;
        lock (_shareBuilder) done = _shareBuilder.Add(args);
        if (done == null) return Calls.Ok;
        SoulseekClient? client;
        lock (_lock)
        {
            _shares = done;
            client = _online ? _client : null;
        }
        Log.Info($"sharing {done.FileCount} files in {done.FolderCount} folders");
        // Emptied while on a network that requires sharing: end the session
        // rather than stay on it sharing nothing.
        if (client != null && ServerConfig.Resolve(out _) is var (host, _)
            && ServerConfig.ShareRequirement(host, done.FileCount) is string why)
        {
            _ = Task.Run(() => EndFromEngine("shares", why));
            return Calls.Write(w => w.WriteNumber("files", done.FileCount));
        }
        if (client != null) ReportSharedCounts(client, done);
        return Calls.Write(w => w.WriteNumber("files", done.FileCount));
    }

    string SetUploadLimits(JsonElement args)
    {
        var wifi = (int)Calls.Num(args, "wifi", 1, 10);
        var cellular = (int)Calls.Num(args, "cellular", 1, 10);
        lock (_lock)
        {
            _slotsWifi = wifi;
            _slotsCellular = cellular;
        }
        ApplySlotLimit();
        return Calls.Ok;
    }

    string CancelUpload(JsonElement args)
    {
        var id = (int)Calls.Num(args, "id", 0, int.MaxValue);
        Upload? u;
        lock (_lock) u = _uploads.GetValueOrDefault(id);
        u?.Cts.Cancel();
        return Calls.Ok;
    }

    /// <summary>Can the engine read the shared files? (Mai-An asks before going online.)</summary>
    string StorageAccess(JsonElement _) =>
        Calls.Write(w => w.WriteBoolean("granted", CanReadShares()));

    bool CanReadShares()
    {
        var permission = OperatingSystem.IsAndroidVersionAtLeast(33)
            ? Android.Manifest.Permission.ReadMediaAudio
            : Android.Manifest.Permission.ReadExternalStorage;
        return _ctx.CheckSelfPermission(permission) == Permission.Granted;
    }

    // ── At login ─────────────────────────────────────────────────────────

    /// <summary>Why this session can't share what Mai-An listed, or null.</summary>
    string? ShareProblem(string host)
    {
        ShareIndex shares;
        lock (_lock) shares = _shares;
        if (ServerConfig.ShareRequirement(host, shares.FileCount) is string why) return why;
        if (shares.FileCount > 0 && !CanReadShares())
            return "The Soulseek engine isn't allowed to read your shared music yet.";
        return null;
    }

    void HookShareEvents(SoulseekClient client)
    {
        client.ExcludedSearchPhrasesReceived += OnExcludedPhrases;
        client.PrivilegedUserListReceived += OnPrivilegedUsers;
    }

    void UnhookShareEvents(SoulseekClient client)
    {
        client.ExcludedSearchPhrasesReceived -= OnExcludedPhrases;
        client.PrivilegedUserListReceived -= OnPrivilegedUsers;
    }

    void OnExcludedPhrases(object? sender, IReadOnlyCollection<string> phrases) =>
        _excluded = phrases.Where(p => !string.IsNullOrWhiteSpace(p)).ToArray();

    void OnPrivilegedUsers(object? sender, IReadOnlyCollection<string> users) =>
        _privileged = new HashSet<string>(users, StringComparer.Ordinal);

    void AfterLogin(SoulseekClient client)
    {
        ShareIndex shares;
        lock (_lock) shares = _shares;
        ReportSharedCounts(client, shares);
        ApplySlotLimit();
        StartChat(client);
    }

    static void ReportSharedCounts(SoulseekClient client, ShareIndex shares) =>
        _ = Task.Run(async () =>
        {
            try { await client.SetSharedCountsAsync(shares.FolderCount, shares.FileCount); }
            catch (Exception e) { Log.Warn($"shared counts: {e.Message}"); }
        });

    /// <summary>Wi-Fi or mobile data under the VPN picks the limit (Q2).</summary>
    void ApplySlotLimit()
    {
        VpnGate? gate;
        int wifi, cellular;
        lock (_lock)
        {
            gate = _gate;
            wifi = _slotsWifi;
            cellular = _slotsCellular;
        }
        _slots.SetLimit(gate?.CarriedBy(TransportType.Cellular) == true ? cellular : wifi);
    }

    // ── Answering other users ────────────────────────────────────────────

    Task<SearchResponse> ResolveSearch(string username, int token, SearchQuery query)
    {
        ShareIndex shares;
        string? me;
        lock (_lock)
        {
            shares = _shares;
            me = _client?.Username;
        }
        var hits = shares.Search(query.SearchText ?? "", _excluded);
        // Null: no answer, as the protocol expects when nothing matches.
        if (hits.Count == 0 || me == null) return Task.FromResult<SearchResponse>(null!);
        return Task.FromResult(new SearchResponse(
            me, token,
            hasFreeUploadSlot: _slots.HasFreeSlot,
            uploadSpeed: 0,
            queueLength: _slots.QueueLength,
            fileList: hits.Select(e => ToFile(e, e.VirtualPath)).ToList()));
    }

    Task<BrowseResponse> ResolveBrowse(string username, IPEndPoint endpoint)
    {
        ShareIndex shares;
        lock (_lock) shares = _shares;
        var dirs = shares.Browse(_excluded)
            .Select(g => new SDirectory(g.Key, g.Select(e => ToFile(e, Basename(e.VirtualPath))).ToList()))
            .ToList();
        return Task.FromResult(new BrowseResponse(dirs));
    }

    Task<IEnumerable<SDirectory>> ResolveFolder(string username, IPEndPoint endpoint, int token, string folder)
    {
        ShareIndex shares;
        lock (_lock) shares = _shares;
        var files = shares.Folder(folder, _excluded);
        IEnumerable<SDirectory> result = new[]
        {
            new SDirectory(folder, files.Select(e => ToFile(e, Basename(e.VirtualPath))).ToList()),
        };
        return Task.FromResult(result);
    }

    Task<UserInfo> ResolveUserInfo(string username, IPEndPoint endpoint) =>
        Task.FromResult(new UserInfo(
            description: UserDescription,
            uploadSlots: _slots.Limit,
            queueLength: _slots.QueueLength,
            hasFreeUploadSlot: _slots.HasFreeSlot));

    Task<int?> ResolvePlaceInQueue(string username, IPEndPoint endpoint, string filename) =>
        Task.FromResult(_slots.PlaceOf(username, filename));

    static string Basename(string virtualPath) => virtualPath[(virtualPath.LastIndexOf('\\') + 1)..];

    static SFile ToFile(ShareIndex.Entry e, string name)
    {
        var attrs = new List<FileAttribute>();
        if (e.BitRate is int br) attrs.Add(new FileAttribute(FileAttributeType.BitRate, br));
        if (e.Length is int len) attrs.Add(new FileAttribute(FileAttributeType.Length, len));
        if (e.SampleRate is int sr) attrs.Add(new FileAttribute(FileAttributeType.SampleRate, sr));
        if (e.BitDepth is int bd) attrs.Add(new FileAttribute(FileAttributeType.BitDepth, bd));
        var dot = e.VirtualPath.LastIndexOf('.');
        var ext = dot < 0 ? "" : e.VirtualPath[(dot + 1)..];
        return new SFile(1, name, e.Size, ext, attrs);
    }

    // ── Uploads ──────────────────────────────────────────────────────────

    /// <summary>
    /// A peer asks for one of our files. The upload boundary: only a name
    /// on the share list, matched exactly; the path we read comes from the
    /// list, never from the peer. Accepting returns at once; the upload
    /// waits for a slot in the background.
    /// </summary>
    Task EnqueueUpload(string username, IPEndPoint endpoint, string filename)
    {
        SoulseekClient? client;
        ShareIndex shares;
        lock (_lock)
        {
            client = _online ? _client : null;
            shares = _shares;
        }
        var entry = client == null ? null : shares.Lookup(filename);
        if (client == null || entry == null)
            throw new DownloadEnqueueException("File not shared.");

        var u = new Upload { Username = username, Filename = filename, Size = entry.Size };
        lock (_lock)
        {
            if (_client != client) throw new DownloadEnqueueException("File not shared.");
            // Asked again for a file already on its way: it's queued.
            if (_uploads.Values.Any(x => x.Username == username && x.Filename == filename))
                return Task.CompletedTask;
            u.Id = ++_nextUploadId;
            _uploads[u.Id] = u;
        }
        // The phone may have moved between Wi-Fi and mobile data.
        ApplySlotLimit();
        EmitUpload(u, force: true);
        var slots = _slots;

        _ = Task.Run(async () =>
        {
            try
            {
                var options = new TransferOptions(
                    stateChanged: e => OnUploadState(u, e.Transfer),
                    progressUpdated: e => OnUploadProgress(u, e.Transfer),
                    slotAwaiter: async (_, ct) =>
                        await slots.Wait(username, filename, await IsPrivileged(client, username, ct), ct),
                    slotReleased: _ => slots.Release(),
                    disposeInputStreamOnCompletion: true);
                var t = await client.UploadAsync(
                    username, filename, entry.Size,
                    offset => Task.FromResult(OpenShared(shares, entry, offset)),
                    options: options,
                    cancellationToken: u.Cts.Token);
                FinishUpload(u, "completed");
                if (t.AverageSpeed > 0)
                {
                    try { await client.SendUploadSpeedAsync((int)t.AverageSpeed); }
                    catch (Exception e) { Log.Warn($"upload speed: {e.Message}"); }
                }
            }
            catch (Exception e) when (e is OperationCanceledException ||
                                      (e is TransferException && u.Cts.IsCancellationRequested))
            {
                FinishUpload(u, "cancelled");
            }
            catch (Exception e)
            {
                Log.Warn($"upload {u.Id} to {username}: {e.GetType().Name}: {e.Message}");
                FinishUpload(u, "failed", Refusal(e) ?? "The upload failed.");
            }
        });
        return Task.CompletedTask;
    }

    /// <summary>Our own refusal's reason, wherever Soulseek.NET wrapped it.</summary>
    static string? Refusal(Exception? e)
    {
        for (; e != null; e = e.InnerException)
            if (e is UploadRefusedException r) return r.Message;
        return null;
    }

    /// <summary>
    /// The shared file, checked again now: it still exists, is still the
    /// size Mai-An listed, and with every link resolved is still inside the
    /// share folder (the list checked paths as text only).
    /// </summary>
    static Stream OpenShared(ShareIndex shares, ShareIndex.Entry entry, long offset)
    {
        var real = new Java.IO.File(entry.RealPath);
        string canonical, root;
        try
        {
            canonical = real.CanonicalPath;
            root = new Java.IO.File(shares.Root).CanonicalPath.TrimEnd('/') + "/";
        }
        catch (Java.IO.IOException)
        {
            throw new UploadRefusedException("The file is no longer there.");
        }
        if (!canonical.StartsWith(root, StringComparison.Ordinal))
            throw new UploadRefusedException("The file is no longer in the shared folder.");
        if (!real.IsFile || real.Length() != entry.Size)
            throw new UploadRefusedException("The file changed since Mai-An listed it. Rescan the shared folder.");
        var stream = new FileStream(canonical, FileMode.Open, FileAccess.Read, FileShare.Read);
        if (offset > 0) stream.Seek(offset, SeekOrigin.Begin);
        return stream;
    }

    void OnUploadState(Upload u, Transfer t)
    {
        var state = t.State.HasFlag(TransferStates.InProgress) || t.State.HasFlag(TransferStates.Initializing)
            ? "transferring"
            : t.State.HasFlag(TransferStates.Completed) ? null : "queued";
        if (state == null) return; // the task's result says how it ended
        lock (_lock)
        {
            u.State = state;
            u.Bytes = t.BytesTransferred;
        }
        EmitUpload(u, force: true);
    }

    void OnUploadProgress(Upload u, Transfer t)
    {
        lock (_lock) u.Bytes = t.BytesTransferred;
        EmitUpload(u, force: false);
    }

    void FinishUpload(Upload u, string state, string? message = null)
    {
        lock (_lock)
        {
            // Gone with its session: Mai-An has already cleared it.
            if (!_uploads.Remove(u.Id)) return;
            u.State = state;
        }
        EmitUpload(u, force: true, message);
    }

    void EmitUpload(Upload u, bool force, string? message = null)
    {
        string json;
        lock (_lock)
        {
            var now = DateTime.UtcNow;
            if (!force && now - u.LastEmit < UploadProgressEvery) return;
            u.LastEmit = now;
            json = Calls.Write(w =>
            {
                w.WriteNumber("id", u.Id);
                w.WriteString("username", u.Username);
                w.WriteString("filename", u.Filename);
                w.WriteNumber("size", u.Size);
                w.WriteNumber("bytes", u.Bytes);
                w.WriteString("state", u.State);
                w.WriteString("message", message);
            });
        }
        EmitEvent("upload", json);
    }

    /// <summary>Under no lock: every upload of the ending session stops; no events.</summary>
    void DropUploads()
    {
        List<Upload> uploads;
        lock (_lock)
        {
            uploads = _uploads.Values.ToList();
            _uploads.Clear();
        }
        foreach (var u in uploads) u.Cts.Cancel();
        int limit;
        lock (_lock) limit = _slotsWifi;
        _slots = new UploadSlots(limit);
        _excluded = Array.Empty<string>();
        _privileged = new HashSet<string>(StringComparer.Ordinal);
    }
}

/// <summary>An upload refused for a reason worth telling the user.</summary>
sealed class UploadRefusedException(string message) : Exception(message);
