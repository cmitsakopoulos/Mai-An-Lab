using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Text;

namespace MaiAn.SoulseekEngine;

/// <summary>
/// Ties one socket to a network interface before it connects, and reads the
/// option back: a socket the kernel didn't take the option for is refused,
/// never used (O10/O13, rule 1).
/// <list type="bullet">
/// <item>Linux: <c>SO_BINDTODEVICE</c> (any address family).</item>
/// <item>macOS: <c>IP_BOUND_IF</c> for AF_INET; <c>IPV6_BOUND_IF</c> for
/// AF_INET6, which also covers the IPv4-mapped traffic of the dual-mode
/// sockets .NET's <c>new TcpClient()</c> makes (Soulseek.NET's case).</item>
/// </list>
/// </summary>
static class SocketBinding
{
    // <sys/socket.h>, <netinet/in.h> on each OS.
    const int LinuxSolSocket = 1, LinuxSoBindToDevice = 25;
    const int MacIpProtoIp = 0, MacIpBoundIf = 25, MacIpProtoIpv6 = 41, MacIpv6BoundIf = 125;

    /// <summary>Binds and verifies; throws <see cref="SocketException"/> when the kernel didn't take it.</summary>
    public static void Bind(Socket socket, string interfaceName, int interfaceIndex)
    {
        if (!InterfaceMatches(interfaceName, interfaceIndex))
            throw Refused($"interface {interfaceName} changed");
        if (OperatingSystem.IsLinux())
        {
            var name = Encoding.ASCII.GetBytes(interfaceName + "\0");
            socket.SetRawSocketOption(LinuxSolSocket, LinuxSoBindToDevice, name);
            var bound = BoundTo(socket);
            if (bound != interfaceName) throw Refused($"bound to \"{bound}\", not {interfaceName}");
        }
        else if (OperatingSystem.IsMacOS())
        {
            var (level, option) = Option(socket);
            Span<byte> value = stackalloc byte[sizeof(int)];
            MemoryMarshal.Write(value, in interfaceIndex);
            socket.SetRawSocketOption(level, option, value);
            var bound = BoundTo(socket);
            if (bound != interfaceIndex.ToString()) throw Refused($"bound to interface {bound}, not {interfaceIndex}");
        }
        else
        {
            throw new PlatformNotSupportedException("Binding a socket to an interface needs Linux or macOS.");
        }
        if (!InterfaceMatches(interfaceName, interfaceIndex))
            throw Refused($"interface {interfaceName} changed while binding");
    }

    public static bool IsBoundTo(Socket socket, string interfaceName, int interfaceIndex) =>
        InterfaceMatches(interfaceName, interfaceIndex) &&
        BoundTo(socket) == (OperatingSystem.IsLinux() ? interfaceName : interfaceIndex.ToString());

    public static bool InterfaceMatches(string name, int index) =>
        index > 0 && InterfaceIndex(name) == (uint)index;

    [DllImport("libc", EntryPoint = "if_nametoindex")]
    static extern uint InterfaceIndex([MarshalAs(UnmanagedType.LPUTF8Str)] string name);

    /// <summary>
    /// What the kernel says the socket is bound to: the interface name on
    /// Linux, its index on macOS ("0" or "" when unbound).
    /// </summary>
    public static string BoundTo(Socket socket)
    {
        if (OperatingSystem.IsLinux())
        {
            Span<byte> back = stackalloc byte[32];
            var n = socket.GetRawSocketOption(LinuxSolSocket, LinuxSoBindToDevice, back);
            return Encoding.ASCII.GetString(back[..n]).TrimEnd('\0');
        }
        if (OperatingSystem.IsMacOS())
        {
            var (level, option) = Option(socket);
            Span<byte> back = stackalloc byte[sizeof(int)];
            var n = socket.GetRawSocketOption(level, option, back);
            return n == sizeof(int) ? MemoryMarshal.Read<int>(back).ToString() : "";
        }
        return "";
    }

    /// <summary>"AF_INET", "AF_INET6 dual-mode"…, for the log.</summary>
    public static string Describe(Socket socket) =>
        socket.AddressFamily == AddressFamily.InterNetworkV6
            ? socket.DualMode ? "AF_INET6 dual-mode" : "AF_INET6"
            : socket.AddressFamily == AddressFamily.InterNetwork ? "AF_INET" : socket.AddressFamily.ToString();

    static (int Level, int Option) Option(Socket socket) =>
        socket.AddressFamily == AddressFamily.InterNetworkV6
            ? (MacIpProtoIpv6, MacIpv6BoundIf)
            : (MacIpProtoIp, MacIpBoundIf);

    static SocketException Refused(string why)
    {
        Log.Warn($"interface binding didn't take: {why}");
        return new SocketException((int)SocketError.NetworkUnreachable);
    }
}
