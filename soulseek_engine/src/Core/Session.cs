using System.Diagnostics;
using System.Net;
using System.Net.Sockets;
using OperationCanceledException = System.OperationCanceledException;
using Soulseek;
using Soulseek.Diagnostics;

namespace MaiAn.SoulseekEngine;

/// <summary>
/// One Soulseek session at a time, driven by Mai-An over the binder
/// (SOULSEEK_ENGINE_CONTRACT.md §4) or by the Companion over the host's
/// local socket (HOST.md). Offline by default. A session starts
/// only with <see cref="Connect"/> and ends with <see cref="Disconnect"/>,
/// the VPN changing, the server dropping it, a drain finishing, or Mai-An
/// dying. Nothing reconnects by itself.
///
/// Calls arrive on the caller's threads (binder or socket), Soulseek.NET
/// events on its own; state is guarded by <c>_lock</c>, and nothing slow
/// runs under it. Everything platform-specific goes through
/// <see cref="IEnginePlatform"/>.
/// </summary>
sealed partial class Session
{
    /// <summary>
    /// The minor version Soulseek.NET reports at login. Unique to Mai-An
    /// (Soulseek.NET's Additional Terms 5); Mai-An may change it with
    /// <c>setClientVersion</c>, so a clash can be fixed without a new engine.
    /// </summary>
    int _clientVersion = ServerConfig.DefaultClientVersion;

    /// <summary>Byte progress goes to Mai-An at most this often per download.</summary>
    static readonly TimeSpan ProgressEvery = TimeSpan.FromMilliseconds(250);

    /// <summary>
    /// The largest file the engine downloads. The size comes from the
    /// peer's search answer, so it is the peer's claim: without a cap a
    /// hostile peer could fill the phone's storage.
    /// </summary>
    const long MaxDownloadBytes = 4L << 30;

    /// <summary>Storage left free after a download, whatever it claims.</summary>
    public const long KeepFreeBytes = 256L << 20;

    /// <summary>Peer strings Mai-An would drop anyway (SoulseekResultSet) aren't sent.</summary>
    const int MaxUsernameLength = 64;
    const int MaxFilenameLength = 1024;

    readonly IEnginePlatform _platform;
    readonly object _lock = new();

    /// <summary>One <see cref="Connect"/> at a time: a second one waits.</summary>
    readonly SemaphoreSlim _connecting = new(1, 1);

    /// <summary>
    /// Bumped by every <see cref="Disconnect"/>. A login that started
    /// before it must not go online, even if the disconnect arrived before
    /// the login had a client to tear down.
    /// </summary>
    int _epoch;

    IEngineEvents? _cb;

    SoulseekClient? _client;
    INetworkGate? _gate;
    CancellationTokenSource? _login;
    string? _loginEndedBy;
    bool _online;
    bool _draining;

    readonly Dictionary<int, CancellationTokenSource> _searches = new();
    readonly Dictionary<int, Download> _downloads = new();

    public Session(IEnginePlatform platform) => _platform = platform;

    // ── Mai-An ────────────────────────────────────────────────────────────

    /// <summary>
    /// Mai-An's callbacks, replacing any earlier ones. The platform calls
    /// <see cref="CallerDied"/> when that caller goes (binder death, socket
    /// closed): the session then ends at once.
    /// </summary>
    public void Attach(IEngineEvents callbacks)
    {
        lock (_lock) _cb = callbacks;
    }

    /// <summary>
    /// The caller behind <paramref name="callbacks"/> died. Ignored when a
    /// newer caller has attached since.
    /// </summary>
    public void CallerDied(IEngineEvents callbacks)
    {
        lock (_lock)
        {
            if (_cb != callbacks) return;
            _cb = null;
        }
        // No Mai-An, nothing can show the session or stop it: fail closed,
        // no draining.
        Log.Info("Mai-An died: disconnecting");
        lock (_lock) _epoch++;
        Teardown(sendFinals: false);
    }

    // ── Connect / disconnect ─────────────────────────────────────────────

