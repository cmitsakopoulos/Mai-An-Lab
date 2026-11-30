using Android.Content;
using Android.Provider;
using Android.Webkit;
using Uri = Android.Net.Uri;

namespace MaiAn.SoulseekEngine;

/// <summary>
/// Where a download is written: <c>Music/Soulseek/&lt;folder&gt;/&lt;file&gt;</c>
/// in shared storage, through MediaStore. Mai-An's library scans Music, so
/// the file shows up there, and the engine needs no storage permission for
/// files it adds itself. The entry stays pending (hidden from other apps)
/// until <see cref="Complete"/>; a failed or cancelled one is deleted.
/// </summary>
sealed class MusicSink
{
    public const string Folder = "Music/Soulseek";

    readonly ContentResolver _resolver;
    readonly Uri _uri;
    int _done;

    MusicSink(ContentResolver resolver, Uri uri)
    {
        _resolver = resolver;
        _uri = uri;
    }

    /// <summary>A pending entry for the peer's file, or null and why not.</summary>
    public static MusicSink? Create(Context ctx, string remoteFilename, out string? why)
    {
        why = null;
        if (SafePath.Of(remoteFilename) is not var (dir, name))
        {
            why = "The file's name has nothing Mai-An can save it as.";
            return null;
        }
        var dot = name.LastIndexOf('.');
        var ext = dot > 0 ? name[(dot + 1)..].ToLowerInvariant() : "";
        var mime = MimeTypeMap.Singleton?.GetMimeTypeFromExtension(ext);
        if (mime == null || !mime.StartsWith("audio/"))
        {
            why = "Only audio files can be downloaded.";
            return null;
        }
        var values = new ContentValues();
        values.Put(MediaStore.IMediaColumns.DisplayName, name);
        values.Put(MediaStore.IMediaColumns.MimeType, mime);
        values.Put(MediaStore.IMediaColumns.RelativePath, dir == null ? Folder : $"{Folder}/{dir}");
        values.Put(MediaStore.IMediaColumns.IsPending, 1);
        var resolver = ctx.ContentResolver!;
        var collection = MediaStore.Audio.Media.GetContentUri(MediaStore.VolumeExternalPrimary)!;
        var uri = resolver.Insert(collection, values);
        if (uri == null)
        {
            why = "Couldn't create the file in Music/Soulseek.";
            return null;
        }
        return new MusicSink(resolver, uri);
    }

    /// <summary>The stream Soulseek.NET writes into (it closes it).</summary>
    public Task<Stream> Open() =>
        Task.FromResult(_resolver.OpenOutputStream(_uri, "w")
            ?? throw new IOException("Couldn't open the file for writing."));

    /// <summary>Publishes the file; returns its path, as Mai-An's library sees it.</summary>
    public string? Complete()
    {
        if (Interlocked.Exchange(ref _done, 1) != 0) return null;
        var values = new ContentValues();
        values.Put(MediaStore.IMediaColumns.IsPending, 0);
        _resolver.Update(_uri, values, null, null);
        return PathOf();
    }

    /// <summary>Removes a download that didn't finish. Safe to call twice.</summary>
    public void Discard()
    {
        if (Interlocked.Exchange(ref _done, 1) != 0) return;
        try { _resolver.Delete(_uri, null, null); }
        catch (Exception e) { Log.Warn($"discard {_uri}: {e.Message}"); }
    }

    string? PathOf()
    {
#pragma warning disable CA1422 // DATA is deprecated, but it's still the real path, which Mai-An needs.
        string[] cols = { MediaStore.IMediaColumns.Data };
#pragma warning restore CA1422
        using var c = _resolver.Query(_uri, cols, null, null, null);
        return c != null && c.MoveToFirst() ? c.GetString(0) : null;
    }
}
