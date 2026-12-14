// A Soulseek server for tests on this computer (127.0.0.1 only): login,
// search and downloads between local clients, accounts made on first login.
// tools/HostInteropTest runs it in-process; this runs it on its own:
//
//   dotnet run --project tools/FixtureServer -- --port 22420

using MaiAn.Fixtures;

var i = Array.IndexOf(args, "--port");
var port = i >= 0 && i + 1 < args.Length && int.TryParse(args[i + 1], out var p) ? p : 22420;
using var server = new FixtureServer(port, Console.WriteLine);
server.Start();
Console.WriteLine($"fixture server on 127.0.0.1:{server.Port}; Ctrl+C to stop");
await Task.Delay(Timeout.Infinite);
