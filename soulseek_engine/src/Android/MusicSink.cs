using Android.Content;
using Android.Provider;
using Android.Webkit;
using Uri = Android.Net.Uri;

namespace MaiAn.SoulseekEngine;

/// <summary>
/// Where a download is written: <c>Music/Soulseek/&lt;folder&gt;/&lt;file&gt;</c>
/// in shared storage, through MediaStore. Mai-An's library scans Music, so
/// the file shows up there, and the engine needs no storage permission for
/// files it adds itself. The entry is created only when the peer starts
/// sending (a download queued by the peer leaves nothing on the phone),
/// stays pending (hidden from other apps) until <see cref="Complete"/>, and
/// is deleted if the download fails or is cancelled.
/// </summary>
sealed class MusicSink : IDownloadSink
{
    public const string Folder = "Music/Soulseek";

    readonly ContentResolver _resolver;
    readonly ContentValues _values;
    readonly object _lock = new();
    Uri? _uri;
    bool _done;

    MusicSink(ContentResolver resolver, ContentValues values)
    {
        _resolver = resolver;
        _values = values;
    }

    /// <summary>The audio MIME type for a peer's file name, or null.</summary>
    static string? AudioMime(string name)
    {
        var dot = name.LastIndexOf('.');
        if (dot <= 0 || name.Length - dot > 8) return null;
        var ext = name[(dot + 1)..].ToLowerInvariant();
        var mime = MimeTypeMap.Singleton?.GetMimeTypeFromExtension(ext);
        return mime != null && mime.StartsWith("audio/") ? mime : null;
    }

    /// <summary>Can a file of this name be saved? (The search filter uses it too.)</summary>
    public static bool IsAudioName(string remoteFilename)
    {
        var cut = remoteFilename.LastIndexOfAny(new[] { '\\', '/' });
        return AudioMime(cut < 0 ? remoteFilename : remoteFilename[(cut + 1)..]) != null;
    }

    /// <summary>A sink for the peer's file, or null and why not. Writes nothing yet.</summary>
    public static MusicSink? Create(Context ctx, string remoteFilename, out string? why)
    {
        why = null;
        if (SafePath.Of(remoteFilename) is not var (dir, name))
        {
            why = "The file's name has nothing Mai-An can save it as.";
            return null;
        }
        if (AudioMime(name) is not string mime)
        {
            why = "Only audio files can be downloaded.";
            return null;
        }
        var values = new ContentValues();
        values.Put(MediaStore.IMediaColumns.DisplayName, name);
        values.Put(MediaStore.IMediaColumns.MimeType, mime);
        values.Put(MediaStore.IMediaColumns.RelativePath, dir == null ? Folder : $"{Folder}/{dir}");
        values.Put(MediaStore.IMediaColumns.IsPending, 1);
        return new MusicSink(ctx.ContentResolver!, values);
    }

    /// <summary>
    /// The stream Soulseek.NET writes into (it closes it). Called when the
    /// transfer starts, so this is where the pending entry is made.
    /// </summary>
    public Task<Stream> Open()
    {
        lock (_lock)
        {
            if (_done) throw new OperationCanceledException("The download ended.");
            if (_uri == null)
            {
                var collection = MediaStore.Audio.Media.GetContentUri(MediaStore.VolumeExternalPrimary)!;
                _uri = _resolver.Insert(collection, _values)
                    ?? throw new IOException("Couldn't create the file in Music/Soulseek.");
            }
            var output = _resolver.OpenOutputStream(_uri, "wt")
                ?? throw new IOException("Couldn't open the file for writing.");
            return Task.FromResult<Stream>(new CountingStream(output));
        }
    }

    /// <summary>Publishes the file; returns its path, as Mai-An's library sees it.</summary>
    public string? Complete()
    {
        Uri? uri;
        lock (_lock)
        {
            if (_done) return null;
            _done = true;
            uri = _uri;
        }
        if (uri == null) return null;
        var values = new ContentValues();
        values.Put(MediaStore.IMediaColumns.IsPending, 0);
        _resolver.Update(uri, values, null, null);
        return PathOf(uri);
    }

    /// <summary>Removes a download that didn't finish. Safe to call twice.</summary>
    public void Discard()
    {
        Uri? uri;
        lock (_lock)
        {
            if (_done) return;
            _done = true;
            uri = _uri;
        }
        if (uri == null) return;
        try { _resolver.Delete(uri, null, null); }
        catch (Exception e) { Log.Warn($"discard {uri}: {e.Message}"); }
    }

    string? PathOf(Uri uri)
    {
#pragma warning disable CA1422 // DATA is deprecated, but it's still the real path, which Mai-An needs.
        string[] cols = { MediaStore.IMediaColumns.Data };
#pragma warning restore CA1422
        using var c = _resolver.Query(uri, cols, null, null, null);
        return c != null && c.MoveToFirst() ? c.GetString(0) : null;
    }
}

/// <summary>
/// MediaStore's output stream can't tell its position, and Soulseek.NET
/// reads it when a download ends to check every byte arrived (without it,
/// every download failed on the phone with NotSupportedException). This
/// counts the bytes written and reports them as the position and length.
/// Write-only and forward-only, like the stream it wraps.
/// </summary>
sealed class CountingStream(Stream inner) : Stream
{
    long _written;

    public override bool CanRead => false;
    public override bool CanSeek => false;
    public override bool CanWrite => true;
    public override long Length => Interlocked.Read(ref _written);

    public override long Position
    {
        get => Interlocked.Read(ref _written);
        set => throw new NotSupportedException();
    }

    public override void Write(byte[] buffer, int offset, int count)
    {
        inner.Write(buffer, offset, count);
        Interlocked.Add(ref _written, count);
    }

    public override void Write(ReadOnlySpan<byte> buffer)
    {
        inner.Write(buffer);
        Interlocked.Add(ref _written, buffer.Length);
    }

    public override async Task WriteAsync(byte[] buffer, int offset, int count, CancellationToken ct)
    {
        await inner.WriteAsync(buffer.AsMemory(offset, count), ct).ConfigureAwait(false);
        Interlocked.Add(ref _written, count);
    }

    public override async ValueTask WriteAsync(ReadOnlyMemory<byte> buffer, CancellationToken ct = default)
    {
        await inner.WriteAsync(buffer, ct).ConfigureAwait(false);
        Interlocked.Add(ref _written, buffer.Length);
    }

    public override void Flush() => inner.Flush();
    public override Task FlushAsync(CancellationToken ct) => inner.FlushAsync(ct);
    public override int Read(byte[] buffer, int offset, int count) => throw new NotSupportedException();
    public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
    public override void SetLength(long value) => throw new NotSupportedException();

    protected override void Dispose(bool disposing)
    {
        if (disposing) inner.Dispose();
        base.Dispose(disposing);
    }

    public override async ValueTask DisposeAsync()
    {
        await inner.DisposeAsync().ConfigureAwait(false);
        await base.DisposeAsync().ConfigureAwait(false);
    }
}
