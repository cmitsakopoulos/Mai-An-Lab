// Checks the share index (src/ShareIndex.cs), the upload boundary, on the Mac:
//   dotnet run --project tools/ShareIndexTest   (exit code = failures)

using System.Text.Json;
using MaiAn.SoulseekEngine;

int fails = 0;
void Check(string name, bool ok, string detail = "")
{
    Console.WriteLine($"{(ok ? "ok  " : "FAIL")} {name}{(detail.Length > 0 ? ": " + detail : "")}");
    if (!ok) fails++;
}
string? Refused(Func<object?> body)
{
    try { body(); return null; } catch (CallException e) { return e.Message; }
}

const string Root = "/storage/emulated/0/Music/Soulseek Share";
object F(string v, string real, long size = 1000) => new { virtualPath = v, path = $"{Root}/{real}", size, length = 200, bitDepth = 16 };
JsonElement Part(int part, int parts, params object[] files) =>
    JsonSerializer.SerializeToElement(new { part, parts, root = Root, files });

// ── building ──
var b = new ShareIndex.Builder();
Check("first of two parts isn't live yet", b.Add(Part(0, 2,
    F(@"@@maian\Artist\Album\01 - One.flac", "Artist/Album/01 - One.flac"),
    F(@"@@maian\Artist\Album\02 - Two.flac", "Artist/Album/02 - Two.flac"))) == null);
var idx = b.Add(Part(1, 2,
    F(@"@@maian\Other\Live\01 - Intro.mp3", "Other/Live/01 - Intro.mp3"),
    F(@"@@maian\Other\Live\02 - Banned Words.mp3", "Other/Live/02 - Banned Words.mp3")))!;
Check("last part commits", idx != null && idx.FileCount == 4, $"{idx?.FileCount} files");
Check("folder count", idx!.FolderCount == 2);

// ── the upload boundary ──
Check("exact name found", idx.Lookup(@"@@maian\Artist\Album\01 - One.flac")?.RealPath == $"{Root}/Artist/Album/01 - One.flac");
Check("case differs: refused", idx.Lookup(@"@@maian\artist\album\01 - one.flac") == null);
Check("traversal: refused", idx.Lookup(@"@@maian\Artist\Album\..\..\..\..\data\secret") == null);
Check("absolute path: refused", idx.Lookup("/storage/emulated/0/Music/Soulseek Share/Artist/Album/01 - One.flac") == null);
Check("forward slashes: refused", idx.Lookup("@@maian/Artist/Album/01 - One.flac") == null);
Check("trailing space: refused", idx.Lookup(@"@@maian\Artist\Album\01 - One.flac ") == null);

// ── search ──
var none = Array.Empty<string>();
Check("all words, any case", idx.Search("ARTIST two", none).Select(e => e.VirtualPath).SequenceEqual(new[] { @"@@maian\Artist\Album\02 - Two.flac" }));
Check("-word excludes", idx.Search("artist -two", none).Count == 1);
Check("only exclusions: nothing", idx.Search("-two", none).Count == 0);
Check("empty query: nothing", idx.Search("   ", none).Count == 0);
Check("excluded phrase dropped", idx.Search("live", new[] { "banned words" }).Count == 1);
Check("result cap", idx.Search("@@maian", none, max: 3).Count == 3);

// ── browse ──
var tree = idx.Browse(new[] { "BANNED" }).ToDictionary(g => g.Key, g => g.Count());
Check("browse by folder, phrase dropped", tree.Count == 2 && tree[@"@@maian\Artist\Album"] == 2 && tree[@"@@maian\Other\Live"] == 1);
Check("one folder", idx.Folder(@"@@maian\Other\Live", none).Count == 2);
Check("unknown folder: empty", idx.Folder(@"@@maian\Nope", none).Count == 0);

// ── what Mai-An may send ──
string? Bad(params object[] files) => Refused(() => new ShareIndex.Builder().Add(Part(0, 1, files)));
Check("file outside the share folder", Bad(new { virtualPath = @"@@maian\A\B\x.flac", path = "/data/data/com.maian/x.flac", size = 1 }) != null);
Check("climbing out of the share folder", Bad(new { virtualPath = @"@@maian\A\B\x.flac", path = $"{Root}/../Private/x.flac", size = 1 }) != null);
Check("sibling folder with the same prefix", Bad(new { virtualPath = @"@@maian\A\B\x.flac", path = $"{Root} 2/x.flac", size = 1 }) != null);
Check("virtual path without our root", Bad(F(@"@@other\A\x.flac", "A/x.flac")) != null);
Check("virtual path with ..", Bad(F(@"@@maian\A\..\x.flac", "A/x.flac")) != null);
Check("virtual path without a folder", Bad(F(@"@@maian\x.flac", "x.flac")) != null);
Check("virtual path with an empty part", Bad(F(@"@@maian\A\\x.flac", "A/x.flac")) != null);
Check("virtual path with a control char", Bad(F("@@maian\\A\\x\u0007.flac", "A/x.flac")) != null);
Check("duplicate names", Bad(F(@"@@maian\A\x.flac", "A/x.flac"), F(@"@@maian\A\x.flac", "A/y.flac")) != null);
Check("zero size", Bad(F(@"@@maian\A\x.flac", "A/x.flac", 0)) != null);
Check("relative root", Refused(() => new ShareIndex.Builder().Add(JsonSerializer.SerializeToElement(new { part = 0, parts = 1, root = "Music", files = Array.Empty<object>() }))) != null);

// ── ordering ──
var o = new ShareIndex.Builder();
Check("part 1 first: refused", Refused(() => o.Add(Part(1, 2))) != null);
o.Add(Part(0, 3));
Check("skipped part: refused", Refused(() => o.Add(Part(2, 3))) != null);
Check("after a failure the sequence must restart", Refused(() => o.Add(Part(1, 3))) != null);
var bad = new ShareIndex.Builder();
bad.Add(Part(0, 2, F(@"@@maian\A\x.flac", "A/x.flac")));
Refused(() => bad.Add(Part(1, 2, F(@"@@maian\A\..\y.flac", "A/y.flac"))));
Check("a bad last part never commits", Refused(() => bad.Add(Part(1, 2, F(@"@@maian\A\y.flac", "A/y.flac")))) != null);
Check("restart works", new ShareIndex.Builder().Add(Part(0, 1, F(@"@@maian\A\x.flac", "A/x.flac")))?.FileCount == 1);
Check("empty share", new ShareIndex.Builder().Add(Part(0, 1))?.FileCount == 0);
return fails;
