using System.Text.Json;
using System.Text;

namespace MaiAn.SoulseekEngine;

/// <summary>
/// API version 2 on the session: the methods Mai-An reaches through
/// <c>call</c>, and events out through <c>onEvent</c>
/// (SOULSEEK_ENGINE_CONTRACT.md §6). M3 and M4 add their methods to
/// <see cref="CallTable"/>.
/// </summary>
sealed partial class Session
{
    IReadOnlyDictionary<string, Calls.Handler>? _callTable;

    IReadOnlyDictionary<string, Calls.Handler> CallTable => _callTable ??= BuildCallTable();

    Dictionary<string, Calls.Handler> BuildCallTable()
    {
        var table = new Dictionary<string, Calls.Handler>
        {
            // What this engine answers, so Mai-An can tell a feature apart from a mismatch.
            ["methods"] = _ => Calls.Write(w =>
            {
                w.WriteStartArray("methods");
                foreach (var m in CallTable.Keys.Order(StringComparer.Ordinal)) w.WriteStringValue(m);
                w.WriteEndArray();
            }),
            // M3: sharing and uploads.
            ["setShares"] = SetShares,
            ["setUploadLimits"] = SetUploadLimits,
            ["cancelUpload"] = CancelUpload,
            ["storageAccess"] = StorageAccess,
            // Step 8: the client version sent at the next login.
            ["setClientVersion"] = SetClientVersion,
        };
        // M4: chat, rooms, wishlist, privileges, user info, browse.
        foreach (var (name, handler) in ChatCalls) table.Add(name, handler);
        return table;
    }

    string SetClientVersion(JsonElement args)
    {
        var v = Calls.Num(args, "version", long.MinValue, long.MaxValue);
        if (ServerConfig.ClientVersionProblem(v) is string why) throw new CallException(why);
        lock (_lock) _clientVersion = (int)v;
        return Calls.Ok;
    }

    /// <summary>One <c>call</c> from Mai-An. Never throws.</summary>
    public string Call(string method, string argsJson) =>
        Calls.Dispatch(CallTable, method, argsJson, Log.Warn);

    /// <summary>
    /// One event to Mai-An. Dropped (and logged) when Mai-An isn't attached,
    /// or when it is over the one-way size limit: the sender must split it.
    /// </summary>
    void EmitEvent(string type, string json)
    {
        if (Encoding.UTF8.GetByteCount(json) > Json.MaxBytes)
        {
            Log.Warn($"event {type}: {json.Length} chars is over the limit; dropped");
            return;
        }
        CallbackProxy? cb;
        lock (_lock) cb = _cb;
        cb?.OnEvent(type, json);
    }
}
