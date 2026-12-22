// <copyright file="RouteGuard.cs" company="Mai-An contributors">
//     Copyright (c) 2026 Mai-An contributors.
//
//     This program is free software: you can redistribute it and/or modify
//     it under the terms of the GNU General Public License as published by
//     the Free Software Foundation, version 3.
//
//     This program is distributed in the hope that it will be useful,
//     but WITHOUT ANY WARRANTY; without even the implied warranty of
//     MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
//     GNU General Public License for more details.
//
//     You should have received a copy of the GNU General Public License
//     along with this program.  If not, see https://www.gnu.org/licenses/.
//
//     SPDX-FileCopyrightText: Mai-An contributors
//     SPDX-License-Identifier: GPL-3.0-only
// </copyright>

using System.Buffers.Binary;
using System.Net;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;

namespace MaiAn.SoulseekEngine;

/// <summary>One interface as getifaddrs reports it.</summary>
sealed record NetInterface(string Name, uint Index, uint Flags, IReadOnlyList<IPAddress> Addresses)
{
    public const uint Up = 0x1, Loopback = 0x8, PointToPoint = 0x10, Running = 0x40;
    public bool Owns(IPAddress a) => Addresses.Any(x => x.Equals(a));
}

/// <summary>What the kernel says. A seam, so the policy below runs in tests.</summary>
interface INetView
{
    IReadOnlyList<NetInterface> Interfaces();

    /// <summary>
    /// The source address the kernel selects for <paramref name="destination"/>
    /// (UDP connect: a route lookup, no packet is sent). With a non-zero
    /// <paramref name="index"/> the probe is bound to that interface first.
    /// Null when the kernel has no route.
    /// </summary>
    IPAddress? Source(IPAddress destination, uint index);

    /// <summary>
    /// Why the last <see cref="Source"/> on this thread gave no address:
    /// the operation and the error, never an address.
    /// </summary>
    SourceFailure? LastSourceFailure => null;

    /// <summary>The system resolvers, in order.</summary>
    IReadOnlyList<IPEndPoint> Resolvers();

    /// <summary>A bound socket for this interface, or a throw when the kernel refuses the binding.</summary>
    Socket BoundUdp(AddressFamily family, uint index);

    /// <summary>True only for the simulator fixture, whose tunnel is loopback.</summary>
    bool LoopbackTunnel => false;

    /// <summary>Route probes for the simulator fixture; null uses the public probes.</summary>
    IPAddress[]? FixtureProbes => null;
}

/// <summary>Which step of a route lookup failed (socket, bind, connect, localEndpoint, wildcard) and the error.</summary>
sealed record SourceFailure(string Op, string Error, int Errno)
{
    public static SourceFailure From(string op, SocketException e) => new(op, e.SocketErrorCode.ToString(), e.NativeErrorCode);
    public JsonObject Json() => new() { ["op"] = Op, ["error"] = Error, ["errno"] = Errno };
}

/// <summary>
/// This process's file descriptors: how many are open, and the soft and
/// hard limits. Every socket is one, so a full table makes every new socket
/// fail whatever the route is. Counts only; never what they are.
/// </summary>
static class Descriptors
{
    [StructLayout(LayoutKind.Sequential)]
    struct RLimit { public ulong Cur, Max; }
    [DllImport("/usr/lib/libSystem.B.dylib", SetLastError = true)] static extern int getrlimit(int resource, out RLimit limit);
    [DllImport("/usr/lib/libSystem.B.dylib", SetLastError = true)] static extern int setrlimit(int resource, ref RLimit limit);

    /// <summary>
    /// Raises this process's soft descriptor limit to <paramref name="target"/>
    /// (never above the hard limit, never lowers it). An iPhone app starts
    /// at 256; one search answered by a few hundred peers holds a socket per
    /// peer. Returns the soft limit before and after.
    /// </summary>
    public static (long Before, long After) EnsureSoftLimit(ulong target)
    {
        if (getrlimit(RlimitNofile, out var l) != 0) return (-1, -1);
        var before = (long)Math.Min(l.Cur, long.MaxValue);
        if (l.Cur >= target) return (before, before);
        // The kernel refuses more than its per-process maximum: step down until accepted.
        for (var want = Math.Min(target, l.Max); want > l.Cur; want /= 2)
        {
            var set = l with { Cur = want };
            if (setrlimit(RlimitNofile, ref set) == 0) return (before, (long)want);
        }
        return (before, before);
    }
    [DllImport("/usr/lib/libSystem.B.dylib")] static extern int fcntl(int fd, int cmd);
    const int RlimitNofile = 8, FGetfd = 1;

    public static (long Open, long Soft, long Hard) Snapshot()
    {
        if (getrlimit(RlimitNofile, out var l) != 0) return (-1, -1, -1);
        var soft = (long)Math.Min(l.Cur, long.MaxValue);
        var hard = l.Max >= long.MaxValue ? -1 : (long)l.Max;
        var open = 0L;
        for (var fd = 0; fd < Math.Min(soft, 65536); fd++)
            if (fcntl(fd, FGetfd) != -1) open++;
        return (open, soft, hard);
    }