    /// <summary>
    /// Blocks until logged in. Null on success, else why not.
    /// <paramref name="serverAddress"/>: the server's IPv4 address as the
    /// caller resolved it through its own VPN-bound DNS (a host, O10/O13),
    /// so the engine does no lookup of its own. Null: the engine resolves the
    /// build's server name itself, which only a platform whose lookups go
    /// through the VPN allows (<see cref="IEnginePlatform.ResolvesNames"/>).
    /// </summary>
    public string? Connect(string username, string password, int listenPort, string networkId,
        IPAddress? serverAddress = null)
    {
        if (username.Length == 0 || password.Length == 0) return "Missing username or password.";
        if (listenPort is < 1024 or > 65535) return "The listen port must be between 1024 and 65535.";
        if (ServerConfig.Resolve(out var why) is not var (host, port)) return why;
        if (EndpointProblem(host, serverAddress) is string endpointWhy) return endpointWhy;

        // Overlapping connects would tear down each other's clients.
        if (!_connecting.Wait(TimeSpan.FromSeconds(30))) return "The engine is busy logging in. Try again.";
        try
        {
            return ConnectSerialized(username, password, listenPort, networkId, host, port, serverAddress);
        }
        finally
        {
            _connecting.Release();
        }
    }

    /// <summary>Why <paramref name="serverAddress"/> can't stand for the build's server, or null.</summary>
    string? EndpointProblem(string host, IPAddress? serverAddress)
    {
        var literal = IPAddress.TryParse(host, out var hostIp);
        if (serverAddress == null)
        {
            return literal || _platform.ResolvesNames
                ? null
                : $"This computer's Soulseek engine needs the address of {host} checked through the VPN.";
        }
        if (serverAddress.AddressFamily != AddressFamily.InterNetwork)
            return "The Soulseek server must have an IPv4 address.";
        if (literal && !serverAddress.Equals(hostIp))
            return $"That isn't the address of this engine's server ({host}).";
        return null;
    }

