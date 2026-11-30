namespace MaiAn.SoulseekEngine;

/// <summary>logcat, tag <c>SoulseekEngine</c>. Never log passwords.</summary>
static class Log
{
    const string Tag = "SoulseekEngine";

    public static void Info(string m) => Android.Util.Log.Info(Tag, m);
    public static void Warn(string m) => Android.Util.Log.Warn(Tag, m);
    public static void Error(string m) => Android.Util.Log.Error(Tag, m);
}
