using Android.App;
using Android.Content;
using Android.Content.PM;
using Android.OS;
using Com.Maian.Soulseek_engine.Api;

namespace MaiAn.SoulseekEngine;

/// <summary>
/// The service Mai-An binds to. Only apps signed with the engine's key can
/// (the BIND_ENGINE signature permission), and each call checks the caller
/// again. While a session is up it runs in the foreground, so a download
/// can finish (drain) after Mai-An leaves the screen; otherwise it is only
/// bound, and Android stops it when Mai-An unbinds.
/// </summary>
[Service(
    Name = "com.maian.soulseek_engine.EngineService",
    Exported = true,
    Permission = BindPermission,
    ForegroundServiceType = ForegroundService.TypeDataSync)]
[IntentFilter(new[] { "com.maian.soulseek_engine.BIND_ENGINE" })]
public sealed class EngineService : Service
{
    public const string BindPermission = "com.maian.soulseek_engine.permission.BIND_ENGINE";

    /// <summary>The contract version (ISoulseekEngine.aidl, Mai-An's SoulseekEngineLink.API_VERSION).</summary>
    public const int ApiVersion = EngineInfo.ApiVersion;

    const string Channel = "soulseek_engine_status";
    const int NotificationId = 1;
    const string ActionForeground = "com.maian.soulseek_engine.FOREGROUND";

    Session? _session;
    EngineBinder? _binder;
    readonly object _fgLock = new();
    ManualResetEventSlim? _fgStarted;
    bool _foreground;

    public override void OnCreate()
    {
        base.OnCreate();
        _session = new Session(new AndroidPlatform(this, EnterForeground, LeaveForeground));
        _binder = new EngineBinder(this, _session);
        var nm = (NotificationManager)GetSystemService(NotificationService)!;
        nm.CreateNotificationChannel(new NotificationChannel(
            Channel, "Soulseek session", NotificationImportance.Low)
        {
            Description = "Shown while Mai-An's Soulseek engine is online.",
        });
        Log.Info("created");
    }

    public override IBinder? OnBind(Intent? intent) => _binder;

    public override bool OnUnbind(Intent? intent)
    {
        // Mai-An let go: nothing may stay online without it.
        Log.Info("unbound");
        _session?.Disconnect();
        return false;
    }

    public override void OnDestroy()
    {
        _session?.Disconnect();
        Log.Info("destroyed");
        base.OnDestroy();
    }

    public override StartCommandResult OnStartCommand(Intent? intent, StartCommandFlags flags, int startId)
    {
        if (intent?.Action == ActionForeground)
        {
            // Android insists on startForeground after startForegroundService,
            // even when the session that asked has since given up waiting.
            var started = false;
            try
            {
                StartForeground(NotificationId, BuildNotification(), ForegroundService.TypeDataSync);
                started = true;
            }
            catch (Exception e)
            {
                Log.Warn($"startForeground: {e.Message}");
            }
            bool wanted;
            lock (_fgLock)
            {
                wanted = _fgStarted != null;
                if (started && wanted) _foreground = true;
                _fgStarted?.Set();
                _fgStarted = null;
            }
            if (started && !wanted)
            {
                // Too late: nobody is waiting, so no session. Don't leave an
                // "online" card and a foreground service behind.
                StopForeground(StopForegroundFlags.Remove);
                StopSelf();
            }
        }
        // Never restarted by Android after a kill: a new session is the user's call.
        return StartCommandResult.NotSticky;
    }

