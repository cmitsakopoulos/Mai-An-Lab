// <copyright file="DirectSession.cs" company="Mai-An contributors">
//     Copyright (c) 2026 Mai-An contributors.
//
//     This program is free software: you can redistribute it and/or modify
//     it under the terms of the GNU General Public License as published by
//     the Free Software Foundation, version 3.
//
//     This program is distributed in the hope that it will be useful,
//     but WITHOUT ANY WARRANTY; without even the implied warranty of
//     MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
//     GNU General Public License for more details.
//
//     You should have received a copy of the GNU General Public License
//     along with this program.  If not, see https://www.gnu.org/licenses/.
//
//     This program is distributed with Additional Terms pursuant to Section 7
//     of the GPLv3.  See the LICENSE file in the root directory of this
//     project for the complete terms and conditions.
//
//     SPDX-FileCopyrightText: Mai-An contributors
//     SPDX-License-Identifier: GPL-3.0-only
// </copyright>

using System.Collections.Concurrent;
using System.Diagnostics;
using System.Net;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using Microsoft.Win32.SafeHandles;
using System.Text.Json;
using System.Text.Json.Nodes;
using Soulseek;
using IODirectory = System.IO.Directory;

namespace MaiAn.SoulseekEngine;

sealed class RouteRefusedException(string message) : InvalidOperationException(message);

sealed class DirectSession
{
    readonly int handle;
    readonly Session community;
    public DirectSession(int handle)
    {
        this.handle = handle;
        community = new Session((type, json) => Emit(new JsonObject {
            ["kind"] = "event", ["type"] = type, ["json"] = json }));
    }

    readonly ConcurrentQueue<JsonObject> events = new();
    readonly CancellationTokenSource lifetime = new();
    readonly ConcurrentDictionary<int, CancellationTokenSource> jobs = new();
    readonly ConcurrentDictionary<int, SearchRun> searches = new();
    int pendingChunks;
    const int MaxPendingChunks = 512; // session-wide, each chunk <= 64 KiB

    sealed class SearchRun
    {
        public string? Reason;
        public volatile TaskCompletionSource? Writing;
        public void Request(string reason) => Interlocked.CompareExchange(ref Reason, reason, null);
    }
    readonly record struct FileStamp(
        int Dev, ulong Ino, long Size, long MtimeSec, long MtimeNsec, long CtimeSec, long CtimeNsec);
    sealed class Pin(byte[] sha256)
    {
        public readonly byte[] Sha256 = sha256;
        public (FileStamp Stamp, bool Valid)? Verified;
    }
    sealed record LiveShares(ShareIndex Index, IReadOnlyDictionary<string, Pin> Pins);

    readonly object shareGate = new();
    ShareIndex.Builder shareBuilder = new();
    Dictionary<string, Pin> pendingPins = new(StringComparer.Ordinal);
    readonly object gate = new();
    // Replaced whole on each committed setShares. Browse, search answers and
    // every upload open read the current snapshot, so revocation is immediate.
    volatile LiveShares liveShares = new(ShareIndex.Empty, new Dictionary<string, Pin>());
    // Uploads by job, with the entry (and optional content digest) they were
    // accepted for. A new index that no longer lists that exact file/digest
    // cancels the upload, queued or not.
    readonly ConcurrentDictionary<int, (string Name, ShareIndex.Entry Entry, byte[]? Sha256)> uploads = new();
    readonly ConcurrentDictionary<int, byte> revoked = new();
    SoulseekClient? client;
    DownloadJournal journal = null!;
    readonly ConcurrentDictionary<int, DownloadJournal.Entry> downloads = new();
    readonly ConcurrentDictionary<int, byte> limited = new();
    static readonly ConcurrentDictionary<string, int> writers = new();
    volatile bool hidden;
    Task? stopping;
    int version;
    int slots = 1;
    int nextUpload;
    string music = "";
    string documents = "";
    volatile string[] excluded = [];
    // Peer message sockets, bounded so one search cannot fill the table.
    readonly PeerSockets peerSockets = new();
    readonly SearchWindows searchWindows = new();
    // The one confirmed queue: at most one active peer file.
    AlbumQueue? queue;
    RouteGuard? guard;
    string policy = Policies.Disconnect;
    Task? runner;
    string? activeKey;
    int activeJob;
    Exports.Progress? activeProgress;
    int nextQueueJob = 1 << 30;
    // Every pause starts a new run. A worker from an earlier run may still be
    // closing its socket after an immediate Resume: it records only a terminal
    // outcome and never pauses or advances the newer run.
    int runEpoch;
    int runnerEpoch = -1;

    /// <summary>Tests only: replaces the peer transfer of a queued file.</summary>
    internal Func<JsonNode, DownloadJournal.Entry, CancellationToken, Task<(string, string?)>>? FetchForTest;

    /// <summary>Tests only: a queue for this journal without a Soulseek login.</summary>
    internal void OpenForTest(DownloadJournal saved, string leavePolicy)
    {
        lock (gate)
        {
            journal = saved;
            policy = leavePolicy;
            queue = AlbumQueue.Load(journal, journal.Root);
        }
    }

    public static class Policies
    {
        public const string Disconnect = "disconnect", ContinueOverVpn = "continueOverVpn";
    }

    public JsonNode? Command(string? method, JsonElement a)
    {
        int Id() => a.GetProperty("id").GetInt32();
        switch (method)
        {
            case "poll":
                var batch = new JsonArray();
                while (batch.Count < 128 && events.TryDequeue(out var e))
                {
                    if ((string?)e["kind"] == "searchResponse") Interlocked.Decrement(ref pendingChunks);
                    batch.Add((JsonNode)e);
                }
                return batch;
            case "setup":
                using (var doc = JsonDocument.Parse(a.GetProperty("args").GetString()!))
                {
                    var p = doc.RootElement;
                    switch (a.GetProperty("method").GetString())
                    {
                        case "communityInfo":
                            return new JsonObject { ["version"] = 1 };
                        case "savedDownloads":
                            lock (gate) return new JsonObject { ["rows"] = queue!.SavedDownloads() };
                        case "downloadImported":
                            lock (gate) ReadEntry(p).MarkImported(p.GetProperty("path").GetString()!,
                                p.TryGetProperty("published", out var resultPath) ? resultPath.GetString() : null);
                            break;
                        case "queueStatus":
                            lock (gate) return QueueView();
                        case "queuePause":
                            lock (gate) PauseQueue(AlbumQueue.Reasons.User, "You paused the album. Tap Resume album to continue.");
                            return QueueView();
                        case "queueResume":
                            return ResumeQueue();
                        case "queueReplace":
                            return ReplaceQueued(p);
                        case "queueCancel":
                            lock (gate) CancelQueued(p.GetProperty("key").GetString()!, CancelText(p, "track"));
                            return QueueView();
                        case "queueCancelAll":
                            lock (gate)
                            {
                                var all = queue ?? throw new InvalidOperationException("Start a session first.");
                                var text = CancelText(p, "album");
                                foreach (var row in QueueKeys()) CancelQueued(row, text);
                            }
                            return QueueView();
                        case "queueClearFinished":
                            lock (gate)
                            {
                                queue!.ClearTerminal(p.GetProperty("targets"));
                                EmitQueue();
                                return QueueView();
                            }
                        case "routeStatus":
                            lock (gate) return new JsonObject { ["policy"] = policy,
                                ["verified"] = guard != null && guard.LostWhy == null,
                                ["evidence"] = guard?.Evidence.Json(), ["lost"] = guard?.LostWhy };
                        case "discardDownload":
                            lock (gate)
                            {
                                journal.RecoverSelection();
                                var discarded = ReadEntry(p);
                                foreach (var job in downloads)
                                    if (job.Value.Metadata == discarded.Metadata) Cancel(job.Key);
                                discarded.Discard();
                            }
                            break;
                        case "setReviewedShares":
                        case "setShares":
                            lock (shareGate) AddSharesPart(p);
                            break;
                        case "shareStatus":
                            return ShareStatus();
                        case "setUploadLimits":
                            slots = Math.Min((int)Calls.Num(p, "wifi", 1, 10), (int)Calls.Num(p, "cellular", 1, 10));
                            break;
                        case "setClientVersion":
                            version = (int)Calls.Num(p, "version", 1, int.MaxValue);
                            break;
                        case "storageAccess":
                            return new JsonObject { ["granted"] = true };
                        case "cancelUpload":
                            Cancel(-p.GetProperty("id").GetInt32());
                            break;
                        default:
                            if (hidden) throw new InvalidOperationException("Open Mai-An to use community features.");
                            var call = a.GetProperty("method").GetString()!;
                            // The user asked for this peer: its sockets go past the bound,
                            // even mid-flood (the flag flows into the browse's own task).
                            if (call is not ("browse" or "userInfo")) return community.Call(call, p.GetRawText());
                            PeerSockets.Asked.Value = true;
                            try { return community.Call(call, p.GetRawText()); }
                            finally { PeerSockets.Asked.Value = false; }
                    }
                }
                return null;
            case "connect":
                Connect(a).GetAwaiter().GetResult();
                return null;
            case "search":
                var query = a.GetProperty("query").GetString()!;
                var searchId = Id();
                var run = new SearchRun();
                if (!searches.TryAdd(searchId, run)) throw new InvalidOperationException("Duplicate search.");
                try { StartJob(searchId, (ct, id) => Search(id, query, run, ct)); }
                catch { searches.TryRemove(searchId, out _); throw; }
                return null;
            case "stageDownloads":
                lock (gate)
                {
                    lifetime.Token.ThrowIfCancellationRequested();
                    journal.Stage(a.GetProperty("files").EnumerateArray().Select(ReadEntry));
                }
                return null;
            case "queueAdd":
                // The route check may wait; never under the gate (OnRouteLost takes it).
                if (guard?.Recheck() is string unverified) throw new InvalidOperationException(unverified);
                lock (gate)
                {
                    lifetime.Token.ThrowIfCancellationRequested();
                    if (hidden) throw new InvalidOperationException("Open Mai-An to confirm downloads.");
                    var q = queue ?? throw new InvalidOperationException("Start a session first.");
                    if (guard?.LostWhy is string lost) throw new InvalidOperationException(lost);
                    var entries = a.GetProperty("files").EnumerateArray().Select(ReadEntry).ToList();
                    var added = q.Append(entries, policy);
                    if (added > 0) q.Run(policy);
                    EnsureRunner();
                    EmitQueue();
                    var view = QueueView();
                    view["added"] = added;
                    return view;
                }
            case "download":
                var entry = ReadEntry(a);
                var id = Id();
                lock (gate)
                {
                    lifetime.Token.ThrowIfCancellationRequested();
                    if (hidden) throw new InvalidOperationException("Open Mai-An to start the download.");
                    if (!writers.TryAdd(entry.Metadata, id)) throw new IOException("This download is already closing or running.");
                    try
                    {
                        entry.Prepare();
                        entry.Retry();
                        downloads[id] = entry;
                        var status = new Exports.Progress(entry.Bytes);
                        Exports.Status[(handle, id)] = status;
                        var request = a.Clone();
                        StartJob(id, async (ct, _) =>
                        {
                            await Download(id, request.GetProperty("username").GetString()!,
                                request.GetProperty("filename").GetString()!,
                                request.TryGetProperty("latin1Filename", out var latin) && latin.GetBoolean(),
                                entry, status, (state, bytes, message, path) => Emit(new JsonObject {
                                    ["kind"] = "transfer", ["id"] = id,
                                    ["json"] = Json.Transfer(state, bytes, message: message, localPath: path) }), ct);
                        });
                    }
                    catch
                    {
                        writers.TryRemove(entry.Metadata, out _);
                        downloads.TryRemove(id, out _);
                        Exports.Status.TryRemove((handle, id), out _);
                        throw;
                    }
                }
                return null;
            case "limited":
                if (downloads.ContainsKey(Id())) limited.TryAdd(Id(), 0);
                return null;
            case "cancel":
                var reason = a.TryGetProperty("reason", out var why) ? why.GetString() : null;
                Cancel(Id(), reason is "stop" or "replaced" or "cap" ? reason : "cancelled");
                return null;
            default: throw new InvalidOperationException("Unknown iPhone engine command.");
        }
    }

