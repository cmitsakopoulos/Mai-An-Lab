using System.Diagnostics;
using Android.Content;
using Android.OS;
using OperationCanceledException = System.OperationCanceledException;
using Soulseek;
using Soulseek.Diagnostics;

namespace MaiAn.SoulseekEngine;

/// <summary>
/// One Soulseek session at a time, driven by Mai-An over the binder
/// (SOULSEEK_ENGINE_CONTRACT.md §4). Offline by default. A session starts
/// only with <see cref="Connect"/> and ends with <see cref="Disconnect"/>,
/// the VPN changing, the server dropping it, a drain finishing, or Mai-An
/// dying. Nothing reconnects by itself.
///
/// Binder calls arrive on binder threads, Soulseek.NET events on its own;
/// state is guarded by <c>_lock</c>, and nothing slow runs under it.
/// </summary>
sealed class Session
{
    /// <summary>
    /// The minor version Soulseek.NET reports at login. The network asks
    /// every client for its own; register one before M4 (the official
    /// server is refused until then, see <see cref="ServerConfig"/>).
    /// </summary>
    const int ClientMinorVersion = 7601;

    /// <summary>Byte progress goes to Mai-An at most this often per download.</summary>
    static readonly TimeSpan ProgressEvery = TimeSpan.FromMilliseconds(250);

    readonly Context _ctx;
    readonly Func<string?> _enterForeground;
    readonly Action _leaveForeground;
    readonly object _lock = new();

    CallbackProxy? _cb;
    DeathWatch? _cbDeath;

    SoulseekClient? _client;
    VpnGate? _gate;
    CancellationTokenSource? _login;
    string? _loginEndedBy;
    bool _online;
    bool _draining;

    readonly Dictionary<int, CancellationTokenSource> _searches = new();
    readonly Dictionary<int, Download> _downloads = new();

    public Session(Context ctx, Func<string?> enterForeground, Action leaveForeground)
    {
        _ctx = ctx;
        _enterForeground = enterForeground;
        _leaveForeground = leaveForeground;
    }

    // ── Mai-An ────────────────────────────────────────────────────────────

    /// <summary>Mai-An's callback; the session ends at once if Mai-An dies.</summary>
    public void Attach(IBinder binder)
    {
        lock (_lock)
        {
            _cbDeath?.Unlink();
            _cb = new CallbackProxy(binder);
            _cbDeath = new DeathWatch(binder, () => OnMaiAnDied(binder));
        }
    }

    void OnMaiAnDied(IBinder binder)
    {
        lock (_lock)
        {
            if (_cb?.Binder != binder) return;
            _cb = null;
            _cbDeath = null;
        }
        // No Mai-An, nothing can show the session or stop it: fail closed,
        // no draining.
        Log.Info("Mai-An died: disconnecting");
        Teardown(sendFinals: false);
    }

    // ── Connect / disconnect ─────────────────────────────────────────────