    /// <summary>
    /// Into the foreground for a session. Called on a binder thread, while
    /// Mai-An is on screen (the user just asked to go online). Null on
    /// success, else why not.
    /// </summary>
    string? EnterForeground()
    {
        var started = new ManualResetEventSlim();
        lock (_fgLock)
        {
            if (_foreground) return null;
            _fgStarted = started;
        }
        try
        {
            StartForegroundService(new Intent(this, typeof(EngineService)).SetAction(ActionForeground));
        }
        catch (Exception e)
        {
            Log.Warn($"startForegroundService: {e.Message}");
            lock (_fgLock) if (_fgStarted == started) _fgStarted = null;
            return "Android wouldn't let the Soulseek engine run. Open Mai-An and try again.";
        }
        started.Wait(TimeSpan.FromSeconds(5));
        lock (_fgLock)
        {
            if (_foreground) return null;
            // Given up: a late start must leave the foreground at once.
            if (_fgStarted == started) _fgStarted = null;
            return "Android wouldn't let the Soulseek engine run in the foreground. " +
                   "Open Mai-An and try again.";
        }
    }

    void LeaveForeground()
    {
        lock (_fgLock)
        {
            if (!_foreground) return;
            _foreground = false;
        }
        StopForeground(StopForegroundFlags.Remove);
        StopSelf();
    }

    Notification BuildNotification() =>
        new Notification.Builder(this, Channel)
            .SetContentTitle("Soulseek engine online")!
            .SetContentText("Through your VPN. Go offline from Mai-An.")!
            .SetSmallIcon(Android.Resource.Drawable.StatSysDownload)!
            .SetOngoing(true)!
            .SetCategory(Notification.CategoryService)!
            .Build()!;

    /// <summary>Is the binder call from an app signed with our key?</summary>
    internal bool CallerTrusted()
    {
        var uid = Binder.CallingUid;
        if (uid == Process.MyUid()) return true;
        return PackageManager!.CheckSignatures(Process.MyUid(), uid) == SignatureResult.Match;
    }
}

/// <summary>ISoulseekEngine. Every call is checked and never throws across the binder.</summary>
sealed class EngineBinder : ISoulseekEngineStub
{
    readonly EngineService _service;
    readonly Session _session;
    readonly AndroidCaller _caller;

    public EngineBinder(EngineService service, Session session)
    {
        _service = service;
        _session = session;
        _caller = new AndroidCaller(session);
    }

    T Guarded<T>(string name, T fallback, Func<T> body)
    {
        try
        {
            if (!_service.CallerTrusted())
            {
                Log.Warn($"{name}: refused an untrusted caller (uid {Binder.CallingUid})");
                return fallback;
            }
            return body();
        }
        catch (Exception e)
        {
            Log.Error($"{name}: {e}");
            return fallback;
        }
    }

    void Guarded(string name, Action body) => Guarded(name, 0, () => { body(); return 0; });

    public override int ApiVersion() => Guarded("apiVersion", -1, () => EngineService.ApiVersion);

    public override void Attach(ISoulseekEngineCallback? callback) =>
        Guarded("attach", () =>
        {
            if (callback?.AsBinder() is IBinder b) _caller.Attach(b);
        });

    // "" is success, as the contract allows.
    public override string Connect(string? username, string? password, int listenPort, string? networkId) =>
        Guarded("connect", "The Soulseek engine refused the connection.", () =>
            _session.Connect(username ?? "", password ?? "", listenPort, networkId ?? "") ?? "");

    public override void Disconnect() => Guarded("disconnect", _session.Disconnect);

    public override void SetDraining(bool on) => Guarded("setDraining", () => _session.SetDraining(on));

    public override void Search(int id, string? query) =>
        Guarded("search", () => _session.Search(id, query ?? ""));

    public override void CancelSearch(int id) => Guarded("cancelSearch", () => _session.CancelSearch(id));

    public override void Download(int id, string? username, string? filename, long size) =>
        Guarded("download", () => _session.StartDownload(id, username ?? "", filename ?? "", size));

    public override void CancelDownload(int id) => Guarded("cancelDownload", () => _session.CancelDownload(id));

    public override string Call(string? method, string? argsJson) =>
        Guarded("call", Calls.Error("The Soulseek engine refused the call."), () =>
            _session.Call(method ?? "", argsJson ?? ""));
}