    public static JsonObject Json()
    {
        var (open, soft, hard) = Snapshot();
        return new JsonObject { ["open"] = open, ["soft"] = soft, ["hard"] = hard };
    }
}

/// <summary>
/// Evidence that the session's traffic can only use one tunnel. Public iOS
/// APIs cannot say which VPN app or server owns that tunnel, or whether it
/// encrypts; this proves interface, route and DNS binding.
/// </summary>
sealed record RouteEvidence(string Interface, uint Index, IPAddress Local, IPEndPoint Dns,
    IReadOnlyList<IPAddress> Server, DateTimeOffset VerifiedAt)
{
    public JsonObject Json() => new()
    {
        ["interface"] = Interface, ["index"] = Index, ["local"] = Local.ToString(),
        ["dns"] = Dns.ToString(), ["server"] = new JsonArray(Server.Select(a => (JsonNode?)a.ToString()).ToArray()),
        ["verifiedAt"] = VerifiedAt.ToString("O"),
    };
}

/// <summary>
/// Fail-closed VPN guard for the iPhone engine (verified-VPN mode only).
/// <list type="number">
/// <item>Tunnel: the kernel's actual route to several public addresses must
/// select one up, running, point-to-point, non-loopback interface with a
/// routable address. The interface name is never evidence.</item>
/// <item>DNS: queries go to the system resolvers from a UDP socket bound to
/// that interface, so they can only leave through it. No answer refuses.</item>
/// <item>Sockets: every Soulseek socket is bound with IP_BOUND_IF or
/// IPV6_BOUND_IF and the binding is read back before connecting. A bound
/// socket without a route fails (ENETUNREACH); it never falls back.</item>
/// <item>Changes: <see cref="Recheck"/> runs before every file, every two
/// seconds while working and on every system path change. A different
/// interface, index or address, or a route leaving the tunnel, fires
/// <c>lost</c> once. A result that proves nothing either way (no source
/// address, a source no interface lists yet, a bound probe failing) is
/// sampled again a few times, under a second in all, with new sockets
/// refused meanwhile; it fires only if it persists. Existing sockets are
/// bound to the tunnel and cannot leave it. Nothing re-binds by itself.</item>
/// <item>Concurrency: one check runs at a time. A caller that arrives while
/// one runs waits for it and takes its result only if it sampled after the
/// caller asked. <c>lost</c> is called once, outside every lock, never after
/// <see cref="Dispose"/>. <see cref="Recheck"/> may wait up to about a
/// second: never call it under the session's lock or on the main thread;
/// <see cref="CheckNow"/> answers at once.</item>
/// </list>
/// </summary>
sealed class RouteGuard : IDisposable
{
    // Spread over both halves of IPv4 so a /1 split route is caught too.
    // These are route lookups only; nothing is sent to them.
    public static readonly IPAddress[] Probes =
        [IPAddress.Parse("1.1.1.1"), IPAddress.Parse("9.9.9.9"), IPAddress.Parse("151.101.1.1"), IPAddress.Parse("208.67.222.222")];

    readonly INetView view;
    readonly IPAddress[] probes;
    readonly int probeCount;
    readonly JsonObject fdsAtOpen = Descriptors.Json();
    readonly Action<string, string, JsonObject?> lost;
    Timer? timer;

    // Check state, under checkLock. lost is called outside it.
    readonly object checkLock = new();
    readonly ManualResetEventSlim stopped = new(false);
    bool checking;
    long lastSampleAt;
    int published;
    volatile bool settling, disposed, starved;
    long starvedSince;
    int starvedSamples;
    JsonObject? starvedFirst;
    readonly Action<JsonObject>? note;
    volatile string? lostWhy;

    /// <summary>Extra samples of an indeterminate result before it counts, and the wait between them.</summary>
    internal static int SettleSamples = 3;
    internal static TimeSpan SettleDelay = TimeSpan.FromMilliseconds(250);

    /// <summary>Tests only: runs after each sample of a check, on the checking thread.</summary>
    internal Action<int>? AfterSampleForTest;

    RouteGuard(INetView view, IPAddress[] probes, int probeCount, RouteEvidence evidence, Action<string, string, JsonObject?> lost,
        Action<JsonObject>? note = null)
    {
        this.note = note;
        this.view = view;
        this.probes = probes;
        this.probeCount = probeCount;
        Evidence = evidence;
        this.lost = lost;
    }

    public RouteEvidence Evidence { get; private set; }
    public string? LostWhy => lostWhy;
    public string LostCode { get; private set; } = AlbumQueue.Reasons.VpnLost;

