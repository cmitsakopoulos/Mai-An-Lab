using System.Security.Cryptography;
using System.Text;

namespace MaiAn.SoulseekEngine;

/// <summary>
/// The host's sink, instead of MediaStore: <c>&lt;root&gt;/&lt;folder&gt;/&lt;file&gt;</c>
/// with the folder and file from <see cref="SafePath"/> (the phone's
/// <c>Music/Soulseek/&lt;folder&gt;/&lt;file&gt;</c> rule, rooted where the
/// Companion says). Same life cycle as the phone's: nothing on disk until
/// the peer starts sending, a hidden <c>.maian-*.part</c> file until
/// <see cref="Complete"/>, which renames it into place without ever
/// overwriting (a taken name gets " (1)", " (2)"… like MediaStore), and
/// <see cref="Discard"/> deletes it (and the folder, if it made it and it
/// is empty).
/// </summary>
sealed class FileSink : IDownloadSink
{
    /// <summary>Longest file name written, in UTF-8 bytes (filesystems allow 255).</summary>
    public const int MaxNameBytes = 240;

    readonly string _root;
    readonly string _folder;
    readonly string _name;
    readonly object _lock = new();
    string? _temp;
    bool _madeFolder;
    bool _done;

    FileSink(string root, string folder, string name)
    {
        _root = root;
        _folder = folder;
        _name = name;
    }

    /// <summary>A sink for the peer's file under <paramref name="root"/>, or null and why not. Writes nothing yet.</summary>
    public static FileSink? Create(string root, string remoteFilename, Func<string, bool> isAudioName, out string? why)
    {
        why = null;
        if (SafePath.Of(remoteFilename) is not var (dir, name))
        {
            why = "The file's name has nothing Mai-An can save it as.";
            return null;
        }
        if (!isAudioName(name))
        {
            why = "Only audio files can be downloaded.";
            return null;
        }
        dir = dir == null ? null : FitName(dir);
        name = FitName(name);
        var full = Path.GetFullPath(root);
        var folder = dir == null ? full : Path.Combine(full, dir);
        // SafePath leaves no separators or leading dots; this is the belt to its braces.
        if (!Path.GetFullPath(Path.Combine(folder, name)).StartsWith(full.TrimEnd('/') + "/", StringComparison.Ordinal))
        {
            why = "The file's name has nothing Mai-An can save it as.";
            return null;
        }
        return new FileSink(full, folder, name);
    }

    /// <summary>
    /// A name cut to <see cref="MaxNameBytes"/> UTF-8 bytes, keeping its
    /// extension and whole characters. (SafePath caps characters, not
    /// bytes, and 120 characters of CJK are 360 bytes.)
    /// </summary>
    public static string FitName(string name)
    {
        if (Encoding.UTF8.GetByteCount(name) <= MaxNameBytes) return name;
        var dot = name.LastIndexOf('.');
        var ext = dot > 0 && name.Length - dot <= 8 ? name[dot..] : "";
        var stem = name[..^ext.Length];
        var budget = MaxNameBytes - Encoding.UTF8.GetByteCount(ext);
        var sb = new StringBuilder();
        var used = 0;
        foreach (var rune in stem.EnumerateRunes())
        {
            var n = rune.Utf8SequenceLength;
            if (used + n > budget) break;
            sb.Append(rune.ToString());
            used += n;
        }
        return sb.ToString().TrimEnd(' ', '.') + ext;
    }

    public Task<Stream> Open()
    {
        lock (_lock)
        {
            if (_done) throw new OperationCanceledException("The download ended.");
            if (!Directory.Exists(_folder))
            {
                Directory.CreateDirectory(_folder);
                _madeFolder = true;
            }
            Stream stream;
            if (_temp == null)
            {
                _temp = Path.Combine(_folder, $".maian-{Convert.ToHexString(RandomNumberGenerator.GetBytes(8)).ToLowerInvariant()}.part");
                stream = new FileStream(_temp, FileMode.CreateNew, FileAccess.Write, FileShare.None);
            }
            else
            {
                // Opened again (the peer restarted the transfer): from the top.
                stream = new FileStream(_temp, FileMode.Truncate, FileAccess.Write, FileShare.None);
            }
            return Task.FromResult(stream);
        }
    }

    public string? Complete()
    {
        string? temp;
        lock (_lock)
        {
            if (_done) return null;
            _done = true;
            temp = _temp;
        }
        if (temp == null) return null;
        var dot = _name.LastIndexOf('.');
        var stem = dot > 0 ? _name[..dot] : _name;
        var ext = dot > 0 ? _name[dot..] : "";
        for (var n = 0; n < 1000; n++)
        {
            var target = Path.Combine(_folder, n == 0 ? _name : $"{stem} ({n}){ext}");
            if (File.Exists(target) || Directory.Exists(target)) continue;
            try
            {
                // Never overwrites: on Unix this is link + unlink, which fails if taken.
                File.Move(temp, target, overwrite: false);
                return target;
            }
            catch (IOException) when (File.Exists(target))
            {
                // Taken between the check and the move: try the next name.
            }
        }
        TryDelete(temp);
        throw new IOException("Couldn't find a free name for the file.");
    }

    public void Discard()
    {
        string? temp;
        bool madeFolder;
        lock (_lock)
        {
            if (_done) return;
            _done = true;
            temp = _temp;
            madeFolder = _madeFolder;
        }
        if (temp != null) TryDelete(temp);
        if (madeFolder && _folder != _root)
        {
            try
            {
                if (!Directory.EnumerateFileSystemEntries(_folder).Any()) Directory.Delete(_folder);
            }
            catch (Exception e) { Log.Warn($"discard folder: {e.Message}"); }
        }
    }

    static void TryDelete(string path)
    {
        try { File.Delete(path); }
        catch (Exception e) { Log.Warn($"discard {Path.GetFileName(path)}: {e.Message}"); }
    }
}
