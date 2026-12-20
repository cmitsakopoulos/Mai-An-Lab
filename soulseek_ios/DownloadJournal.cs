using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;
using Disk = System.IO.File;

namespace MaiAn.SoulseekEngine;

// Metadata lives in Application Support. Both the final path and the queue are
// relative to this installation, since an in-place update can move its container.
sealed class DownloadJournal(string directory, string music, string downloads)
{
    // Walk from the app-selected root before every open or publish. A peer
    // provides only a virtual name and cannot choose a local path.
    internal static void CheckPath(string root, string path)
    {
        root = Path.GetFullPath(root).TrimEnd('/');
        var relative = Path.GetRelativePath(root, path);
        if (relative == ".." || relative.StartsWith("../") || Path.IsPathRooted(relative))
            throw new IOException("Outside the selected folder.");
        var current = root;
        foreach (var component in relative.Split('/').Prepend(""))
        {
            current = Path.Combine(current, component);
            if (new FileInfo(current.TrimEnd('/')).LinkTarget != null) throw new IOException("Links cannot be transferred.");
        }
    }

    public static string Key(params string[] fields) =>
        Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(new JsonArray(
            fields.Select(s => (JsonNode?)JsonValue.Create(s)).ToArray()).ToJsonString())));

    public Entry Open(string peer, string filename, bool latin1, long size, bool audio, string? requestedTier = null)
    {
        if (size < 0 || SafePath.Of(filename) == null) throw new IOException("Invalid shared file.");
        var data = new JsonObject { ["username"] = peer, ["filename"] = filename, ["size"] = size,
            ["latin1Filename"] = latin1, ["music"] = audio };
        if (requestedTier != null) data["requestedTier"] = requestedTier;
        return EntryFor(data);
    }

    public string Root => directory;

    // A queued identity, exactly as it was confirmed.
    public Entry Reopen(JsonObject identity) => EntryFor(identity.DeepClone().AsObject());

    Entry EntryFor(JsonObject data)
    {
        var name = (string)data["filename"]!;
        var safe = SafePath.Of(name) ?? throw new IOException("Invalid queued filename.");
        var key = Key((string)data["username"]!, name, data["size"]!.ToJsonString(),
            data["latin1Filename"]!.ToJsonString(), data["music"]!.ToJsonString());
        var root = (bool)data["music"]! ? music : downloads;
        return new Entry(directory, key, root, Path.Combine("Soulseek", safe.Dir ?? "", safe.Name), data);
    }

    // Commit the entire consented selection before opening the first socket.
    // A crash during materialization replays only missing per-file receipts.
    string Pending => Path.Combine(directory, "selection.pending");

    public void Stage(IEnumerable<Entry> entries)
    {
        var files = new JsonArray(entries.Select(entry => entry.Identity).ToArray());
        RecoverSelection();
        System.IO.Directory.CreateDirectory(directory);
        var temp = Pending + ".new";
        CheckPath(directory, temp);
        using (var stream = new FileStream(temp, FileMode.Create, FileAccess.Write, FileShare.None))
        {
            stream.Write(Encoding.UTF8.GetBytes(files.ToJsonString()));
            stream.Flush(true);
        }
        Disk.Move(temp, Pending, true);
    }

    public void RecoverSelection()
    {
        CheckPath(directory, Pending);
        if (!Disk.Exists(Pending)) return;
        var files = JsonNode.Parse(Disk.ReadAllText(Pending))!.AsArray();
        foreach (var file in files)
        {
            var entry = EntryFor(file!.AsObject());
            if (!Disk.Exists(entry.Metadata)) entry.Prepare();
        }
        Disk.Delete(Pending);
    }

    public JsonArray List()
    {
        RecoverSelection();
        var rows = new JsonArray();
        if (!System.IO.Directory.Exists(directory)) return rows;
        foreach (var path in System.IO.Directory.EnumerateFiles(directory, "*.json"))
        {
            if (path == AlbumQueue.FileIn(directory)) continue;
            CheckPath(directory, path);
            var row = JsonNode.Parse(Disk.ReadAllText(path))!.AsObject();
            var entry = EntryFor(row);
            if (entry.Metadata != path) throw new IOException("Invalid download receipt.");
            var view = entry.View();
            view["key"] = Path.GetFileNameWithoutExtension(path);
            rows.Add((JsonNode)view);
        }
        return rows;
    }

    public sealed class Entry(string directory, string key, string root, string relative, JsonObject data)
    {
        public JsonNode Identity => data.DeepClone();
        public string Metadata => Path.Combine(directory, key + ".json");
        public string Partial => Path.Combine(directory, key + ".part");
        public long Size => (long)data["size"]!;
        public long Bytes => Disk.Exists(Partial) ? new FileInfo(Partial).Length : 0;

        public void Prepare()
        {
            CheckPath(directory, Metadata);
            CheckPath(directory, Partial);
            System.IO.Directory.CreateDirectory(directory);
            if (Disk.Exists(Metadata)) data = JsonNode.Parse(Disk.ReadAllText(Metadata))!.AsObject();
            else
            {
                // An uncommitted or discarded partial has no valid identity.
                Disk.Delete(Partial);
                Save();
            }
            if (Bytes > Size)
            {
                Fail("Saved partial was larger than the advertised file. Choose a fresh copy.");
                throw new InvalidDataException((string)data["failure"]!);
            }
        }

        void Save()
        {
            var tmp = Metadata + ".new";
            CheckPath(directory, tmp);
            using (var output = new FileStream(tmp, FileMode.Create, FileAccess.Write, FileShare.None))
            {
                output.Write(Encoding.UTF8.GetBytes(data.ToJsonString()));
                output.Flush(true);
            }
            Disk.Move(tmp, Metadata, true);
        }

        // Persist the destination before the atomic rename. A process death
        // between the rename and Dart's import must not request the file twice.
        public string Publish()
        {
            var path = Path.Combine(root, relative);
            CheckPath(root, path);
            System.IO.Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            if (Disk.Exists(path)) path = Path.Combine(Path.GetDirectoryName(path)!,
                $"{Path.GetFileNameWithoutExtension(path)}-{Guid.NewGuid():N}{Path.GetExtension(path)}");
            data["destination"] = Path.GetRelativePath(root, path);
            Save();
            Disk.Move(Partial, path);
            return path;
        }

        public JsonObject View(bool refresh = false)
        {
            // AlbumQueue holds a frozen peer identity, not the mutable
            // publication record. A snapshot must not prepare or alter files.
            if (refresh)
            {
                CheckPath(directory, Metadata);
                data = JsonNode.Parse(Disk.ReadAllText(Metadata))!.AsObject();
            }
            var row = data.DeepClone().AsObject();
            if (data["destination"] is JsonValue destination && !Disk.Exists(Partial))
            {
                var path = Path.Combine(root, destination.GetValue<string>());
                CheckPath(root, path);
                // Wire bytes belong to the peer offer. Stored bytes may describe
                // a smaller local encode. Legacy receipts have no stored size.
                var stored = (long?)data["storedBytes"] ?? Size;
                if (Disk.Exists(path) && new FileInfo(path).Length == stored) row["localPath"] = path;
            }
            row["bytes"] = row["localPath"] != null ? Size : Bytes;
            return row;
        }

        public void MarkImported(string path, string? published = null)
        {
            if (!Disk.Exists(Metadata)) return;
            data = JsonNode.Parse(Disk.ReadAllText(Metadata))!.AsObject();
            if (data["destination"] is not JsonValue destination || Disk.Exists(Partial)) return;
            var original = Path.Combine(root, destination.GetValue<string>());
            CheckPath(root, original);
            if (original != path) return;
            published ??= original;
            CheckPath(root, published);
            if (Path.GetDirectoryName(published) != Path.GetDirectoryName(original))
                throw new IOException("Converted audio left its download folder.");
            var stored = new FileInfo(published).Length;
            if (stored <= 0) throw new IOException("Empty published audio.");
            data["destination"] = Path.GetRelativePath(root, published);
            data["storedBytes"] = stored;
            data["imported"] = true;
            Save();
        }

        public void Fail(string message)
        {
            data["failure"] = message;
            Save();
            Disk.Delete(Partial);
        }

        public void Retry()
        {
            if (data.Remove("failure")) Save();
        }

        public void Discard()
        {
            // Delete intent first so a crash cannot resurrect a cancellation.
            if (Disk.Exists(Metadata)) Disk.Delete(Metadata);
            if (Disk.Exists(Partial)) Disk.Delete(Partial);
        }
    }
}

