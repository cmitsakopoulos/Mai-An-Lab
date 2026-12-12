using System.Text.Json;

namespace MaiAn.SoulseekEngine;

/// <summary>
/// M4's pure parts (SOULSEEK_M3_M4_PLAN.md): checking what Mai-An sends for
/// chat, the wishlist's terms and turn order, and the room list Mai-An
/// shows. No Soulseek.NET or Android here, so tools/ChatTest runs it on
/// the Mac.
/// </summary>
static class Chat
{
    /// <summary>A private or room message, in UTF-8 bytes (Soulfind's limit).</summary>
    public const int MaxMessageBytes = 2048;

    /// <summary>A message passed on to Mai-An, in characters.</summary>
    public const int MaxMessageLength = 2048;

    /// <summary>Soulseek usernames and room names are short; longer is a mistake.</summary>
    public const int MaxNameLength = 64;

    /// <summary>Rooms in one list: the official server has thousands, most nearly empty.</summary>
    public const int MaxRooms = 300;

    /// <summary>Usernames returned when joining a room.</summary>
    public const int MaxRoomUsers = 500;

    // The protocol sends an unsigned balance in seconds; Soulseek.NET reads it as an int.
    public static int PrivilegeDays(int wireSeconds) =>
        (int)Math.Ceiling(TimeSpan.FromSeconds(unchecked((uint)wireSeconds)).TotalDays);

    /// <summary>
    /// The text of a message argument: not blank, at most
    /// <see cref="MaxMessageBytes"/>, one line. Servers drop a message with
    /// a line break without a word (Soulfind does), so it's refused here,
    /// where the user can be told.
    /// </summary>
    public static string Message(JsonElement args, string name = "message")
    {
        var s = Calls.Str(args, name, MaxMessageBytes).Trim();
        if (s.Length == 0) throw new CallException("The message is empty.");
        if (s.Any(char.IsControl))
            throw new CallException("Soulseek messages are one line, without special characters.");
        if (System.Text.Encoding.UTF8.GetByteCount(s) > MaxMessageBytes)
            throw new CallException("The message is too long for Soulseek.");
        return s;
    }

    /// <summary>A username or room name argument.</summary>
    public static string Name(JsonElement args, string name)
    {
        var s = Calls.Str(args, name, MaxNameLength).Trim();
        if (s.Length == 0 || s.Any(char.IsControl)) throw new CallException($"Argument \"{name}\" isn't a valid name.");
        return s;
    }

    /// <summary>
    /// The rooms Mai-An lists: biggest first, then by name, at most
    /// <see cref="MaxRooms"/>, without blank or overlong names.
    /// </summary>
    public static List<(string Name, int Users)> TopRooms(IEnumerable<(string Name, int Users)> rooms) =>
        rooms
            .Where(r => r.Name.Length is > 0 and <= MaxNameLength)
            .GroupBy(r => r.Name, StringComparer.Ordinal)
            .Select(g => g.MaxBy(r => r.Users))
            .OrderByDescending(r => r.Users)
            .ThenBy(r => r.Name, StringComparer.OrdinalIgnoreCase)
            .Take(MaxRooms)
            .ToList();
}

/// <summary>
/// The saved searches the engine runs while online, one every
/// <c>WishlistInterval</c> seconds (the server's pace, E5), taking turns.
/// Thread-safe: Mai-An replaces the list while the loop reads it.
/// </summary>
sealed class Wishlist
{
    public const int MaxTerms = 50;
    public const int MaxTermLength = 100;

    /// <summary>The fastest the engine searches, whatever the server says.</summary>
    public const int MinIntervalSeconds = 60;

    /// <summary>When the server hasn't said (the official one says 720).</summary>
    public const int DefaultIntervalSeconds = 720;

    readonly object _lock = new();
    string[] _terms = Array.Empty<string>();
    int _next;

    public int Count
    {
        get { lock (_lock) return _terms.Length; }
    }

    /// <summary>
    /// Replaces the list from <c>{"terms": [...]}</c>. Blank terms are
    /// skipped and repeats (ignoring case) kept once; anything else wrong
    /// refuses the whole list. Returns how many terms are kept.
    /// </summary>
    public int Set(JsonElement args)
    {
        if (!args.TryGetProperty("terms", out var list) || list.ValueKind != JsonValueKind.Array)
            throw new CallException("Missing list argument \"terms\".");
        var terms = new List<string>();
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var t in list.EnumerateArray())
        {
            if (t.ValueKind != JsonValueKind.String) throw new CallException("Every wishlist term must be text.");
            var s = t.GetString()!.Trim();
            if (s.Length == 0) continue;
            if (s.Length > MaxTermLength) throw new CallException("A wishlist term is too long.");
            if (s.Any(char.IsControl)) throw new CallException("A wishlist term has characters Soulseek can't send.");
            if (seen.Add(s)) terms.Add(s);
        }
        if (terms.Count > MaxTerms) throw new CallException($"The wishlist holds at most {MaxTerms} searches.");
        lock (_lock)
        {
            // Keep the turn where it was, so a change doesn't restart from the top.
            _terms = terms.ToArray();
            if (_next >= _terms.Length) _next = 0;
        }
        return terms.Count;
    }

    /// <summary>The next term in turn, or null when the list is empty.</summary>
    public string? Next()
    {
        lock (_lock)
        {
            if (_terms.Length == 0) return null;
            var t = _terms[_next];
            _next = (_next + 1) % _terms.Length;
            return t;
        }
    }

    /// <summary>The wait between two searches: the server's, but never under a minute.</summary>
    public static TimeSpan Interval(int? serverSeconds) =>
        TimeSpan.FromSeconds(Math.Max(serverSeconds is int s && s > 0 ? s : DefaultIntervalSeconds, MinIntervalSeconds));
}
