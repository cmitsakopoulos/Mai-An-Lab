using System.Text.Json;
using Soulseek;
using OperationCanceledException = System.OperationCanceledException;
using SFile = Soulseek.File;

namespace MaiAn.SoulseekEngine;

/// <summary>
/// M4 on the session (SOULSEEK_M3_M4_PLAN.md): private messages, one chat
/// room at a time, the wishlist, privileges, other users' info and their
/// shares. Everything lives inside a session Mai-An started; nothing here
/// keeps one alive or starts one. Messages are acknowledged to the server
/// only once Mai-An has stored them (<c>ackMessage</c>), so a frozen Mai-An
/// loses nothing: the server sends them again at the next login.
/// </summary>
sealed partial class Session
{
    /// <summary>How long a call waits on the server or a peer.</summary>
    static readonly TimeSpan NetworkWait = TimeSpan.FromSeconds(15);

    /// <summary>Files sent from one browse: what Mai-An keeps of a search.</summary>
    const int MaxBrowseFiles = 25_000;

    /// <summary>A user's self-description, in characters.</summary>
    const int MaxDescriptionLength = 1000;

    readonly Wishlist _wishlist = new();
    CancellationTokenSource? _chatCts;

    /// <summary>The one room joined this session, or null.</summary>
    string? _room;

    /// <summary>The server's last room list (sent at login), biggest first.</summary>
    List<(string Name, int Users)> _rooms = new();

    /// <summary>Privileged or not, asked once per user per session.</summary>
    readonly Dictionary<string, bool> _privilegedAsked = new(StringComparer.Ordinal);

    readonly Dictionary<int, CancellationTokenSource> _browses = new();

    IEnumerable<KeyValuePair<string, Calls.Handler>> ChatCalls => new Dictionary<string, Calls.Handler>
    {
        ["sendMessage"] = SendMessage,
        ["ackMessage"] = AckMessage,
        ["roomList"] = RoomList,
        ["joinRoom"] = JoinRoom,
        ["leaveRoom"] = LeaveRoom,
        ["sayInRoom"] = SayInRoom,
        ["setWishlist"] = a => Calls.Write(w => w.WriteNumber("terms", _wishlist.Set(a))),
        ["privileges"] = Privileges,
        ["userInfo"] = UserInfoCall,
        ["browse"] = Browse,
        ["folder"] = Folder,
        ["cancelBrowse"] = CancelBrowse,
    };

    // ── Mai-An's calls ───────────────────────────────────────────────────

    string SendMessage(JsonElement args)
    {
        var to = Chat.Name(args, "username");
        var text = Chat.Message(args);
        Await((c, ct) => c.SendPrivateMessageAsync(to, text, ct), $"Couldn't send the message to {to}.");
        return Calls.Ok;
    }

    string AckMessage(JsonElement args)
    {
        var id = (int)Calls.Num(args, "id", int.MinValue, int.MaxValue);
        // The protocol's ids are unsigned; Soulseek.NET reads them as int
        // and refuses to acknowledge one past 2^31. Such a message comes
        // again at the next login, and Mai-An, storing by id, shows it once.
        if (id < 0)
        {
            Log.Info("message id past 2^31: Soulseek.NET can't acknowledge it");
            return Calls.Ok;
        }
        Await((c, ct) => c.AcknowledgePrivateMessageAsync(id, ct), "Couldn't confirm the message to the server.");
        return Calls.Ok;
    }

    string RoomList(JsonElement args)
    {
        var refresh = args.TryGetProperty("refresh", out var r) && r.ValueKind == JsonValueKind.True;
        List<(string Name, int Users)> rooms;
        lock (_lock) rooms = _rooms;
        if (refresh || rooms.Count == 0)
        {
            var list = Await((c, ct) => c.GetRoomListAsync(ct), "Couldn't get the room list.");
            rooms = Chat.TopRooms(list.Public.Select(i => (i.Name, i.UserCount)));
            lock (_lock) _rooms = rooms;
        }
        return Calls.Write(w =>
        {
            w.WriteStartArray("rooms");
            foreach (var (name, users) in rooms)
            {
                w.WriteStartObject();
                w.WriteString("name", name);
                w.WriteNumber("users", users);
                w.WriteEndObject();
            }
            w.WriteEndArray();
        });
    }

