// Does the kernel enforce the host's interface binding (host/src/SocketBinding.cs)?
// For an AF_INET socket and for the dual-mode AF_INET6 socket that .NET's
// `new TcpClient()` makes (what Soulseek.NET uses): bind, read back, then
// connect where the binding allows and where it must not.
//
//   dotnet run --project tools/SocketBindingTest                  this computer: loopback and one other interface
//   SocketBindingTest --serve PORT                                listen on every address (the far side)
//   SocketBindingTest --peer IP:PORT --far-if eth0                also: reach a peer on another host only through eth0
#pragma warning disable CA1416
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using MaiAn.SoulseekEngine;

string? Arg(string n) { var i = Array.IndexOf(args, n); return i >= 0 && i + 1 < args.Length ? args[i + 1] : null; }

if (Arg("--serve") is string servePort)
{
    var l = new TcpListener(IPAddress.IPv6Any, int.Parse(servePort));
    l.Server.DualMode = true;
    l.Start();
    Console.WriteLine($"serving on {servePort}");
    while (true) (await l.AcceptTcpClientAsync()).Dispose();
}

var failures = 0;
void Check(bool ok, string what)
{
    Console.WriteLine($"{(ok ? "ok  " : "FAIL")} {what}");
    if (!ok) failures++;
}

var nics = NetworkInterface.GetAllNetworkInterfaces();
var lo = nics.First(n => n.NetworkInterfaceType == NetworkInterfaceType.Loopback);
var other = nics.FirstOrDefault(n => n.NetworkInterfaceType != NetworkInterfaceType.Loopback &&
    n.OperationalStatus == OperationalStatus.Up &&
    n.GetIPProperties().UnicastAddresses.Any(a => a.Address.AddressFamily == AddressFamily.InterNetwork));
int Index(NetworkInterface n) => n.GetIPProperties().GetIPv4Properties().Index;
Console.WriteLine($"{Environment.OSVersion}: loopback {lo.Name} ({Index(lo)}), other {other?.Name ?? "none"} ({(other == null ? 0 : Index(other))})");

var listener = new TcpListener(IPAddress.Loopback, 0);
listener.Start();
var loPort = ((IPEndPoint)listener.LocalEndpoint).Port;
_ = Task.Run(async () => { while (true) (await listener.AcceptTcpClientAsync()).Dispose(); });

Socket Make(bool dual) => dual ? new TcpClient().Client : new Socket(AddressFamily.InterNetwork, SocketType.Stream, ProtocolType.Tcp);

async Task<string> Connect(Socket s, IPAddress ip, int port)
{
    try
    {
        using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(3));
        await s.ConnectAsync(ip, port, cts.Token);
        return "connected";
    }
    catch (OperationCanceledException) { return "timed out"; }
    catch (SocketException e) { return e.SocketErrorCode.ToString(); }
    finally { s.Dispose(); }
}

string Expect(NetworkInterface n) => OperatingSystem.IsLinux() ? n.Name : Index(n).ToString();

foreach (var dual in new[] { false, true })
{
    var kind = dual ? "dual-mode AF_INET6 (new TcpClient())" : "AF_INET";
    var probe = Make(dual);
    Check(!dual || (probe.AddressFamily == AddressFamily.InterNetworkV6 && probe.DualMode), $"{kind}: the socket is {SocketBinding.Describe(probe)}");
    Check(SocketBinding.BoundTo(probe) is "" or "0", $"{kind}: unbound before ({SocketBinding.BoundTo(probe)})");
    probe.Dispose();

    var s = Make(dual);
    SocketBinding.Bind(s, lo.Name, Index(lo));
    Check(SocketBinding.BoundTo(s) == Expect(lo), $"{kind}: bound to {lo.Name}, read back {SocketBinding.BoundTo(s)}");
    Check(await Connect(s, IPAddress.Loopback, loPort) == "connected", $"{kind} on {lo.Name} reaches 127.0.0.1");

    if (other != null)
    {
        s = Make(dual);
        SocketBinding.Bind(s, other.Name, Index(other));
        Check(SocketBinding.BoundTo(s) == Expect(other), $"{kind}: bound to {other.Name}, read back {SocketBinding.BoundTo(s)}");
        var r = await Connect(s, IPAddress.Loopback, loPort);
        Check(r != "connected", $"{kind} on {other.Name} can't reach 127.0.0.1 ({r})");
    }

    if (Arg("--peer") is string peer && Arg("--far-if") is string farIf)
    {
        var ep = IPEndPoint.Parse(peer);
        var far = nics.First(n => n.Name == farIf);
        s = Make(dual);
        SocketBinding.Bind(s, far.Name, Index(far));
        Check(await Connect(s, ep.Address, ep.Port) == "connected", $"{kind} on {far.Name} reaches the peer {peer}");
        s = Make(dual);
        SocketBinding.Bind(s, lo.Name, Index(lo));
        var r = await Connect(s, ep.Address, ep.Port);
        Check(r != "connected", $"{kind} on {lo.Name} can't reach the peer {peer} ({r})");
    }

    var bad = Make(dual);
    try
    {
        SocketBinding.Bind(bad, "nosuch0", 9999);
        Check(false, $"{kind}: an interface that doesn't exist is refused");
    }
    catch (SocketException e) { Check(true, $"{kind}: an interface that doesn't exist is refused ({e.SocketErrorCode})"); }
    finally { bad.Dispose(); }
}

using (var ipv6 = new TcpListener(IPAddress.IPv6Loopback, 0))
{
    ipv6.Start();
    var port = ((IPEndPoint)ipv6.LocalEndpoint).Port;
    var socket = Make(dual: true);
    SocketBinding.Bind(socket, lo.Name, Index(lo));
    Check(await Connect(socket, IPAddress.IPv6Loopback, port) == "connected",
        $"dual-mode AF_INET6 on {lo.Name} reaches ::1");
    socket = Make(dual: true);
    SocketBinding.Bind(socket, lo.Name, Index(lo));
    socket.Bind(new IPEndPoint(IPAddress.Loopback, 0));
    Check(await Connect(socket, IPAddress.IPv6Loopback, port) != "connected",
        "the engine's IPv4-mapped source excludes native IPv6");
}

Console.WriteLine(failures == 0 ? "all passed" : $"{failures} FAILED");
return failures;
