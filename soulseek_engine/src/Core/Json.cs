using System.Text;
using System.Text.Json;
using Soulseek;

namespace MaiAn.SoulseekEngine;

/// <summary>
/// The contract's JSON (SOULSEEK_ENGINE_CONTRACT.md §5), written by hand so
/// trimming can't break it.
/// </summary>
static class Json
{
    /// <summary>
    /// The size of one callback. A process's binder buffer is 1 MB, and
    /// one-way calls in flight share half of it: chunks of 400 KB would
    /// fill it with two, and later callbacks would fail (results lost).
    /// </summary>
    public const int MaxBytes = 64 * 1024;

    /// <summary>
    /// Files sent from one peer's answer. Mai-An keeps 25,000 in all; one
    /// peer listing more than this is flooding, not sharing.
    /// </summary>
    public const int MaxFilesPerResponse = 5000;

    /// <summary>
    /// One response as one or more JSON objects, each under
    /// <see cref="MaxBytes"/>. A huge share is split, keeping the username.
    /// </summary>
    public static IEnumerable<string> Responses(SearchResponse r, Action<Utf8JsonWriter, Soulseek.File>? fileFields = null) =>
        Responses(r.Username, r.HasFreeUploadSlot, r.UploadSpeed, r.QueueLength,
            r.Files.Take(MaxFilesPerResponse).ToList(), extra: null, fileFields: fileFields);

    /// <summary>
    /// A response's files as JSON objects under <see cref="MaxBytes"/>,
    /// each with the peer's fields and <paramref name="extra"/>'s (an id
    /// or a wishlist term) written first.
    /// </summary>
    public static IEnumerable<string> Responses(
        string username, bool hasFreeUploadSlot, int uploadSpeed, long queueLength,
        IReadOnlyList<Soulseek.File> files, Action<Utf8JsonWriter>? extra,
        Action<Utf8JsonWriter, Soulseek.File>? fileFields = null)
    {
        var start = 0;
        do
        {
            using var ms = new MemoryStream();
            var end = start;
            using (var w = new Utf8JsonWriter(ms))
            {
                w.WriteStartObject();
                extra?.Invoke(w);
                w.WriteString("username", username);
                w.WriteBoolean("hasFreeUploadSlot", hasFreeUploadSlot);
                w.WriteNumber("uploadSpeed", uploadSpeed);
                w.WriteNumber("queueLength", queueLength);
                w.WriteStartArray("files");
                while (end < files.Count)
                {
                    w.Flush();
                    // Room for one more file of up to 1024 escaped characters.
                    if (end > start && ms.Length > MaxBytes - 8 * 1024) break;
                    WriteFile(w, files[end], fileFields);
                    end++;
                }
                w.WriteEndArray();
                w.WriteEndObject();
            }
            yield return Encoding.UTF8.GetString(ms.ToArray());
            start = end;
        } while (start < files.Count);
    }

    static void WriteFile(Utf8JsonWriter w, Soulseek.File f, Action<Utf8JsonWriter, Soulseek.File>? fileFields)
    {
        w.WriteStartObject();
        w.WriteString("filename", f.Filename);
        fileFields?.Invoke(w, f);
        w.WriteNumber("size", f.Size);
        NumberOrNull(w, "bitRate", f.BitRate);
        NumberOrNull(w, "bitDepth", f.BitDepth);
        NumberOrNull(w, "sampleRate", f.SampleRate);
        NumberOrNull(w, "length", f.Length);
        w.WriteBoolean("isVbr", f.IsVariableBitRate == true);
        w.WriteEndObject();
    }

    static void NumberOrNull(Utf8JsonWriter w, string name, int? v)
    {
        if (v is int i) w.WriteNumber(name, i);
        else w.WriteNull(name);
    }

    /// <summary>One transfer update (§5).</summary>
    public static string Transfer(
        string state, long bytes, int? queuePosition = null,
        string? message = null, string? localPath = null)
    {
        using var ms = new MemoryStream();
        using (var w = new Utf8JsonWriter(ms))
        {
            w.WriteStartObject();
            w.WriteString("state", state);
            w.WriteNumber("bytes", bytes);
            NumberOrNull(w, "queuePosition", queuePosition);
            w.WriteString("message", message);
            w.WriteString("localPath", localPath);
            w.WriteEndObject();
        }
        return Encoding.UTF8.GetString(ms.ToArray());
    }
}
