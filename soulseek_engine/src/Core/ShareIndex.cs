using System.Text.Json;

namespace MaiAn.SoulseekEngine;

/// <summary>
/// What the engine shares (M3, SOULSEEK_M3_M4_PLAN.md): the files Mai-An
/// listed from the user's share folder, in memory for one session only.
/// It answers searches and browses, and it is the security boundary for
/// uploads: a peer gets a file only when the name it asks for is exactly
/// one listed here, and the real path always comes from this list, never
/// from what the peer sent. Pure, so tools/ShareIndexTest runs it on the Mac.
/// </summary>
sealed class ShareIndex
{
    /// <summary>The root every virtual path starts with: <c>@@maian\</c>.</summary>
    public const string VirtualRoot = @"@@maian\";

    public const int MaxFiles = 100_000;
    public const int MaxVirtualPathLength = 1024;

    /// <summary>Files in one search answer.</summary>
    public const int MaxSearchResults = 100;

    public sealed record Entry(
        string VirtualPath, string RealPath, long Size,
        int? Length, int? BitRate, int? SampleRate, int? BitDepth)
    {
        /// <summary>The folder part, e.g. <c>@@maian\Artist\Album</c>.</summary>
        public string Folder => VirtualPath[..VirtualPath.LastIndexOf('\\')];
    }

    readonly Dictionary<string, Entry> _byPath;
    readonly Entry[] _entries;
    readonly string[] _lowerPaths;

    /// <summary>The share folder, as Mai-An named it ("" when empty).</summary>
    public string Root { get; }

    ShareIndex(string root, List<Entry> entries)
    {
        Root = root;
        _entries = entries.ToArray();
        _byPath = new Dictionary<string, Entry>(StringComparer.Ordinal);
        foreach (var e in _entries) _byPath[e.VirtualPath] = e;
        _lowerPaths = _entries.Select(e => e.VirtualPath.ToLowerInvariant()).ToArray();
    }

    public static readonly ShareIndex Empty = new("", new List<Entry>());

    public int FileCount => _entries.Length;
    public int FolderCount => _entries.Select(e => e.Folder).Distinct(StringComparer.Ordinal).Count();

    /// <summary>The upload boundary: exact, ordinal match, or null.</summary>
    public Entry? Lookup(string virtualPath) => _byPath.GetValueOrDefault(virtualPath);

    /// <summary>
    /// Files matching <paramref name="query"/>: every word must appear in
    /// the path, and no <c>-word</c> may (case-insensitive). Files with an
    /// excluded phrase are left out: the server requires it (P8).
    /// </summary>
    public List<Entry> Search(string query, IReadOnlyCollection<string> excludedPhrases, int max = MaxSearchResults)
    {
        var include = new List<string>();
        var exclude = new List<string>();
        foreach (var raw in query.ToLowerInvariant().Split(' ', StringSplitOptions.RemoveEmptyEntries))
        {
            if (raw.Length > 1 && raw[0] == '-') exclude.Add(raw[1..]);
            else if (raw != "-") include.Add(raw);
        }
        var results = new List<Entry>();
        if (include.Count == 0) return results; // exclusions alone would list everything
        var phrases = Lower(excludedPhrases);
        for (var i = 0; i < _entries.Length && results.Count < max; i++)
        {
            var p = _lowerPaths[i];
            if (include.All(p.Contains) && !exclude.Any(p.Contains) && !phrases.Any(p.Contains))
                results.Add(_entries[i]);
        }
        return results;
    }

    /// <summary>Every shared file but those with an excluded phrase, by folder.</summary>
    public IEnumerable<IGrouping<string, Entry>> Browse(IReadOnlyCollection<string> excludedPhrases)
    {
        var phrases = Lower(excludedPhrases);
        return _entries
            .Where((_, i) => !phrases.Any(_lowerPaths[i].Contains))
            .GroupBy(e => e.Folder, StringComparer.Ordinal);
    }

    /// <summary>One folder's files, for a peer's folder request; empty when unknown.</summary>
    public List<Entry> Folder(string folder, IReadOnlyCollection<string> excludedPhrases)
    {
        var phrases = Lower(excludedPhrases);
        return _entries
            .Where((e, i) => e.Folder == folder && !phrases.Any(_lowerPaths[i].Contains))
            .ToList();
    }