    string? ConnectSerialized(string username, string password, int listenPort, string networkId,
        string host, int port, IPAddress? serverAddress)
    {
        string? why;
        // A connect while a session is up starts over, quietly.
        Teardown(sendFinals: false);
        int epoch;
        lock (_lock) epoch = _epoch;

        if (ShareProblem(host) is string shareWhy) return shareWhy;
        if (_platform.EnterForeground() is string fgWhy) return fgWhy;

        var serverIp = serverAddress;
        // A name the engine must look up itself: the VPN must cover DNS too.
        var isName = serverIp == null && !IPAddress.TryParse(host, out serverIp);
        var gate = _platform.OpenGate(networkId, isName, w => EndFromEngine("network", w), out why);
        if (gate == null)
        {
            _platform.LeaveForeground();
            return why;
        }

        // Soulseek.NET takes a name's first address, which may be IPv6, and
        // the VPN gate only vouches for IPv4. Resolve here (the process is
        // bound to the VPN, so the lookup goes through it) and hand over the
        // IPv4 address. A private server address (a test server on the LAN)
        // never reaches the internet.
        if (isName)
        {
            try
            {
                serverIp = Dns.GetHostAddresses(host)
                    .FirstOrDefault(a => a.AddressFamily == AddressFamily.InterNetwork);
            }
            catch (Exception e)
            {
                Log.Warn($"resolve {host}: {e.Message}");
                serverIp = null;
            }
            if (serverIp == null)
            {
                // Not in the fields yet, so Teardown wouldn't see it.
                gate.Close();
                _platform.LeaveForeground();
                return $"Couldn't find the Soulseek server {host} over the VPN.";
            }
        }
        if (serverIp!.AddressFamily != AddressFamily.InterNetwork)
        {
            gate.Close();
            _platform.LeaveForeground();
            return "The Soulseek server must have an IPv4 address.";
        }

        bool sharing;
        lock (_lock) sharing = _shares.FileCount > 0;
        var outgoing = new ConnectionOptions(
            connectTimeout: 10_000,
            configureSocket: s => gate.BindSocket(s, strict: true));
        var incoming = new ConnectionOptions(
            configureSocket: s => gate.BindSocket(s, strict: false));
        var options = new SoulseekClientOptions(
            enableListener: true,
            listenIPAddress: gate.ListenAddress,
            listenPort: listenPort,
            // The distributed network carries other users' searches to us.
            // Joined only with something to share, and never as a parent:
            // the phone relays no one else's searches (E3, E4).
            enableDistributedNetwork: sharing,
            acceptDistributedChildren: false,
            distributedChildLimit: 0,
            // The queue (UploadSlots) sets the real limit; this is a ceiling.
            maximumConcurrentUploads: 10,
            autoAcknowledgePrivateMessages: false,
            acceptPrivateRoomInvitations: false,
            minimumDiagnosticLevel: DiagnosticLevel.Warning,
            // The library's 5 s default is too short on the real network,
            // where a peer often answers through the server (indirect).
            messageTimeout: 12_000,
            serverConnectionOptions: outgoing,
            peerConnectionOptions: outgoing,
            transferConnectionOptions: outgoing,
            incomingConnectionOptions: incoming,
            distributedConnectionOptions: outgoing,
            // M3: answered from the share list (SessionShares.cs).
            searchResponseResolver: ResolveSearch,
            browseResponseResolver: ResolveBrowse,
            directoryContentsResolver: ResolveFolder,
            userInfoResolver: ResolveUserInfo,
            enqueueDownload: EnqueueUpload,
            placeInQueueResolver: ResolvePlaceInQueue);

        int clientVersion;
        lock (_lock) clientVersion = _clientVersion;
        var client = new SoulseekClient(clientVersion, options);
        client.Disconnected += OnClientDisconnected;
        client.KickedFromServer += OnKicked;
        client.DiagnosticGenerated += OnDiagnostic;
        HookShareEvents(client);
        HookChatEvents(client);

        var login = new CancellationTokenSource();
        bool cancelled;
        lock (_lock)
        {
            cancelled = _epoch != epoch || _cb == null;
            _client = client;
            _gate = gate;
            _login = login;
            _loginEndedBy = null;
        }

        // Mai-An disconnected while the gate opened: don't log in.
        if (cancelled)
        {
            Teardown(sendFinals: false);
            return "Disconnected while logging in.";
        }

        // The VPN may have gone between opening the gate and now.
        if (gate.LostWhy is string lostEarly)
        {
            Teardown(sendFinals: false);
            return lostEarly;
        }

        try
        {
            Log.Info($"logging in to {host} ({serverIp}):{port}, listening on {gate.ListenAddress}:{listenPort}");
            client.ConnectAsync(serverIp.ToString(), port, username, password, login.Token).GetAwaiter().GetResult();
        }
        catch (Exception e)
        {
            string reason;
            lock (_lock) reason = _loginEndedBy ?? LoginFailure(e);
            Log.Warn($"login failed: {e.GetType().Name}: {e.Message}");
            Teardown(sendFinals: false);
            return reason;
        }

        string? late = null;
        lock (_lock)
        {
            if (_client != client || _epoch != epoch || login.IsCancellationRequested || gate.LostWhy != null)
            {
                // Disconnected (or the VPN went) as the login finished.
                late = _loginEndedBy ?? gate.LostWhy ?? "Disconnected while logging in.";
            }
            else
            {
                _login = null;
                _online = true;
            }
        }
        if (late != null)
        {
            // Make sure this client is logged out, whoever got here first.
            client.Disconnected -= OnClientDisconnected;
            client.KickedFromServer -= OnKicked;
            UnhookShareEvents(client);
            UnhookChatEvents(client);
            try { client.Disconnect("Logged out"); client.Dispose(); } catch (Exception) { }
            Teardown(sendFinals: false);
            return late;
        }
        AfterLogin(client);
        Log.Info("online");
        return null;
    }

    static string LoginFailure(Exception e) => e switch
    {
        OperationCanceledException => "Disconnected while logging in.",
        LoginRejectedException r => $"The Soulseek server refused the login: {r.Message}",
        ListenException => "The engine couldn't listen on that port. Is another app using it?",
        _ => $"Couldn't log in to Soulseek: {e.Message}",
    };

