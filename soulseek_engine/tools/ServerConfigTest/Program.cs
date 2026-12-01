// Mac test for src/ServerConfig.cs: official-server detection and the
// "must share on the official network" rule. Exit code = failures.
using MaiAn.SoulseekEngine;

namespace MaiAn.SoulseekEngine
{
    // The real one is generated at build time from -p:SoulseekServer.
    static class ServerBuild { public const string Value = "100.122.228.64:2242"; }
}

static class Program
{
    static int failures;

    static void Check(bool ok, string what)
    {
        Console.WriteLine($"{(ok ? "ok  " : "FAIL")} {what}");
        if (!ok) failures++;
    }

    static int Main()
    {
        Check(ServerConfig.IsOfficial("server.slsknet.org"), "official host");
        Check(ServerConfig.IsOfficial("Server.SlskNet.org."), "official host, case and trailing dot");
        Check(ServerConfig.IsOfficial("vps.slsknet.org"), "older official host");
        Check(!ServerConfig.IsOfficial("notslsknet.org"), "look-alike is not official");
        Check(!ServerConfig.IsOfficial("100.122.228.64"), "test server is not official");

        Check(ServerConfig.ShareRequirement("server.slsknet.org", 0) != null, "official + empty share: refused");
        Check(ServerConfig.ShareRequirement("server.slsknet.org", 1) == null, "official + shared files: allowed");
        Check(ServerConfig.ShareRequirement("100.122.228.64", 0) == null, "test server + empty share: allowed");

        Check(ServerConfig.Resolve(out var why) is ("100.122.228.64", 2242) && why == null, "resolves the built server");
        Check(ServerConfig.ClientVersionProblem(ServerConfig.DefaultClientVersion) == null, "default client version is free");
        foreach (var taken in new long[] { 100, 760, 7601, 52031, 7_699_999, 9999 })
            Check(ServerConfig.ClientVersionProblem(taken) != null, $"client version {taken} refused (taken)");
        foreach (var bad in new long[] { 0, -1, (long)int.MaxValue + 1 })
            Check(ServerConfig.ClientVersionProblem(bad) != null, $"client version {bad} refused (invalid)");
        foreach (var ok in new long[] { 1, 759, 7_700_000, 20_261_201 })
            Check(ServerConfig.ClientVersionProblem(ok) == null, $"client version {ok} allowed");
        Console.WriteLine(failures == 0 ? "all passed" : $"{failures} failed");
        return failures;
    }
}