    /// <summary>Quiet diagnostics for the end: cause, samples and time. Never shown as the reason.</summary>
    public JsonObject? LostCheck { get; private set; }

    /// <summary>What every indeterminate failure tells the user: what is known, and what to do.</summary>
    public const string CouldNotVerify =
        "Mai-An could not verify the VPN route to Soulseek. Check that your VPN is connected, then start the session again.";

    /// <summary>No socket could be made for the check: the iPhone's connections are all in use.</summary>
    public const string Busy =
        "Too many connections are open on this iPhone right now, so Mai-An cannot check the VPN route. Wait a moment and try again.";

    /// <summary>Picks the tunnel from the live route table. Null and a reason when unverified.</summary>
    public static NetInterface? Tunnel(INetView view, IEnumerable<IPAddress> destinations, out IPAddress? local, out string? why) =>
        Tunnel(view, destinations, out local, out why, out _);

    /// <summary>
    /// As above; <paramref name="cause"/> is set when the failure proves
    /// nothing about the tunnel: noSource (the system gave no source address,
    /// or the lookup failed), unlistedSource (a source address no interface
    /// lists) or boundProbe (the bound lookup failed), as while the system or
    /// a VPN app reapplies its routes. The reason is then
    /// <see cref="CouldNotVerify"/>.
    /// </summary>
    public static NetInterface? Tunnel(INetView view, IEnumerable<IPAddress> destinations, out IPAddress? local,
        out string? why, out string? cause) =>
        Tunnel(view, destinations, int.MaxValue, out local, out why, out cause, out _);

    /// <summary>
    /// As above, with what failed for the diagnostics: the destination's class
    /// and ordinal (the first <paramref name="probeCount"/> are probes, the
    /// rest the server's addresses), whether the lookup was bound, and the
    /// failed operation and error. Never an address.
    /// </summary>
    public static NetInterface? Tunnel(INetView view, IEnumerable<IPAddress> destinations, int probeCount,
        out IPAddress? local, out string? why, out string? cause, out JsonObject? detail)
    {
        local = null;
        why = null;
        cause = null;
        detail = null;
        var all = view.Interfaces();
        NetInterface? chosen = null;
        var list = destinations as IReadOnlyList<IPAddress> ?? destinations.ToList();
        JsonObject Detail(int i, bool bound, SourceFailure? f)
        {
            var d = new JsonObject
            {
                ["dest"] = i < probeCount ? $"probe{i}" : $"server{i - probeCount}",
                ["bound"] = bound,
            };
            if (f != null) foreach (var (k, v) in f.Json()) d[k] = v?.DeepClone();
            return d;
        }
        for (var i = 0; i < list.Count; i++)
        {
            var destination = list[i];
            var source = view.Source(destination, 0);
            if (source == null)
            {
                var failure = view.LastSourceFailure;
                // No socket could be made at all: this says nothing about the route.
                var busy = failure?.Error is nameof(SocketError.TooManyOpenSockets) or nameof(SocketError.NoBufferSpaceAvailable);
                why = busy ? Busy : CouldNotVerify;
                cause = busy ? "descriptors" : "noSource";
                detail = Detail(i, false, failure);
                return null;
            }
            var owner = all.FirstOrDefault(i => i.Owns(source));
            if (owner == null)
            {
                why = CouldNotVerify;
                cause = "unlistedSource";
                detail = Detail(i, false, null);
                return null;
            }
            if (chosen != null && chosen.Index != owner.Index)
            {
                why = "Only part of this iPhone’s traffic goes through the VPN (split tunnel). Mai-An needs a VPN that carries all traffic.";
                return null;
            }
            chosen = owner;
            local = source;
        }
        if (chosen == null) { why = "No route to check."; return null; }
        const uint needed = NetInterface.Up | NetInterface.Running | NetInterface.PointToPoint;
        if ((chosen.Flags & needed) != needed || (chosen.Flags & NetInterface.Loopback) != 0)
        {
            why = "This iPhone’s traffic does not go through a VPN tunnel. Turn on your VPN to use Soulseek on this iPhone.";
            return null;
        }
        if (!Routable(local!) && !(view.LoopbackTunnel && IPAddress.IsLoopback(local!)))
        {
            why = "The VPN tunnel has no routable address.";
            return null;
        }
        // The bound route must lead to the same address as the default one.
        for (var i = 0; i < list.Count; i++)
            if (!Equals(view.Source(list[i], chosen.Index), local))
            {
                var failure = view.LastSourceFailure;
                var busy = failure?.Error is nameof(SocketError.TooManyOpenSockets) or nameof(SocketError.NoBufferSpaceAvailable);
                why = busy ? Busy : CouldNotVerify;
                cause = busy ? "descriptors" : "boundProbe";
                detail = Detail(i, true, failure);
                return null;
            }
        return chosen;
    }

