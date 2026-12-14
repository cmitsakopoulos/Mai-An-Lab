using System.Collections.Concurrent;
using System.Net;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;

namespace MaiAn.SoulseekEngine;

/// <summary>
/// API version 2 over the host's local socket (HOST.md): the same calls and
/// callbacks as the Android binder, one JSON object per line in UTF-8.
///
/// <code>
/// → {"seq": 1, "method": "connect", "args": {"username": …}}
/// ← {"seq": 1, "result": {}}                       (or {"error": "why"})
/// ← {"cb": "onTransfer", "id": 7, "json": {"state": "transferring", …}}
/// </code>
///
/// One connection per process: it is Mai-An's <c>attach</c>, and when it
/// closes the session ends at once (binder death on Android) and the
/// process exits. Like Mai-An's link, <c>connect</c> runs on its own,
/// <c>call</c> methods run concurrently (await each reply where order
/// matters, as for <c>setShares</c> parts), and the rest (disconnect,
/// search, download, cancels, draining) run in order as they arrive.
/// </summary>
sealed class LocalApi : IEngineEvents
{
    /// <summary>Longest request line, in bytes: a 64 KB call plus room for the envelope.</summary>
    public const int MaxLineBytes = Calls.MaxArgsBytes + 4 * 1024;

    /// <summary>Callbacks waiting to be written; past this a stuck reader loses them (logged), as a full binder would.</summary>
    const long MaxPendingBytes = 64L << 20;

    readonly Session _session;
    readonly IHostVpn _vpn;
    readonly Stream _stream;
    readonly IReadOnlyDictionary<string, Calls.Handler> _table;
    readonly BlockingCollection<byte[]> _out = new();
    long _pending;
    int _closed;

    public LocalApi(Session session, IHostVpn vpn, Stream stream)
    {
        _session = session;
        _vpn = vpn;
        _stream = stream;
        _table = BuildTable();
    }

    /// <summary>Runs until the connection closes; then the session is over.</summary>
    public async Task RunAsync(CancellationToken stop)
    {
        _session.Attach(this);
        var writer = Task.Factory.StartNew(WriteLoop, TaskCreationOptions.LongRunning);
        try
        {
            await ReadLoop(stop);
        }
        catch (OperationCanceledException) { }
        catch (Exception e)
        {
            Log.Warn($"local socket: {e.GetType().Name}: {e.Message}");
        }
        Close();
        // The caller is gone: fail closed, no draining (binder death on Android).
        _session.CallerDied(this);
        await writer;
    }

    void Close()
    {
        if (Interlocked.Exchange(ref _closed, 1) != 0) return;
        _out.CompleteAdding();
        try { _stream.Dispose(); } catch (Exception) { }
        // Revoke a login queued by the reader but not yet in Session.
        if (_vpn is GuardedVpn guarded) guarded.Revoke("The Companion disconnected.");
    }

    // ── Reading ──────────────────────────────────────────────────────────

    async Task ReadLoop(CancellationToken stop)
    {
        var buffer = new byte[16 * 1024];
        var line = new MemoryStream();
        while (true)
        {
            var n = await _stream.ReadAsync(buffer, stop);
            if (n == 0) return;
            var start = 0;
            for (var i = 0; i < n; i++)
            {
                if (buffer[i] != (byte)'\n') continue;
                line.Write(buffer, start, i - start);
                start = i + 1;
                if (line.Length > MaxLineBytes) return;
                if (line.Length > 0) Handle(line.ToArray());
                line.SetLength(0);
            }
            line.Write(buffer, start, n - start);
            if (line.Length > MaxLineBytes)
            {
                // A protocol error from the one trusted caller: stop, fail closed.
                Log.Warn($"request line over {MaxLineBytes} bytes: closing");
                return;
            }
        }
    }

    void Handle(byte[] line)
    {
        long? seq = null;
        string method, argsJson;
        try
        {
            using var doc = JsonDocument.Parse(line);
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object) throw new CallException("A request must be a JSON object.");
            if (root.TryGetProperty("seq", out var s) && s.ValueKind == JsonValueKind.Number && s.TryGetInt64(out var sv))
                seq = sv;
            else throw new CallException("A request needs a whole-number \"seq\".");
            if (!root.TryGetProperty("method", out var m) || m.ValueKind != JsonValueKind.String)
                throw new CallException("A request needs a \"method\".");
            method = m.GetString()!;
            if (root.TryGetProperty("args", out var a))
            {
                if (a.ValueKind != JsonValueKind.Object) throw new CallException("\"args\" must be a JSON object.");
                argsJson = a.GetRawText();
            }
            else argsJson = "{}";
        }
        catch (JsonException)
        {
            Reply(seq, Calls.Error("The request isn't JSON."));
            return;
        }
        catch (CallException e)
        {
            Reply(seq, Calls.Error(e.Message));
            return;
        }