    /// <summary>The user's or Mai-An's disconnect. Ends everything; no onEnded.</summary>
    public void Disconnect()
    {
        lock (_lock) _epoch++;
        Teardown(sendFinals: true);
    }

    /// <summary>The engine ends the session itself, then tells Mai-An why.</summary>
    void EndFromEngine(string reason, string? message)
    {
        IEngineEvents? cb;
        lock (_lock)
        {
            if (!_online)
            {
                // Still logging in. A VPN change aborts it and becomes the
                // reason Connect returns. A server disconnect is how a
                // refused login ends too: let the login's own error explain.
                if (_login != null && reason == "network")
                {
                    _loginEndedBy ??= message;
                    _login.Cancel();
                }
                return;
            }
            cb = _cb;
        }
        Log.Info($"ending: {reason} ({message})");
        // Mai-An pauses the downloads itself on onEnded; per-download
        // "cancelled" updates first would read as the user cancelling them.
        if (Teardown(sendFinals: false)) cb?.OnEnded(reason, message);
    }

    /// <summary>Offline, whatever the state. True when a session was up.</summary>
    bool Teardown(bool sendFinals)
    {
        SoulseekClient? client;
        INetworkGate? gate;
        CancellationTokenSource? login;
        List<(int Id, CancellationTokenSource Cts)> searches;
        List<Download> downloads;
        IEngineEvents? cb;
        bool wasOnline;
        lock (_lock)
        {
            client = _client;
            gate = _gate;
            login = _login;
            wasOnline = _online;
            cb = _cb;
            searches = _searches.Select(kv => (kv.Key, kv.Value)).ToList();
            downloads = _downloads.Values.ToList();
            _searches.Clear();
            _downloads.Clear();
            _client = null;
            _gate = null;
            _login = null;
            _online = false;
            _draining = false;
        }
        if (client == null && gate == null) return false;

        login?.Cancel();
        foreach (var (id, cts) in searches)
        {
            cts.Cancel();
            if (sendFinals) cb?.OnSearchDone(id, null);
        }
        foreach (var d in downloads)
        {
            d.Cts.Cancel();
            d.Sink.Discard();
            if (sendFinals) cb?.OnTransfer(d.Id, Json.Transfer("cancelled", d.Bytes));
        }
        // Uploads end with the session (Q4); Mai-An drops its list itself.
        DropUploads();
        StopChat();
        if (client != null)
        {
            client.Disconnected -= OnClientDisconnected;
            client.KickedFromServer -= OnKicked;
            client.DiagnosticGenerated -= OnDiagnostic;
            UnhookShareEvents(client);
            UnhookChatEvents(client);
            try
            {
                client.Disconnect("Logged out");
                client.Dispose();
            }
            catch (Exception e)
            {
                Log.Warn($"disconnect: {e.Message}");
            }
        }
        gate?.Close();
        _platform.LeaveForeground();
        Log.Info("offline");
        return wasOnline;
    }

    void OnClientDisconnected(object? sender, SoulseekClientDisconnectedEventArgs e)
    {
        lock (_lock)
        {
            if (sender != _client) return;
        }
        EndFromEngine("kicked", e.Exception is KickedFromServerException
            ? "You logged in to Soulseek somewhere else, so the server ended this session."
            : $"The Soulseek server disconnected: {e.Message}");
    }

    void OnKicked(object? sender, EventArgs e)
    {
        lock (_lock)
        {
            if (sender != _client) return;
        }
        EndFromEngine("kicked",
            "You logged in to Soulseek somewhere else, so the server ended this session.");
    }

    static void OnDiagnostic(object? sender, DiagnosticEventArgs e) =>
        Log.Info($"soulseek {e.Level}: {e.Message}");

    // ── Draining ─────────────────────────────────────────────────────────

    public void SetDraining(bool on)
    {
        lock (_lock) _draining = on;
        CheckDrain();
    }