    DownloadJournal.Entry ReadEntry(JsonElement p) => journal.Open(
        p.GetProperty("username").GetString()!, p.GetProperty("filename").GetString()!,
        p.TryGetProperty("latin1Filename", out var l) && l.GetBoolean(),
        p.GetProperty("size").GetInt64(), p.GetProperty("musicFile").GetBoolean(),
        p.TryGetProperty("requestedTier", out var tier) ? tier.GetString() : null);

    async Task Connect(JsonElement args)
    {
        var host = "server.slsknet.org";
        var port = 2271;
        var fixture = args.TryGetProperty("fixtureHost", out var fixtureHost);
        INetView net = new SystemNetView();
        var journalHost = host;
        if (fixture)
        {
#if DIRECT_SIMULATOR
            var bytes = IPAddress.Parse(fixtureHost.GetString()!).GetAddressBytes();
            if (bytes.Length != 4 || !(bytes[0] == 127 || bytes[0] == 10 || bytes[0] == 192 && bytes[1] == 168 ||
                bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31))
                throw new InvalidOperationException("The simulator fixture needs a private IPv4 address.");
            host = journalHost = fixtureHost.GetString()!;
            port = args.GetProperty("fixturePort").GetInt32();
            // The simulator fixture treats loopback as its tunnel: the same
            // kernel binding, bound DNS and route checks, on a local network.
            if (args.TryGetProperty("fixtureDnsPort", out var dnsPort))
            {
                net = new FixtureNetView(new IPEndPoint(IPAddress.Loopback, dnsPort.GetInt32()),
                    args.GetProperty("queueRoot").GetString()!);
                host = args.GetProperty("fixtureName").GetString()!;
            }
#else
            throw new InvalidOperationException("Fixture connections are unavailable on this device.");
#endif
        }
        var user = args.GetProperty("username").GetString()!;
        music = Path.GetFullPath(args.GetProperty("music").GetString()!);
        documents = Path.GetDirectoryName(Path.GetFullPath(args.GetProperty("downloadsRoot").GetString()!))!;
        // The setup and connect commands run in a worker isolate. Verify
        // initial pins here, before peers can ask to browse the library.
        var initialShares = Listed(liveShares);
        journal = new DownloadJournal(Path.Combine(args.GetProperty("queueRoot").GetString()!,
            DownloadJournal.Key(journalHost, user)), music, args.GetProperty("downloadsRoot").GetString()!);
        policy = args.TryGetProperty("routePolicy", out var requested) && requested.GetString() == Policies.ContinueOverVpn
            ? Policies.ContinueOverVpn : Policies.Disconnect;
        lock (gate)
        {
            // Relaunch: a queue that was running comes back paused, with its partials.
            queue = AlbumQueue.Load(journal, journal.Root);
            AdoptSaved();
        }
        var listenPort = fixture ? args.GetProperty("listenPort").GetInt32() : 0;
        IPAddress? serverAddress = null;
        // Public Direct always needs the verified VPN; the leave choice only
        // changes the lifecycle. Simulator fixtures without a fixture
        // resolver keep their plain loopback transport.
        if (!fixture || net is not SystemNetView)
        {
            // Fail closed: no socket, DNS query or login before the route is verified.
            // An iPhone app starts with 256 descriptors; one search can hold a
            // socket per answering peer. Raised before any socket of the session.
            var (softBefore, softAfter) = Descriptors.EnsureSoftLimit(4096);
            peerSockets.Limit((int)Math.Min(softAfter, int.MaxValue));
            var (opened, why) = await RouteGuard.OpenAsync(net, host, OnRouteLost, lifetime.Token,
                probes: net.FixtureProbes, note: n =>
                {
                    n["softRaised"] = new JsonArray(softBefore, softAfter);
                    Emit(new JsonObject { ["kind"] = "event", ["type"] = "routeCheck", ["json"] = n.ToJsonString() });
                });
            if (opened == null) throw new RouteRefusedException(why ?? "The VPN route could not be verified.");
            lock (gate)
            {
                if (lifetime.IsCancellationRequested) { opened.Dispose(); throw new OperationCanceledException(); }
                guard = opened;
            }
            serverAddress = opened.Evidence.Server[0];
        }
        // Soulseek.NET creates the socket, then calls configureSocket; a
        // refusal there is never disposed by it, so the descriptor stayed
        // open until a GC (build 38: the table stayed full after a busy
        // search). Every refused socket is closed here, at once.
        void BindOrClose(Socket s, bool peer)
        {
            try { guard!.Bind(s); }
            catch
            {
                if (peer) peerSockets.RouteRefused();
                s.Dispose();
                throw;
            }
        }
        ConnectionOptions Bound(int connectTimeout = 10000) => new(connectTimeout: connectTimeout,
            configureSocket: s => BindOrClose(s, false));
        // Peer message connections (search replies, browsing, transfer
        // negotiation) within PeerSockets' bound; transfers, the server and
        // the distributed network are never counted or reclaimed.
        ConnectionOptions PeerBound() => new(connectTimeout: 10000, configureSocket: s =>
        {
            if (!peerSockets.Admit(s, Busy))
            {
                s.Dispose();
                throw new SocketException((int)SocketError.TooManyOpenSockets);
            }
            BindOrClose(s, true);
        }) { PeerActivity = peerSockets.Observe, SearchActivity = searchWindows.Count };
        // Endpoints of transfers in flight: their peers' connections are kept.
        HashSet<IPAddress> Busy()
        {
            var c = client;
            if (c == null) return [];
            try
            {
                return c.Downloads.Concat(c.Uploads).Select(t => t.IPEndPoint?.Address)
                    .OfType<IPAddress>().ToHashSet();
            }
            catch (InvalidOperationException) { return []; }
        }
        Soulseek.Directory DirectoryEntry(string folder, IEnumerable<ShareIndex.Entry> entries) =>
            new(folder, entries.Select(e => new Soulseek.File(1,
                e.VirtualPath[(e.VirtualPath.LastIndexOf('\\') + 1)..], e.Size, Path.GetExtension(e.RealPath).TrimStart('.'))));
        var options = new SoulseekClientOptions(
            // Peers can finish an old search after we reconnect. Replies carry
            // only the token, so don't restart the sequence at zero each login.
            startingToken: RandomNumberGenerator.GetInt32(1, int.MaxValue),
            autoAcknowledgePrivateMessages: false, acceptPrivateRoomInvitations: false,
            browseResponseResolver: (_, _) =>
            {
                if (hidden) return Task.FromResult(new BrowseResponse([]));
                var now = liveShares;
                return Task.FromResult(new BrowseResponse(
                    now.Index.Browse(excluded).Select(g => g.Where(e => Present(now, e)).ToList())
                        .Where(g => g.Count > 0)
                        .Select(g => DirectoryEntry(g[0].Folder, g))));
            },
            directoryContentsResolver: (_, _, _, folder) =>
            {
                if (hidden) return Task.FromResult<IEnumerable<Soulseek.Directory>>([]);
                var now = liveShares;
                var entries = now.Index.Folder(folder, excluded).Where(e => Present(now, e)).ToList();
                return Task.FromResult<IEnumerable<Soulseek.Directory>>(
                    entries.Count > 0 ? [DirectoryEntry(folder, entries)] : []);
            },
            userInfoResolver: (_, _) => Task.FromResult(new UserInfo("Mai An for iPhone", uploadSlots: slots,
                queueLength: 0, hasFreeUploadSlot: !hidden && jobs.Keys.Count(i => i < 0) < slots)),
            listenPort: listenPort > 0 ? listenPort : 50000,
            enableListener: listenPort > 0, enableDistributedNetwork: initialShares.Files > 0,
            acceptDistributedChildren: false, distributedChildLimit: 0, messageTimeout: 12000,
            maximumConcurrentUploads: slots,
            serverConnectionOptions: guard == null ? null : Bound(),
            peerConnectionOptions: guard == null ? new ConnectionOptions { SearchActivity = searchWindows.Count } : PeerBound(),
            transferConnectionOptions: guard == null ? null : Bound(),
            distributedConnectionOptions: guard == null ? null : Bound(),
            incomingConnectionOptions: guard == null ? null : new ConnectionOptions(configureSocket: AcceptBound),
            listenIPAddress: guard?.Evidence.Local,
            searchResponseResolver: (_, token, query) =>
            {
                if (hidden) return Task.FromResult<SearchResponse>(null!);
                var now = liveShares;
                var files = now.Index.Search(query.SearchText, excluded).Where(e => Present(now, e)).Select(e =>
                    new Soulseek.File(1, e.VirtualPath, e.Size, Path.GetExtension(e.RealPath).TrimStart('.'))).ToList();
                return Task.FromResult(files.Count == 0 ? null! : new SearchResponse(user, token, true, 0, 0, files));
            },
            enqueueDownload: EnqueueUpload);
        var c = new SoulseekClient(version, options);
        lock (gate)
        {
            if (lifetime.IsCancellationRequested) { c.Dispose(); throw new OperationCanceledException(); }
            client = c;
            community.Attach(c);
        }
        c.ExcludedSearchPhrasesReceived += (_, phrases) => excluded = phrases.Where(p => p.Length > 0).ToArray();
        c.Disconnected += (_, e) => OnDisconnected(e.Exception);
        using var login = CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);
        login.CancelAfter(TimeSpan.FromSeconds(30));
        try
        {
            var address = serverAddress ?? (await Dns.GetHostAddressesAsync(host, login.Token)).First();
            await c.ConnectAsync(address.ToString(), port, user, args.GetProperty("password").GetString()!, login.Token);
            lock (gate) if (!hidden && !lifetime.IsCancellationRequested) community.Online(c, () => !hidden);
            var counts = Listed(liveShares);
            await c.SetSharedCountsAsync(counts.Folders, counts.Files, login.Token);
        }
        catch (LoginRejectedException)
        {
            throw new InvalidOperationException("Soulseek refused the login. Check the username and password in Soulseek account.");
        }
        catch (Exception) when (!lifetime.IsCancellationRequested)
        {
            throw new InvalidOperationException(guard?.LostWhy ?? (guard != null
                ? "Could not reach the Soulseek server through the verified VPN. Check the VPN and try again."
                : "Could not reach the Soulseek server. Check cellular data or Wi-Fi on this iPhone and try again."));
        }
    }

    // A failed write can raise Disconnected inside WriteAsync. Dart stops
    // listening on "ended". Allow the failing writer to enqueue its summary
    // first, without blocking teardown or waiting for a search to time out.
    async Task ReportDisconnect(JsonObject end)
    {
        var writes = searches.Values.Select(run => run.Writing?.Task)
            .OfType<Task>().Where(task => !task.IsCompleted).ToArray();
        if (writes.Length > 0)
        {
            try { await Task.WhenAll(writes).WaitAsync(TimeSpan.FromMilliseconds(250)); }
            catch (TimeoutException) { }
        }
        Emit(end);
    }

    // Accepted connections must have arrived at the tunnel's own address.
    void AcceptBound(Socket socket)
    {
        var g = guard ?? throw new SocketException((int)SocketError.NetworkUnreachable);
        if (!socket.Connected) { g.Bind(socket); return; }
        var local = (socket.LocalEndPoint as IPEndPoint)?.Address;
        if (local is { IsIPv4MappedToIPv6: true }) local = local.MapToIPv4();
        if (g.LostWhy != null || g.Settling || local == null || !local.Equals(g.Evidence.Local))
        {
            socket.Dispose();
            throw new SocketException((int)SocketError.NetworkUnreachable);
        }
    }

    static string RouteEnd(string code) => code == AlbumQueue.Reasons.VpnChanged ? "vpnChanged" : "network";

    internal void OnDisconnected(Exception? error)
    {
        lock (gate)
        {
            if (lifetime.IsCancellationRequested) return;
            var lost = guard?.LostWhy;
            var kick = error is KickedFromServerException;
            var message = lost ?? (kick
                ? "Another client signed in with this account."
                : "The Soulseek connection ended. Check the iPhone’s connection and start a session again.");
            PauseQueue(lost != null ? guard!.LostCode : kick ? AlbumQueue.Reasons.Kicked : AlbumQueue.Reasons.SessionEnded,
                message + " Tap Resume album to continue.");
            var end = Ended(lost != null ? RouteEnd(guard!.LostCode) : kick ? "kicked" : "disconnected", message, lost != null ? guard!.LostCode : null);
            if (kick || lost != null) Emit(end);
            else _ = ReportDisconnect(end);
        }
    }

    void EmitEnd(string reason, string message) =>
        Emit(new JsonObject { ["kind"] = "ended", ["reason"] = reason, ["message"] = message });

    internal void OnRouteLost(string code, string why, JsonObject? check = null)
    {
        // Fail closed at once: pause and save, then close every socket.
        lock (gate) PauseQueue(code, why + " Tap Resume album once the VPN is back.");
        Emit(new JsonObject { ["kind"] = "event", ["type"] = "route", ["json"] = new JsonObject {
            ["verified"] = false, ["reason"] = code, ["message"] = why }.ToJsonString() });
        var ended = Ended(RouteEnd(code), why, code);
        // Quiet diagnostics: cause, samples and time, for the journal only.
        if (check != null) ended["check"] = check.DeepClone();
        Emit(ended);
        _ = Stop();
    }

    // Every end carries its reason; a missing reason used to read as a kick.
    static JsonObject Ended(string reason, string message, string? code = null) => new()
    {
        ["kind"] = "ended", ["reason"] = reason, ["message"] = message, ["code"] = code,
    };

    /// <summary>Called by the app's NWPathMonitor on every path change.</summary>
    public void NetworkChanged() => guard?.Poke();

    public void Pause(int id) => Cancel(id);

    /// <summary>UIKit's execution grant for the queue ended.</summary>
    public void PauseForExecution()
    {
        lock (gate) PauseQueue(AlbumQueue.Reasons.ExecutionEnded,
            "iOS stopped background time for Mai-An. Progress is saved. Tap Resume album to continue.");
    }

    bool QueueRunning => queue?.State == "running" && runner is { IsCompleted: false };

    public void Visibility(bool background)
    {
        lock (gate)
        {
            hidden = background;
            if (!background) return;
            foreach (var id in jobs.Keys)
                if (!downloads.ContainsKey(id)) Cancel(id, "background");
            // Continue only an explicitly started queue, only over the verified VPN.
            var work = QueueRunning || !downloads.IsEmpty;
            // UIKit's main thread, under the gate: one sample, no waiting.
            var keep = work && policy == Policies.ContinueOverVpn && guard is { LostWhy: null } && guard.CheckNow() == null;
            if (keep) return;
            var message = !work ? "No download is running in the background."
                : policy == Policies.ContinueOverVpn
                ? "The VPN could not be verified when you left, so Mai-An paused the album and disconnected. Tap Resume album to continue."
                : "You left Mai-An, so it paused the album and disconnected. Tap Resume album to continue.";
            if (queue?.State == "running") PauseQueue(AlbumQueue.Reasons.LeftApp, message);
            foreach (var id in downloads.Keys) Cancel(id);
            EndBackground(message, work && policy == Policies.ContinueOverVpn ? "network" : "background");
        }
    }

    string BackgroundEnd() => queue?.State switch
    {
        "finished" => "No downloads are running in the background.",
        "paused" => (string?)QueueView()["pause"]?["message"] ?? "The album paused in the background.",
        _ => "No download is running in the background.",
    };

    void EndBackground(string message, string? reason = null)
    {
        EmitEnd(reason ?? (queue?.State == "paused" ? "background" : "drained"), message);
        _ = Stop();
    }

    public Task Stop()
    {
        lock (gate)
        {
            if (stopping != null) return stopping;
            PauseQueue(AlbumQueue.Reasons.SessionEnded, "The Soulseek session ended. Progress is saved. Tap Resume album to continue.");
            // Cancellation is marked immediately. Never wait for a socket's
            // teardown callbacks on the UIKit expiration or scene thread.
            var cancelling = lifetime.CancelAsync();
            var c = client;
            guard?.Dispose();
            return stopping = Task.WhenAll(cancelling, Task.Run(() => {
                community.End();
                c?.Dispose();
            }));
        }
    }

    void Emit(JsonObject e)
    {
        if (!lifetime.IsCancellationRequested) events.Enqueue(e);
    }

    void StartJob(int id, Func<CancellationToken, int, Task> work)
    {
        CancellationTokenSource source;
        lock (gate)
        {
            lifetime.Token.ThrowIfCancellationRequested();
            if (hidden) throw new DownloadEnqueueException("The iPhone is in the background.");
            source = CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);
            if (!jobs.TryAdd(id, source)) { source.Dispose(); throw new InvalidOperationException("Duplicate transfer."); }
        }
        _ = Task.Run(async () =>
        {
            try { await work(source.Token, id); }
            finally { jobs.TryRemove(id, out _); source.Dispose(); }
        });
    }

    void Cancel(int id, string reason = "cancelled")
    {
        if (searches.TryGetValue(id, out var run)) run.Request(reason);
        if (jobs.TryGetValue(id, out var source))
            try { _ = source.CancelAsync(); } catch (ObjectDisposedException) { }
    }

    async Task Search(int id, string query, SearchRun run, CancellationToken ct)
    {
        string? error = null;
        var outcome = "completed";
        int responses = 0, files = 0, locked = 0, chunks = 0;
        var users = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var window = searchWindows.Begin();
        var round = peerSockets.NewSearch();
        var phase = "pending";
        const int maxResponses = 250, maxFiles = 25000;
        try
        {
            await client!.SearchAsync(SearchQuery.FromText(query), response =>
            {
                // Callbacks run concurrently. A response admitted before Stop
                // finishes before the terminal event. Never admit another one.
                lock (run)
                {
                    if (ct.IsCancellationRequested || Volatile.Read(ref run.Reason) != null) return;
                    responses++;
                    users.Add(response.Username);
                    locked += Math.Min(response.LockedFileCount, maxFiles - locked);
                    var accepted = response.Files.Take(Math.Min(Json.MaxFilesPerResponse, maxFiles - files)).ToList();
                    // The backlog can fill partway through a response.
                    // Count only files in chunks actually placed on the wire.
                    int serialized = files;
                    foreach (var json in Json.Responses(response.Username, response.HasFreeUploadSlot,
                        response.UploadSpeed, response.QueueLength, accepted, extra: null, fileFields: (writer, file) =>
                        {
                            serialized++;
                            if (file.FilenameEncoding == CharacterEncoding.ISO88591)
                                writer.WriteBoolean("latin1Filename", true);
                        }))
                    {
                        if (Interlocked.Increment(ref pendingChunks) > MaxPendingChunks)
                        {
                            Interlocked.Decrement(ref pendingChunks);
                            Cancel(id, "cap");
                            return;
                        }
                        files = serialized;
                        chunks++;
                        Emit(new JsonObject { ["kind"] = "searchResponse", ["id"] = id, ["json"] = json });
                    }
                    if (responses >= maxResponses || files >= maxFiles || response.FileCount > accepted.Count)
                        Cancel(id, "cap");
                }
            }, options: new SearchOptions(searchTimeout: 15000,
                responseFilter: r => r.Username.Length is > 0 and <= 64,
                fileFilter: f => f.Filename.Length is > 0 and <= 1024 && f.Size >= 0,
                stateChanged: state =>
                {
                    if (state.Search.State == SearchStates.Queued) phase = "queued";
                    if (state.Search.State == SearchStates.InProgress)
                    {
                        phase = "written";
                        run.Writing?.TrySetResult();
                    }
                })
            {
                BeforeWrite = () =>
                {
                    phase = "writing";
                    run.Writing = new(TaskCreationOptions.RunContinuationsAsynchronously);
                }
            }, cancellationToken: ct);
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested) { outcome = "cancelled"; }
        catch (ArgumentException) when (phase == "pending")
        {
            error = "Search needs at least one word with two or more characters.";
            outcome = "failed";
        }
        catch (Exception)
        {
            if (phase == "writing") phase = "writeFailed";
            error = phase switch
            {
                "writeFailed" => "Couldn’t send the search. Try again.",
                "written" => "Couldn’t finish the search. Try again.",
                _ => "Couldn’t start the search. Try again."
            };
            outcome = "failed";
        }
        finally
        {
            lock (run)
            {
                var reason = outcome == "failed" ? outcome : run.Reason ?? outcome;
                if (reason == "cap") outcome = "truncated";
                else if (reason != "completed" && reason != "failed") outcome = "cancelled";
                if (outcome == "cancelled" && reason != "stop") error = "Operation cancelled";
                var stats = peerSockets.Stats(round);
                stats["phase"] = phase;
                stats["window"] = searchWindows.End(window);
                stats["responses"] = responses;
                stats["users"] = users.Count;
                stats["files"] = files;
                stats["locked"] = locked;
                stats["chunks"] = chunks;
                stats["outcome"] = outcome;
                stats["reason"] = reason;
                Emit(new JsonObject { ["kind"] = "event", ["type"] = "searchStats", ["json"] = stats.ToJsonString() });
                Emit(new JsonObject { ["kind"] = "searchDone", ["id"] = id, ["error"] = error, ["stats"] = stats.DeepClone() });
                run.Writing?.TrySetResult();
                searches.TryRemove(id, out _);
            }
        }
    }

    /// <summary>One file. Returns completed, refused, failed or interrupted.</summary>
    async Task<(string State, string? Message)> Download(int id, string peer, string name, bool latin1,
        DownloadJournal.Entry entry, Exports.Progress status, Action<string, long, string?, string?> report,
        CancellationToken ct)
    {
        var encoding = latin1 ? CharacterEncoding.ISO88591 : CharacterEncoding.UTF8;
        var size = entry.Size;
        var bytes = entry.Bytes;
        var progress = new Stopwatch();
        // The album's own peer sockets (negotiation and transfer) go past the
        // bound, even mid-flood; scoped to this download's async flow.
        PeerSockets.Asked.Value = true;
        var succeeded = false;
        void Report(string state, string? error = null, string? path = null) =>
            report(state, bytes, error ?? (limited.ContainsKey(id) && state is "transferring" or "queuedRemotely"
                    ? "iOS granted limited background time. Progress is saved if it pauses." : null), path);
        async Task<Transfer> Receive()
        {
            var previous = entry.Bytes;
            var offset = Math.Max(0, previous - 65536);
            if (new DriveInfo(Path.GetDirectoryName(entry.Partial)!).AvailableFreeSpace < size - previous)
                throw new IOException("There is not enough free storage on this iPhone.");
            return await client!.DownloadAsync(peer, name, () =>
            {
                lock (gate)
                {
                    ct.ThrowIfCancellationRequested();
                    return Task.FromResult<Stream>(new ResumeStream(entry.Partial, previous, offset));
                }
            }, size, startOffset: offset, options: new TransferOptions(filenameEncoding: encoding,
                seekOutputStreamAutomatically: false, disposeOutputStreamOnCompletion: true, stateChanged: e =>
                {
                    if (e.Transfer.State.HasFlag(TransferStates.Queued | TransferStates.Remotely))
                        Report("queuedRemotely");
                }, progressUpdated: e =>
                {
                    bytes = Math.Max(previous, e.Transfer.BytesTransferred);
                    Interlocked.Exchange(ref status.Bytes, bytes);
                    if (bytes > 0 && (!progress.IsRunning || progress.ElapsedMilliseconds >= 250))
                    {
                        Report("transferring");
                        progress.Restart();
                    }
                }), cancellationToken: ct);
        }

        try
        {
            ct.ThrowIfCancellationRequested();
            var completed = entry.View()["localPath"]?.GetValue<string>();
            if (completed == null)
            {
                var checkpoint = entry.Bytes;
                Transfer transfer;
                try { transfer = await Receive(); }
                catch (Exception e) when (!ct.IsCancellationRequested && entry.Bytes > checkpoint &&
                    client!.State.HasFlag(SoulseekClientStates.LoggedIn) &&
                    e is not (TransferRejectedException or TransferSizeMismatchException) &&
                    e.GetBaseException() is not InvalidDataException && (e is SoulseekClientException or TimeoutException))
                {
                    bytes = entry.Bytes;
                    Report("requested", "Connection interrupted. Reconnecting to the peer…");
                    await Task.Delay(TimeSpan.FromSeconds(2), ct);
                    transfer = await Receive();
                }
                lock (gate)
                {
                    ct.ThrowIfCancellationRequested();
                    if (transfer.BytesTransferred != size || entry.Bytes != size) throw new IOException("Incomplete file.");
                    completed = entry.Publish();
                }
            }
            bytes = size;
            succeeded = true;
            Report("completed", path: completed);
            return ("completed", null);
        }
        catch (Exception e)
        {
            bytes = entry.Bytes;
            var refusal = e is TransferRejectedException;
            var invalid = e is TransferSizeMismatchException || e.GetBaseException() is InvalidDataException;
            lock (gate)
            {
                if (!ct.IsCancellationRequested && (refusal || invalid))
                {
                    var message = refusal ? $"{peer} declined the download. {e.Message}. Choose another shared copy."
                        : "The peer's file changed or the saved offset did not match. Choose a fresh copy.";
                    entry.Fail(message);
                    Report("failed", message);
                    return (refusal ? "refused" : "failed", message);
                }
                var reason = ct.IsCancellationRequested ? "Execution stopped" : e.GetBaseException().Message;
                // The queue supplies its own recovery action. Its row displays
                // the receipt's byte count, which may differ from this peer's.
                var paused = reason.TrimEnd('.') + ".";
                Report("interrupted", $"Paused. {paused} Tap Resume to continue.");
                return ("interrupted", paused);
            }
        }
        finally
        {
            lock (gate)
            {
                Interlocked.Exchange(ref status.Bytes, succeeded ? -2 : -1);
                limited.TryRemove(id, out _);
                writers.TryRemove(entry.Metadata, out _);
                downloads.TryRemove(id, out _);
                if (hidden && downloads.IsEmpty && !QueueRunning) EndBackground(BackgroundEnd());
            }
        }
    }

    // ── The confirmed queue ─────────────────────────────────────────────

    JsonObject QueueView()
    {
        var q = queue;
        if (q == null) return new JsonObject { ["state"] = "none", ["items"] = new JsonArray() };
        var view = q.Snapshot(key => key == activeKey && activeProgress is { } live
            ? Math.Max(0, Interlocked.Read(ref live.Bytes)) : 0);
        view["route"] = guard == null ? null : new JsonObject {
            ["verified"] = guard.LostWhy == null, ["evidence"] = guard.Evidence.Json(), ["lost"] = guard.LostWhy };
        view["sessionPolicy"] = policy;
        // A running queue must have a live worker: otherwise it is dead, not
        // waiting, and Resume album restarts it.
        view["worker"] = runner is { IsCompleted: false };
        if (activeKey != null)
            foreach (var row in view["items"]!.AsArray())
                if ((string?)row!["key"] == activeKey)
                    row["wait"] = new JsonObject
                    {
                        ["phase"] = activePhase, ["since"] = activeSince.ToString("O"),
                        ["placeInQueue"] = activePlace,
                    };
        return view;
    }

    // What the active file is waiting for, and since when.
    string activePhase = "connecting";
    DateTimeOffset activeSince;
    int? activePlace;

    void Phase(string phase)
    {
        if (phase == activePhase) return;
        activePhase = phase;
        activeSince = DateTimeOffset.UtcNow;
        if (phase != "queuedRemotely") activePlace = null;
    }

    /// <summary>Asks the peer for our place in its queue while we wait in it.</summary>
    async Task WatchPlace(string peer, string name, string key, CancellationToken ct)
    {
        await Task.Delay(TimeSpan.FromSeconds(3), ct);
        while (!ct.IsCancellationRequested)
        {
            lock (gate) if (activeKey != key || activePhase != "queuedRemotely") return;
            try
            {
                var place = await client!.GetDownloadPlaceInQueueAsync(peer, name, ct);
                lock (gate) if (activeKey == key) activePlace = place;
                EmitQueue();
            }
            catch (OperationCanceledException) { return; }
            catch (Exception) { }
            await Task.Delay(TimeSpan.FromSeconds(60), ct);
        }
    }

    long lastQueueEmit;

    void EmitQueue(bool progress = false)
    {
        var now = Environment.TickCount64;
        if (progress && now - Interlocked.Read(ref lastQueueEmit) < 250) return;
        Interlocked.Exchange(ref lastQueueEmit, now);
        JsonObject view;
        lock (gate) view = QueueView();
        Emit(new JsonObject { ["kind"] = "event", ["type"] = "queue", ["json"] = view.ToJsonString() });
    }

    List<string> QueueKeys() => queue == null ? [] :
        QueueView()["items"]!.AsArray().Select(r => (string)r!["key"]!).ToList();

    /// <summary>Under gate. Saves the reason before closing the active file's socket.</summary>
    void PauseQueue(string reason, string message)
    {
        var q = queue;
        if (q == null || q.State != "running") return;
        q.Pause(reason, message);
        runEpoch++;
        if (activeJob != 0) Cancel(activeJob);
        EmitQueue();
    }

    /// <summary>
    /// Who stopped a track, saved with it, so a cancellation always says
    /// where it came from: this iPhone's row or album button, another
    /// source replacing it, or a paired device.
    /// </summary>
    static (string Text, string By) CancelText(JsonElement p, string scope)
    {
        var by = p.TryGetProperty("by", out var b) && b.ValueKind == JsonValueKind.String ? b.GetString()! : "unknown";
        var detail = p.TryGetProperty("detail", out var d) && d.ValueKind == JsonValueKind.String ? d.GetString() : null;
        var text = by switch
        {
            "user" when scope == "album" => "You cancelled the rest of the album on this iPhone.",
            "user" => "You stopped this track on this iPhone.",
            "replaced" => detail == null ? "Replaced by a copy from another person." : $"Replaced by a copy from {detail}.",
            "remote" => detail == null ? "Stopped from a paired device." : $"Stopped from {detail}.",
            _ => "Stopped (the app did not say why).",
        };
        return (text, by);
    }

    void CancelQueued(string key, (string Text, string By) why)
    {
        var q = queue ?? throw new InvalidOperationException("Start a session first.");
        var item = q.Find(key);
        if (item == null || AlbumQueue.States.Terminal((string)item["state"]!)) return;
        var entry = q.EntryOf(item);
        if (why.By == "restore")
        {
            var closing = activeKey == key && activeJob != 0;
            if (closing && entry.View(refresh: true)["localPath"] != null) return;
            if (q.Restore(item, "Stopped this alternative.", closing))
            {
                if (closing) Cancel(activeJob);
                if (!q.HasUnfinished && q.State == "running") q.Finish();
                EmitQueue();
            }
            return;
        }
        item["cancelledBy"] = why.By;
        item["cancelledAt"] = DateTimeOffset.UtcNow.ToString("O");
        // Intent first, so a crash cannot resurrect a cancellation.
        q.Set(item, AlbumQueue.States.Cancelled, why.Text);
        if (key == activeKey && activeJob != 0) Cancel(activeJob);
        else entry.Discard();
        if (!q.HasUnfinished && q.State == "running") q.Finish();
        EmitQueue();
    }

    JsonObject ReplaceQueued(JsonElement p)
    {
        if (guard?.Recheck() is string unverified) throw new RouteRefusedException(unverified);
        lock (gate)
        {
            lifetime.Token.ThrowIfCancellationRequested();
            if (hidden) throw new InvalidOperationException("Open Mai-An to change source.");
            var q = queue ?? throw new InvalidOperationException("Start a session first.");
            if (guard?.LostWhy is string why) throw new RouteRefusedException(why);
            var key = p.GetProperty("key").GetString()!;
            if (activeKey == key && !jobs.ContainsKey(activeJob))
                throw new InvalidOperationException("This download is changing. Try again in a moment.");
            var finished = q.State == "finished";
            q.Replace(key, ReadEntry(p.GetProperty("file")), policy);
            // The queue is durable. The old worker sees that its key has
            // left the queue and moves on without discarding its receipt.
            if (activeKey == key) Cancel(activeJob);
            if (finished) runEpoch++;
            EnsureRunner();
            EmitQueue();
            return QueueView();
        }
    }

    JsonObject ResumeQueue()
    {
        // The route check may wait; never under the gate (OnRouteLost takes it).
        if (guard?.Recheck() is string unverified) throw new RouteRefusedException(unverified);
        lock (gate)
        {
            lifetime.Token.ThrowIfCancellationRequested();
            if (hidden) throw new InvalidOperationException("Open Mai-An to resume the album.");
            var q = queue ?? throw new InvalidOperationException("Start a session first.");
            if (guard?.LostWhy is string why) throw new RouteRefusedException(why);
            if (q.HasUnfinished)
            {
                q.Run(policy);
                EnsureRunner();
            }
            EmitQueue();
            return QueueView();
        }
    }

    /// <summary>Build 28 receipts outside any queue join it paused, so one Resume covers them.</summary>
    void AdoptSaved()
    {
        var q = queue!;
        var orphans = new List<DownloadJournal.Entry>();
        foreach (var row in q.SavedDownloads().Select(n => n!.AsObject()))
        {
            if (row["localPath"] != null || row["failure"] != null) continue;
            var identity = row.DeepClone().AsObject();
            foreach (var field in new[] { "key", "bytes", "localPath", "destination", "imported", "failure" }) identity.Remove(field);
            var entry = journal.Reopen(identity);
            var key = Path.GetFileNameWithoutExtension(entry.Metadata);
            if (q.Find(key) == null && !q.IsReserved(key)) orphans.Add(entry);
        }
        if (orphans.Count == 0) return;
        q.Append(orphans, policy);
        q.Pause(AlbumQueue.Reasons.Relaunch, "Saved downloads from an earlier session are waiting. Tap Resume album to continue.");
    }

    /// <summary>Bytes received for the running queue, -1 when paused or stopped, -2 when finished.</summary>
    public long QueueBytes()
    {
        lock (gate)
        {
            var q = queue;
            if (q == null || lifetime.IsCancellationRequested) return -1;
            if (q.State == "finished") return -2;
            if (q.State != "running") return -1;
            return Math.Max(0, (long)QueueView()["bytesDone"]!);
        }
    }

    public long QueueTotal()
    {
        lock (gate) return queue == null ? 0 : (long)QueueView()["bytesTotal"]!;
    }

    void EnsureRunner()
    {
        if (queue?.State != "running") return;
        var token = lifetime.Token;
        var epoch = runEpoch;
        if (runner is { IsCompleted: false } previous)
        {
            if (runnerEpoch == epoch) return;
            // Resumed while the previous run's file is still closing: start
            // this run only after that worker has let go of the file.
            runner = previous.ContinueWith(_ => RunQueue(token, epoch), CancellationToken.None,
                TaskContinuationOptions.None, TaskScheduler.Default).Unwrap();
        }
        else runner = Task.Run(() => RunQueue(token, epoch));
        runnerEpoch = epoch;
    }

    async Task RunQueue(CancellationToken lifetimeToken, int epoch)
    {
        try
        {
            while (true)
            {
                int id;
                JsonObject item;
                DownloadJournal.Entry entry;
                Exports.Progress progress;
                string key;
                // Before every file: the route must still be the verified one. The
                // check may wait, so outside the gate; OnRouteLost pauses and saves.
                // While no socket can be made for the check, wait for one.
                while (guard?.Recheck() is string && guard.LostWhy == null && guard.Starved)
                    if (lifetimeToken.WaitHandle.WaitOne(1000)) return;
                if (guard?.Recheck() is string) return;
                lock (gate)
                {
                    var q = queue;
                    if (q == null || q.State != "running" || epoch != runEpoch ||
                        lifetimeToken.IsCancellationRequested) return;
                    if (guard?.LostWhy != null) return;
                    var next = q.Next();
                    if (next == null)
                    {
                        q.Finish();
                        EmitQueue();
                        return;
                    }
                    item = next;
                    key = (string)item["key"]!;
                    entry = q.EntryOf(item);
                    try
                    {
                        entry.Prepare();
                        entry.Retry();
                    }
                    catch (InvalidDataException e)
                    {
                        q.Set(item, AlbumQueue.States.Failed, e.Message);
                        EmitQueue();
                        continue;
                    }
                    if (!writers.TryAdd(entry.Metadata, -1))
                    {
                        q.Pause(AlbumQueue.Reasons.Connection, "A previous transfer of this file is still closing. Tap Resume album in a moment.");
                        EmitQueue();
                        return;
                    }
                    id = ++nextQueueJob;
                    progress = new Exports.Progress(entry.Bytes);
                    activeKey = key;
                    activeJob = id;
                    activeProgress = progress;
                    downloads[id] = entry;
                    item.Remove("transfer");
                    activePhase = "";
                    Phase("connecting");
                    q.Set(item, AlbumQueue.States.Active);
                }
                EmitQueue();
                var done = new TaskCompletionSource<(string, string?)>(TaskCreationOptions.RunContinuationsAsynchronously);
                var file = item["file"]!;
                try
                {
                    StartQueueJob(id, async ct =>
                    {
                        try
                        {
                            if (FetchForTest is { } fetch)
                            {
                                done.TrySetResult(await fetch(file, entry, ct));
                                return;
                            }
                            done.TrySetResult(await Download(id, (string)file["username"]!, (string)file["filename"]!,
                                (bool?)file["latin1Filename"] == true, entry, progress,
                                (state, bytes, message, _) =>
                                {
                                    lock (gate)
                                        if (queue?.Find(key) is { } live && (string)live["state"]! == AlbumQueue.States.Active)
                                        {
                                            if (message != null) live["message"] = message; else live.Remove("message");
                                            live["transfer"] = state;
                                            var was = activePhase;
                                            Phase(state);
                                            if (state == "queuedRemotely" && was != state)
                                                WatchPlace((string)file["username"]!, (string)file["filename"]!, key, ct)
                                                    .ContinueWith(t => t.Exception, TaskScheduler.Default);
                                        }
                                    EmitQueue(progress: state == "transferring");
                                }, ct));
                        }
                        catch (Exception e) { done.TrySetResult(("interrupted", e.Message)); }
                    });
                }
                catch (Exception e)
                {
                    lock (gate)
                    {
                        writers.TryRemove(entry.Metadata, out _);
                        downloads.TryRemove(id, out _);
                        activeKey = null;
                        activeJob = 0;
                        PauseQueue(AlbumQueue.Reasons.Connection, $"{e.Message} Tap Resume album to continue.");
                    }
                    return;
                }
                var (state, message) = await done.Task;
                lock (gate)
                {
                    activeKey = null;
                    activeJob = 0;
                    activeProgress = null;
                    writers.TryRemove(entry.Metadata, out _);
                    downloads.TryRemove(id, out _);
                    var q = queue!;
                    var current = q.Find(key);
                    if (current == null)
                    {
                        if (!q.IsReserved(key)) entry.Discard();
                        continue;
                    }
                    var now = (string)current["state"]!;
                    var stale = epoch != runEpoch;
                    if (now == AlbumQueue.States.Cancelled)
                    {
                        entry.Discard();
                    }
                    else if (state == "completed") q.Set(current, AlbumQueue.States.Completed);
                    else if (state == "refused") q.Set(current, AlbumQueue.States.Refused, message);
                    else if (state == "failed") q.Set(current, AlbumQueue.States.Failed, message);
                    else
                    {
                        // Interrupted: someone already saved why (user, app left,
                        // execution, VPN). Otherwise it was the connection.
                        if (stale)
                        {
                            // Paused (and perhaps resumed) while this file closed:
                            // the item is already pending for the newer run.
                            if (now == AlbumQueue.States.Pending) current["message"] = message;
                        }
                        else if (q.State == "running")
                        {
                            if (!q.Restore(current, message))
                                q.Pause(AlbumQueue.Reasons.Connection, $"{message} Tap Resume album to continue.");
                        }
                        else if (now == AlbumQueue.States.Active) q.Set(current, AlbumQueue.States.Pending, message);
                        else current["message"] = message;
                    }
                    if (!q.HasUnfinished && q.State == "running") q.Finish();
                }
                EmitQueue();
                lock (gate) if (epoch != runEpoch) return;
            }
        }
        catch (Exception e) when (!lifetimeToken.IsCancellationRequested)
        {
            // Never leave a queue "running" without a worker: that is a dead
            // queue which only looks like waiting. Save why and offer Resume.
            lock (gate)
                if (epoch == runEpoch)
                    PauseQueue(AlbumQueue.Reasons.EngineError,
                        $"Mai-An could not continue the album ({e.GetBaseException().Message}). Progress is saved. Tap Resume album.");
        }
        finally
        {
            lock (gate)
                if (hidden && downloads.IsEmpty && queue?.State != "running") EndBackground(BackgroundEnd());
        }
    }

    void StartQueueJob(int id, Func<CancellationToken, Task> work)
    {
        CancellationTokenSource source;
        lock (gate)
        {
            lifetime.Token.ThrowIfCancellationRequested();
            source = CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);
            if (!jobs.TryAdd(id, source)) { source.Dispose(); throw new InvalidOperationException("Duplicate transfer."); }
        }
        _ = Task.Run(async () =>
        {
            try { await work(source.Token); }
            finally { jobs.TryRemove(id, out _); source.Dispose(); }
        });
    }

    // Darwin sys/fcntl.h & sys/stat.h (arm64 64-bit struct stat, 144 bytes).
    // openat confines the kernel lookup to the allowed base directory and
    // refuses symlinks in every selected component.
    [DllImport("/usr/lib/libSystem.B.dylib", EntryPoint = "open")]
    static extern int OpenDirectory(string path, int flags);
    [DllImport("/usr/lib/libSystem.B.dylib", EntryPoint = "openat")]
    static extern int OpenRelative(SafeFileHandle directory, string path, int flags);
    [StructLayout(LayoutKind.Explicit, Size = 144)]
    struct DarwinStat
    {
        [FieldOffset(0)] public int Dev;
        [FieldOffset(4)] public ushort Mode;
        [FieldOffset(8)] public ulong Ino;
        [FieldOffset(48)] public long MtimeSec;
        [FieldOffset(56)] public long MtimeNsec;
        [FieldOffset(64)] public long CtimeSec;
        [FieldOffset(72)] public long CtimeNsec;
        [FieldOffset(96)] public long Size;
        public readonly bool Regular => (Mode & 0xF000) == 0x8000;
        public readonly FileStamp Stamp => new(Dev, Ino, Size, MtimeSec, MtimeNsec, CtimeSec, CtimeNsec);
    }

    [DllImport("/usr/lib/libSystem.B.dylib", EntryPoint = "lstat")]
    static extern int Lstat(string path, out DarwinStat stat);
    [DllImport("/usr/lib/libSystem.B.dylib", EntryPoint = "fstat")]
    static extern int Fstat(SafeFileHandle fd, out DarwinStat stat);

    FileStream OpenSharedAudio(string path)
    {
        var relative = Path.GetRelativePath(documents, path);
        if (relative == ".." || relative.StartsWith("../") || Path.IsPathRooted(relative))
            throw new IOException("Shared file is outside this iPhone's Files folder.");
        const int directory = 0x00100000, noFollowAny = 0x20000000, nonBlock = 4;
        using var root = new SafeFileHandle(OpenDirectory(documents, directory), true);
        if (root.IsInvalid) throw new IOException("The Files folder is unavailable.");
        var handle = new SafeFileHandle(OpenRelative(root, relative, noFollowAny | nonBlock), true);
        if (handle.IsInvalid) { handle.Dispose(); throw new IOException("The shared file moved or is unavailable."); }
        try { return new FileStream(handle, FileAccess.Read); }
        catch { handle.Dispose(); throw; }
    }

    void AddSharesPart(JsonElement p)
    {
        // Keep iPhone-only metadata and the shared builder transactional.
        // A rejected part must never leave a sequence that can lose its pins.
        try
        {
            if (Calls.Num(p, "part", 0, 10_000) == 0) pendingPins.Clear();
            var next = shareBuilder.Add(p);
            foreach (var f in p.GetProperty("files").EnumerateArray())
            {
                if (!f.TryGetProperty("sha256", out var value)) continue;
                if (value.ValueKind != JsonValueKind.String || value.GetString() is not { Length: 64 } hex)
                    throw new CallException("A shared file has an invalid digest.");
                byte[] digest;
                try { digest = Convert.FromHexString(hex); }
                catch (FormatException) { throw new CallException("A shared file has an invalid digest."); }
                var name = Calls.Str(f, "virtualPath", ShareIndex.MaxVirtualPathLength);
                pendingPins[name] = liveShares.Pins.TryGetValue(name, out var old) &&
                    old.Sha256.AsSpan().SequenceEqual(digest) ? old : new Pin(digest);
            }
            if (next == null) return;
            var committed = new LiveShares(next, pendingPins);
            pendingPins = new(StringComparer.Ordinal);
            ApplyShares(committed);
        }
        catch
        {
            shareBuilder = new();
            pendingPins.Clear();
            throw;
        }
    }

    // Only cache a digest we verified ourselves. Darwin's inode and
    // nanosecond change time invalidate it even when mtime is restored.
    // The cache is for visibility only, never permission to send bytes.
    bool Present(LiveShares current, ShareIndex.Entry e)
    {
        try
        {
            if (!current.Pins.TryGetValue(e.VirtualPath, out var pin))
                return Lstat(e.RealPath, out var file) == 0 && file.Regular && file.Size == e.Size;
            lock (pin)
            {
                if (Lstat(e.RealPath, out var st) != 0 || !st.Regular || st.Size != e.Size) return false;
                if (pin.Verified is { } cached && cached.Stamp == st.Stamp) return cached.Valid;
                if (documents.Length == 0) return false;
                using var stream = OpenSharedAudio(e.RealPath);
                if (Fstat(stream.SafeFileHandle, out var opened) != 0 || !opened.Regular ||
                    opened.Stamp != st.Stamp) return false;
                var hash = SHA256.HashData(stream);
                if (Fstat(stream.SafeFileHandle, out var end) != 0 || end.Stamp != st.Stamp ||
                    Lstat(e.RealPath, out var path) != 0 || path.Stamp != st.Stamp) return false;
                var valid = stream.Position == e.Size && hash.AsSpan().SequenceEqual(pin.Sha256);
                pin.Verified = (st.Stamp, valid);
                return valid;
            }
        }
        catch (Exception x) when (x is IOException or UnauthorizedAccessException) { return false; }
    }

    static bool Same(LiveShares now, string name, ShareIndex.Entry accepted, byte[]? acceptedSha256)
    {
        if (now.Index.Lookup(name) is not { } current ||
            current.RealPath != accepted.RealPath ||
            current.Size != accepted.Size)
            return false;
        now.Pins.TryGetValue(name, out var pin);
        if (acceptedSha256 == null) return pin == null;
        return pin != null && CryptographicOperations.FixedTimeEquals(pin.Sha256, acceptedSha256);
    }

    void ApplyShares(LiveShares committed)
    {
        liveShares = committed;
        foreach (var (id, upload) in uploads)
            if (!Same(committed, upload.Name, upload.Entry, upload.Sha256))
            {
                revoked.TryAdd(id, 0);
                Cancel(-id);
            }
        var c = client;
        if (c == null || !c.State.HasFlag(SoulseekClientStates.LoggedIn)) return;
        var counts = Listed(committed);
        _ = c.SetSharedCountsAsync(counts.Folders, counts.Files).ContinueWith(
            t => _ = t.Exception, TaskContinuationOptions.OnlyOnFaulted);
    }

    (int Files, int Folders, long Bytes) Listed(LiveShares now)
    {
        var listed = now.Index.Browse([]).SelectMany(g => g).Where(e => Present(now, e)).ToList();
        return (listed.Count, listed.Select(e => e.Folder).Distinct(StringComparer.Ordinal).Count(), listed.Sum(e => e.Size));
    }

    // What a peer can be offered right now: counts only, never a path.
    JsonObject ShareStatus()
    {
        var counts = Listed(liveShares);
        return new JsonObject { ["files"] = counts.Files, ["folders"] = counts.Folders,
            ["bytes"] = counts.Bytes, ["paused"] = hidden, ["active"] = uploads.Count };
    }

    Task EnqueueUpload(string user, IPEndPoint endpoint, string name)
    {
        if (hidden) throw new DownloadEnqueueException("Sharing is paused.");
        var now = liveShares;
        if (excluded.Any(x => name.Contains(x, StringComparison.OrdinalIgnoreCase))) throw new DownloadEnqueueException("File not shared.");
        var entry = now.Index.Lookup(name) ?? throw new DownloadEnqueueException("File not shared.");
        if (!Present(now, entry)) throw new DownloadEnqueueException("File not shared.");
        var expectedSha256 = now.Pins.TryGetValue(name, out var pin) ? pin.Sha256 : null;
        var id = Interlocked.Increment(ref nextUpload);
        uploads[id] = (name, entry, expectedSha256);
        // A revocation committed between the lookup and the registration.
        if (!Same(liveShares, name, entry, expectedSha256))
        {
            uploads.TryRemove(id, out _);
            throw new DownloadEnqueueException("File not shared.");
        }
        try { StartUpload(id, user, name, entry, expectedSha256); }
        catch { uploads.TryRemove(id, out _); throw; }
        return Task.CompletedTask;
    }

    // An open descriptor prevents rename substitution, but an in-place
    // writer can still change unread bytes. Hash while copying into an
    // anonymous file and give the protocol that same verified snapshot.
    // Only active pinned uploads use scratch space, never a browse or queue.
    static Stream ReviewedSnapshot(FileStream source, long size, byte[] expected, CancellationToken ct)
    {
        if (OperatingSystem.IsWindows()) throw new PlatformNotSupportedException();
        var path = Path.Combine(Path.GetTempPath(), Path.GetRandomFileName());
        var snapshot = new FileStream(path, new FileStreamOptions {
            Mode = FileMode.CreateNew, Access = FileAccess.ReadWrite, Share = FileShare.Delete,
            UnixCreateMode = UnixFileMode.UserRead | UnixFileMode.UserWrite
        });
        try
        {
            System.IO.File.Delete(path); // unlink before any music is written
            using var hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
            var buffer = new byte[64 * 1024];
            for (long remaining = size; remaining > 0;)
            {
                ct.ThrowIfCancellationRequested();
                var n = source.Read(buffer, 0, (int)Math.Min(buffer.Length, remaining));
                if (n == 0) throw new InvalidDataException("Shared file changed.");
                hash.AppendData(buffer, 0, n);
                snapshot.Write(buffer, 0, n);
                remaining -= n;
            }
            if (source.ReadByte() != -1 || !hash.GetHashAndReset().AsSpan().SequenceEqual(expected))
                throw new InvalidDataException("Shared file changed.");
            snapshot.Position = 0;
            return snapshot;
        }
        catch
        {
            snapshot.Dispose();
            throw;
        }
    }

    void StartUpload(int id, string user, string name, ShareIndex.Entry entry, byte[]? expectedSha256)
    {
        StartJob(-id, async (ct, job) =>
        {
            long bytes = 0;
            var progress = new Stopwatch();
            void Report(string state, string? message = null) => Emit(new JsonObject
            {
                ["kind"] = "event", ["type"] = "upload", ["json"] = new JsonObject {
                    ["id"] = id, ["username"] = user, ["filename"] = name, ["size"] = entry.Size,
                    ["bytes"] = bytes, ["state"] = state, ["message"] = message,
                    ["reason"] = revoked.ContainsKey(id) ? "revoked" : null }
            });
            try
            {
                Report("queued");
                var t = await client!.UploadAsync(user, name, entry.Size, offset =>
                {
                    // This callback runs after the slot is granted. Never
                    // reopen by name between verification and transmission.
                    var now = liveShares;
                    if (hidden || !Same(now, name, entry, expectedSha256))
                    {
                        revoked.TryAdd(id, 0);
                        throw new IOException("No longer shared.");
                    }
                    if (offset < 0 || offset > entry.Size) throw new IOException("Invalid upload offset.");
                    DownloadJournal.CheckPath(now.Index.Root, entry.RealPath);
                    var source = OpenSharedAudio(entry.RealPath);
                    Stream stream = source;
                    try
                    {
                        if (Fstat(source.SafeFileHandle, out var st) != 0 || !st.Regular || st.Size != entry.Size)
                            throw new InvalidDataException("Shared file changed.");
                        if (expectedSha256 != null)
                        {
                            stream = ReviewedSnapshot(source, entry.Size, expectedSha256, ct);
                            source.Dispose();
                            if (Lstat(entry.RealPath, out var latest) != 0 || latest.Stamp != st.Stamp ||
                                hidden || !Same(liveShares, name, entry, expectedSha256))
                                throw new InvalidDataException("Shared file changed.");
                        }
                        ct.ThrowIfCancellationRequested();
                        stream.Position = offset;
                        return Task.FromResult(stream);
                    }
                    catch (Exception error)
                    {
                        stream.Dispose();
                        if (error is InvalidDataException) revoked.TryAdd(id, 0);
                        throw;
                    }
                }, options: new TransferOptions(disposeInputStreamOnCompletion: true, progressUpdated: e =>
                {
                    bytes = e.Transfer.BytesTransferred;
                    if (bytes > 0 && (!progress.IsRunning || progress.ElapsedMilliseconds >= 250))
                    {
                        Report("transferring");
                        progress.Restart();
                    }
                }), cancellationToken: ct);
                bytes = t.BytesTransferred;
                Report("completed");
            }
            catch (Exception e)
            {
                Report(ct.IsCancellationRequested || revoked.ContainsKey(id) ? "cancelled" : "failed",
                    revoked.ContainsKey(id) ? "No longer shared." : e.Message);
            }
            finally
            {
                uploads.TryRemove(id, out _);
                revoked.TryRemove(id, out _);
            }
        });
    }
}

