// The host's file sink (host/src/FileSink.cs), on this computer's disk:
//   dotnet run --project tools/HostSinkTest
using System.Text;
using MaiAn.SoulseekEngine;

var failures = 0;
void Check(string name, bool ok, string detail = "")
{
    Console.WriteLine($"{(ok ? "ok  " : "FAIL")} {name}{(detail.Length > 0 ? ": " + detail : "")}");
    if (!ok) failures++;
}
static bool Audio(string n) => n.EndsWith(".flac") || n.EndsWith(".mp3");
var root = Directory.CreateTempSubdirectory("maian-sink-").FullName;

async Task<string?> Save(string remote, byte[] data)
{
    var s = FileSink.Create(root, remote, Audio, out var why) ?? throw new Exception(why);
    await using (var st = await s.Open()) await st.WriteAsync(data);
    return s.Complete();
}

// Paths.
var p1 = await Save(@"@@x\Artist\Album\01 - One.flac", new byte[] { 1, 2, 3 });
Check("lands in <root>/<folder>/<file>", p1 == Path.Combine(root, "Album", "01 - One.flac"), p1 ?? "");
Check("content written", File.ReadAllBytes(p1!).SequenceEqual(new byte[] { 1, 2, 3 }));
var p2 = await Save(@"@@x\Artist\Album\01 - One.flac", new byte[] { 9 });
Check("a taken name gets (1)", p2 == Path.Combine(root, "Album", "01 - One (1).flac"), p2 ?? "");
Check("the first file is untouched", File.ReadAllBytes(p1!).SequenceEqual(new byte[] { 1, 2, 3 }));
var p3 = await Save("loose.mp3", new byte[] { 7 });
Check("no folder: straight into the root", p3 == Path.Combine(root, "loose.mp3"), p3 ?? "");
var p4 = await Save(@"..\..\..\etc\..\passwd.flac", new byte[] { 5 });
Check("traversal stays inside", p4 != null && p4.StartsWith(root + "/") && !p4.Contains(".."), p4 ?? "");

// Refusals.
Check("non-audio refused", FileSink.Create(root, @"a\cover.jpg", Audio, out var w1) == null && w1 == "Only audio files can be downloaded.");
Check("empty name refused", FileSink.Create(root, @"\\\", Audio, out var w2) == null && w2 != null);

// Life cycle.
var s5 = FileSink.Create(root, @"x\Never\02 - Two.flac", Audio, out _)!;
s5.Discard();
Check("discard before open: nothing on disk", !Directory.Exists(Path.Combine(root, "Never")));
var s6 = FileSink.Create(root, @"x\Partial\03 - Three.flac", Audio, out _)!;
await using (var st = await s6.Open()) await st.WriteAsync(new byte[100]);
Check("while open: only a hidden .part", Directory.GetFiles(Path.Combine(root, "Partial")).All(f => Path.GetFileName(f).StartsWith(".maian-") && f.EndsWith(".part")));
s6.Discard();
Check("discard: the .part and the folder it made are gone", !Directory.Exists(Path.Combine(root, "Partial")));
s6.Discard();
Check("discard twice is safe", true);
Check("complete after discard: null", s6.Complete() == null);
var s7 = FileSink.Create(root, @"x\Album\04 - Four.flac", Audio, out _)!;
await using (var st = await s7.Open()) await st.WriteAsync(new byte[50]);
await using (var st = await s7.Open()) await st.WriteAsync(new byte[] { 4 });
var p7 = s7.Complete();
Check("reopened: starts from the top", p7 != null && new FileInfo(p7).Length == 1);
s7.Discard();
Check("discard after complete keeps the file", File.Exists(p7!));
var s8 = FileSink.Create(root, @"x\Album\05 - Five.flac", Audio, out _)!;
s8.Discard();
try { await s8.Open(); Check("open after discard throws", false); }
catch (OperationCanceledException) { Check("open after discard throws", true); }
Check("a shared folder is never removed", Directory.Exists(Path.Combine(root, "Album")));
var st9 = await FileSink.Create(root, @"x\Album\06 - Six.flac", Audio, out _)!.Open();
await st9.WriteAsync(new byte[1234]);
Check("the stream counts its position", st9.Position == 1234);
await st9.DisposeAsync();

// Names cut to bytes, not characters.
var cjk = new string('音', 120) + ".flac";
var fit = FileSink.FitName(cjk);
Check("CJK name cut under 240 bytes", Encoding.UTF8.GetByteCount(fit) <= FileSink.MaxNameBytes && fit.EndsWith(".flac"), $"{Encoding.UTF8.GetByteCount(fit)} bytes");
var emoji = string.Concat(Enumerable.Repeat("🎵", 70)) + ".mp3";
var fe = FileSink.FitName(emoji);
Check("no half characters", !fe.Contains('�') && fe.EnumerateRunes().All(r => r.Value == 0x1F3B5 || ".mp3".Contains((char)r.Value)), $"{Encoding.UTF8.GetByteCount(fe)} bytes");
Check("short names unchanged", FileSink.FitName("01 - One.flac") == "01 - One.flac");
var pc = await Save(@"x\Album\" + cjk, new byte[] { 1 });
Check("a long CJK name saves", pc != null && File.Exists(pc));

Directory.Delete(root, recursive: true);
Console.WriteLine(failures == 0 ? "all passed" : $"{failures} FAILED");
return failures;
