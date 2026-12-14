using Android.Content;
using Android.Content.PM;
using Android.Net;
using Android.OS;

namespace MaiAn.SoulseekEngine;

/// <summary>
/// The Android half of <see cref="IEnginePlatform"/>: the foreground
/// service, the VPN Network (<see cref="VpnGate"/>), MediaStore
/// (<see cref="MusicSink"/>) and the storage permission. Behaviour is the
/// engine's from before the O9 split, moved here unchanged.
/// </summary>
sealed class AndroidPlatform(Context ctx, Func<string?> enterForeground, Action leaveForeground) : IEnginePlatform
{
    public string? EnterForeground() => enterForeground();

    public void LeaveForeground() => leaveForeground();

    public INetworkGate? OpenGate(string networkId, bool needDns, Action<string> lost, out string? why) =>
        VpnGate.Open(ctx, networkId, needDns, lost, out why);

    public IDownloadSink? CreateSink(string remoteFilename, out string? why) =>
        MusicSink.Create(ctx, remoteFilename, out why);

    public string? StorageProblem(long size)
    {
        try
        {
#pragma warning disable CA1422 // Deprecated, but still the volume MediaStore writes Music/ to.
            var root = Android.OS.Environment.ExternalStorageDirectory?.AbsolutePath;
#pragma warning restore CA1422
            if (root != null && new StatFs(root).AvailableBytes - Session.KeepFreeBytes < size)
                return "Not enough free storage on the phone for this file.";
        }
        catch (Exception e)
        {
            Log.Warn($"free space: {e.Message}");
        }
        return null;
    }

    public bool IsAudioName(string remoteFilename) => MusicSink.IsAudioName(remoteFilename);

    /// <summary>Android's permission, whatever the root (the share folder is under Music).</summary>
    public bool CanReadShares(string root)
    {
        var permission = OperatingSystem.IsAndroidVersionAtLeast(33)
            ? Android.Manifest.Permission.ReadMediaAudio
            : Android.Manifest.Permission.ReadExternalStorage;
        return ctx.CheckSelfPermission(permission) == Permission.Granted;
    }

    public Stream OpenShared(ShareIndex shares, ShareIndex.Entry entry, long offset)
    {
        var real = new Java.IO.File(entry.RealPath);
        string canonical, root;
        try
        {
            canonical = real.CanonicalPath;
            root = new Java.IO.File(shares.Root).CanonicalPath.TrimEnd('/') + "/";
        }
        catch (Java.IO.IOException)
        {
            throw new UploadRefusedException("The file is no longer there.");
        }
        if (!canonical.StartsWith(root, StringComparison.Ordinal))
            throw new UploadRefusedException("The file is no longer in the shared folder.");
        if (!real.IsFile || real.Length() != entry.Size)
            throw new UploadRefusedException("The file changed since Mai-An listed it. Rescan the shared folder.");
        var stream = new FileStream(canonical, FileMode.Open, FileAccess.Read, FileShare.Read);
        if (offset > 0) stream.Seek(offset, SeekOrigin.Begin);
        return stream;
    }

    public string UserDescription => "Mai-An for Android";

    /// <summary>The process is bound to the VPN, so its lookups go through it.</summary>
    public bool ResolvesNames => true;
}

/// <summary>
/// Mai-An's callback binder, attached to the session: the session ends at
/// once when Mai-An's process dies (SOULSEEK_ENGINE_CONTRACT.md §4).
/// </summary>
sealed class AndroidCaller
{
    readonly Session _session;
    readonly object _lock = new();
    CallbackProxy? _cb;
    DeathWatch? _death;

    public AndroidCaller(Session session) => _session = session;

    /// <summary>Mai-An's callback; replaces any earlier one.</summary>
    public void Attach(IBinder binder)
    {
        var cb = new CallbackProxy(binder);
        lock (_lock)
        {
            _death?.Unlink();
            _cb = cb;
            _session.Attach(cb);
            _death = new DeathWatch(binder, () => OnMaiAnDied(cb));
        }
    }

    void OnMaiAnDied(CallbackProxy cb)
    {
        lock (_lock)
        {
            if (_cb != cb) return;
            _cb = null;
            _death = null;
        }
        _session.CallerDied(cb);
    }

    sealed class DeathWatch : Java.Lang.Object, IBinderDeathRecipient
    {
        readonly IBinder _binder;
        readonly Action _died;

        public DeathWatch(IBinder binder, Action died)
        {
            _binder = binder;
            _died = died;
            binder.LinkToDeath(this, 0);
        }

        public void BinderDied() => _died();

        public void Unlink()
        {
            try { _binder.UnlinkToDeath(this, 0); } catch (Exception) { }
        }
    }
}