/// <summary>
/// One fixed set of counters per Direct session. Uncorrelated traffic (including
/// unrelated peer activity) belongs to the time window, never to a search token.
/// </summary>
sealed class SearchWindows
{
    static readonly (SearchSignal Signal, string Key)[] Fields = [
        (SearchSignal.ServerFrame, "serverFrames"),
        (SearchSignal.Offer, "peerOffers"),
        (SearchSignal.InvalidOffer, "invalidOffers"),
        (SearchSignal.PreAdmissionFailed, "preAdmissionFailed"),
        (SearchSignal.OfferReuse, "offerReuse"),
        (SearchSignal.Connected, "connected"),
        (SearchSignal.ConnectFailed, "connectFailed"),
        (SearchSignal.PierceWritten, "pierceWritten"),
        (SearchSignal.PierceFailed, "pierceFailed"),
        (SearchSignal.ReplyFrame, "replyFrames"),
        (SearchSignal.RepeatFrame, "repeatFrames"),
        (SearchSignal.DecodeFailed, "decodeFailed"),
        (SearchSignal.Unmatched, "unmatched"),
        (SearchSignal.Filtered, "filtered"),
        (SearchSignal.Delivered, "delivered"),
    ];
    readonly long[] totals = new long[Fields.Length];
    long generation;
    int active;