    /// <summary>One room at a time (the plan's minimal chat): joining leaves the last.</summary>
    string JoinRoom(JsonElement args)
    {
        var room = Chat.Name(args, "room");
        string? previous;
        lock (_lock) previous = _room;
        if (previous != null && previous != room)
        {
            try { Await((c, ct) => c.LeaveRoomAsync(previous, ct), ""); }
            catch (CallException) { } // left or not, the new room is what counts
            lock (_lock) if (_room == previous) _room = null;
        }
        var data = Await((c, ct) => c.JoinRoomAsync(room, false, ct), $"Couldn't join {room}.");
        lock (_lock) _room = room;
        var users = data.Users
            .Select(u => u.Username)
            .Where(u => u.Length is > 0 and <= Chat.MaxNameLength)
            .Order(StringComparer.OrdinalIgnoreCase)
            .Take(Chat.MaxRoomUsers)
            .ToList();
        return Calls.Write(w =>
        {
            w.WriteString("room", room);
            w.WriteNumber("userCount", data.UserCount);
            w.WriteStartArray("users");
            foreach (var u in users) w.WriteStringValue(u);
            w.WriteEndArray();
        });
    }

    string LeaveRoom(JsonElement args)
    {
        var room = Chat.Name(args, "room");
        lock (_lock)
        {
            if (_room != room) return Calls.Ok;
            _room = null;
        }
        Await((c, ct) => c.LeaveRoomAsync(room, ct), $"Couldn't leave {room}.");
        return Calls.Ok;
    }

    string SayInRoom(JsonElement args)
    {
        var room = Chat.Name(args, "room");
        var text = Chat.Message(args);
        lock (_lock)
        {
            if (_room != room) throw new CallException($"Join {room} first.");
        }
        // The server echoes it back to everyone in the room, us included:
        // Mai-An shows it from the roomMessage event.
        Await((c, ct) => c.SendRoomMessageAsync(room, text, ct), $"Couldn't send to {room}.");
        return Calls.Ok;
    }

    string Privileges(JsonElement _)
    {
        var seconds = Await((c, ct) => c.GetPrivilegesAsync(ct), "Couldn't ask the server about privileges.");
        return PrivilegesJson(seconds);
    }

    static string PrivilegesJson(int seconds)
    {
#if ANDROID
        // Preserve the public Android service's existing wire contract.
        return Calls.Write(w => w.WriteNumber("days", seconds));
#else
        return Calls.Write(w => w.WriteNumber("days", Chat.PrivilegeDays(seconds)));
#endif
    }

    /// <summary>
    /// The user's status and share size from the server, and their own info
    /// from them when they're online.
    /// </summary>
    /// <remarks>
    /// The official server doesn't answer a plain status request for a name
    /// nobody has (the request just times out), so this asks with the watch
    /// request, which says whether the user exists. The watch is dropped
    /// again straight after.
    /// </remarks>
    string UserInfoCall(JsonElement args)
    {
        var user = Chat.Name(args, "username");
        UserData data;
        try
        {
            data = Await((c, ct) => c.WatchUserAsync(user, ct), $"Couldn't look up {user}.");
        }
        finally
        {
            Unwatch(user);
        }
        UserInfo? info = null;
        string? why = null;
        if (data.Status != UserPresence.Offline)
        {
            try
            {
                info = Await((c, ct) => c.GetUserInfoAsync(user, ct), $"{user} didn't answer.");
            }
            catch (CallException e)
            {
                // Their status is still worth showing.
                why = e.Message;
            }
        }
        bool privileged;
        try
        {
            privileged = Await((c, ct) => c.GetUserStatusAsync(user, ct), "").IsPrivileged;
        }
        catch (CallException)
        {
            privileged = false;
        }
        return Calls.Write(w =>
        {
            w.WriteString("username", user);
            w.WriteString("presence", data.Status switch
            {
                UserPresence.Online => "online",
                UserPresence.Away => "away",
                _ => "offline",
            });
            w.WriteBoolean("privileged", privileged);
            w.WriteNumber("files", data.FileCount);
            w.WriteNumber("folders", data.DirectoryCount);
            w.WriteNumber("averageSpeed", data.AverageSpeed);
            if (info != null)
            {
                var d = info.Description ?? "";
                w.WriteString("description", d.Length > MaxDescriptionLength ? d[..MaxDescriptionLength] : d);
                w.WriteNumber("uploadSlots", info.UploadSlots);
                w.WriteNumber("queueLength", info.QueueLength);
                w.WriteBoolean("hasFreeUploadSlot", info.HasFreeUploadSlot);
            }
            if (why != null) w.WriteString("infoError", why);
        });
    }

    void Unwatch(string user)
    {
        SoulseekClient? client;
        lock (_lock) client = _client;
        if (client == null) return;
        _ = client.UnwatchUserAsync(user).ContinueWith(_ => { }, TaskScheduler.Default);
    }

