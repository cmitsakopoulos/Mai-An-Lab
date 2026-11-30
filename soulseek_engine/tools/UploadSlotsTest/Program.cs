// Checks the upload queue (src/UploadSlots.cs) on the Mac:
//   dotnet run --project tools/UploadSlotsTest   (exit code = failures)

using MaiAn.SoulseekEngine;

int fails = 0;
void Check(string name, bool ok, string detail = "")
{
    Console.WriteLine($"{(ok ? "ok  " : "FAIL")} {name}{(detail.Length > 0 ? ": " + detail : "")}");
    if (!ok) fails++;
}
async Task Settle() { for (var i = 0; i < 5; i++) await Task.Yield(); await Task.Delay(10); }

var none = CancellationToken.None;
var s = new UploadSlots(2);
var a = s.Wait("ann", "a", false, none);
var b = s.Wait("bob", "b", false, none);
var c = s.Wait("cat", "c", false, none);
await Settle();
Check("two slots: the first two start", a.IsCompleted && b.IsCompleted && !c.IsCompleted);
Check("one waits", s.QueueLength == 1 && s.PlaceOf("cat", "c") == 1 && !s.HasFreeSlot);

var p = s.Wait("vip", "p", true, none);
var d = s.Wait("dan", "d", false, none);
var p2 = s.Wait("vip2", "p2", true, none);
Check("privileged jump the line, in their own order",
    s.PlaceOf("vip", "p") == 1 && s.PlaceOf("vip2", "p2") == 2 && s.PlaceOf("cat", "c") == 3 && s.PlaceOf("dan", "d") == 4);

s.Release();
await Settle();
Check("a release starts the first privileged", p.IsCompleted && !p2.IsCompleted && !c.IsCompleted);

using var cts = new CancellationTokenSource();
var e = s.Wait("eve", "e", false, cts.Token);
cts.Cancel();
await Settle();
Check("cancelling leaves the line", e.IsCanceled && s.PlaceOf("eve", "e") == null && s.QueueLength == 3);

s.SetLimit(4);
await Settle();
Check("raising the limit starts the next ones", p2.IsCompleted && c.IsCompleted && !d.IsCompleted && s.Running == 4);

s.SetLimit(1);
s.Release(); s.Release(); s.Release();
await Settle();
Check("lowering it lets running ones finish first", !d.IsCompleted && s.Running == 1);
s.Release();
await Settle();
Check("then the line moves again", d.IsCompleted && s.Running == 1 && s.QueueLength == 0);
s.Release(); s.Release();
Check("extra releases never go below zero", s.Running == 0 && s.HasFreeSlot);
Check("limit is at least 1", new UploadSlots(0).Limit == 1);

// Many at once from many threads: never more than the limit running.
var q = new UploadSlots(3);
int moving = 0, peak = 0;
var all = Enumerable.Range(0, 200).Select(i => Task.Run(async () =>
{
    await q.Wait($"u{i}", "f", i % 7 == 0, none);
    var now = Interlocked.Increment(ref moving);
    int seen;
    while ((seen = Volatile.Read(ref peak)) < now && Interlocked.CompareExchange(ref peak, now, seen) != seen) { }
    await Task.Delay(1);
    Interlocked.Decrement(ref moving);
    q.Release();
})).ToArray();
await Task.WhenAll(all);
Check("200 concurrent: never over the limit", peak <= 3, $"peak {peak}");
Check("and all finish", q.Running == 0 && q.QueueLength == 0);
return fails;
