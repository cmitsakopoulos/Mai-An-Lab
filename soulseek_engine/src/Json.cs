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
    /// <summary>A binder transaction is capped at 1 MB; stay well under it.</summary>
    public const int MaxBytes = 400 * 1024;

    /// <summary>
    /// One response as one or more JSON objects, each under
    /// <see cref="MaxBytes"/>. A huge share is split, keeping the username.
    /// </summary>
    public static IEnumerable<string> Responses(SearchResponse r)
    {
        var files = r.Files.ToList();
        var start = 0;
        do
        {
            using var ms = new MemoryStream();
            var end = start;
            using (var w = new Utf8JsonWriter(ms))
            {
                w.WriteStartObject();
                w.WriteString("username", r.Username);
                w.WriteBoolean("hasFreeUploadSlot", r.HasFreeUploadSlot);
                w.WriteNumber("uploadSpeed", r.UploadSpeed);
                w.WriteNumber("queueLength", r.QueueLength);
                w.WriteStartArray("files");
                while (end < files.Count)
                {
                    w.Flush();
                    if (end > start && ms.Length > MaxBytes) break;
                    WriteFile(w, files[end]);
                    end++;
                }
                w.WriteEndArray();
                w.WriteEndObject();
            }
            yield return Encoding.UTF8.GetString(ms.ToArray());
            start = end;
        } while (start < files.Count);
    }

    static void WriteFile(Utf8JsonWriter w, Soulseek.File f)
    {
        w.WriteStartObject();
        w.WriteString("filename", f.Filename);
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
