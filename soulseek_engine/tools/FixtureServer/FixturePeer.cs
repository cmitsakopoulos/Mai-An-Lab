using System.Net;
using System.Security.Cryptography;
using Soulseek;
using SFile = Soulseek.File;

namespace MaiAn.Fixtures;

/// <summary>
/// A Soulseek peer for tests ("fixturepeer"/"fixture"): shares generated
/// files whose bytes come from fixed seeds, so a test anywhere can know
/// their hashes without seeing them; answers searches; serves downloads.
/// </summary>
sealed class FixturePeer : IDisposable
{
    public const string Username = "fixturepeer";
    const string Album = @"@@fixture\Fixture Artist - Sine Album\";
    public const string FileA = Album + "01 - Sine 440.flac";
    public const string FileB = Album + "02 - Sine 880.flac";
    public const string Cover = Album + "cover.jpg";
    public const string Slow = @"@@fixture\Slow Sine\04 - Sine slow.flac";

    /// <summary>virtual path → (seed, length, slow).</summary>
    public static readonly IReadOnlyDictionary<string, (int Seed, int Length, bool Slow)> Files =
        new Dictionary<string, (int, int, bool)>
        {
            [FileA] = (1, 300_000, false),
            [FileB] = (2, 1_500_000, false),
            [Cover] = (3, 20_000, false),
            [Slow] = (5, 8_000_000, true),
        };

    public static byte[] Bytes(string virtualPath)
    {
        var (seed, length, _) = Files[virtualPath];
        var b = new byte[length];
        new Random(seed).NextBytes(b);
        return b;
    }

    public static long SizeOf(string virtualPath) => Files[virtualPath].Length;

    public static string HashOf(string virtualPath) => Convert.ToHexString(SHA256.HashData(Bytes(virtualPath)));

    readonly string _dir;
    readonly SoulseekClient _client;

    public FixturePeer(string dir, IPAddress listen, int listenPort)
    {
        _dir = System.IO.Directory.CreateDirectory(dir).FullName;
        foreach (var v in Files.Keys) System.IO.File.WriteAllBytes(Local(v), Bytes(v));
        _client = new SoulseekClient(7602, new SoulseekClientOptions(
            enableListener: true,
            listenIPAddress: listen,
            listenPort: listenPort,
            enableDistributedNetwork: false,
            searchResponseResolver: (from, token, q) =>
            {
                var terms = q.Terms.Select(t => t.ToLowerInvariant()).ToList();
                var hits = Files.Keys
                    .Where(v => terms.All(v.ToLowerInvariant().Contains))
                    .Select(v => new SFile(1, v, SizeOf(v), Path.GetExtension(v).TrimStart('.')))
                    .ToList();
                return Task.FromResult(hits.Count == 0 ? null! : new SearchResponse(Username, token, true, 1_000_000, 0, hits));
            },
            enqueueDownload: (from, ep, filename) =>
            {
                if (!Files.TryGetValue(filename, out var f)) throw new DownloadEnqueueException("File not shared.");
                _ = Task.Run(async () =>
                {
                    try
                    {
                        await _client!.UploadAsync(from, filename, f.Length,
                            _ => Task.FromResult<Stream>(f.Slow ? new SlowStream(Local(filename)) : System.IO.File.OpenRead(Local(filename))));
                    }
                    catch (Exception e) { Console.WriteLine($"     fixture peer: upload of {filename} ended: {e.Message}"); }
                });
                return Task.CompletedTask;
            }));
    }

    string Local(string virtualPath) => Path.Combine(_dir, $"f{Files[virtualPath].Seed}.bin");

    public SoulseekClient Client => _client;

    public Task Connect(string server, int port) => _client.ConnectAsync(server, port, Username, "fixture");

    public void Dispose() => _client.Dispose();
}