    /// <summary>Draining and no bytes moving: offline now.</summary>
    void CheckDrain()
    {
        lock (_lock)
        {
            if (!_draining || !_online || _downloads.Values.Any(d => d.Moving)) return;
        }
        // Often reached from inside a Soulseek.NET transfer callback: end
        // the session off that thread, not under the client's feet.
        _ = Task.Run(() => EndFromEngine("drained", null));
    }

    // ── Search ───────────────────────────────────────────────────────────

    public void Search(int id, string query)
    {
        SoulseekClient? client;
        IEngineEvents? cb;
        var cts = new CancellationTokenSource();
        CancellationTokenSource? replaced = null;
        lock (_lock)
        {
            client = _online ? _client : null;
            cb = _cb;
            if (client != null)
            {
                _searches.Remove(id, out replaced);
                _searches[id] = cts;
            }
        }
        // The same id again: the old search must not run on unseen.
        replaced?.Cancel();
        if (client == null)
        {
            cb?.OnSearchDone(id, "Not connected to Soulseek.");
            return;
        }
        // Only files Mai-An can show and save, so the response and file
        // limits count those, and the rest never crosses the binder.
        var options = new SearchOptions(
            responseFilter: r => r.Username.Length is > 0 and <= MaxUsernameLength,
            fileFilter: f => f.Filename.Length <= MaxFilenameLength && _platform.IsAudioName(f.Filename));
        _ = Task.Run(async () =>
        {
            string? error = null;
            try
            {
                await client.SearchAsync(
                    SearchQuery.FromText(query),
                    r =>
                    {
                        if (!IsLive(id, cts)) return;
                        try
                        {
                            foreach (var json in Json.Responses(r)) cb?.OnSearchResponse(id, json);
                        }
                        catch (Exception e)
                        {
                            // One malformed answer mustn't end the search.
                            Log.Warn($"search response from a peer dropped: {e.Message}");
                        }
                    },
                    SearchScope.Network,
                    options: options,
                    cancellationToken: cts.Token);
            }
            catch (OperationCanceledException) { }
            catch (Exception e) { error = e.Message; }
            lock (_lock)
            {
                // Cancelled or torn down: no further callbacks for this id.
                if (!_searches.TryGetValue(id, out var cur) || cur != cts) return;
                _searches.Remove(id);
            }
            cb?.OnSearchDone(id, error);
        });
    }

    bool IsLive(int id, CancellationTokenSource cts)
    {
        lock (_lock) return _searches.TryGetValue(id, out var cur) && cur == cts;
    }

    public void CancelSearch(int id)
    {
        CancellationTokenSource? cts;
        lock (_lock)
        {
            if (!_searches.Remove(id, out cts)) return;
        }
        cts.Cancel();
    }

    // ── Downloads ────────────────────────────────────────────────────────

    sealed class Download
    {
        public required int Id;
        public required CancellationTokenSource Cts;
        public required IDownloadSink Sink;
        public string State = "requested";
        public long Bytes;
        public bool Moving;
        public readonly Stopwatch SinceEmit = Stopwatch.StartNew();
    }

