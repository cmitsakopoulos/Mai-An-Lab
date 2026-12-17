using System.Text.Json;
using System.Text.Json.Nodes;
using MaiAn.SoulseekEngine;
using Soulseek;
using Directory = System.IO.Directory;
using File = System.IO.File;

// Start a disposable loopback Soulfind. Never accept a hostname or a real account.
int port = int.Parse(args[0]);
bool checkWishlist = args.Contains("--wishlist");
using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(checkWishlist ? 180 : 45));
var ct = timeout.Token;
var root = Directory.CreateTempSubdirectory("iphone-community-").FullName;
var direct = new DirectSession(1);
JsonElement Arg(object o) => JsonSerializer.SerializeToElement(o);
JsonNode? Call(string name, object data)
{
    var result = direct.Command("setup", Arg(new { method = name, args = JsonSerializer.Serialize(data) }));
    if (result?["error"] is {} e) throw new Exception(e.ToString());
    return result;
}
async Task<JsonNode> Event(string type)
{
    while (true)
    {
        var batch = (JsonArray)direct.Command("poll", Arg(new {}))!;
        foreach (var e in batch) if (e?["type"]?.GetValue<string>() == type)
            return JsonNode.Parse(e["json"]!.GetValue<string>())!;
        await Task.Delay(30, ct);
    }
}
const string user = "iphonefixture", peer = "peerfixture", room = "fixture-room";
using var remote = new SoulseekClient(7602, new SoulseekClientOptions(enableDistributedNetwork: false,
    listenIPAddress: System.Net.IPAddress.Loopback, listenPort: port + 1,
    searchResponseResolver: (_, token, query) => Task.FromResult(query.Terms.Contains("fixture") ?
        new SearchResponse(peer, token, true, 0, 0, [new Soulseek.File(1, @"album\fixture.wav", 16, "wav")]) : null!),
    browseResponseResolver: (_, _) => Task.FromResult(new BrowseResponse([new Soulseek.Directory("album",
        [new Soulseek.File(1, "fixture.wav", 16, "wav")])]))));
try
{
    await remote.ConnectAsync("127.0.0.1", port, peer, "local-test", ct);
    var pm = new TaskCompletionSource<string>(TaskCreationOptions.RunContinuationsAsynchronously);
    remote.PrivateMessageReceived += (_, e) => pm.TrySetResult(e.Message);
    var line = new TaskCompletionSource<string>(TaskCreationOptions.RunContinuationsAsynchronously);
    remote.RoomMessageReceived += (_, e) => { if (e.Username == user) line.TrySetResult(e.Message); };
    var share = Directory.CreateDirectory(Path.Combine(root, "chosen")).FullName;
    var wav = Path.Combine(share, "selected.wav");
    File.WriteAllBytes(wav, new byte[16]);
    File.WriteAllBytes(Path.Combine(root, "outside.wav"), new byte[16]);
    const string name = @"@@maian\chosen\selected.wav";
    Call("setShares", new { part = 0, parts = 1, root = share, files = new[] {new { virtualPath = name, path = wav, size = 16 }} });
    Call("setClientVersion", new { version = 7602 });
    Call("setWishlist", new { terms = new[] {"fixture"} });
    direct.Command("connect", Arg(new { fixtureHost = "127.0.0.1", fixturePort = port, listenPort = port+2,
        username = user, password = "local-test", music = root, downloadsRoot = Path.Combine(root, "downloads"), queueRoot = Path.Combine(root, "queue") }));
    await remote.JoinRoomAsync(room, false, ct);
    Call("roomList", new { refresh = true });
    Call("joinRoom", new { room });
    Call("sayInRoom", new { room, message = "fixture room line" });
    if (await line.Task.WaitAsync(ct) != "fixture room line") throw new Exception("Room delivery failed");
    Call("sendMessage", new { username = peer, message = "fixture outgoing" });
    if (await pm.Task.WaitAsync(ct) != "fixture outgoing") throw new Exception("Private delivery failed");
    await remote.SendPrivateMessageAsync(user, "fixture reply", ct);
    var incoming = await Event("message");
    if (incoming["message"]!.GetValue<string>() != "fixture reply") throw new Exception("Wrong reply");
    Call("ackMessage", new { id = incoming["id"]!.GetValue<int>() });
    var privilegeDays = Call("privileges", new {})!["days"]!.GetValue<int>();
    if (privilegeDays != (checkWishlist ? 1 : 0)) throw new Exception($"Unexpected privilege days: {privilegeDays}");
    Call("browse", new { username = peer, id = 8 });
    var files = (await Event("browse"))["files"]!.AsArray();
    if (files.Single()!["filename"]!.GetValue<string>() != @"album\fixture.wav") throw new Exception("Wrong browse");
    var offered = await remote.BrowseAsync(user, cancellationToken: ct);
    if (offered.Directories.SelectMany(d => d.Files).Single().Filename != "selected.wav") throw new Exception("Unexpected share");
    using var output = new MemoryStream();
    await remote.DownloadAsync(user, name, () => Task.FromResult<Stream>(output), size: 16,
        options: new TransferOptions(disposeOutputStreamOnCompletion: false), cancellationToken: ct);
    if (!output.ToArray().SequenceEqual(File.ReadAllBytes(wav))) throw new Exception("Wrong bytes");
    Call("leaveRoom", new { room });
    if (checkWishlist)
    {
        var hit = await Event("wishlistResult");
        if (hit["term"]!.GetValue<string>() != "fixture" || hit["username"]!.GetValue<string>() != peer)
            throw new Exception("Unexpected scheduled wishlist hit");
        Console.WriteLine("Direct received a scheduled wishlist hit from the controlled peer.");
    }
    Console.WriteLine("Direct private message send/receive/ack, room exchange, wishlist setup, privileges, peer browse and selected share upload passed.");
}
finally
{
    await direct.Stop();
    Directory.Delete(root, true);
}