    static bool Routable(IPAddress a) => a.AddressFamily switch
    {
        AddressFamily.InterNetwork => !IPAddress.IsLoopback(a) && !(a.GetAddressBytes() is [169, 254, ..]) &&
            !a.Equals(IPAddress.Any),
        AddressFamily.InterNetworkV6 => !a.IsIPv6LinkLocal && !IPAddress.IsLoopback(a) && !a.Equals(IPAddress.IPv6Any),
        _ => false,
    };

    /// <summary>
    /// Verify, resolve <paramref name="host"/> through the tunnel, check the
    /// server's route, then start watching. Null and a reason when anything
    /// is unverified: the caller must not connect.
    /// </summary>
    public static async Task<(RouteGuard? Guard, string? Why)> OpenAsync(INetView view, string host,
        Action<string, string, JsonObject?> lost, CancellationToken ct, IPAddress[]? probes = null, TimeSpan? every = null,
        Action<JsonObject>? note = null)
    {
        probes ??= Probes;
        var tunnel = Tunnel(view, probes, out var local, out var why);
        if (tunnel == null) return (null, why);
        IPAddress[] server;
        IPEndPoint dns;
        if (IPAddress.TryParse(host, out var literal))
        {
            server = [literal];
            dns = new IPEndPoint(IPAddress.None, 0);
        }
        else
        {
            var resolved = await ResolveAsync(view, tunnel.Index, host, ct);
            if (resolved.Addresses.Length == 0) return (null, resolved.Why);
            server = resolved.Addresses;
            dns = resolved.Server!;
        }
        // The server itself must route through the same tunnel.
        var check = Tunnel(view, [.. probes, .. server], out var again, out why);
        if (check == null) return (null, why);
        if (check.Index != tunnel.Index || !Equals(again, local))
            return (null, "The VPN changed while connecting. Try again.");
        var guard = new RouteGuard(view, [.. probes, .. server], probes.Length,
            new RouteEvidence(tunnel.Name, tunnel.Index, local!, dns, server, DateTimeOffset.UtcNow), lost, note);
        var period = every ?? TimeSpan.FromSeconds(2);
        // Timer callbacks run on pool threads, where waiting is allowed.
        guard.timer = new Timer(_ => guard.Recheck(), null, period, period);
        return (guard, null);
    }

    /// <summary>
    /// Null while the route is still the verified one. An indeterminate
    /// result is sampled again, each time from a fresh interface snapshot,
    /// before it ends the session; new sockets are refused meanwhile. Blocks
    /// for up to about a second, and while another check runs: never call it
    /// under the session's lock or on the main thread.
    /// </summary>
    public string? Recheck()
    {
        var asked = System.Diagnostics.Stopwatch.GetTimestamp();
        lock (checkLock)
        {
            while (true)
            {
                if (lostWhy != null || disposed) return lostWhy;
                if (!checking) { checking = true; break; }
                Monitor.Wait(checkLock);
                // The check that just ended sampled after this call asked: its answer stands.
                if (!checking && lastSampleAt >= asked) return lostWhy;
            }
        }
        return Run(SettleSamples, decideIndeterminate: true);
    }

    /// <summary>
    /// One sample now, without waiting: for callers holding the session's
    /// lock or on the main thread. While another check is still deciding,
    /// the route is not verified yet and this says so (it ends nothing).
    /// </summary>
    public string? CheckNow()
    {
        lock (checkLock)
        {
            if (lostWhy != null || disposed) return lostWhy;
            if (checking || settling) return CouldNotVerify;
            checking = true;
        }
        var why = Run(0, decideIndeterminate: false);
        return why ?? (Settling ? CouldNotVerify : null);
    }

