namespace MaiAn.SoulseekEngine;

/// <summary>
/// The host's log: one line per entry on stderr (the Companion keeps it with
/// the job). stdout carries only the ready line. Never log passwords.
/// </summary>
static class Log
{
    static readonly object Gate = new();

    public static void Info(string m) => Write("I", m);
    public static void Warn(string m) => Write("W", m);
    public static void Error(string m) => Write("E", m);

    static void Write(string level, string m)
    {
        lock (Gate) Console.Error.WriteLine($"{DateTime.UtcNow:yyyy-MM-ddTHH:mm:ss.fffZ} {level} SoulseekEngine: {m}");
    }
}
