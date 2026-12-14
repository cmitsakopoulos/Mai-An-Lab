using System.Text.Json.Nodes;
using Soulseek;

namespace MaiAn.SoulseekEngine;

// SessionChat is the same protocol implementation used by Android and CompanionLive.
sealed partial class Session(Action<string, string> emit)
{
    readonly MusicSink _platform = new();
    const int MaxFilenameLength = 1024, MaxUsernameLength = 64;
    readonly object _lock = new();
    SoulseekClient? _client;
    bool _online;
    readonly HashSet<string> _privileged = new(StringComparer.Ordinal);
    void EmitEvent(string type, string json) => emit(type, json);

    public void Attach(SoulseekClient client)
    {
        lock (_lock) _client = client;
        HookChatEvents(client); // queued private messages can arrive during login
    }

    public void Online(SoulseekClient client, Func<bool> foreground)
    {
        lock (_lock)
        {
            if (_client != client || _online) return;
            _online = true;
            StartChat(client, foreground);
        }
    }

    public void End()
    {
        lock (_lock)
        {
            _online = false;
            if (_client is {} client) UnhookChatEvents(client);
            _client = null;
        }
        StopChat();
    }

    public JsonNode? Call(string method, string args) =>
        JsonNode.Parse(Calls.Dispatch(ChatCalls.ToDictionary(), method, args));
}

// Shared handlers can log peer-supplied text. Keep it out of iPhone logs.
static class Log
{
    public static void Info(string _) { }
    public static void Warn(string _) { }
}

sealed class MusicSink
{
    public bool IsAudioName(string name) =>
        Path.GetExtension(name).ToLowerInvariant() is ".flac" or ".mp3" or ".wav" or ".m4a" or ".ogg" or ".opus" or ".aac";
}