    string? Run(int settleSamples, bool decideIndeterminate)
    {
        var started = System.Diagnostics.Stopwatch.StartNew();
        long sampledAt = 0;
        (string Code, string? Why, string? Cause, JsonObject? Detail) result = default;
        var samples = 0;
        var details = new JsonArray();
        JsonObject? busyNote = null;
        try
        {
            while (true)
            {
                sampledAt = System.Diagnostics.Stopwatch.GetTimestamp();
                samples++;
                result = Evaluate();
                if (result.Detail != null) details.Add((JsonNode)result.Detail);
                AfterSampleForTest?.Invoke(samples);
                if (result.Why == null || result.Cause is null or "descriptors" || samples > settleSamples || disposed) break;
                settling = true;
                if (stopped.Wait(SettleDelay)) break; // disposed: end quietly
            }
        }
        finally
        {
            lock (checkLock)
            {
                // No socket for the check: no evidence about the route. New sockets
                // stay refused (they would fail too) until a sample gets through.
                if (result.Cause == "descriptors" && !disposed)
                {
                    starvedSamples++;
                    if (!starved)
                    {
                        starved = true;
                        starvedSince = System.Diagnostics.Stopwatch.GetTimestamp();
                        busyNote = new JsonObject { ["state"] = "busy", ["detail"] = result.Detail?.DeepClone(),
                            ["fds"] = Descriptors.Json(), ["fdsAtOpen"] = fdsAtOpen.DeepClone() };
                        // The busy note may not reach disk (writing needs a descriptor
                        // too): the "checked" note repeats it.
                        starvedFirst = busyNote.DeepClone().AsObject();
                    }
                }
                else if (starved && result.Cause != "descriptors")
                {
                    busyNote = new JsonObject { ["state"] = "checked", ["busySamples"] = starvedSamples,
                        ["busyMs"] = (long)System.Diagnostics.Stopwatch.GetElapsedTime(starvedSince).TotalMilliseconds,
                        ["first"] = starvedFirst?["detail"]?.DeepClone(), ["fdsAtBusy"] = starvedFirst?["fds"]?.DeepClone(),
                        ["fds"] = Descriptors.Json() };
                    starved = false;
                    starvedSamples = 0;
                }
                // A late answer never replaces a decided loss.
                if (result.Why != null && lostWhy == null && !disposed && result.Cause != "descriptors" &&
                    (result.Cause == null || decideIndeterminate && samples > settleSamples))
                {
                    LostCode = result.Code;
                    LostCheck = new JsonObject
                    {
                        ["cause"] = result.Cause ?? result.Code,
                        ["samples"] = samples,
                        ["ms"] = started.ElapsedMilliseconds,
                        // What failed in each sample, and this process's descriptors
                        // at login and now: counts and errors, never addresses.
                        ["detail"] = details,
                        ["fds"] = Descriptors.Json(),
                        ["fdsAtOpen"] = fdsAtOpen.DeepClone(),
                        ["busy"] = starved ? starvedFirst?.DeepClone() : null,
                    };
                    lostWhy = result.Why;
                }
                lastSampleAt = sampledAt;
                checking = false;
                settling = false;
                Monitor.PulseAll(checkLock);
            }
        }
        if (busyNote != null && !disposed) note?.Invoke(busyNote);
        Publish();
        return lostWhy ?? (result.Cause != null ? result.Why : null);
    }

    (string Code, string? Why, string? Cause, JsonObject? Detail) Evaluate()
    {
        try
        {
            var now = view.Interfaces().FirstOrDefault(i => i.Index == Evidence.Index);
            if (now == null || now.Name != Evidence.Interface || !now.Owns(Evidence.Local))
                return (AlbumQueue.Reasons.VpnLost, "The VPN dropped, so Mai-An disconnected at once.", null, null);
            var tunnel = Tunnel(view, probes, probeCount, out var local, out var why, out var cause, out var detail);
            if (tunnel != null && (tunnel.Index != Evidence.Index || !Equals(local, Evidence.Local)))
                return (AlbumQueue.Reasons.VpnChanged,
                    "Your traffic stopped going through the verified VPN, so Mai-An disconnected.", null, null);
            if (tunnel == null)
                return (AlbumQueue.Reasons.VpnUnverified, why, cause, detail);
            return (AlbumQueue.Reasons.VpnChanged, null, null, null);
        }
        catch (Exception e)
        {
            return (AlbumQueue.Reasons.VpnUnverified, CouldNotVerify, "checkError",
                new JsonObject { ["op"] = "check", ["error"] = e.GetType().Name });
        }
    }

    /// <summary>Calls lost once, outside every lock, never after Dispose.</summary>
    void Publish()
    {
        if (lostWhy is not string why || disposed || Interlocked.Exchange(ref published, 1) != 0) return;
        timer?.Dispose();
        lost(LostCode, why, LostCheck);
    }

    /// <summary>True while an indeterminate result is being sampled again.</summary>
    public bool Settling => settling;

    /// <summary>True while no socket could be made for the check (all descriptors in use).</summary>
    public bool Starved => starved;

    /// <summary>The app's NWPathMonitor: check on a pool thread, never on the caller's.</summary>
    public void Poke()
    {
        if (lostWhy == null && !disposed) ThreadPool.QueueUserWorkItem(_ => Recheck());
    }

    // Darwin netinet/in.h and netinet6/in6.h.
    const int IpBoundIf = 25, Ipv6BoundIf = 125;

    /// <summary>For Soulseek.NET's configureSocket. Throws so the connection is never attempted unbound.</summary>
    public void Bind(Socket socket)
    {
        if (LostWhy != null || Settling || Starved) throw new SocketException((int)SocketError.NetworkUnreachable);
        if (socket.Connected) throw new SocketException((int)SocketError.NetworkUnreachable);
        BindTo(socket, Evidence.Index);
    }

