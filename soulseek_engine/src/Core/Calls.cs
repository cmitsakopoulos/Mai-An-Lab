using System.Text;
using System.Text.Json;

namespace MaiAn.SoulseekEngine;

/// <summary>
/// API version 2's general call (SOULSEEK_ENGINE_CONTRACT.md §6): a method
/// name and a JSON object in, a JSON object out, or <c>{"error": "why"}</c>.
/// Pure, so tools/CallsTest runs it on the Mac.
/// </summary>
static class Calls
{
    /// <summary>The largest argsJson accepted, in UTF-8 bytes (one share chunk).</summary>
    public const int MaxArgsBytes = 64 * 1024;

    public delegate string Handler(JsonElement args);

    /// <summary>
    /// Runs <paramref name="method"/> from <paramref name="table"/>. Never
    /// throws: a bad name, bad JSON or a handler's exception becomes an
    /// error object. An <see cref="CallException"/>'s message reaches the
    /// user; any other exception's doesn't (it may carry internals).
    /// </summary>
    public static string Dispatch(
        IReadOnlyDictionary<string, Handler> table, string method, string argsJson,
        Action<string>? log = null)
    {
        if (!table.TryGetValue(method, out var handler)) return Error($"Unknown call: {Clip(method)}.");
        if (Encoding.UTF8.GetByteCount(argsJson) > MaxArgsBytes) return Error("The call's arguments are too large.");
        JsonDocument doc;
        try
        {
            doc = JsonDocument.Parse(argsJson.Length == 0 ? "{}" : argsJson);
        }
        catch (JsonException)
        {
            return Error("The call's arguments aren't JSON.");
        }
        using (doc)
        {
            if (doc.RootElement.ValueKind != JsonValueKind.Object) return Error("The call's arguments aren't a JSON object.");
            try
            {
                return handler(doc.RootElement);
            }
            catch (CallException e)
            {
                return Error(e.Message);
            }
            catch (Exception e)
            {
                log?.Invoke($"call {method}: {e}");
                return Error("The Soulseek engine couldn't do that.");
            }
        }
    }

    /// <summary><c>{"error": message}</c>.</summary>
    public static string Error(string message) => Write(w => w.WriteString("error", message));

    /// <summary><c>{}</c>: done, nothing to return.</summary>
    public const string Ok = "{}";

    /// <summary>A JSON object built by <paramref name="body"/> (which writes its members).</summary>
    public static string Write(Action<Utf8JsonWriter> body)
    {
        using var ms = new MemoryStream();
        using (var w = new Utf8JsonWriter(ms))
        {
            w.WriteStartObject();
            body(w);
            w.WriteEndObject();
        }
        return Encoding.UTF8.GetString(ms.ToArray());
    }

    // ── Reading arguments: a wrong type is the caller's mistake ──────────

    public static string Str(JsonElement args, string name, int maxLength = 1024)
    {
        if (!args.TryGetProperty(name, out var v) || v.ValueKind != JsonValueKind.String)
            throw new CallException($"Missing text argument \"{name}\".");
        var s = v.GetString()!;
        if (s.Length > maxLength) throw new CallException($"Argument \"{name}\" is too long.");
        return s;
    }

    public static long Num(JsonElement args, string name, long min, long max)
    {
        // TryGetInt64 throws on a non-number, which would hide the reason.
        if (!args.TryGetProperty(name, out var v) || v.ValueKind != JsonValueKind.Number || !v.TryGetInt64(out var n))
            throw new CallException($"Missing whole-number argument \"{name}\".");
        if (n < min || n > max) throw new CallException($"Argument \"{name}\" is out of range.");
        return n;
    }

    public static bool Bool(JsonElement args, string name)
    {
        if (!args.TryGetProperty(name, out var v) || v.ValueKind is not (JsonValueKind.True or JsonValueKind.False))
            throw new CallException($"Missing true/false argument \"{name}\".");
        return v.GetBoolean();
    }

    static string Clip(string s) => s.Length <= 64 ? s : s[..64] + "…";
}

/// <summary>A call refused for a reason the user may read.</summary>
sealed class CallException(string message) : Exception(message);
