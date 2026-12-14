using Android.App;
using Android.Content.PM;
using Android.OS;

namespace MaiAn.SoulseekEngine;

/// <summary>
/// The engine's only screen, and it shows nothing of its own: Android's
/// "Allow access to music and audio?" prompt, so the engine can read the
/// files the user shares (M3). Mai-An opens it once, when the engine says
/// it can't read them yet. Only apps signed with the engine's key can
/// start it (BIND_ENGINE).
/// </summary>
[Activity(
    Name = "com.maian.soulseek_engine.PermissionActivity",
    Exported = true,
    Permission = EngineService.BindPermission,
    Theme = "@android:style/Theme.Translucent.NoTitleBar",
    ExcludeFromRecents = true,
    NoHistory = true)]
public sealed class PermissionActivity : Activity
{
    static string Needed => OperatingSystem.IsAndroidVersionAtLeast(33)
        ? Android.Manifest.Permission.ReadMediaAudio
        : Android.Manifest.Permission.ReadExternalStorage;

    protected override void OnCreate(Bundle? savedInstanceState)
    {
        base.OnCreate(savedInstanceState);
        if (CheckSelfPermission(Needed) == Permission.Granted)
        {
            Finish();
            return;
        }
        RequestPermissions(new[] { Needed }, 1);
    }

    public override void OnRequestPermissionsResult(int requestCode, string[] permissions, Permission[] grantResults)
    {
        base.OnRequestPermissionsResult(requestCode, permissions, grantResults);
        Log.Info($"read access to shared music: {(grantResults.FirstOrDefault() == Permission.Granted ? "granted" : "refused")}");
        Finish();
    }
}
