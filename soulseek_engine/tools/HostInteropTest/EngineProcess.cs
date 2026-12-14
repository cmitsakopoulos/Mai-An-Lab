// Shared by the host tests: one engine process and its socket (HOST.md §3).
using System.Diagnostics;
using System.Net.Sockets;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Threading.Channels;

/// <summary>One engine process and the socket to it.</summary>
sealed class EngineProcess : IAsyncDisposable
{
    readonly Process _p;
    Socket? _socket;
    NetworkStream? _stream;
    long _seq;
    readonly Dictionary<long, TaskCompletionSource<JsonNode>> _replies = new();
    readonly Channel<JsonNode> _nullSeq = Channel.CreateUnbounded<JsonNode>();
    readonly List<JsonNode> _callbacks = new();
    readonly SemaphoreSlim _arrived = new(0);
    readonly StreamWriter _log;

    public string SocketPath { get; }
    public string Downloads { get; }
    public JsonNode? Ready { get; private set; }

    EngineProcess(Process p, string socketPath, string downloads, StreamWriter log)
    {
        _p = p;
        SocketPath = socketPath;
        Downloads = downloads;
        _log = log;
    }

    public static ProcessStartInfo Info(string engine, IEnumerable<string> a)
    {
        var psi = engine.EndsWith(".dll") ? new ProcessStartInfo("dotnet") : new ProcessStartInfo(engine);
        if (engine.EndsWith(".dll")) psi.ArgumentList.Add(engine);
        foreach (var x in a) psi.ArgumentList.Add(x);
        psi.RedirectStandardOutput = true;
        psi.RedirectStandardError = true;
        psi.Environment["DOTNET_ROLL_FORWARD"] = "Major";
        return psi;
    }

    public static async Task<EngineProcess> Start(string engine, string work, string name, string network,
        int acceptTimeout = 30, bool connect = true)
    {
        var dir = Directory.CreateDirectory(Path.Combine(work, $"sock-{name}"));
        System.IO.File.SetUnixFileMode(dir.FullName, UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute);
        var socketPath = Path.Combine(dir.FullName, "engine.sock");
        var downloads = Path.Combine(work, $"downloads-{name}");
        var p = Process.Start(Info(engine, new[]
        {
            "--socket", socketPath, "--downloads", downloads, "--network", network,
            "--accept-timeout", acceptTimeout.ToString(),
        }))!;
        var log = new StreamWriter(Path.Combine(work, $"engine-{name}.log")) { AutoFlush = true };
        _ = Task.Run(async () =>
        {
            string? line;
            while ((line = await p.StandardError.ReadLineAsync()) != null) log.WriteLine(line);
        });
        var e = new EngineProcess(p, socketPath, Path.GetFullPath(downloads), log);
        var readyLine = await p.StandardOutput.ReadLineAsync().WaitAsync(TimeSpan.FromSeconds(30));
        e.Ready = JsonNode.Parse(readyLine ?? "{}")?["ready"];
        if (e.Ready == null) throw new Exception($"engine {name} not ready: {readyLine}");
        if (connect)
        {
            e._socket = new Socket(AddressFamily.Unix, SocketType.Stream, ProtocolType.Unspecified);
            await e._socket.ConnectAsync(new UnixDomainSocketEndPoint(socketPath));
            e._stream = new NetworkStream(e._socket, ownsSocket: true);
            _ = Task.Run(e.ReadLoop);
        }
        return e;
    }

    async Task ReadLoop()
    {
        using var reader = new StreamReader(_stream!, Encoding.UTF8);
        string? line;
        try
        {
            while ((line = await reader.ReadLineAsync()) != null)
            {
                var n = JsonNode.Parse(line)!;
                if (n["cb"] != null)
                {
                    lock (_callbacks) _callbacks.Add(n);
                    _arrived.Release();
                }
                else if (n["seq"] is JsonNode s)
                {
                    TaskCompletionSource<JsonNode>? tcs;
                    lock (_replies) _replies.Remove((long)s, out tcs);
                    tcs?.TrySetResult(n["result"]!);
                }
                else _nullSeq.Writer.TryWrite(n["result"]!);
            }
        }
        catch (Exception) { }
    }

    public async Task<JsonNode> Call(string method, object args, TimeSpan? timeout = null)
    {
        var seq = Interlocked.Increment(ref _seq);
        var tcs = new TaskCompletionSource<JsonNode>(TaskCreationOptions.RunContinuationsAsynchronously);
        lock (_replies) _replies[seq] = tcs;
        var line = JsonSerializer.Serialize(new { seq, method, args }) + "\n";
        await _stream!.WriteAsync(Encoding.UTF8.GetBytes(line));
        return await tcs.Task.WaitAsync(timeout ?? TimeSpan.FromSeconds(60));
    }

    public void SendRaw(string line) => _stream!.Write(Encoding.UTF8.GetBytes(line + "\n"));

    public async Task<JsonNode> NextReplyWithNullSeq() =>
        await _nullSeq.Reader.ReadAsync().AsTask().WaitAsync(TimeSpan.FromSeconds(10));

    /// <summary>The first callback (from the start) matching, waiting up to <paramref name="timeout"/>.</summary>
    public async Task<JsonNode?> WaitCallback(Func<JsonNode, bool> match, TimeSpan timeout, int from = 0)
    {
        var sw = Stopwatch.StartNew();
        while (true)
        {
            lock (_callbacks)
            {
                var hit = _callbacks.Skip(from).FirstOrDefault(match);
                if (hit != null) return hit;
            }
            var left = timeout - sw.Elapsed;
            if (left <= TimeSpan.Zero) return null;
            await _arrived.WaitAsync(left < TimeSpan.FromMilliseconds(200) ? left : TimeSpan.FromMilliseconds(200));
        }
    }

    static readonly HashSet<string> Finals = new() { "completed", "failed", "cancelled" };

    public Task<JsonNode?> WaitTransferFinal(int id, TimeSpan? timeout = null) =>
        WaitCallback(n => (string?)n["cb"] == "onTransfer" && (int?)n["id"] == id &&
                          Finals.Contains((string?)n["json"]?["state"] ?? ""), timeout ?? TimeSpan.FromSeconds(30));

    public List<string> Transfers(int id)
    {
        lock (_callbacks)
            return _callbacks.Where(n => (string?)n["cb"] == "onTransfer" && (int?)n["id"] == id)
                .Select(n => (string)n["json"]!["state"]!).ToList();
    }

    public void CloseSocket()
    {
        try { _stream?.Dispose(); } catch (Exception) { }
    }

    public async Task<int?> WaitExit(TimeSpan timeout)
    {
        try
        {
            await _p.WaitForExitAsync().WaitAsync(timeout);
            return _p.ExitCode;
        }
        catch (TimeoutException)
        {
            return null;
        }
    }

    public async ValueTask DisposeAsync()
    {
        CloseSocket();
        if (await WaitExit(TimeSpan.FromSeconds(10)) == null)
        {
            try { _p.Kill(); } catch (Exception) { }
        }
        await _log.DisposeAsync();
    }
}
