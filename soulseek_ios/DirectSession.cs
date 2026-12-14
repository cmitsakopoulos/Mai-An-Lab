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
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
using System.Text.Json;
using System.Text.Json.Nodes;
using Soulseek;
using IODirectory = System.IO.Directory;

namespace MaiAn.SoulseekEngine;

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
    readonly ShareIndex.Builder shareBuilder = new();
    readonly object gate = new();
    ShareIndex shares = ShareIndex.Empty;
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

    public JsonNode? Command(string? method, JsonElement a)
    {
        int Id() => a.GetProperty("id").GetInt32();
        switch (method)
        {
            case "poll":
                var batch = new JsonArray();
                while (batch.Count < 128 && events.TryDequeue(out var e)) batch.Add((JsonNode)e);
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
                            lock (gate) return new JsonObject { ["rows"] = journal.List() };
                        case "downloadImported":
                            lock (gate) ReadEntry(p).MarkImported(p.GetProperty("path").GetString()!,
                                p.TryGetProperty("published", out var resultPath) ? resultPath.GetString() : null);
                            break;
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
                        case "setShares":
                            shares = shareBuilder.Add(p) ?? shares;
                            break;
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
                            return community.Call(a.GetProperty("method").GetString()!, p.GetRawText());
                    }
                }
                return null;
            case "connect":
                Connect(a).GetAwaiter().GetResult();
                return null;
            case "search":
                var query = a.GetProperty("query").GetString()!;
                StartJob(Id(), (ct, id) => Search(id, query, ct));
                return null;
            case "stageDownloads":
                lock (gate)
                {
                    lifetime.Token.ThrowIfCancellationRequested();
                    journal.Stage(a.GetProperty("files").EnumerateArray().Select(ReadEntry));
                }
                return null;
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
                        StartJob(id, (ct, _) => Download(id, request, entry, status, ct));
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
            case "cancel": Cancel(Id()); return null;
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
        if (fixture)
        {
#if DIRECT_SIMULATOR
            var bytes = IPAddress.Parse(fixtureHost.GetString()!).GetAddressBytes();
            if (bytes.Length != 4 || !(bytes[0] == 127 || bytes[0] == 10 || bytes[0] == 192 && bytes[1] == 168 ||
                bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31))
                throw new InvalidOperationException("The simulator fixture needs a private IPv4 address.");
            host = fixtureHost.GetString()!;
            port = args.GetProperty("fixturePort").GetInt32();
#else
            throw new InvalidOperationException("Fixture connections are unavailable on this device.");
#endif
        }
        var user = args.GetProperty("username").GetString()!;
        music = Path.GetFullPath(args.GetProperty("music").GetString()!);
        documents = Path.GetDirectoryName(Path.GetFullPath(args.GetProperty("downloadsRoot").GetString()!))!;
        journal = new DownloadJournal(Path.Combine(args.GetProperty("queueRoot").GetString()!,
            DownloadJournal.Key(host, user)), music, args.GetProperty("downloadsRoot").GetString()!);
        var listenPort = fixture ? args.GetProperty("listenPort").GetInt32() : 0;
        Soulseek.Directory DirectoryEntry(string folder, IEnumerable<ShareIndex.Entry> entries) =>
            new(folder, entries.Select(e => new Soulseek.File(1,
                e.VirtualPath[(e.VirtualPath.LastIndexOf('\\') + 1)..], e.Size, Path.GetExtension(e.RealPath).TrimStart('.'))));
        var options = new SoulseekClientOptions(
            autoAcknowledgePrivateMessages: false, acceptPrivateRoomInvitations: false,
            browseResponseResolver: (_, _) => Task.FromResult(new BrowseResponse(hidden ? [] :
                shares.Browse(excluded).Select(g => DirectoryEntry(g.Key, g)))),
            directoryContentsResolver: (_, _, _, folder) => Task.FromResult<IEnumerable<Soulseek.Directory>>(
                !hidden && shares.Folder(folder, excluded) is { Count: > 0 } entries ? [DirectoryEntry(folder, entries)] : []),
            userInfoResolver: (_, _) => Task.FromResult(new UserInfo("Mai An for iPhone", uploadSlots: slots,
                queueLength: 0, hasFreeUploadSlot: !hidden && jobs.Keys.Count(i => i < 0) < slots)),
            listenPort: listenPort > 0 ? listenPort : 50000,
            enableListener: listenPort > 0, enableDistributedNetwork: shares.FileCount > 0,
            acceptDistributedChildren: false, distributedChildLimit: 0, messageTimeout: 12000,
            maximumConcurrentUploads: slots,
            searchResponseResolver: (_, token, query) =>
            {
                if (hidden) return Task.FromResult<SearchResponse>(null!);
                var files = shares.Search(query.SearchText, excluded).Select(e =>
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
        c.Disconnected += (_, e) => Emit(new JsonObject { ["kind"] = "ended", ["message"] =
            e.Exception is KickedFromServerException ? "Another client signed in with this account. Start a session here to reconnect."
                : "The Soulseek connection ended. Check the iPhone’s connection and start a session again." });
        using var login = CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);
        login.CancelAfter(TimeSpan.FromSeconds(30));
        try
        {
            var address = (await Dns.GetHostAddressesAsync(host, login.Token)).First();
            await c.ConnectAsync(address.ToString(), port, user, args.GetProperty("password").GetString()!, login.Token);
            lock (gate) if (!hidden && !lifetime.IsCancellationRequested) community.Online(c, () => !hidden);
            await c.SetSharedCountsAsync(shares.FolderCount, shares.FileCount, login.Token);
        }
        catch (LoginRejectedException)
        {
            throw new InvalidOperationException("Soulseek refused the login. Check the username and password in Soulseek account.");
        }
        catch (Exception) when (!lifetime.IsCancellationRequested)
        {
            throw new InvalidOperationException("Could not reach the Soulseek server. Check cellular data or Wi-Fi on this iPhone and try again.");
        }
    }

    public void Pause(int id) => Cancel(id);

    public void Visibility(bool background)
    {
        lock (gate)
        {
            hidden = background;
            if (!background) return;
            foreach (var id in jobs.Keys)
                if (!downloads.ContainsKey(id)) Cancel(id);
            if (downloads.IsEmpty) EndBackground();
        }
    }

    void EndBackground()
    {
        Emit(new JsonObject { ["kind"] = "ended", ["message"] = "No download is running in the background." });
        _ = Stop();
    }

    public Task Stop()
    {
        lock (gate)
        {
            if (stopping != null) return stopping;
            // Cancellation is marked immediately. Never wait for a socket's
            // teardown callbacks on the UIKit expiration or scene thread.
            var cancelling = lifetime.CancelAsync();
            var c = client;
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

    void Cancel(int id)
    {
        if (jobs.TryGetValue(id, out var source))
            try { _ = source.CancelAsync(); } catch (ObjectDisposedException) { }
    }

    async Task Search(int id, string query, CancellationToken ct)
    {
        string? error = null;
        try
        {
            await client!.SearchAsync(SearchQuery.FromText(query), response =>
            {
                foreach (var json in Json.Responses(response, (writer, file) =>
                {
                    if (file.FilenameEncoding == CharacterEncoding.ISO88591)
                        writer.WriteBoolean("latin1Filename", true);
                }))
                    Emit(new JsonObject { ["kind"] = "searchResponse", ["id"] = id, ["json"] = json });
            }, options: new SearchOptions(searchTimeout: 15000,
                responseFilter: r => r.Username.Length is > 0 and <= 64,
                fileFilter: f => f.Filename.Length is > 0 and <= 1024 && f.Size >= 0), cancellationToken: ct);
        }
        catch (Exception e) { error = e.Message; }
        finally { Emit(new JsonObject { ["kind"] = "searchDone", ["id"] = id, ["error"] = error }); }
    }

    async Task Download(int id, JsonElement request, DownloadJournal.Entry entry, Exports.Progress status, CancellationToken ct)
    {
        var peer = request.GetProperty("username").GetString()!;
        var name = request.GetProperty("filename").GetString()!;
        var encoding = request.TryGetProperty("latin1Filename", out var latin) && latin.GetBoolean()
            ? CharacterEncoding.ISO88591 : CharacterEncoding.UTF8;
        var size = entry.Size;
        var bytes = entry.Bytes;
        var progress = new Stopwatch();
        var succeeded = false;
        void Report(string state, string? error = null, string? path = null) =>
            Emit(new JsonObject { ["kind"] = "transfer", ["id"] = id,
                ["json"] = Json.Transfer(state, bytes, message: error ??
                    (limited.ContainsKey(id) && state is "transferring" or "queuedRemotely"
                    ? "iOS granted limited background time. Progress is saved if it pauses." : null), localPath: path) });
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
                    Report("requested", $"Connection interrupted at {bytes:N0} bytes. Reconnecting to the peer…");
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
                }
                else
                {
                    var reason = ct.IsCancellationRequested ? "Execution stopped" : e.GetBaseException().Message;
                    Report("interrupted", $"{reason}. Paused at {bytes:N0} bytes. Tap Resume to continue.");
                }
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
                if (hidden && downloads.IsEmpty) EndBackground();
            }
        }
    }

    // Darwin sys/fcntl.h. openat confines the kernel lookup to this app's
    // Documents directory and refuses symlinks in every selected component.
    [DllImport("/usr/lib/libSystem.B.dylib", EntryPoint = "open")]
    static extern int OpenDirectory(string path, int flags);
    [DllImport("/usr/lib/libSystem.B.dylib", EntryPoint = "openat")]
    static extern int OpenRelative(SafeFileHandle directory, string path, int flags);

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

    Task EnqueueUpload(string user, IPEndPoint endpoint, string name)
    {
        if (hidden) throw new DownloadEnqueueException("Sharing is paused.");
        var index = shares;
        if (excluded.Any(x => name.Contains(x, StringComparison.OrdinalIgnoreCase))) throw new DownloadEnqueueException("File not shared.");
        var entry = index.Lookup(name) ?? throw new DownloadEnqueueException("File not shared.");
        var id = Interlocked.Increment(ref nextUpload);
        StartJob(-id, async (ct, _) =>
        {
            long bytes = 0;
            var progress = new Stopwatch();
            void Report(string state, string? message = null) => Emit(new JsonObject
            {
                ["kind"] = "event", ["type"] = "upload", ["json"] = new JsonObject {
                    ["id"] = id, ["username"] = user, ["filename"] = name, ["size"] = entry.Size,
                    ["bytes"] = bytes, ["state"] = state, ["message"] = message }
            });
            try
            {
                Report("queued");
                var t = await client!.UploadAsync(user, name, entry.Size, offset =>
                {
                    DownloadJournal.CheckPath(index.Root, entry.RealPath);
                    var stream = OpenSharedAudio(entry.RealPath);
                    if (stream.Length != entry.Size) { stream.Dispose(); throw new IOException("Shared file changed."); }
                    stream.Position = offset;
                    return Task.FromResult<Stream>(stream);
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
            catch (Exception e) { Report(ct.IsCancellationRequested ? "cancelled" : "failed", e.Message); }
        });
        return Task.CompletedTask;
    }
}