    internal readonly record struct Window(long[] Start, long Generation, bool AlreadyActive);

    public void Count(SearchSignal signal) => Interlocked.Increment(ref totals[(int)signal]);

    public Window Begin()
    {
        lock (totals)
        {
            var start = new long[totals.Length];
            for (var i = 0; i < start.Length; i++) start[i] = Volatile.Read(ref totals[i]);
            return new Window(start, ++generation, active++ != 0);
        }
    }

    public JsonObject End(Window window)
    {
        lock (totals)
        {
            active--;
            var result = new JsonObject { ["overlap"] = window.AlreadyActive || window.Generation != generation };
            foreach (var (signal, key) in Fields)
            {
                var i = (int)signal;
                var delta = Volatile.Read(ref totals[i]) - window.Start[i];
                result[key] = (int)Math.Clamp(delta, 0, int.MaxValue);
            }
            return result;
        }
    }
}

/// <summary>
/// Peer message sockets within a bound (build 38 on the handset: one popular
/// search held every one of 4096 descriptors and the next searches found
/// nobody). Soulseek.NET opens one per answering peer and keeps it until 15 s
/// of silence. The bound leaves a reserve for the server session, transfers,
/// route checks and queue saves. When it is reached, the sockets that earlier
/// searches opened while they were collecting answers are closed first, oldest
/// first, so the search on screen gets room before the idle timeout; sockets
/// to transfer peers and those opened outside a search are never reclaimed.
/// Proven stale replies are reclaimable even when they connect in a later round.
/// </summary>
sealed class PeerSockets
{
    sealed class Entry(Socket socket, int round, bool search)
    {
        public readonly Socket Socket = socket;
        public int Round = round;
        public bool Search = search;
        public bool Answered;
        public bool Late;
    }
    readonly Dictionary<Socket, Entry> entries = new();
    int lateReclaimed;
    readonly object gate = new();
    readonly LinkedList<Entry> live = new();
    readonly TimeSpan window;
    readonly Func<long> clock;
    int round, limit = int.MaxValue, spare = 0, peak;
    long roundStarted = long.MinValue;
    readonly Dictionary<int, (int Refused, int Reclaimed, int RouteRefused, int Peak)> counts = [];

