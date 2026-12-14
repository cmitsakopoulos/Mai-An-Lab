// A Soulseek server for tests (FixtureServer.cs), on its own:
//
//   dotnet run --project tools/FixtureServer -- [--port 22420] [--bind 127.0.0.1] [--with-peer]
//
// --bind takes 127.0.0.1 (default) or a private test-network address (the
// host engine's container tests); --with-peer also runs the fixture peer
// (FixturePeer.cs) there, sharing its generated files.

using System.Net;
using MaiAn.Fixtures;

string? Arg(string n) { var i = Array.IndexOf(args, n); return i >= 0 && i + 1 < args.Length ? args[i + 1] : null; }
var port = int.TryParse(Arg("--port"), out var p) ? p : 22420;
// auto: this container's own private IPv4 (the first non-loopback one).
var bind = Arg("--bind") == "auto"
    ? System.Net.NetworkInformation.NetworkInterface.GetAllNetworkInterfaces()
        .SelectMany(n => n.GetIPProperties().UnicastAddresses).Select(a => a.Address)
        .First(a => a.AddressFamily == System.Net.Sockets.AddressFamily.InterNetwork && !IPAddress.IsLoopback(a))
    : IPAddress.Parse(Arg("--bind") ?? "127.0.0.1");
using var server = new FixtureServer(port, Console.WriteLine, bind);
server.Start();
Console.WriteLine($"fixture server on {bind}:{server.Port}");
FixturePeer? peer = null;
if (args.Contains("--with-peer"))
{
    peer = new FixturePeer(Path.Combine(Path.GetTempPath(), "maian-fixture-peer"), bind, 50001);
    await peer.Connect(bind.ToString(), port);
    Console.WriteLine($"fixture peer {FixturePeer.Username} on {bind}:50001");
}
Console.WriteLine("ready");
await Task.Delay(Timeout.Infinite);
