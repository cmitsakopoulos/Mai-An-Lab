// Mai-An's Soulseek engine for a computer (plan 5.2, O9): the same protocol
// half as the Android engine (src/Core), started by the Companion for one
// job and driven over a local socket with API version 2 (HOST.md).
//
//   maian-soulseek-engine --socket /run/user/1000/maian/slsk.sock \
//       --downloads ~/Music/Mai-An/Soulseek [--network vpn|loopback-test] \
//       [--accept-timeout 30]
//   maian-soulseek-engine --version
//
// stdout carries one line, {"ready": …}, once the socket listens; the log goes
// to stderr. The process exits when the Companion's connection closes, on
// SIGTERM/SIGINT, or when nobody connects in time.

using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Text.Json;
using MaiAn.SoulseekEngine;

[assembly: System.Runtime.Versioning.UnsupportedOSPlatform("windows")]

return await HostMain.Run(args);

static class HostMain
{
    public const int ExitUsage = 2;
    public const int ExitNoCaller = 3;

    public static async Task<int> Run(string[] args)
    {
        string? Arg(string name)
        {
            var i = Array.IndexOf(args, name);
            return i >= 0 && i + 1 < args.Length ? args[i + 1] : null;
        }

        if (args.Contains("--version"))
        {
            Console.WriteLine(Calls.Write(w =>
            {
                w.WriteNumber("apiVersion", EngineInfo.ApiVersion);
                w.WriteNumber("engineVersion", EngineBuild.Version);
                w.WriteString("platform", RuntimeInformation.RuntimeIdentifier);
                w.WriteString("server", ServerConfig.Resolve(out _) is var (h, p) ? $"{h}:{p}" : null);
            }));
            return 0;
        }

        var socketPath = Arg("--socket");
        var downloads = Arg("--downloads");
        var network = Arg("--network") ?? "vpn";
        var acceptTimeout = int.TryParse(Arg("--accept-timeout"), out var t) && t is > 0 and <= 3600 ? t : 30;
        if (socketPath == null || downloads == null || !Path.IsPathRooted(socketPath) || !Path.IsPathRooted(downloads))
        {
            Console.Error.WriteLine("usage: maian-soulseek-engine --socket ABSOLUTE_PATH --downloads ABSOLUTE_DIR " +
                                    "[--network vpn|loopback-test] [--accept-timeout SECONDS] | --version");
            return ExitUsage;
        }
        IHostVpn vpn = network switch
        {
            // The Companion's O3 guard drives it; the engine checks and binds itself (HOST.md §4).
            "vpn" => new GuardedVpn(),
            "loopback-test" => new LoopbackTestVpn(),
            _ => null!,
        };
        if (vpn == null)
        {
            Console.Error.WriteLine($"Unknown --network {network}.");
            return ExitUsage;
        }
        if (SocketDirProblem(socketPath) is string dirWhy)
        {
            Console.Error.WriteLine(dirWhy);
            return ExitUsage;
        }
        try
        {
            Directory.CreateDirectory(downloads);
        }
        catch (Exception e)
        {
            Console.Error.WriteLine($"Can't use the downloads folder: {e.Message}");
            return ExitUsage;
        }

        var platform = new HostPlatform(downloads, vpn);
        var session = new Session(platform);
        using var stop = new CancellationTokenSource();
        using var term = PosixSignalRegistration.Create(PosixSignal.SIGTERM, c => { c.Cancel = true; stop.Cancel(); });
        using var intr = PosixSignalRegistration.Create(PosixSignal.SIGINT, c => { c.Cancel = true; stop.Cancel(); });

        Socket? conn;
        using (var listener = new Socket(AddressFamily.Unix, SocketType.Stream, ProtocolType.Unspecified))
        {
            try
            {
                listener.Bind(new UnixDomainSocketEndPoint(socketPath));
                File.SetUnixFileMode(socketPath, UnixFileMode.UserRead | UnixFileMode.UserWrite);
                listener.Listen(1);
            }
            catch (Exception e)
            {
                Console.Error.WriteLine($"Can't listen on {socketPath}: {e.Message}");
                return ExitUsage;
            }
            Console.Out.WriteLine(Calls.Write(w =>
            {
                w.WriteStartObject("ready");
                w.WriteString("socket", socketPath);
                w.WriteNumber("apiVersion", EngineInfo.ApiVersion);
                w.WriteNumber("engineVersion", EngineBuild.Version);
                w.WriteString("platform", RuntimeInformation.RuntimeIdentifier);
                w.WriteNumber("pid", Environment.ProcessId);
                w.WriteString("network", vpn.Name);
                w.WriteEndObject();
            }));
            Console.Out.Flush();
            Log.Info($"listening on {socketPath} ({vpn.Name}), downloads into {platform.DownloadsRoot}");

            using var wait = CancellationTokenSource.CreateLinkedTokenSource(stop.Token);
            wait.CancelAfter(TimeSpan.FromSeconds(acceptTimeout));
            try
            {
                conn = await listener.AcceptAsync(wait.Token);
            }
            catch (OperationCanceledException)
            {
                conn = null;
            }
            // One caller per process: nobody else may connect after it.
            try { File.Delete(socketPath); } catch (Exception) { }
        }
        if (conn == null)
        {
            Log.Info("nobody connected: exiting");
            return ExitNoCaller;
        }

        Log.Info("caller attached");
        await using (var stream = new NetworkStream(conn, ownsSocket: true))
        {
            await new LocalApi(session, vpn, stream).RunAsync(stop.Token);
        }
        Log.Info("caller gone: exiting");
        return 0;
    }

    /// <summary>
    /// The socket's folder must exist and be the user's own (no group or
    /// other access), and the socket must not exist yet: the Companion makes
    /// a fresh private folder per job.
    /// </summary>
    static string? SocketDirProblem(string socketPath)
    {
        var dir = Path.GetDirectoryName(socketPath);
        if (dir == null || !Directory.Exists(dir)) return $"The socket's folder {dir} doesn't exist.";
        var mode = File.GetUnixFileMode(dir);
        const UnixFileMode others = UnixFileMode.GroupRead | UnixFileMode.GroupWrite | UnixFileMode.GroupExecute |
                                    UnixFileMode.OtherRead | UnixFileMode.OtherWrite | UnixFileMode.OtherExecute;
        if ((mode & others) != 0) return $"The socket's folder {dir} must be private (mode 700).";
        if (File.Exists(socketPath) || Directory.Exists(socketPath)) return $"{socketPath} already exists.";
        return null;
    }
}