    public PeerSockets(TimeSpan? window = null, Func<long>? clock = null)
    {
        this.window = window ?? TimeSpan.FromSeconds(30);
        this.clock = clock ?? Stopwatch.GetTimestamp;
    }

    /// <summary>The process's soft limit; the bound leaves a quarter of it (64 to 512) spare.</summary>
    public void Limit(int softLimit)
    {
        if (softLimit <= 0) return;
        lock (gate)
        {
            var reserve = Math.Clamp(softLimit / 4, 64, 512);
            limit = Math.Max(16, softLimit - reserve);
            spare = reserve / 2;
        }
    }

    public int Bound { get { lock (gate) return limit; } }
    public int Live { get { lock (gate) { Prune(); return live.Count; } } }

    public int NewSearch()
    {
        lock (gate)
        {
            round++;
            roundStarted = clock();
            lateReclaimed = 0;
            counts[round] = (0, 0, 0, 0);
            // Keep the last few rounds' counts only.
            foreach (var old in counts.Keys.Where(k => k < round - 8).ToList()) counts.Remove(old);
            return round;
        }
    }

    bool InWindow => roundStarted != long.MinValue &&
        Stopwatch.GetElapsedTime(roundStarted, clock()) < window;

    /// <summary>False when <paramref name="socket"/> must be refused (the caller closes it).</summary>
    public bool Admit(Socket socket, Func<HashSet<IPAddress>> busy)
    {
        lock (gate)
        {
            if (live.Count >= limit) Prune();
            if (live.Count >= limit) Reclaim(busy);
            var asked = Asked.Value;
            if (live.Count >= (asked ? limit + spare : limit))
            {
                Count(c => c with { Refused = c.Refused + 1 });
                return false;
            }
            var entry = new Entry(socket, round, InWindow && !asked);
            entries.Add(socket, entry);
            live.AddLast(entry);
            if (live.Count > peak) peak = live.Count;
            Count(c => c with { Peak = Math.Max(c.Peak, live.Count) });
            return true;
        }
    }

