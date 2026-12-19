// Checks M4's pure parts (src/Chat.cs) on the Mac:
//   dotnet run --project tools/ChatTest   (exit code = failures)

using System.Text.Json;
using MaiAn.SoulseekEngine;

int fails = 0;
void Check(string name, object? got, object? want)
{
    var ok = Equals(got?.ToString(), want?.ToString());
    Console.WriteLine($"{(ok ? "ok  " : "FAIL")} {name}: {got}{(ok ? "" : $"  (want {want})")}");
    if (!ok) fails++;
}
JsonElement A(string json) => JsonDocument.Parse(json).RootElement;
string Refused(Action a)
{
    try { a(); return "accepted"; }
    catch (CallException e) { return e.Message; }
}

// ── Messages and names ─────────────────────────────────────────────────
Check("message trimmed", Chat.Message(A("""{"message":"  hi there \n"}""")), "hi there");
Check("2048 bytes of ä refused", Refused(() => Chat.Message(A($$"""{"message":"{{new string('ä', 1100)}}"}"""))), "The message is too long for Soulseek.");
Check("line breaks refused", Refused(() => Chat.Message(A("""{"message":"a\nb"}"""))), "Soulseek messages are one line, without special characters.");
Check("blank refused", Refused(() => Chat.Message(A("""{"message":"   "}"""))), "The message is empty.");
Check("control chars refused", Refused(() => Chat.Message(A("""{"message":"a\u0007b"}"""))), "Soulseek messages are one line, without special characters.");
Check("too long refused", Refused(() => Chat.Message(A($$"""{"message":"{{new string('x', 2049)}}"}"""))), "Argument \"message\" is too long.");
Check("2048 chars accepted", Chat.Message(A($$"""{"message":"{{new string('x', 2048)}}"}""")).Length, 2048);
Check("missing refused", Refused(() => Chat.Message(A("{}"))), "Missing text argument \"message\".");
Check("name", Chat.Name(A("""{"username":" peer1 "}"""), "username"), "peer1");
Check("blank name refused", Refused(() => Chat.Name(A("""{"room":""}"""), "room")), "Argument \"room\" isn't a valid name.");
Check("name with newline refused", Refused(() => Chat.Name(A("""{"room":"a\nb"}"""), "room")), "Argument \"room\" isn't a valid name.");

// ── Rooms ──────────────────────────────────────────────────────────────
var rooms = Chat.TopRooms(new[] { ("small", 2), ("Big", 90), ("", 500), ("big2", 90), ("mid", 10), ("small", 5), (new string('r', 65), 999) });
Check("rooms sorted, blank/long dropped, repeats merged", string.Join(",", rooms.Select(r => $"{r.Name}:{r.Users}")), "Big:90,big2:90,mid:10,small:5");
var many = Enumerable.Range(0, 1000).Select(i => ($"room{i}", i));
Check("at most 300 rooms", Chat.TopRooms(many).Count, 300);
Check("biggest first", Chat.TopRooms(many)[0].Name, "room999");

Check("expired privileges", Chat.PrivilegeDays(0), 0);
Check("one second still privileged", Chat.PrivilegeDays(1), 1);
Check("one day of privileges", Chat.PrivilegeDays(86400), 1);
Check("a partial second day", Chat.PrivilegeDays(86401), 2);
Check("unsigned privilege balance", Chat.PrivilegeDays(-1), 49711);

// ── Wishlist ───────────────────────────────────────────────────────────
var w = new Wishlist();
Check("empty: no next", w.Next() ?? "null", "null");
Check("set keeps distinct non-blank", w.Set(A("""{"terms":["aphex twin"," ","Aphex Twin","boards of canada"]}""")), 2);
Check("turn 1", w.Next(), "aphex twin");
Check("turn 2", w.Next(), "boards of canada");
Check("turn 3 wraps", w.Next(), "aphex twin");
Check("shrink keeps a valid turn", w.Set(A("""{"terms":["one"]}""")), 1);
Check("after shrink", w.Next(), "one");
Check("not a list", Refused(() => w.Set(A("""{"terms":"x"}"""))), "Missing list argument \"terms\".");
Check("not text", Refused(() => w.Set(A("""{"terms":[1]}"""))), "Every wishlist term must be text.");
Check("too long", Refused(() => w.Set(A($$"""{"terms":["{{new string('x', 101)}}"]}"""))), "A wishlist term is too long.");
var fifty1 = string.Join(",", Enumerable.Range(0, 51).Select(i => $"\"t{i}\""));
Check("too many", Refused(() => w.Set(A($$"""{"terms":[{{fifty1}}]}"""))), "The wishlist holds at most 50 searches.");
Check("a refused list leaves the old one", w.Next(), "one");
Check("cleared", w.Set(A("""{"terms":[]}""")), 0);
Check("cleared: no next", w.Next() ?? "null", "null");
Check("interval: server's", Wishlist.Interval(720).TotalSeconds, 720);
Check("interval: floor", Wishlist.Interval(5).TotalSeconds, 60);
Check("interval: unknown", Wishlist.Interval(null).TotalSeconds, 720);
Check("interval: zero", Wishlist.Interval(0).TotalSeconds, 720);

Console.WriteLine(fails == 0 ? "all passed" : $"{fails} failed");
return fails;
