namespace MaiAn.SoulseekEngine;

/// <summary>
/// Which Soulseek server this build talks to. It is fixed at build time
/// (<c>dotnet build -p:SoulseekServer=host:port</c>) and is empty by
/// default, so an engine built without one cannot connect anywhere.
///
/// The network's rules allow only full clients (chat, rooms, search,
/// downloads, uploads, privileges). Mai-An has all of them since M4, so
/// the official servers are allowed (step 8.5), but only with a non-empty
/// share (<see cref="ShareRequirement"/>). Development still runs against
/// Soulfind, the open-source test server.
/// </summary>
static class ServerConfig
{
    /// <summary>The official servers (and the names they have used).</summary>
    static readonly string[] Official =
    {
        "server.slsknet.org", "vps.slsknet.org", "slsknet.org", "slsk.org",
    };

    /// <summary>Whether this build may log in to the official network (allowed since M4, step 8.5).</summary>
    public const bool OfficialAllowed = true;

    static string Raw => ServerBuild.Value.Trim();

    /// <summary>The server to use, or why there isn't one.</summary>
    public static (string Host, int Port)? Resolve(out string? why)
    {
        why = null;
        var raw = Raw;
        if (raw.Length == 0)
        {
            why = "This Soulseek engine was built without a server. Development builds " +
                  "only talk to a local test server (Soulfind): rebuild it with " +
                  "-p:SoulseekServer=host:port.";
            return null;
        }
        var colon = raw.LastIndexOf(':');
        if (colon <= 0 || !int.TryParse(raw[(colon + 1)..], out var port) || port is < 1 or > 65535)
        {
            why = $"This Soulseek engine's server setting \"{raw}\" isn't host:port.";
            return null;
        }
        var host = Normalize(raw[..colon]);
        if (!OfficialAllowed && IsOfficial(host))
        {
            why = "This Soulseek engine isn't allowed on the official network yet. " +
                  "It only talks to a test server until Mai-An is a full client.";
            return null;
        }
        return (host, port);
    }

    /// <summary>
    /// The client minor version sent at login when Mai-An doesn't set one.
    /// Soulseek.NET's licence (Additional Terms 5) requires a number no
    /// other client uses; this one was checked on 2026-12-01 against the
    /// protocol doc and Soulseek.NET's reserved ranges.
    /// </summary>
    public const int DefaultClientVersion = 20_261_201;

    /// <summary>
    /// Why <paramref name="version"/> can't be our client version (taken
    /// by another client, or not a valid number), or null.
    /// </summary>
    public static string? ClientVersionProblem(long version)
    {
        if (version is < 1 or > int.MaxValue)
            return $"The client version must be a whole number from 1 to {int.MaxValue}.";
        // Soulseek.NET (major 170) minors in use: legacy clients, slskd's
        // reserved range, and the experimental number.
        if (version == 100 || version is >= 760 and <= 7_699_999 || version == 9999)
            return $"Client version {version} belongs to another Soulseek client. Choose another.";
        return null;
    }

    static string Normalize(string host) => host.Trim().TrimEnd('.').ToLowerInvariant();

    /// <summary>Is <paramref name="host"/> one of the official servers?</summary>
    public static bool IsOfficial(string host)
    {
        var h = Normalize(host);
        return Official.Any(o => h == o || h.EndsWith("." + o));
    }

    /// <summary>
    /// The official network requires every client to share (decision Q1),
    /// so the engine refuses it with nothing shared. Null when allowed,
    /// else the reason Mai-An shows. Test servers don't require it.
    /// </summary>
    public static string? ShareRequirement(string host, int sharedFiles) =>
        IsOfficial(host) && sharedFiles <= 0
            ? "The Soulseek network requires you to share music. Put some tracks in " +
              "Music/Soulseek Share, then Rescan in Settings → Account → Soulseek sharing."
            : null;
}
