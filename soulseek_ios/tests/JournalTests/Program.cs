using MaiAn.SoulseekEngine;
using System.Security.Cryptography;

var temp = Directory.CreateTempSubdirectory();
try
{
    var dir = temp.FullName;
    var music = Path.Combine(dir, "Music");
    var files = Path.Combine(dir, "Downloads");
    var queue = Path.Combine(dir, "support", DownloadJournal.Key("public", "my account"));
    DownloadJournal Open() => new(queue, music, files);
    var data = RandomNumberGenerator.GetBytes(250_000);
    DownloadJournal.Entry Track() => Open().Open("peer", @"Music\Café\Track.flac", true, data.Length, true);
    var entry = Track();
    entry.Prepare();
    const int checkpoint = 130_000;
    const int overlap = 65_536;
    using (var stream = new ResumeStream(entry.Partial, 0, 0)) stream.Write(data, 0, checkpoint);
    var restored = Open().List().Single()!;
    Require((long)restored["bytes"]! == checkpoint && restored["localPath"] == null, "Restored partial");
    entry = Track();
    entry.Prepare();
    using (var stream = new ResumeStream(entry.Partial, checkpoint, checkpoint - overlap))
    {
        try { stream.Write(data, 0, 4096); throw new Exception("Accepted a wrong offset"); }
        catch (InvalidDataException) { }
        Require(stream.Length == checkpoint, "Unmodified after mismatch");
    }
    using (var stream = new ResumeStream(entry.Partial, checkpoint, checkpoint - overlap))
    {
        Require(stream.Position == checkpoint - overlap, "Resume position");
        for (var offset = checkpoint - overlap; offset < data.Length; offset += 32_768)
            await stream.WriteAsync(data.AsMemory(offset, Math.Min(32_768, data.Length - offset)));
        Require(stream.Position == data.Length, "Completed position");
    }
    var occupied = Path.Combine(music, "Soulseek", "Café", "Track.flac");
    Directory.CreateDirectory(Path.GetDirectoryName(occupied)!);
    File.WriteAllText(occupied, "existing track");
    var published = entry.Publish();
    Require(published != occupied && File.ReadAllText(occupied) == "existing track", "Collision preservation");
    Require(File.ReadAllBytes(published).SequenceEqual(data), "Published integrity");
    Require((string?)Open().List().Single()!["localPath"] == published, "Crash after publish, before import");
    var encoded = Path.ChangeExtension(published, ".m4a");
    File.WriteAllBytes(encoded, data[..9876]);
    entry.MarkImported(published, encoded);
    var copy = Open().List().Single()!;
    Require((long)copy["storedBytes"]! == 9876 && (long)copy["bytes"]! == data.Length &&
        (string?)copy["localPath"] == encoded && (bool)copy["imported"]!, "Distinct transfer and stored bytes");
    File.AppendAllText(encoded, "changed");
    Require(Open().List().Single()!["localPath"] == null, "Reject changed encoded copy");
    entry.Discard();
    Require(Open().List().Count == 0 && File.Exists(published), "Clear finished retains music");
    entry.Prepare();
    File.WriteAllBytes(entry.Partial, data[..100]);
    entry.Fail("Peer refused");
    Require(!File.Exists(entry.Partial) && (string?)Open().List().Single()!["failure"] == "Peer refused", "Durable refusal");
    entry.Discard();
    Require(Open().List().Count == 0, "Cancel clears recovery");
    // A folder is accepted before its network jobs start. A process may stop
    // after writing the manifest but before creating any individual receipts.
    var second = Open().Open("peer", @"Music\Café\02.flac", false, data.Length, true);
    var third = Open().Open("peer", @"Music\Café\03.flac", false, data.Length, true);
    entry.Prepare();
    File.WriteAllBytes(entry.Partial, data[..checkpoint]);
    second.Prepare();
    second.Fail("Peer refused");
    Open().Stage([entry, second, third]);
    var folder = Open().List();
    Require(folder.Count == 3, "All consented tracks survived staging and cold recovery");
    Require(folder.Any(r => (long?)r!["bytes"] == checkpoint), "Staging kept the existing partial");
    Require(folder.Any(r => (string?)r!["failure"] == "Peer refused"), "Staging kept terminal refusal");
    third.Discard();
    Require(Open().List().Count == 2, "Cancel after recovery stayed cancelled");
    Console.WriteLine("PASS atomic folder staging, partial, refusal, and cancellation");
    Console.WriteLine("PASS checkpoint, wrong offset, resumed integrity, collision, crash after publish, refusal and cancel");
}
finally { temp.Delete(true); }

static void Require(bool ok, string message)
{
    if (!ok) throw new Exception(message);
}