    static string[] Lower(IReadOnlyCollection<string> phrases) =>
        phrases.Where(p => p.Length > 0).Select(p => p.ToLowerInvariant()).ToArray();

    // ── Built from Mai-An's setShares parts ──────────────────────────────

    /// <summary>
    /// Collects one <c>setShares</c> sequence: part 0 (with the share
    /// folder's <c>root</c>) starts it, the last part commits it. Each part
    /// is checked as it arrives; one bad entry fails the whole sequence, so
    /// a half-listed share never goes live.
    /// </summary>
    public sealed class Builder
    {
        readonly List<Entry> _entries = new();
        readonly HashSet<string> _paths = new(StringComparer.Ordinal);
        string? _root;
        int _parts;
        int _next;

        /// <summary>
        /// Adds one part. Returns the finished index after the last part,
        /// else null. Throws <see cref="CallException"/> with the reason.
        /// </summary>
        public ShareIndex? Add(JsonElement args)
        {
            var part = (int)Calls.Num(args, "part", 0, 10_000);
            var parts = (int)Calls.Num(args, "parts", 1, 10_000);
            if (part == 0)
            {
                _entries.Clear();
                _paths.Clear();
                _root = RootOf(Calls.Str(args, "root", 4096));
                _parts = parts;
                _next = 0;
            }
            if (_root == null || part != _next || parts != _parts)
            {
                _root = null;
                throw new CallException("The share list arrived out of order. Rescan and try again.");
            }
            try
            {
                if (!args.TryGetProperty("files", out var files) || files.ValueKind != JsonValueKind.Array)
                    throw new CallException("Missing the share list's files.");
                foreach (var f in files.EnumerateArray()) AddFile(f);
            }
            catch
            {
                _root = null;
                throw;
            }
            _next++;
            if (_next < _parts) return null;
            var root = _root;
            _root = null;
            return new ShareIndex(root, new List<Entry>(_entries));
        }

        static string RootOf(string root)
        {
            if (!Path.IsPathRooted(root)) throw new CallException("The share folder isn't a full path.");
            var full = Path.GetFullPath(root);
            return full.EndsWith('/') ? full : full + "/";
        }

        void AddFile(JsonElement f)
        {
            if (f.ValueKind != JsonValueKind.Object) throw new CallException("A shared file isn't described properly.");
            if (_entries.Count >= MaxFiles) throw new CallException($"Mai-An can share at most {MaxFiles:N0} files.");
            var v = Calls.Str(f, "virtualPath", MaxVirtualPathLength);
            if (!ValidVirtualPath(v)) throw new CallException("A shared file has a name the network can't use.");
            if (!_paths.Add(v)) throw new CallException("Two shared files have the same name.");
            var real = Calls.Str(f, "path", 4096);
            // Defence in depth: Mai-An lists only the share folder, and the
            // engine holds it to that.
            if (!Path.IsPathRooted(real) || !Path.GetFullPath(real).StartsWith(_root!, StringComparison.Ordinal))
                throw new CallException("A shared file is outside the share folder.");
            _entries.Add(new Entry(v, Path.GetFullPath(real), Calls.Num(f, "size", 1, 4L << 30),
                Opt(f, "length"), Opt(f, "bitRate"), Opt(f, "sampleRate"), Opt(f, "bitDepth")));
        }

        static int? Opt(JsonElement f, string name) =>
            f.TryGetProperty(name, out var v) && v.TryGetInt32(out var n) && n >= 0 ? n : null;
    }

    /// <summary>
    /// <c>@@maian\folder\…\file</c>: at least one folder, no empty, <c>.</c>
    /// or <c>..</c> parts, no forward slashes or control characters.
    /// </summary>
    public static bool ValidVirtualPath(string v)
    {
        if (!v.StartsWith(VirtualRoot, StringComparison.Ordinal) || v.Length > MaxVirtualPathLength) return false;
        if (v.Any(c => char.IsControl(c) || c == '/')) return false;
        var parts = v[VirtualRoot.Length..].Split('\\');
        return parts.Length >= 2 && parts.All(p => p.Length > 0 && p != "." && p != "..");
    }
}
