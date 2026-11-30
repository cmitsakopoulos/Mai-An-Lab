using Android.Net;
using static MaiAn.SoulseekEngine.RouteCoverage;

namespace MaiAn.SoulseekEngine;

/// <summary>
/// Does the VPN carry everything the engine could send? Binding to the VPN
/// isn't enough on its own. A socket bound to a VPN still falls through to
/// the phone's Wi-Fi or mobile data for any address the VPN has no route
/// for (netd's VPN fall-through rule), and for the routes it excludes
/// (<c>RTN_THROW</c>, VpnService.Builder.excludeRoute). That happens with
/// split-route VPNs, such as Tailscale without an exit node or a corporate
/// VPN, and it would carry Soulseek traffic under the phone's own IP. So
/// every public IPv4 address must resolve, by longest prefix, to a route
/// that keeps it inside the VPN (<see cref="RouteCoverage"/>). Private and
/// reserved ranges may go to the LAN ("allow LAN" in VPN apps); they never
/// reach the internet. Soulseek peers are IPv4 only, and the server is
/// resolved to IPv4 by <see cref="Session"/>.
/// </summary>
static class VpnRoutes
{
    /// <summary>
    /// Null when the VPN covers all public IPv4, and the DNS servers when
    /// <paramref name="needDns"/>; else why not, for the user.
    /// </summary>
    public static string? Leak(LinkProperties? props, bool needDns)
    {
        if (props == null) return "Android didn't say how the VPN routes traffic.";
        var routes = new List<Route>();
        foreach (var r in props.Routes)
        {
            if (r.Destination is not IpPrefix p || p.Address?.GetAddress() is not byte[] bytes) continue;
            // Unicast stays in the tunnel; unreachable drops; throw falls
            // through. Before Android 13 a VPN could only add unicast routes
            // (excludeRoute, the source of throw routes, came in 13).
            var safe = !OperatingSystem.IsAndroidVersionAtLeast(33) ||
                       r.Type == (int)RouteType.Unicast || r.Type == (int)RouteType.Unreachable;
            routes.Add(new Route(bytes, p.PrefixLength, safe));
        }

        if (FirstPublicV4Hole(routes) is { } hole)
            return $"Your VPN doesn't carry all internet traffic (for example {hole}), so " +
                   "Soulseek traffic could leave outside it. Turn on full-tunnel mode " +
                   "(on Tailscale, use an exit node) and try again.";

        if (needDns)
        {
            foreach (var dns in props.DnsServers)
            {
                if (dns.GetAddress() is byte[] b && !Covers(routes, b))
                    return $"Your VPN's DNS server {dns.HostAddress} is outside the VPN, so " +
                           "looking up the Soulseek server would leak.";
            }
        }
        return null;
    }
}
