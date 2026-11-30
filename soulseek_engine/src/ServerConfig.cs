namespace MaiAn.SoulseekEngine;

/// <summary>
/// Which Soulseek server this build talks to. It is fixed at build time
/// (<c>dotnet build -p:SoulseekServer=host:port</c>) and is empty by
/// default, so an engine built without one cannot connect anywhere.
///
/// The official servers are refused outright. The network's rules allow
/// only full clients (chat, rooms, search, downloads, uploads, privileges),
/// and until Mai-An ships all of them (milestone M4 in
/// SOULSEEK_INVESTIGATION.md) development runs against Soulfind, the
/// open-source test server.
/// </summary>
static class ServerConfig
{
    /// <summary>The official servers (and the names they have used).</summary>
    static readonly string[] Official =
    {
        "server.slsknet.org", "vps.slsknet.org", "slsknet.org", "slsk.org",
    };

    /// <summary>Whether this build may log in to the official network. Not before M4.</summary>
    public const bool OfficialAllowed = false;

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
        var host = raw[..colon].Trim().TrimEnd('.').ToLowerInvariant();
        if (!OfficialAllowed && Official.Any(o => host == o || host.EndsWith("." + o)))
        {
            why = "This Soulseek engine isn't allowed on the official network yet. " +
                  "It only talks to a test server until Mai-An is a full client.";
            return null;
        }
        return (host, port);
    }
}