    /// <summary>
    /// Set on the async flow of something the user asked for (a Browse, the
    /// album's download): its peer sockets may go past the bound, into the
    /// reserve but never more than half of it, and are never reclaimed.
    /// </summary>
    public static readonly AsyncLocal<bool> Asked = new();

    // The connection arrives without a search token. When the protocol
    // decodes the reply it can distinguish a late wave from the current
    // search. A local request or non-search traffic protects a reused
    // connection permanently. Never evict a live answer for a stale one.
    public void Observe(Socket socket, bool? active)
    {
        lock (gate)
        {
            if (!entries.TryGetValue(socket, out var e) || !e.Search) return;
            if (active == null) e.Search = false;
            else if (active.Value)
            {
                e.Answered = true;
                e.Late = false;
                e.Round = round;
            }
            else if (!e.Answered) e.Late = true;
        }
    }

    public void RouteRefused()
    {
        lock (gate) Count(c => c with { RouteRefused = c.RouteRefused + 1 });
    }

    public JsonObject Stats(int of)
    {
        lock (gate)
        {
            Prune();
            var c = counts.GetValueOrDefault(of);
            return new JsonObject
            {
                ["refused"] = c.Refused, ["reclaimed"] = c.Reclaimed, ["routeRefused"] = c.RouteRefused,
                ["lateReclaimed"] = of == round ? lateReclaimed : 0,
                ["peak"] = c.Peak, ["live"] = live.Count, ["bound"] = limit,
            };
        }
    }