    internal static void BindTo(Socket socket, uint index)
    {
        Span<byte> value = stackalloc byte[4];
        BinaryPrimitives.WriteUInt32LittleEndian(value, index);
        Span<byte> read = stackalloc byte[4];
        if (socket.AddressFamily == AddressFamily.InterNetworkV6)
        {
            socket.SetRawSocketOption((int)SocketOptionLevel.IPv6, Ipv6BoundIf, value);
            if (socket.GetRawSocketOption((int)SocketOptionLevel.IPv6, Ipv6BoundIf, read) != 4 ||
                BinaryPrimitives.ReadUInt32LittleEndian(read) != index)
                throw new SocketException((int)SocketError.NetworkUnreachable);
            // A dual-mode socket also carries IPv4: bind that side too where the kernel allows it.
            if (socket.DualMode)
                try { socket.SetRawSocketOption((int)SocketOptionLevel.IP, IpBoundIf, value); }
                catch (SocketException) { }
        }
        else
        {
            socket.SetRawSocketOption((int)SocketOptionLevel.IP, IpBoundIf, value);
            if (socket.GetRawSocketOption((int)SocketOptionLevel.IP, IpBoundIf, read) != 4 ||
                BinaryPrimitives.ReadUInt32LittleEndian(read) != index)
                throw new SocketException((int)SocketError.NetworkUnreachable);
        }
    }

    internal static uint BoundIndex(Socket socket)
    {
        Span<byte> read = stackalloc byte[4];
        var v6 = socket.AddressFamily == AddressFamily.InterNetworkV6;
        socket.GetRawSocketOption(v6 ? (int)SocketOptionLevel.IPv6 : (int)SocketOptionLevel.IP,
            v6 ? Ipv6BoundIf : IpBoundIf, read);
        return BinaryPrimitives.ReadUInt32LittleEndian(read);
    }

    /// <summary>A bound A-record query to each system resolver in turn.</summary>
    internal static async Task<(IPAddress[] Addresses, IPEndPoint? Server, string? Why)> ResolveAsync(
        INetView view, uint index, string host, CancellationToken ct)
    {
        var servers = view.Resolvers();
        if (servers.Count == 0) return ([], null, "This iPhone has no DNS servers.");
        foreach (var server in servers)
            for (var attempt = 0; attempt < 2; attempt++)
            {
                ct.ThrowIfCancellationRequested();
                try
                {
                    using var socket = view.BoundUdp(server.AddressFamily, index);
                    var id = (ushort)RandomNumberGenerator.GetInt32(1, 65536);
                    var query = Dns.Query(id, host);
                    await socket.ConnectAsync(server, ct);
                    await socket.SendAsync(query, ct);
                    var buffer = new byte[1500];
                    using var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct);
                    timeout.CancelAfter(TimeSpan.FromSeconds(3));
                    while (true)
                    {
                        var n = await socket.ReceiveAsync(buffer, timeout.Token);
                        if (Dns.Answer(buffer.AsSpan(0, n), id, host) is { } answer)
                        {
                            if (answer.Length > 0) return (answer, server, null);
                            break;
                        }
                    }
                }
                catch (OperationCanceledException) when (!ct.IsCancellationRequested) { }
                catch (SocketException) { }
            }
        return ([], null, $"The VPN did not answer DNS for {host}. Mai-An only looks up names through the verified tunnel.");
    }

    public void Dispose()
    {
        lock (checkLock)
        {
            disposed = true;
            Monitor.PulseAll(checkLock);
        }
        stopped.Set();
        timer?.Dispose();
    }

    /// <summary>A minimal RFC 1035 A query and answer parser.</summary>
    internal static class Dns
    {
        public static byte[] Query(ushort id, string host)
        {
            var name = new List<byte>();
            foreach (var label in host.TrimEnd('.').Split('.'))
            {
                var bytes = Encoding.ASCII.GetBytes(label);
                if (bytes.Length is 0 or > 63) throw new ArgumentException("Invalid host name.");
                name.Add((byte)bytes.Length);
                name.AddRange(bytes);
            }
            name.Add(0);
            var q = new byte[12 + name.Count + 4];
            BinaryPrimitives.WriteUInt16BigEndian(q, id);
            q[2] = 0x01; // RD
            q[5] = 1; // QDCOUNT
            name.CopyTo(q, 12);
            q[^3] = 1; // QTYPE A
            q[^1] = 1; // QCLASS IN
            return q;
        }

        /// <summary>Null for a reply that is not ours; empty for a negative answer.</summary>
        public static IPAddress[]? Answer(ReadOnlySpan<byte> m, ushort id, string host)
        {
            if (m.Length < 12 || BinaryPrimitives.ReadUInt16BigEndian(m) != id || (m[2] & 0x80) == 0) return null;
            if ((m[3] & 0x0f) != 0) return [];
            int qd = BinaryPrimitives.ReadUInt16BigEndian(m[4..]), an = BinaryPrimitives.ReadUInt16BigEndian(m[6..]);
            if (qd != 1) return null;
            var at = 12;
            if (!string.Equals(Name(m, ref at), host.TrimEnd('.'), StringComparison.OrdinalIgnoreCase)) return null;
            at += 4;
            var found = new List<IPAddress>();
            for (var i = 0; i < an && at < m.Length; i++)
            {
                Name(m, ref at);
                if (at + 10 > m.Length) return null;
                int type = BinaryPrimitives.ReadUInt16BigEndian(m[at..]), length = BinaryPrimitives.ReadUInt16BigEndian(m[(at + 8)..]);
                at += 10;
                if (at + length > m.Length) return null;
                if (type == 1 && length == 4) found.Add(new IPAddress(m.Slice(at, 4)));
                at += length;
            }
            return found.ToArray();
        }

        static string Name(ReadOnlySpan<byte> m, ref int at)
        {
            var labels = new List<string>();
            var position = at;
            var jumped = false;
            for (var guard = 0; guard < 128; guard++)
            {
                if (position >= m.Length) throw new InvalidDataException("Truncated DNS name.");
                int length = m[position];
                if (length == 0) { position++; break; }
                if ((length & 0xc0) == 0xc0)
                {
                    if (position + 1 >= m.Length) throw new InvalidDataException("Truncated DNS pointer.");
                    if (!jumped) at = position + 2;
                    jumped = true;
                    position = ((length & 0x3f) << 8) | m[position + 1];
                    continue;
                }
                if (position + 1 + length > m.Length) throw new InvalidDataException("Truncated DNS label.");
                labels.Add(Encoding.ASCII.GetString(m.Slice(position + 1, length)));
                position += 1 + length;
            }
            if (!jumped) at = position;
            return string.Join('.', labels);
        }
    }
}

