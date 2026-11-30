// Checks the VPN route-coverage rules (src/RouteCoverage.cs) on the Mac:
//   dotnet run --project tools/RouteCoverageTest   (exit code = failures)

using System.Net;
using MaiAn.SoulseekEngine;
using R = MaiAn.SoulseekEngine.RouteCoverage.Route;
R U(string cidr, bool safe = true) { var p = cidr.Split('/'); return new R(IPAddress.Parse(p[0]).GetAddressBytes(), int.Parse(p[1]), safe); }
int fails = 0;
void Check(string name, IEnumerable<R> routes, string? expectHole) {
  var h = RouteCoverage.FirstPublicV4Hole(routes)?.ToString();
  var ok = expectHole == null ? h == null : h != null && (expectHole == "*" || h == expectHole);
  Console.WriteLine($"{(ok ? "ok  " : "FAIL")} {name}: hole={h ?? "none"}"); if (!ok) fails++;
}
Check("full tunnel", new[]{ U("0.0.0.0/0") }, null);
Check("two halves (OpenVPN def1)", new[]{ U("0.0.0.0/1"), U("128.0.0.0/1") }, null);
Check("no routes", new R[0], "*");
Check("tailscale no exit node", new[]{ U("100.64.0.0/10") }, "*");
Check("corporate split", new[]{ U("10.0.0.0/8"), U("203.0.113.0/24") }, "*");
Check("full with excluded public /24", new[]{ U("0.0.0.0/0"), U("8.8.8.0/24", false) }, "8.8.8.0");
Check("full with excluded LAN (allow LAN)", new[]{ U("0.0.0.0/0"), U("192.168.0.0/16", false), U("10.0.0.0/8", false) }, null);
Check("full, public excluded, re-included /25", new[]{ U("0.0.0.0/0"), U("8.8.8.0/24", false), U("8.8.8.0/25") }, "8.8.8.128");
Check("unreachable counts as safe", new[]{ U("0.0.0.0/0", false), U("0.0.0.0/1"), U("128.0.0.0/1") }, null);
// complement-of-LAN style: everything except 192.168/16 via many routes
var comp = new List<R>{ U("0.0.0.0/1"), U("128.0.0.0/2"), U("192.0.0.0/9"), U("192.128.0.0/11"), U("192.160.0.0/13"), U("192.169.0.0/16"), U("192.170.0.0/15"), U("192.172.0.0/14"), U("192.176.0.0/12"), U("192.192.0.0/10"), U("193.0.0.0/8"), U("194.0.0.0/7"), U("196.0.0.0/6"), U("200.0.0.0/5"), U("208.0.0.0/4"), U("224.0.0.0/3") };
Check("complement of 192.168/16", comp, null);
comp.RemoveAt(10);
Check("complement missing 193/8", comp, "193.0.0.0");
var dnsR = new[]{ U("0.0.0.0/0"), U("192.168.0.0/16", false) };
Console.WriteLine(RouteCoverage.Covers(dnsR, IPAddress.Parse("10.2.0.1").GetAddressBytes()) ? "ok   dns 10.2.0.1 covered" : "FAIL dns"); 
Console.WriteLine(!RouteCoverage.Covers(dnsR, IPAddress.Parse("192.168.1.1").GetAddressBytes()) ? "ok   dns LAN not covered" : "FAIL dns lan");
Console.WriteLine(!RouteCoverage.Covers(dnsR, IPAddress.Parse("2001:4860::8888").GetAddressBytes()) ? "ok   dns v6 not covered without v6 route" : "FAIL dns v6");
return fails;
