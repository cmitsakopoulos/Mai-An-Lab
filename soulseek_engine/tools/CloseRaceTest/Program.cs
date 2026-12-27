// Peers leave while the client is being closed. In Soulseek.NET 10.0.2 that
// could throw on a pool thread and take the whole engine down
// (deps/close-race.patch). Opens no sockets: the connections are stand-ins,
// put where the library keeps its own.
//
//   dotnet run --project tools/CloseRaceTest -c Release
using System.Collections;
using System.Reflection;
using Soulseek;

const BindingFlags Any = BindingFlags.Instance | BindingFlags.NonPublic | BindingFlags.Public;

AppDomain.CurrentDomain.UnhandledException += (_, e) =>
{
    Console.WriteLine($"FAIL: closing threw {e.ExceptionObject}");
    Environment.Exit(1);
};

foreach (var peers in new[] { 1, 5, 20, 50 })
{
    var rounds = 0;
    for (var until = DateTime.UtcNow.AddSeconds(5); DateTime.UtcNow < until; rounds++) Round(peers);
    Console.WriteLine($"ok   {peers} peers leaving, {rounds} rounds");
}
await Task.Delay(500); // a throw from the last round lands on a pool thread
Console.WriteLine("All passed");

static void Round(int peers)
{
    var client = new SoulseekClient(170, new SoulseekClientOptions(enableListener: false));
    var manager = typeof(SoulseekClient).GetProperty("PeerConnectionManager", Any).GetValue(client);
    var cache = (IDictionary)manager.GetType().GetProperty("MessageConnectionDictionary", Any).GetValue(manager);
    var lazy = cache.GetType().GetGenericArguments()[1];
    var connection = lazy.GetGenericArguments()[0].GetGenericArguments()[0];
    var none = typeof(Task).GetMethod("FromResult").MakeGenericMethod(connection).Invoke(null, [null]);
    for (var i = 0; i < peers; i++) cache.Add($"peer{i}", Activator.CreateInstance(lazy, none));
    // What the library itself calls when a peer's connection drops.
    var leave = manager.GetType().GetMethod("TryInvalidateMessageConnectionCache", Any)
        .CreateDelegate<Func<string, bool>>(manager);

    using var together = new Barrier(2);
    var leaving = Task.Run(() =>
    {
        together.SignalAndWait();
        for (var i = 0; i < peers; i++) leave($"peer{i}");
    });
    together.SignalAndWait();
    client.Dispose();
    leaving.Wait();
    if (cache.Count != 0) throw new Exception($"{cache.Count} peers left open");
}
