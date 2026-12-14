using System.Net;
using System.Net.Sockets;

namespace MaiAn.SoulseekEngine;

/// <summary>
/// The engine's contract version: API version 2 (SOULSEEK_ENGINE_CONTRACT.md
/// §6). Android answers it from <c>apiVersion()</c>, the host from its local
/// socket's <c>apiVersion</c> (HOST.md). Change it only with Mai-An's
/// <c>SoulseekEngineLink.API_VERSION</c> and the Companion's host client.
/// </summary>
static class EngineInfo
{
    public const int ApiVersion = 2;
}

/// <summary>
/// What a <see cref="Session"/> needs from the platform it runs on. The
/// protocol half (src/Core) only talks to these; the Android half
/// (src/Android: MediaStore, the VPN Network, the foreground service) and
/// the host half (host/src: a file sink, the host's VPN check from O3)
/// implement them.
/// </summary>
interface IEnginePlatform
{
    /// <summary>Kept alive for a session (Android: the foreground service). Null on success, else why not.</summary>
    string? EnterForeground();

    /// <summary>The session is over: nothing needs keeping alive.</summary>
    void LeaveForeground();

    /// <summary>
    /// Checks the VPN <paramref name="networkId"/> names, ties the process
    /// or its sockets to it, and starts watching it. <paramref name="lost"/>
    /// runs at most once, from any thread, the moment it stops passing.
    /// Null and a reason when it can't; nothing stays bound or watched then.
    /// <paramref name="needDns"/>: the server is a name, so DNS must be
    /// covered by the VPN too.
    /// </summary>
    INetworkGate? OpenGate(string networkId, bool needDns, Action<string> lost, out string? why);

    /// <summary>Where a download of the peer's <paramref name="remoteFilename"/> goes, or null and why not. Writes nothing yet.</summary>
    IDownloadSink? CreateSink(string remoteFilename, out string? why);

    /// <summary>Why a file of <paramref name="size"/> bytes won't fit, or null.</summary>
    string? StorageProblem(long size);

    /// <summary>Can a file of this name be saved? Searches only pass on such files.</summary>
    bool IsAudioName(string remoteFilename);

    /// <summary>May the engine read the shared files under <paramref name="root"/>?</summary>
    bool CanReadShares(string root);

    /// <summary>
    /// The shared file for an upload, checked again now: it still exists,
    /// is still the listed size, and with every link resolved is still
    /// inside the share root. Throws <see cref="UploadRefusedException"/>.
    /// </summary>
    Stream OpenShared(ShareIndex shares, ShareIndex.Entry entry, long offset);

    /// <summary>Our user description, as other users see it.</summary>
    string UserDescription { get; }

    /// <summary>
    /// May the engine resolve the server's name itself? Only where its
    /// lookups go through the VPN (Android: the process is bound to it).
    /// Otherwise <c>connect</c> must bring the checked address.
    /// </summary>
    bool ResolvesNames { get; }
}

/// <summary>The VPN lock a session runs behind (Android: <c>VpnGate</c>; host: <c>HostGate</c> over O3).</summary>
interface INetworkGate
{
    /// <summary>The VPN's IPv4 address: the only one the engine listens on.</summary>
    IPAddress? ListenAddress { get; }

    /// <summary>Why the VPN was lost, once it has been.</summary>
    string? LostWhy { get; }

    /// <summary>
    /// Soulseek.NET's <c>configureSocket</c>: ties one socket to the VPN.
    /// <paramref name="strict"/>: throw (abort that connection) when it can't.
    /// </summary>
    void BindSocket(Socket socket, bool strict);

    /// <summary>Does the VPN run over mobile data? (Picks the upload limit.)</summary>
    bool OverCellular { get; }

    /// <summary>Stops watching. Safe to call twice.</summary>
    void Close();
}

/// <summary>
/// A download's destination. Nothing exists until <see cref="Open"/> (the
/// peer starts sending); it stays hidden until <see cref="Complete"/>, and
/// <see cref="Discard"/> removes an unfinished one.
/// </summary>
interface IDownloadSink
{
    /// <summary>The stream Soulseek.NET writes into (and closes). Its Position must count the bytes written.</summary>
    Task<Stream> Open();

    /// <summary>Publishes the file; its absolute path, or null.</summary>
    string? Complete();

    /// <summary>Removes a download that didn't finish. Safe to call twice.</summary>
    void Discard();
}

/// <summary>
/// The callbacks to whoever drives the engine: Mai-An over the binder
/// (<c>CallbackProxy</c>, one-way) or the Companion over the host's local
/// socket. They must never block on the receiver, and never throw.
/// </summary>
interface IEngineEvents
{
    void OnSearchResponse(int id, string json);
    void OnSearchDone(int id, string? error);
    void OnTransfer(int id, string json);
    void OnEnded(string reason, string? message);
    void OnEvent(string type, string json);
}