    public void StartDownload(int id, string username, string filename, long size)
    {
        SoulseekClient? client;
        IEngineEvents? cb;
        lock (_lock)
        {
            client = _online ? _client : null;
            cb = _cb;
        }
        if (client == null)
        {
            cb?.OnTransfer(id, Json.Transfer("failed", 0, message: "Not connected to Soulseek."));
            return;
        }
        if ((SizeProblem(size) ?? _platform.StorageProblem(size)) is string tooBig)
        {
            cb?.OnTransfer(id, Json.Transfer("failed", 0, message: tooBig));
            return;
        }
        var sink = _platform.CreateSink(filename, out var why);
        if (sink == null)
        {
            cb?.OnTransfer(id, Json.Transfer("failed", 0, message: why));
            return;
        }
        var d = new Download { Id = id, Cts = new CancellationTokenSource(), Sink = sink };
        string? refused = null;
        lock (_lock)
        {
            // Torn down (or reconnected) since the check above, or the same
            // id twice: the old one would run on, untracked by drain.
            if (_client != client || !_online) refused = "Not connected to Soulseek.";
            else if (_downloads.ContainsKey(id)) refused = "That download is already running.";
            else _downloads[id] = d;
        }
        if (refused != null)
        {
            cb?.OnTransfer(id, Json.Transfer("failed", 0, message: refused));
            return;
        }
        Emit(d, force: true);

        _ = Task.Run(async () =>
        {
            try
            {
                var options = new TransferOptions(
                    stateChanged: e => OnTransferState(d, e.Transfer),
                    progressUpdated: e => OnTransferProgress(d, e.Transfer),
                    disposeOutputStreamOnCompletion: true);
                var t = await client.DownloadAsync(
                    username, filename, sink.Open,
                    // The peer must send exactly this many bytes, or it fails.
                    size: size,
                    options: options,
                    cancellationToken: d.Cts.Token);
                d.Cts.Token.ThrowIfCancellationRequested();
                var path = sink.Complete();
                Finish(d, "completed", t.BytesTransferred, localPath: path);
            }
            catch (Exception e) when (e is OperationCanceledException ||
                                      (e is TransferException && d.Cts.IsCancellationRequested))
            {
                sink.Discard();
                Finish(d, "cancelled", d.Bytes);
            }
            catch (Exception e)
            {
                sink.Discard();
                Finish(d, "failed", d.Bytes, message: DownloadFailure(e));
            }
        });
    }

    /// <summary>
    /// Why a download of <paramref name="size"/> bytes can't start, or null.
    /// Free space is the platform's (<see cref="IEnginePlatform.StorageProblem"/>).
    /// </summary>
    static string? SizeProblem(long size)
    {
        if (size <= 0) return "The peer didn't say how big the file is.";
        if (size > MaxDownloadBytes) return "The file is bigger than Mai-An downloads (4 GB).";
        return null;
    }

    static string DownloadFailure(Exception e) => e switch
    {
        UserOfflineException => "The peer is offline.",
        TransferRejectedException r => $"The peer refused: {r.Message}",
        TransferReportedFailedException => "The peer reported the transfer failed.",
        TransferSizeMismatchException => "The peer's file isn't the size it said.",
        TimeoutException => "The peer didn't answer.",
        _ => e.Message,
    };

    void OnTransferState(Download d, Transfer t)
    {
        var s = t.State;
        if (s.HasFlag(TransferStates.Completed)) return; // the task reports the end
        d.Moving = s.HasFlag(TransferStates.InProgress);
        d.State = d.Moving
            ? "transferring"
            : s.HasFlag(TransferStates.Queued) && s.HasFlag(TransferStates.Remotely)
                ? "queuedRemotely"
                : "requested";
        d.Bytes = t.BytesTransferred;
        Emit(d, force: true);
        CheckDrain();
    }

    void OnTransferProgress(Download d, Transfer t)
    {
        d.Bytes = t.BytesTransferred;
        if (d.SinceEmit.Elapsed >= ProgressEvery) Emit(d, force: false);
    }

    void Emit(Download d, bool force)
    {
        IEngineEvents? cb;
        lock (_lock)
        {
            if (!_downloads.TryGetValue(d.Id, out var cur) || cur != d) return;
            cb = _cb;
        }
        if (!force && d.SinceEmit.Elapsed < ProgressEvery) return;
        d.SinceEmit.Restart();
        cb?.OnTransfer(d.Id, Json.Transfer(d.State, d.Bytes));
    }

    void Finish(Download d, string state, long bytes, string? message = null, string? localPath = null)
    {
        IEngineEvents? cb;
        lock (_lock)
        {
            // Cancelled by Mai-An or torn down: it's no longer ours to report.
            if (!_downloads.TryGetValue(d.Id, out var cur) || cur != d) return;
            _downloads.Remove(d.Id);
            cb = _cb;
        }
        d.Moving = false;
        cb?.OnTransfer(d.Id, Json.Transfer(state, bytes, message: message, localPath: localPath));
        CheckDrain();
    }

    public void CancelDownload(int id)
    {
        Download? d;
        lock (_lock)
        {
            if (!_downloads.Remove(id, out d)) return;
        }
        d.Cts.Cancel();
    }
}