    /// <summary>Blocks until logged in. Null on success, else why not.</summary>
    public string? Connect(string username, string password, int listenPort, string networkId)
    {
        if (username.Length == 0 || password.Length == 0) return "Missing username or password.";
        if (listenPort is < 1024 or > 65535) return "The listen port must be between 1024 and 65535.";
        if (ServerConfig.Resolve(out var why) is not var (host, port)) return why;

        // A connect while a session is up starts over, quietly.
        Teardown(sendFinals: false);

        if (_enterForeground() is string fgWhy) return fgWhy;

        var gate = VpnGate.Open(_ctx, networkId, w => EndFromEngine("network", w), out why);
        if (gate == null)
        {
            _leaveForeground();
            return why;
        }

        var outgoing = new ConnectionOptions(
            connectTimeout: 10_000,
            configureSocket: s => gate.BindSocket(s, strict: true));
        var incoming = new ConnectionOptions(
            configureSocket: s => gate.BindSocket(s, strict: false));
        var options = new SoulseekClientOptions(
            enableListener: true,
            listenIPAddress: gate.ListenAddress,
            listenPort: listenPort,
            enableDistributedNetwork: true,
            acceptDistributedChildren: false,
            distributedChildLimit: 0,
            autoAcknowledgePrivateMessages: false,
            acceptPrivateRoomInvitations: false,
            minimumDiagnosticLevel: DiagnosticLevel.Warning,
            serverConnectionOptions: outgoing,
            peerConnectionOptions: outgoing,
            transferConnectionOptions: outgoing,
            incomingConnectionOptions: incoming,
            distributedConnectionOptions: outgoing,
            // Shares and uploads come in M3; until then, nothing is shared.
            enqueueDownload: (_, _, _) =>
                Task.FromException(new DownloadEnqueueException("File not shared.")));

        var client = new SoulseekClient(ClientMinorVersion, options);
        client.Disconnected += OnClientDisconnected;
        client.KickedFromServer += OnKicked;
        client.DiagnosticGenerated += OnDiagnostic;

        var login = new CancellationTokenSource();
        lock (_lock)
        {
            _client = client;
            _gate = gate;
            _login = login;
            _loginEndedBy = null;
        }

        // The VPN may have gone between opening the gate and now.
        if (gate.LostWhy is string lostEarly)
        {
            Teardown(sendFinals: false);
            return lostEarly;
        }

        try
        {
            Log.Info($"logging in to {host}:{port}, listening on {gate.ListenAddress}:{listenPort}");
            client.ConnectAsync(host, port, username, password, login.Token).GetAwaiter().GetResult();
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
            if (_client != client || login.IsCancellationRequested || gate.LostWhy != null)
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
            try { client.Disconnect("Logged out"); client.Dispose(); } catch (Exception) { }
            Teardown(sendFinals: false);
            return late;
        }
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
    public void Disconnect() => Teardown(sendFinals: true);

    /// <summary>The engine ends the session itself, then tells Mai-An why.</summary>
    void EndFromEngine(string reason, string? message)
    {
        CallbackProxy? cb;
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
        VpnGate? gate;
        CancellationTokenSource? login;
        List<(int Id, CancellationTokenSource Cts)> searches;
        List<Download> downloads;
        CallbackProxy? cb;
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
            d.Cts.Cancel(); // its task discards the partial file
            if (sendFinals) cb?.OnTransfer(d.Id, Json.Transfer("cancelled", d.Bytes));
        }
        if (client != null)
        {
            client.Disconnected -= OnClientDisconnected;
            client.KickedFromServer -= OnKicked;
            client.DiagnosticGenerated -= OnDiagnostic;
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
        _leaveForeground();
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
        CallbackProxy? cb;
        var cts = new CancellationTokenSource();
        lock (_lock)
        {
            client = _online ? _client : null;
            cb = _cb;
            if (client != null) _searches[id] = cts;
        }
        if (client == null)
        {
            cb?.OnSearchDone(id, "Not connected to Soulseek.");
            return;
        }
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
                        foreach (var json in Json.Responses(r)) cb?.OnSearchResponse(id, json);
                    },
                    SearchScope.Network,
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
        public string State = "requested";
        public long Bytes;
        public bool Moving;
        public readonly Stopwatch SinceEmit = Stopwatch.StartNew();
    }

    public void StartDownload(int id, string username, string filename, long size)
    {
        SoulseekClient? client;
        CallbackProxy? cb;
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
        var sink = MusicSink.Create(_ctx, filename, out var why);
        if (sink == null)
        {
            cb?.OnTransfer(id, Json.Transfer("failed", 0, message: why));
            return;
        }
        var d = new Download { Id = id, Cts = new CancellationTokenSource() };
        lock (_lock) _downloads[id] = d;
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
                    size: size > 0 ? size : null,
                    options: options,
                    cancellationToken: d.Cts.Token);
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
        CallbackProxy? cb;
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
        CallbackProxy? cb;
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

    // ── Death notices ────────────────────────────────────────────────────

    sealed class DeathWatch : Java.Lang.Object, IBinderDeathRecipient
    {
        readonly IBinder _binder;
        readonly Action _died;

        public DeathWatch(IBinder binder, Action died)
        {
            _binder = binder;
            _died = died;
            binder.LinkToDeath(this, 0);
        }

        public void BinderDied() => _died();

        public void Unlink()
        {
            try { _binder.UnlinkToDeath(this, 0); } catch (Exception) { }
        }
    }
}
