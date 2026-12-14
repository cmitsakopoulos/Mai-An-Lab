using System.Runtime.InteropServices;

namespace MaiAn.SoulseekEngine;

/// <summary>
/// The host half of <see cref="IEnginePlatform"/> (Linux and macOS): a
/// <see cref="FileSink"/> under the downloads root the Companion names, the
/// host's VPN check (<see cref="IHostVpn"/>, O3), and plain files for shares.
/// Nothing to keep alive: the Companion starts the process for one job and
/// it exits when the job's connection closes.
/// </summary>
sealed class HostPlatform(string downloadsRoot, IHostVpn vpn) : IEnginePlatform
{
    /// <summary>
    /// What the host saves: music files only (no playlists, MIDI or
    /// ringtones, which Android's MIME table also calls audio). The phone's
    /// search may list a file the host then refuses; the job says why.
    /// </summary>
    public static readonly IReadOnlySet<string> AudioExtensions = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
    {
        "3ga", "aac", "aif", "aifc", "aiff", "alac", "amr", "ape", "awb", "dff", "dsf", "flac",
        "m4a", "m4b", "mka", "mp2", "mp3", "mpc", "mpga", "oga", "ogg", "opus", "wav", "wma", "wv",
    };

    public string DownloadsRoot { get; } = Path.GetFullPath(downloadsRoot);

    public string? EnterForeground() => null;

    public void LeaveForeground() { }

    public INetworkGate? OpenGate(string networkId, bool needDns, Action<string> lost, out string? why) =>
        HostGate.Open(vpn, networkId, needDns, lost, out why);

    public IDownloadSink? CreateSink(string remoteFilename, out string? why) =>
        FileSink.Create(DownloadsRoot, remoteFilename, IsAudioName, out why);

    public string? StorageProblem(long size)
    {
        try
        {
            if (new DriveInfo(DownloadsRoot).AvailableFreeSpace - Session.KeepFreeBytes < size)
                return "Not enough free space on this computer for this file.";
        }
        catch (Exception e)
        {
            Log.Warn($"free space: {e.Message}");
        }
        return null;
    }

    public bool IsAudioName(string remoteFilename)
    {
        var cut = remoteFilename.LastIndexOfAny(new[] { '\\', '/' });
        var name = cut < 0 ? remoteFilename : remoteFilename[(cut + 1)..];
        var dot = name.LastIndexOf('.');
        if (dot <= 0 || name.Length - dot > 8) return false;
        return AudioExtensions.Contains(name[(dot + 1)..]);
    }

    public bool CanReadShares(string root)
    {
        if (root.Length == 0) return true; // nothing shared
        try
        {
            _ = Directory.EnumerateFileSystemEntries(root).FirstOrDefault();
            return true;
        }
        catch (Exception)
        {
            return false;
        }
    }

    public Stream OpenShared(ShareIndex shares, ShareIndex.Entry entry, long offset)
    {
        var canonical = RealPath(entry.RealPath);
        var rootReal = RealPath(shares.Root);
        if (canonical == null || rootReal == null)
            throw new UploadRefusedException("The file is no longer there.");
        var root = rootReal.TrimEnd('/') + "/";
        if (!canonical.StartsWith(root, StringComparison.Ordinal))
            throw new UploadRefusedException("The file is no longer in the shared folder.");
        var info = new FileInfo(canonical);
        if (!info.Exists || info.Length != entry.Size)
            throw new UploadRefusedException("The file changed since Mai-An listed it. Rescan the shared folder.");
        var stream = new FileStream(canonical, FileMode.Open, FileAccess.Read, FileShare.Read);
        if (offset > 0) stream.Seek(offset, SeekOrigin.Begin);
        return stream;
    }

    public string UserDescription => "Mai-An";

    /// <summary>Never: the system resolver isn't bound to the VPN. <c>connect</c> brings the checked address.</summary>
    public bool ResolvesNames => false;

    /// <summary>
    /// <paramref name="path"/> with every link resolved (libc <c>realpath</c>,
    /// on Linux and macOS alike), or null when it doesn't exist.
    /// </summary>
    public static string? RealPath(string path)
    {
        var p = realpath(path, IntPtr.Zero);
        if (p == IntPtr.Zero) return null;
        try { return Marshal.PtrToStringUTF8(p); }
        finally { free(p); }
    }

    [DllImport("libc", SetLastError = true)]
    static extern IntPtr realpath([MarshalAs(UnmanagedType.LPUTF8Str)] string path, IntPtr resolved);

    [DllImport("libc")]
    static extern void free(IntPtr p);
}
