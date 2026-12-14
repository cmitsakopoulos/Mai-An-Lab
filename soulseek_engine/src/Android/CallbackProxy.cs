using Android.OS;

namespace MaiAn.SoulseekEngine;

/// <summary>
/// Mai-An's ISoulseekEngineCallback, written by hand. The proxy .NET
/// generates from the AIDL ignores <c>oneway</c> and makes every call
/// synchronous, so the engine would wait on Mai-An for each event, and a
/// call into a frozen Mai-An would fail. These go out one-way, as the AIDL
/// says. The parcel layout and transaction codes match the AIDL's
/// (methods numbered from FIRST_CALL_TRANSACTION in declaration order).
/// </summary>
sealed class CallbackProxy : IEngineEvents
{
    const string Descriptor = "com.maian.soulseek_engine.api.ISoulseekEngineCallback";
    const int First = 1; // IBinder.FIRST_CALL_TRANSACTION
    const int OnSearchResponseCode = First + 0;
    const int OnSearchDoneCode = First + 1;
    const int OnTransferCode = First + 2;
    const int OnEndedCode = First + 3;
    const int OnEventCode = First + 4; // API version 2

    public CallbackProxy(IBinder binder) => Binder = binder;

    public IBinder Binder { get; }

    public void OnSearchResponse(int id, string json) =>
        Send(OnSearchResponseCode, p => { p.WriteInt(id); p.WriteString(json); });

    public void OnSearchDone(int id, string? error) =>
        Send(OnSearchDoneCode, p => { p.WriteInt(id); p.WriteString(error); });

    public void OnTransfer(int id, string json) =>
        Send(OnTransferCode, p => { p.WriteInt(id); p.WriteString(json); });

    public void OnEnded(string reason, string? message) =>
        Send(OnEndedCode, p => { p.WriteString(reason); p.WriteString(message); });

    public void OnEvent(string type, string json) =>
        Send(OnEventCode, p => { p.WriteString(type); p.WriteString(json); });

    void Send(int code, Action<Parcel> write)
    {
        var data = Parcel.Obtain();
        try
        {
            data.WriteInterfaceToken(Descriptor);
            write(data);
            Binder.Transact(code, data, null, TransactionFlags.Oneway);
        }
        catch (Exception e)
        {
            // Mai-An is gone: its death notice ends the session.
            Log.Warn($"callback {code}: {e.Message}");
        }
        finally
        {
            data.Recycle();
        }
    }
}