/// <summary>The live Darwin kernel view: getifaddrs, UDP route probes and libresolv.</summary>
sealed class SystemNetView : INetView
{
    [DllImport("/usr/lib/libSystem.B.dylib")] static extern int getifaddrs(out IntPtr list);
    [DllImport("/usr/lib/libSystem.B.dylib")] static extern void freeifaddrs(IntPtr list);
    [DllImport("/usr/lib/libSystem.B.dylib")] static extern uint if_nametoindex(string name);
    [DllImport("/usr/lib/libresolv.9.dylib")] static extern int res_9_ninit(IntPtr state);
    [DllImport("/usr/lib/libresolv.9.dylib")] static extern int res_9_getservers(IntPtr state, IntPtr servers, int count);
    [DllImport("/usr/lib/libresolv.9.dylib")] static extern void res_9_ndestroy(IntPtr state);

    const int AfInet = 2, AfInet6 = 30;

    public IReadOnlyList<NetInterface> Interfaces()
    {
        if (getifaddrs(out var list) != 0) throw new IOException("getifaddrs failed.");
        var found = new Dictionary<string, (uint Flags, List<IPAddress> Addresses)>();
        try
        {
            // struct ifaddrs: next, name, flags (+pad), addr, netmask, dstaddr, data.
            for (var p = list; p != IntPtr.Zero; p = Marshal.ReadIntPtr(p))
            {
                var name = Marshal.PtrToStringUTF8(Marshal.ReadIntPtr(p, IntPtr.Size))!;
                var flags = (uint)Marshal.ReadInt32(p, 2 * IntPtr.Size);
                var address = Address(Marshal.ReadIntPtr(p, 3 * IntPtr.Size));
                if (!found.TryGetValue(name, out var entry)) found[name] = entry = (flags, []);
                if (address != null) entry.Addresses.Add(address);
            }
        }
        finally { freeifaddrs(list); }
        return found.Select(kv => new NetInterface(kv.Key, if_nametoindex(kv.Key), kv.Value.Flags, kv.Value.Addresses)).ToList();
    }

    static IPAddress? Address(IntPtr sa)
    {
        if (sa == IntPtr.Zero) return null;
        var family = Marshal.ReadByte(sa, 1);
        if (family == AfInet)
        {
            var bytes = new byte[4];
            Marshal.Copy(sa + 4, bytes, 0, 4);
            return new IPAddress(bytes);
        }
        if (family == AfInet6)
        {
            var bytes = new byte[16];
            Marshal.Copy(sa + 8, bytes, 0, 16);
            return new IPAddress(bytes, (uint)Marshal.ReadInt32(sa, 24));
        }
        return null;
    }

    [ThreadStatic] static SourceFailure? lastFailure;
    public SourceFailure? LastSourceFailure => lastFailure;

    public IPAddress? Source(IPAddress destination, uint index)
    {
        lastFailure = null;
        Socket socket;
        try { socket = new Socket(destination.AddressFamily, SocketType.Dgram, ProtocolType.Udp); }
        catch (SocketException e) { lastFailure = SourceFailure.From("socket", e); return null; }
        using (socket)
        {
            if (index != 0)
                try { RouteGuard.BindTo(socket, index); }
                catch (SocketException e) { lastFailure = SourceFailure.From("bind", e); return null; }
            try { socket.Connect(destination, 9); }
            catch (SocketException e) { lastFailure = SourceFailure.From("connect", e); return null; }
            IPAddress local;
            try { local = ((IPEndPoint)socket.LocalEndPoint!).Address; }
            catch (SocketException e) { lastFailure = SourceFailure.From("localEndpoint", e); return null; }
            if (local.Equals(IPAddress.Any) || local.Equals(IPAddress.IPv6Any))
            {
                lastFailure = new SourceFailure("wildcard", "", 0);
                return null;
            }
            return local;
        }
    }