    /// <summary>
    /// Starts browsing a user's share. Answers at once; the files arrive as
    /// <c>browse</c> events (search responses with the id), then one
    /// <c>browseDone</c>. One-way calls to Mai-An arrive in order, so the
    /// done event comes after the last part.
    /// </summary>
    string Browse(JsonElement args)
    {
        var user = Chat.Name(args, "username");
        return SendFiles(args, user, async (client, ct) =>
            (await client.BrowseAsync(user, cancellationToken: ct)).Directories);
    }

    /// <summary>
    /// One folder of a user's share, whole: a search only answers with the
    /// files that matched its words. The same events as <c>browse</c>.
    /// </summary>
    string Folder(JsonElement args)
    {
        var user = Chat.Name(args, "username");
        var folder = args.TryGetProperty("folder", out var f) && f.ValueKind == JsonValueKind.String
            ? f.GetString()! : "";
        if (folder.Length is 0 or > MaxFilenameLength) throw new CallException("That folder can't be opened.");
        return SendFiles(args, user, async (client, ct) =>
        {
            using var wait = CancellationTokenSource.CreateLinkedTokenSource(ct);
            wait.CancelAfter(NetworkWait);
            try
            {
                var found = await client.GetDirectoryContentsAsync(user, folder, cancellationToken: wait.Token);
                // Some clients add the folders inside it: those are other releases.
                return found.Where(d => string.Equals(d.Name.TrimEnd('\\'), folder, StringComparison.OrdinalIgnoreCase));
            }
            catch (OperationCanceledException) when (!ct.IsCancellationRequested)
            {
                throw new TimeoutException();
            }
        });
    }

    string SendFiles(JsonElement args, string user,
        Func<SoulseekClient, CancellationToken, Task<IEnumerable<Soulseek.Directory>>> read)
    {
        var id = (int)Calls.Num(args, "id", 0, int.MaxValue);
        var client = OnlineClient();
        var cts = new CancellationTokenSource();
        CancellationTokenSource? replaced;
        lock (_lock)
        {
            _browses.Remove(id, out replaced);
            _browses[id] = cts;
        }
        replaced?.Cancel();
        _ = Task.Run(async () =>
        {
            string? error = null;
            try
            {
                var directories = await read(client, cts.Token);
                // Full names (folder\file), so a download asks for the right
                // file; only what Mai-An can show and save.
                var files = directories
                    .SelectMany(d => d.Files.Select(f => new SFile(
                        f.Code, $"{d.Name}\\{f.Filename}", f.Size, f.Extension, f.Attributes)))
                    .Where(f => f.Filename.Length <= MaxFilenameLength && _platform.IsAudioName(f.Filename))
                    .Take(MaxBrowseFiles)
                    .ToList();
                foreach (var json in Json.Responses(user, false, 0, 0, files, w => w.WriteNumber("id", id)))
                {
                    if (cts.IsCancellationRequested) return;
                    EmitEvent("browse", json);
                }
            }
            catch (OperationCanceledException) { return; }
            catch (Exception e) { error = PeerFailure(e, user); }
            lock (_lock)
            {
                if (!_browses.TryGetValue(id, out var cur) || cur != cts) return;
                _browses.Remove(id);
            }
            EmitEvent("browseDone", Calls.Write(w =>
            {
                w.WriteNumber("id", id);
                w.WriteString("error", error);
            }));
        });
        return Calls.Ok;
    }

    string CancelBrowse(JsonElement args)
    {
        var id = (int)Calls.Num(args, "id", 0, int.MaxValue);
        CancellationTokenSource? cts;
        lock (_lock) _browses.Remove(id, out cts);
        cts?.Cancel();
        return Calls.Ok;
    }

    // ── Waiting on the network from a call ───────────────────────────────

    /// <summary>The live client, or the call fails with a reason the user can read.</summary>
    SoulseekClient OnlineClient()
    {
        lock (_lock)
        {
            if (_online && _client != null) return _client;
        }
        throw new CallException("Not connected to Soulseek.");
    }

    /// <summary>
    /// Runs one network request for a call, bounded by <see cref="NetworkWait"/>
    /// and the session. Failures become <see cref="CallException"/>s with
    /// <paramref name="failed"/> (or a better reason) for the user.
    /// </summary>
    T Await<T>(Func<SoulseekClient, CancellationToken, Task<T>> request, string failed)
    {
        var client = OnlineClient();
        CancellationToken session;
        lock (_lock) session = _chatCts?.Token ?? new CancellationToken(true);
        using var cts = CancellationTokenSource.CreateLinkedTokenSource(session);
        cts.CancelAfter(NetworkWait);
        try
        {
            return request(client, cts.Token).GetAwaiter().GetResult();
        }
        catch (OperationCanceledException)
        {
            throw new CallException(session.IsCancellationRequested
                ? "Soulseek went offline."
                : "The Soulseek server didn't answer in time.");
        }
        catch (Exception e)
        {
            Log.Warn($"call failed: {e.GetType().Name}: {e.Message}");
            throw new CallException(e switch
            {
                UserNotFoundException => "There's no Soulseek user by that name.",
                UserOfflineException => "That user is offline.",
                _ => failed,
            });
        }
    }

