// Checks API version 2's call dispatch (src/Calls.cs) on the Mac:
//   dotnet run --project tools/CallsTest   (exit code = failures)

using System.Text.Json;
using MaiAn.SoulseekEngine;

int fails = 0;
void Check(string name, string got, string want)
{
    var ok = got == want;
    Console.WriteLine($"{(ok ? "ok  " : "FAIL")} {name}: {got}{(ok ? "" : $"  (want {want})")}");
    if (!ok) fails++;
}

var table = new Dictionary<string, Calls.Handler>
{
    ["echo"] = a => Calls.Write(w => w.WriteString("text", Calls.Str(a, "text", 8))),
    ["slots"] = a => Calls.Write(w => w.WriteNumber("n", Calls.Num(a, "n", 1, 10))),
    ["flag"] = a => Calls.Write(w => w.WriteBoolean("on", Calls.Bool(a, "on"))),
    ["ok"] = _ => Calls.Ok,
    ["boom"] = _ => throw new InvalidOperationException("secret internals"),
};
var logged = new List<string>();
string D(string m, string a) => Calls.Dispatch(table, m, a, logged.Add);
string Err(string json) => JsonDocument.Parse(json).RootElement.TryGetProperty("error", out var v) ? v.GetString()! : json;

Check("echo", D("echo", """{"text":"hi"}"""), """{"text":"hi"}""");
Check("empty args are {}", D("ok", ""), "{}");
Check("unknown method", Err(D("nope", "{}")), "Unknown call: nope.");
Check("long unknown name clipped", D(new string('x', 100), "{}").Length < 120 ? "short" : "long", "short");
Check("not JSON", Err(D("ok", "{")), "The call's arguments aren't JSON.");
Check("not an object", Err(D("ok", "[1]")), "The call's arguments aren't a JSON object.");
Check("missing arg", Err(D("echo", "{}")), "Missing text argument \"text\".");
Check("wrong type", Err(D("echo", """{"text":3}""")), "Missing text argument \"text\".");
Check("too long", Err(D("echo", """{"text":"123456789"}""")), "Argument \"text\" is too long.");
Check("number in range", D("slots", """{"n":3}"""), """{"n":3}""");
Check("number out of range", Err(D("slots", """{"n":11}""")), "Argument \"n\" is out of range.");
Check("fraction refused", Err(D("slots", """{"n":2.5}""")), "Missing whole-number argument \"n\".");
Check("number as string refused", Err(D("slots", """{"n":"3"}""")), "Missing whole-number argument \"n\".");
Check("number as null refused", Err(D("slots", """{"n":null}""")), "Missing whole-number argument \"n\".");
Check("bool", D("flag", """{"on":false}"""), """{"on":false}""");
Check("bool as string refused", Err(D("flag", """{"on":"true"}""")), "Missing true/false argument \"on\".");
Check("handler crash hides internals", Err(D("boom", "{}")), "The Soulseek engine couldn't do that.");
Check("crash logged", logged.Count == 1 && logged[0].Contains("secret internals") ? "yes" : "no", "yes");
var big = JsonSerializer.Serialize(new { text = new string('a', Calls.MaxArgsBytes) });
Check("oversized args", Err(D("echo", big)), "The call's arguments are too large.");
// The error strings Mai-An parses must round-trip as JSON.
var e = JsonDocument.Parse(D("echo", "{}")).RootElement.GetProperty("error").GetString();
Check("error parses", e!, "Missing text argument \"text\".");
return fails;