    public IReadOnlyList<IPEndPoint> Resolvers()
    {
        var state = Marshal.AllocHGlobal(4096);
        var servers = Marshal.AllocHGlobal(128 * 8);
        try
        {
            unsafe { new Span<byte>((void*)state, 4096).Clear(); }
            if (res_9_ninit(state) != 0) return [];
            try
            {
                var n = res_9_getservers(state, servers, 8);
                var result = new List<IPEndPoint>();
                for (var i = 0; i < n; i++)
                {
                    var sa = servers + 128 * i;
                    var address = Address(sa);
                    var port = (ushort)((Marshal.ReadByte(sa, 2) << 8) | Marshal.ReadByte(sa, 3));
                    if (address != null) result.Add(new IPEndPoint(address, port == 0 ? 53 : port));
                }
                return result;
            }
            finally { res_9_ndestroy(state); }
        }
        finally
        {
            Marshal.FreeHGlobal(servers);
            Marshal.FreeHGlobal(state);
        }
    }

    public Socket BoundUdp(AddressFamily family, uint index)
    {
        var socket = new Socket(family, SocketType.Dgram, ProtocolType.Udp);
        try { RouteGuard.BindTo(socket, index); }
        catch { socket.Dispose(); throw; }
        return socket;
    }
}

#if DIRECT_SIMULATOR || ROUTE_TESTS
/// <summary>
/// Simulator fixture only. Loopback stands in for the tunnel so the real
/// kernel binding, bound DNS and route checks run against a local Soulseek
/// fixture. A control file in the queue root simulates what cannot be done
/// without root on the test Mac: "lost" removes the tunnel, "wifi" moves the
/// default route to the host's physical interface.
/// </summary>
sealed class FixtureNetView(IPEndPoint dns, string controlRoot) : INetView
{
    readonly SystemNetView system = new();
    string Control
    {
        get
        {
            var path = Path.Combine(controlRoot, "fixture-route");
            try { return File.Exists(path) ? File.ReadAllText(path).Trim() : ""; }
            catch (IOException) { return ""; }
        }
    }

    public IReadOnlyList<NetInterface> Interfaces()
    {
        var control = Control;
        fresh = true;
        return system.Interfaces()
            .Where(i => !(control == "lost" && i.Name == "lo0"))
            .Select(i => i.Name == "lo0" ? i with { Flags = (i.Flags | NetInterface.PointToPoint) & ~NetInterface.Loopback } : i)
            .ToList();
    }

    // "noroute-samples:N" / "unowned-samples:N": the next N route samples
    // (one per interface snapshot) see no route, or a source address the
    // interface list doesn't show. Each new control text starts a new count.
    string seen = "";
    int remaining;
    string gapMode = "";
    bool fresh, gapNow;

    void NextSample(string control)
    {
        if (control != seen)
        {
            seen = control;
            var parts = control.Split(':');
            gapMode = parts.Length == 2 && parts[0].EndsWith("-samples") ? parts[0][..^8] : "";
            remaining = gapMode.Length > 0 && int.TryParse(parts[1], out var n) ? n : 0;
        }
        gapNow = remaining > 0;
        if (gapNow) remaining--;
    }

    public IPAddress? Source(IPAddress destination, uint index)
    {
        var control = Control;
        if (fresh)
        {
            fresh = false;
            NextSample(control);
        }
        fixtureFailure = gapNow;
        if (gapNow && gapMode == "noroute") return null;
        if (gapNow && gapMode == "unowned" && index == 0) return IPAddress.Parse("127.0.0.9");
        if (control == "lost" && index != 0) return null;
        if (control == "wifi" && index == 0)
            return system.Interfaces().FirstOrDefault(i => i.Name == "en0")?.Addresses
                .FirstOrDefault(a => a.AddressFamily == destination.AddressFamily);
        return system.Source(destination, index);
    }

    [ThreadStatic] static bool fixtureFailure;
    public SourceFailure? LastSourceFailure =>
        fixtureFailure ? new SourceFailure("fixture", "", 0) : system.LastSourceFailure;
    public IReadOnlyList<IPEndPoint> Resolvers() => [dns];
    public bool LoopbackTunnel => true;
    public IPAddress[]? FixtureProbes => [IPAddress.Loopback];
    public Socket BoundUdp(AddressFamily family, uint index) => system.BoundUdp(family, index);
}
#endif
