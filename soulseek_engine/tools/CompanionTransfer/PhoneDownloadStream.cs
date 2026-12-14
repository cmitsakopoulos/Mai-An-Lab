using System.Collections.Concurrent;
using System.Text.Json;

namespace MaiAn.SoulseekEngine;

/// The controller acknowledges each chunk after writing it to its partial file.
/// At most one 128 KiB chunk per active download can be in flight.
sealed class PhoneDownloadStream : Stream
{
    readonly byte[] buffer = new byte[128 * 1024];
    readonly int id;
    readonly long size;
    readonly Action<object> send;
    readonly CancellationToken stop;
    readonly object gate = new();
    TaskCompletionSource? waiting;
    long sent, position;
    int buffered;

    public PhoneDownloadStream(int id, long size, Action<object> send, CancellationToken stop)
    {
        this.id = id;
        this.size = size;
        this.send = send;
        this.stop = stop;
    }

    public void Acknowledge(long offset)
    {
        lock (gate)
            if (offset == sent) waiting?.TrySetResult();
    }

    public override async ValueTask WriteAsync(ReadOnlyMemory<byte> bytes, CancellationToken ct = default)
    {
        if (bytes.Length > size - position) throw new IOException("Peer sent more bytes than offered.");
        while (bytes.Length > 0)
        {
            int count = Math.Min(buffer.Length - buffered, bytes.Length);
            bytes[..count].CopyTo(buffer.AsMemory(buffered));
            bytes = bytes[count..];
            buffered += count;
            position += count;
            if (buffered == buffer.Length) await FlushAsync(ct);
        }
    }

    public override async Task FlushAsync(CancellationToken ct)
    {
        if (buffered == 0) return;
        using var cancelled = CancellationTokenSource.CreateLinkedTokenSource(ct, stop);
        var ack = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var offset = position - buffered;
        lock (gate) { waiting = ack; sent = position; }
        send(new { kind = "fileChunk", id, offset, data = Convert.ToBase64String(buffer, 0, buffered) });
        await ack.Task.WaitAsync(TimeSpan.FromMinutes(1), cancelled.Token);
        lock (gate) waiting = null;
        buffered = 0;
    }

    public override Task WriteAsync(byte[] bytes, int offset, int count, CancellationToken ct) =>
        WriteAsync(bytes.AsMemory(offset, count), ct).AsTask();
    public override void Write(byte[] bytes, int offset, int count) => WriteAsync(bytes, offset, count, stop).GetAwaiter().GetResult();
    public override void Flush() => FlushAsync(stop).GetAwaiter().GetResult();
    public override long Position { get => position; set => throw new NotSupportedException(); }
    public override long Length => position;
    public override bool CanRead => false;
    public override bool CanWrite => true;
    public override bool CanSeek => false;
    public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
    public override int Read(byte[] bytes, int offset, int count) => throw new NotSupportedException();
    public override void SetLength(long len) => throw new NotSupportedException();
}

sealed class PhoneDownloads(Action<object> send)
{
    readonly ConcurrentDictionary<int, PhoneDownloadStream> streams = new();

    // Keeping acknowledgements on the existing authenticated download command
    // also works with a controller already running on the Mac.
    public bool HandleAcknowledgement(int id, JsonElement args)
    {
        if (!args.TryGetProperty("received", out var received)) return false;
        if (streams.TryGetValue(id, out var stream)) stream.Acknowledge(received.GetInt64());
        return true;
    }

    public async Task Receive(Soulseek.SoulseekClient client, string peer, string name, long size,
        int id, JsonElement request, CancellationToken ct)
    {
        if (!request.TryGetProperty("fileStream", out var version) || version.GetInt32() != 1)
            throw new IOException("Update the iPhone preview to transfer files.");
        using var output = new PhoneDownloadStream(id, size, send, ct);
        if (!streams.TryAdd(id, output)) throw new IOException("Duplicate file transfer.");
        try
        {
            var t = await client.DownloadAsync(peer, name, () => Task.FromResult<Stream>(output), size: size,
                options: new Soulseek.TransferOptions(disposeOutputStreamOnCompletion: false),
                cancellationToken: ct);
            await output.FlushAsync(ct);
            ct.ThrowIfCancellationRequested();
            if (t.BytesTransferred != size || output.Length != size) throw new IOException("Incomplete file.");
            send(new { kind = "fileEnd", id, size });
        }
        finally { streams.TryRemove(id, out _); }
    }
}
