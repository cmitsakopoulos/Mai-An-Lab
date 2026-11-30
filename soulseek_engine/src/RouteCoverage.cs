using System.Net;
using System.Numerics;

namespace MaiAn.SoulseekEngine;

/// <summary>
/// The arithmetic behind <see cref="VpnRoutes"/>, with no Android types, so
/// it can be tested on the Mac. A route table answers by longest prefix:
/// an address is safe when its most specific route keeps it in the VPN.
/// </summary>
static class RouteCoverage
{
    /// <summary>One route: <c>Addr/Prefix</c>, and whether it keeps traffic in the VPN.</summary>
    public readonly record struct Route(byte[] Addr, int Prefix, bool Safe);

    readonly record struct Span(BigInteger Start, BigInteger End, int Prefix, bool Safe);

    /// <summary>IPv4 ranges that never route to the public internet.</summary>
    static readonly (string Net, int Prefix)[] NotPublicV4 =
    {
        ("0.0.0.0", 8), ("10.0.0.0", 8), ("100.64.0.0", 10), ("127.0.0.0", 8),
        ("169.254.0.0", 16), ("172.16.0.0", 12), ("192.0.0.0", 24), ("192.168.0.0", 16),
        ("198.18.0.0", 15), ("224.0.0.0", 3), // multicast and reserved, to the end
    };

    /// <summary>A public IPv4 address whose traffic would leave outside the VPN, or null.</summary>
    public static IPAddress? FirstPublicV4Hole(IEnumerable<Route> routes)
    {
        var v4 = Spans(routes, 4);
        var excluded = NotPublicV4
            .Select(r => ToSpan(IPAddress.Parse(r.Net).GetAddressBytes(), r.Prefix, true))
            .ToList();

        // Every place the answer can change: route and range edges.
        var top = BigInteger.One << 32;
        var points = new SortedSet<BigInteger> { 0, top };
        foreach (var r in v4.Concat(excluded)) { points.Add(r.Start); points.Add(r.End + 1); }

        BigInteger? prev = null;
        foreach (var p in points)
        {
            // [prev, p) has one route (or none) and one kind of range throughout.
            if (prev is BigInteger s && s < top &&
                !excluded.Any(e => s >= e.Start && s <= e.End) && !Covered(v4, s))
                return FromNumber(s, 4);
            prev = p;
        }
        return null;
    }

    /// <summary>Does traffic to <paramref name="addr"/> stay in the VPN?</summary>
    public static bool Covers(IEnumerable<Route> routes, byte[] addr) =>
        Covered(Spans(routes, addr.Length), ToNumber(addr));

    static List<Span> Spans(IEnumerable<Route> routes, int len) =>
        routes.Where(r => r.Addr.Length == len && r.Prefix >= 0 && r.Prefix <= len * 8)
              .Select(r => ToSpan(r.Addr, r.Prefix, r.Safe))
              .ToList();

    static Span ToSpan(byte[] addr, int prefix, bool safe)
    {
        var bits = addr.Length * 8;
        var size = BigInteger.One << (bits - prefix);
        var start = ToNumber(addr) / size * size;
        return new Span(start, start + size - 1, prefix, safe);
    }

    static bool Covered(List<Span> spans, BigInteger addr)
    {
        Span? best = null;
        foreach (var r in spans)
            if (addr >= r.Start && addr <= r.End && (best == null || r.Prefix > best.Value.Prefix))
                best = r;
        return best?.Safe == true;
    }

    static BigInteger ToNumber(byte[] b) => new(b, isUnsigned: true, isBigEndian: true);

    static IPAddress FromNumber(BigInteger n, int len)
    {
        var raw = n.ToByteArray(isUnsigned: true, isBigEndian: true);
        var b = new byte[len];
        Array.Copy(raw, 0, b, len - raw.Length, raw.Length);
        return new IPAddress(b);
    }
}