    void Await(Func<SoulseekClient, CancellationToken, Task> request, string failed) =>
        Await<bool>(async (c, ct) => { await request(c, ct); return true; }, failed);

    static string PeerFailure(Exception e, string user) => e switch
    {
        UserOfflineException => $"{user} is offline.",
        TimeoutException => $"{user} didn't answer.",
        _ => $"Couldn't browse {user}'s files.",
    };

    // ── The server's events ──────────────────────────────────────────────

    void HookChatEvents(SoulseekClient client)
    {
        client.PrivateMessageReceived += OnPrivateMessage;
        client.RoomListReceived += OnRoomList;
        client.RoomMessageReceived += OnRoomMessage;
        client.RoomJoined += OnRoomJoined;
        client.RoomLeft += OnRoomLeft;
    }

    void UnhookChatEvents(SoulseekClient client)
    {
        client.PrivateMessageReceived -= OnPrivateMessage;
        client.RoomListReceived -= OnRoomList;
        client.RoomMessageReceived -= OnRoomMessage;
        client.RoomJoined -= OnRoomJoined;
        client.RoomLeft -= OnRoomLeft;
    }

    bool IsOurs(object? sender)
    {
        lock (_lock) return sender != null && sender == _client;
    }

    /// <summary>
    /// Passed on, not acknowledged: Mai-An calls <c>ackMessage</c> once it
    /// has stored it. Replayed (unacknowledged from before) ones come at
    /// login, so this runs from the first moment the client exists.
    /// </summary>
    void OnPrivateMessage(object? sender, PrivateMessageReceivedEventArgs e)
    {
        if (!IsOurs(sender) || e.Username.Length is 0 or > Chat.MaxNameLength) return;
        var text = e.Message ?? "";
        if (text.Length > Chat.MaxMessageLength) text = text[..Chat.MaxMessageLength];
        EmitEvent("message", Calls.Write(w =>
        {
            w.WriteNumber("id", e.Id);
            w.WriteString("username", e.Username);
            w.WriteString("message", text);
            w.WriteNumber("timestamp", new DateTimeOffset(DateTime.SpecifyKind(e.Timestamp, DateTimeKind.Utc)).ToUnixTimeMilliseconds());
            w.WriteBoolean("replayed", e.Replayed);
        }));
    }

    void OnRoomList(object? sender, Soulseek.RoomList list)
    {
        if (!IsOurs(sender)) return;
        var rooms = Chat.TopRooms(list.Public.Select(i => (i.Name, i.UserCount)));
        lock (_lock) _rooms = rooms;
    }

    void OnRoomMessage(object? sender, RoomMessageReceivedEventArgs e)
    {
        if (!InOurRoom(sender, e.RoomName) || e.Username.Length is 0 or > Chat.MaxNameLength) return;
        var text = e.Message ?? "";
        if (text.Length > Chat.MaxMessageLength) text = text[..Chat.MaxMessageLength];
        EmitEvent("roomMessage", Calls.Write(w =>
        {
            w.WriteString("room", e.RoomName);
            w.WriteString("username", e.Username);
            w.WriteString("message", text);
            w.WriteNumber("timestamp", DateTimeOffset.UtcNow.ToUnixTimeMilliseconds());
        }));
    }

    void OnRoomJoined(object? sender, RoomJoinedEventArgs e) => EmitRoomUser(sender, e.RoomName, e.Username, true);

    void OnRoomLeft(object? sender, RoomLeftEventArgs e) => EmitRoomUser(sender, e.RoomName, e.Username, false);

    void EmitRoomUser(object? sender, string room, string user, bool joined)
    {
        if (!InOurRoom(sender, room) || user.Length is 0 or > Chat.MaxNameLength) return;
        EmitEvent("roomUser", Calls.Write(w =>
        {
            w.WriteString("room", room);
            w.WriteString("username", user);
            w.WriteBoolean("joined", joined);
        }));
    }

    bool InOurRoom(object? sender, string room)
    {
        lock (_lock) return sender != null && sender == _client && _room == room;
    }