    void Count(Func<(int Refused, int Reclaimed, int RouteRefused, int Peak), (int, int, int, int)> f)
    {
        if (round > 0) counts[round] = f(counts.GetValueOrDefault(round));
    }

    void Prune()
    {
        for (var n = live.First; n != null;)
        {
            var next = n.Next;
            if (Closed(n.Value.Socket)) { entries.Remove(n.Value.Socket); live.Remove(n); }
            n = next;
        }
    }

    static bool Closed(Socket s)
    {
        try { return s.SafeHandle.IsClosed || s.SafeHandle.IsInvalid; }
        catch (ObjectDisposedException) { return true; }
    }

    /// <summary>Closes earlier rounds' search sockets, oldest first, until one place is free.</summary>
    void Reclaim(Func<HashSet<IPAddress>> busy)
    {
        HashSet<IPAddress>? keep = null;
        var freed = 0;
        for (var n = live.First; n != null && live.Count - freed >= limit;)
        {
            var next = n.Next;
            var e = n.Value;
            if (e.Search && (e.Late || e.Round < round))
            {
                keep ??= busy();
                IPAddress? remote = null;
                try { remote = (e.Socket.RemoteEndPoint as IPEndPoint)?.Address; }
                catch (ObjectDisposedException) { }
                catch (SocketException) { }
                if (remote == null || !keep.Contains(remote))
                {
                    // Shutdown wakes Soulseek.NET's read; it disconnects and
                    // disposes the connection as if the peer had closed it.
                    try { e.Socket.Shutdown(SocketShutdown.Both); } catch { }
                    try { e.Socket.Close(); } catch { }
                    entries.Remove(e.Socket);
                    live.Remove(n);
                    if (e.Late) lateReclaimed++;
                    freed++;
                }
            }
            n = next;
        }
        if (freed > 0) Count(c => c with { Reclaimed = c.Reclaimed + freed });
    }
}