        if (method == "connect" || !_table.ContainsKey(method))
        {
            // The login blocks, and calls may wait on the network: neither
            // may hold up a disconnect behind it.
            _ = Task.Run(() => Reply(seq, Run(method, argsJson)));
        }
        else
        {
            Reply(seq, Run(method, argsJson));
        }
    }

    string Run(string method, string argsJson) =>
        _table.ContainsKey(method)
            ? Calls.Dispatch(_table, method, argsJson, Log.Warn)
            : _session.Call(method, argsJson);

    // ── The binder's methods, by name ────────────────────────────────────

    Dictionary<string, Calls.Handler> BuildTable() => new()
    {
        ["apiVersion"] = _ => Calls.Write(w =>
        {
            w.WriteNumber("apiVersion", EngineInfo.ApiVersion);
            w.WriteNumber("engineVersion", EngineBuild.Version);
            w.WriteString("platform", RuntimeInformation.RuntimeIdentifier);
            w.WriteString("network", _vpn.Name);
            if (_vpn is GuardedVpn) w.WriteNumber("guardLeaseSeconds", (int)GuardedVpn.LeaseTimeout.TotalSeconds);
        }),
        ["connect"] = a =>
        {
            IPAddress? server = null;
            if (a.TryGetProperty("serverAddress", out var sa) && sa.ValueKind != JsonValueKind.Null)
            {
                if (sa.ValueKind != JsonValueKind.String || !IPAddress.TryParse(sa.GetString(), out server))
                    throw new CallException("Argument \"serverAddress\" isn't an IP address.");
            }
            var why = _session.Connect(
                Calls.Str(a, "username"), Calls.Str(a, "password"),
                (int)Calls.Num(a, "listenPort", 0, 65535), Calls.Str(a, "networkId"), server);
            return why == null ? Calls.Ok : Calls.Error(why);
        },
        // The Companion's VPN guard (O3), renewed while it holds: HOST.md §4.
        ["vpnGuard"] = a =>
        {
            if (_vpn is not GuardedVpn guarded) throw new CallException("This engine isn't running behind the VPN guard.");
            var ok = Calls.Bool(a, "ok");
            string? message = a.TryGetProperty("message", out var m) && m.ValueKind == JsonValueKind.String
                ? m.GetString() : null;
            if (message is { Length: > 300 }) message = message[..300];
            guarded.Verdict(ok, message);
            return Calls.Ok;
        },
        ["disconnect"] = _ =>
        {
            _session.Disconnect();
            return Calls.Ok;
        },
        ["setDraining"] = a =>
        {
            _session.SetDraining(Calls.Bool(a, "on"));
            return Calls.Ok;
        },
        ["search"] = a =>
        {
            _session.Search(Id(a), Calls.Str(a, "query"));
            return Calls.Ok;
        },
        ["cancelSearch"] = a =>
        {
            _session.CancelSearch(Id(a));
            return Calls.Ok;
        },
        ["download"] = a =>
        {
            _session.StartDownload(Id(a), Calls.Str(a, "username"), Calls.Str(a, "filename", 4096),
                Calls.Num(a, "size", long.MinValue, long.MaxValue));
            return Calls.Ok;
        },
        ["cancelDownload"] = a =>
        {
            _session.CancelDownload(Id(a));
            return Calls.Ok;
        },
    };

    static int Id(JsonElement a) => (int)Calls.Num(a, "id", int.MinValue, int.MaxValue);

    // ── Writing ──────────────────────────────────────────────────────────

    void Reply(long? seq, string resultJson) => Send(w =>
    {
        if (seq is long s) w.WriteNumber("seq", s);
        else w.WriteNull("seq");
        w.WritePropertyName("result");
        w.WriteRawValue(resultJson, skipInputValidation: true);
    }, droppable: false);

    public void OnSearchResponse(int id, string json) => Send(w =>
    {
        w.WriteString("cb", "onSearchResponse");
        w.WriteNumber("id", id);
        w.WritePropertyName("json");
        w.WriteRawValue(json, skipInputValidation: true);
    });

    public void OnSearchDone(int id, string? error) => Send(w =>
    {
        w.WriteString("cb", "onSearchDone");
        w.WriteNumber("id", id);
        w.WriteString("error", error);
    });

    public void OnTransfer(int id, string json) => Send(w =>
    {
        w.WriteString("cb", "onTransfer");
        w.WriteNumber("id", id);
        w.WritePropertyName("json");
        w.WriteRawValue(json, skipInputValidation: true);
    });

    public void OnEnded(string reason, string? message) => Send(w =>
    {
        w.WriteString("cb", "onEnded");
        w.WriteString("reason", reason);
        w.WriteString("message", message);
    }, droppable: false);

    public void OnEvent(string type, string json) => Send(w =>
    {
        w.WriteString("cb", "onEvent");
        w.WriteString("type", type);
        w.WritePropertyName("json");
        w.WriteRawValue(json, skipInputValidation: true);
    });

    /// <summary>Queues one line; never blocks the engine on the reader, never throws.</summary>
    void Send(Action<Utf8JsonWriter> body, bool droppable = true)
    {
        try
        {
            var line = Encoding.UTF8.GetBytes(Calls.Write(body) + "\n");
            if (droppable && Interlocked.Read(ref _pending) + line.Length > MaxPendingBytes)
            {
                Log.Warn("the Companion isn't reading: a callback was dropped");
                return;
            }
            Interlocked.Add(ref _pending, line.Length);
            if (!_out.TryAdd(line)) Interlocked.Add(ref _pending, -line.Length);
        }
        catch (InvalidOperationException) { } // closed
        catch (Exception e)
        {
            Log.Warn($"callback: {e.Message}");
        }
    }

    void WriteLoop()
    {
        try
        {
            foreach (var line in _out.GetConsumingEnumerable())
            {
                Interlocked.Add(ref _pending, -line.Length);
                _stream.Write(line);
                _stream.Flush();
            }
        }
        catch (Exception e)
        {
            Log.Warn($"local socket write: {e.Message}");
            Close();
        }
    }
}
