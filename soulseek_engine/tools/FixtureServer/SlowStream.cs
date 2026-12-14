// A fixture peer's slow file, so a download can be caught moving.

/// <summary>A file read slowly (64 KB every 50 ms), so a download can be caught moving.</summary>
sealed class SlowStream(string path) : Stream
{
    readonly FileStream _f = System.IO.File.OpenRead(path);
    public override bool CanRead => true;
    public override bool CanSeek => _f.CanSeek;
    public override bool CanWrite => false;
    public override long Length => _f.Length;
    public override long Position { get => _f.Position; set => _f.Position = value; }
    public override void Flush() { }
    public override int Read(byte[] buffer, int offset, int count)
    {
        Thread.Sleep(50);
        return _f.Read(buffer, offset, Math.Min(count, 64 * 1024));
    }
    public override async Task<int> ReadAsync(byte[] buffer, int offset, int count, CancellationToken ct)
    {
        await Task.Delay(50, ct);
        return await _f.ReadAsync(buffer.AsMemory(offset, Math.Min(count, 64 * 1024)), ct);
    }
    public override async ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken ct = default)
    {
        await Task.Delay(50, ct);
        return await _f.ReadAsync(buffer[..Math.Min(buffer.Length, 64 * 1024)], ct);
    }
    public override long Seek(long offset, SeekOrigin origin) => _f.Seek(offset, origin);
    public override void SetLength(long value) => throw new NotSupportedException();
    public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
    protected override void Dispose(bool disposing)
    {
        if (disposing) _f.Dispose();
        base.Dispose(disposing);
    }
}