// Re-read up to 64 KiB before the checkpoint. A peer ignoring the seek or
// serving a changed boundary must never produce a spliced published file.
sealed class ResumeStream : Stream
{
    readonly FileStream file;
    readonly byte[] overlap;
    int checkedBytes;
    public ResumeStream(string path, long previous, long offset)
    {
        file = new FileStream(path, FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.Read);
        try
        {
            if (file.Length != previous) throw new IOException("Saved partial changed.");
            overlap = new byte[checked((int)(previous - offset))];
            file.Position = offset;
            file.ReadExactly(overlap);
        }
        catch { file.Dispose(); throw; }
    }
    public override long Position { get => file.Position - overlap.Length + checkedBytes; set => throw new NotSupportedException(); }
    public override bool CanRead => false;
    public override bool CanSeek => false;
    public override bool CanWrite => true;
    public override long Length => file.Length;
    public override void Flush() => file.Flush(true);
    public override void Write(byte[] buffer, int offset, int count) => Write(buffer.AsSpan(offset, count));
    public override void Write(ReadOnlySpan<byte> buffer)
    {
        var match = Math.Min(buffer.Length, overlap.Length - checkedBytes);
        if (!buffer[..match].SequenceEqual(overlap.AsSpan(checkedBytes, match)))
            throw new InvalidDataException("Peer returned different bytes at the saved offset.");
        checkedBytes += match;
        file.Write(buffer[match..]);
    }
    public override ValueTask WriteAsync(ReadOnlyMemory<byte> buffer, CancellationToken ct = default)
    {
        ct.ThrowIfCancellationRequested();
        Write(buffer.Span);
        return ValueTask.CompletedTask;
    }
    public override int Read(byte[] buffer, int offset, int count) => throw new NotSupportedException();
    public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
    public override void SetLength(long length) => throw new NotSupportedException();
    protected override void Dispose(bool disposing) { if (disposing) file.Dispose(); base.Dispose(disposing); }
}
