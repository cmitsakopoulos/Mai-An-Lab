using System.Text.RegularExpressions;

namespace MaiAn.SoulseekEngine;

/// <summary>
/// Where a peer's file may land: <c>Album folder/Track.flac</c>, from the
/// last two segments of its virtual path only. The peer chooses the name,
/// so it is hostile: separators, <c>..</c>, drive letters, control and
/// reserved characters go, so do invisible format characters (a right-to-left
/// override would make <c>evil‮calf.mp3</c> read as another name), and
/// each segment is length-capped without splitting a character. The same
/// rules as Mai-An's <c>SoulseekFile.safeRelativePath</c>
/// (lib/soulseek/soulseek_models.dart); keep them in step.
/// </summary>
static partial class SafePath
{
    [GeneratedRegex(@"[\x00-\x1F\x7F<>:""/\\|?*]")]
    private static partial Regex Reserved();

    [GeneratedRegex(@"\p{Cf}")]
    private static partial Regex Format();

    [GeneratedRegex(@"^\.+")]
    private static partial Regex LeadingDots();

    [GeneratedRegex(@"[. ]+$")]
    private static partial Regex TrailingDotsSpaces();

    /// <summary>(folder or null, file name), or null when nothing usable is left.</summary>
    public static (string? Dir, string Name)? Of(string remoteFilename)
    {
        var segs = remoteFilename
            .Split('\\', '/')
            .Where(s => s.Length > 0)
            .ToArray();
        if (segs.Length == 0) return null;
        var name = Segment(segs[^1]);
        if (name == null) return null;
        var dir = segs.Length >= 2 ? Segment(segs[^2]) : null;
        return (dir, name);
    }

    static string? Segment(string s)
    {
        var o = Format().Replace(Reserved().Replace(s, "_"), "").Trim();
        o = LeadingDots().Replace(o, "");
        o = TrailingDotsSpaces().Replace(o, "");
        if (o.Length > 120)
        {
            var dot = o.LastIndexOf('.');
            var ext = dot > 0 && o.Length - dot <= 8 ? o[dot..] : "";
            var keep = 120 - ext.Length;
            if (char.IsHighSurrogate(o[keep - 1])) keep--; // not half a character
            o = o[..keep] + ext;
        }
        return o.Length == 0 ? null : o;
    }
}