    // ── The session's life ───────────────────────────────────────────────

    /// <summary>After login: privileges for Mai-An, and the wishlist's turns.</summary>
    void StartChat(SoulseekClient client, Func<bool>? allowWishlist = null)
    {
        var cts = new CancellationTokenSource();
        CancellationTokenSource? old;
        lock (_lock)
        {
            old = _chatCts;
            _chatCts = cts;
            _privilegedAsked.Clear();
        }
        old?.Cancel();
        _ = Task.Run(async () =>
        {
            try
            {
                var seconds = await client.GetPrivilegesAsync(cts.Token);
                if (!cts.IsCancellationRequested)
                    EmitEvent("privileges", PrivilegesJson(seconds));
            }
            catch (Exception e) when (e is not OperationCanceledException)
            {
                Log.Warn($"privileges: {e.Message}");
            }
        });
        _ = Task.Run(() => WishlistLoop(client, cts.Token, allowWishlist));
    }

    /// <summary>
    /// One wishlist search per server interval, terms taking turns. The
    /// first waits a full interval too: a session that reconnects can't
    /// search faster than the server allows.
    /// </summary>
    async Task WishlistLoop(SoulseekClient client, CancellationToken ct, Func<bool>? allowWishlist)
    {
        try
        {
            while (!ct.IsCancellationRequested)
            {
#if ANDROID
                await Task.Delay(Wishlist.Interval(client.ServerInfo?.WishlistInterval), ct);
#else
                // Login can complete before the server advertises its interval.
                // Re-read it while waiting, including if account privileges change.
                var elapsed = System.Diagnostics.Stopwatch.StartNew();
                var tick = TimeSpan.FromSeconds(Wishlist.MinIntervalSeconds);
                while (true)
                {
                    var remaining = Wishlist.Interval(client.ServerInfo?.WishlistInterval) - elapsed.Elapsed;
                    if (remaining <= TimeSpan.Zero) break;
                    await Task.Delay(remaining < tick ? remaining : tick, ct);
                }
#endif
                if (allowWishlist?.Invoke() == false) continue;
                if (_wishlist.Next() is not string term) continue;
                var options = new SearchOptions(
                    responseFilter: r => r.Username.Length is > 0 and <= MaxUsernameLength,
                    fileFilter: f => f.Filename.Length <= MaxFilenameLength && _platform.IsAudioName(f.Filename));
                try
                {
                    await client.SearchAsync(
                        SearchQuery.FromText(term),
                        r =>
                        {
                            if (ct.IsCancellationRequested) return;
                            var files = r.Files.Take(Json.MaxFilesPerResponse).ToList();
                            foreach (var json in Json.Responses(r.Username, r.HasFreeUploadSlot, r.UploadSpeed,
                                         r.QueueLength, files, w => w.WriteString("term", term)))
                                EmitEvent("wishlistResult", json);
                        },
                        SearchScope.Wishlist,
                        options: options,
                        cancellationToken: ct);
                }
                catch (Exception e) when (e is not OperationCanceledException)
                {
                    Log.Warn($"wishlist search: {e.Message}");
                }
            }
        }
        catch (OperationCanceledException) { }
    }

    /// <summary>
    /// Is <paramref name="user"/> privileged? The server's list at login
    /// first; anyone not on it is asked once per session (the list doesn't
    /// follow privileges bought since).
    /// </summary>
    async Task<bool> IsPrivileged(SoulseekClient client, string user, CancellationToken ct)
    {
        if (_privileged.Contains(user)) return true;
        lock (_lock)
        {
            if (_privilegedAsked.TryGetValue(user, out var known)) return known;
        }
        bool yes;
        try
        {
            using var cts = CancellationTokenSource.CreateLinkedTokenSource(ct);
            cts.CancelAfter(TimeSpan.FromSeconds(5));
            yes = await client.GetUserPrivilegedAsync(user, cts.Token);
        }
        catch (Exception e) when (e is not OperationCanceledException || !ct.IsCancellationRequested)
        {
            // Unknown counts as not privileged; ask again next upload.
            return false;
        }
        lock (_lock) _privilegedAsked[user] = yes;
        return yes;
    }

    /// <summary>Under no lock: the room, the wishlist's turns and browses end with the session.</summary>
    void StopChat()
    {
        CancellationTokenSource? cts;
        List<CancellationTokenSource> browses;
        lock (_lock)
        {
            cts = _chatCts;
            _chatCts = null;
            _room = null;
            _rooms = new();
            browses = _browses.Values.ToList();
            _browses.Clear();
        }
        cts?.Cancel();
        foreach (var b in browses) b.Cancel();
    }
}
