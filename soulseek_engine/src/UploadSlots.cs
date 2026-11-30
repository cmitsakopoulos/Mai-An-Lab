namespace MaiAn.SoulseekEngine;

/// <summary>
/// The upload queue (M3): at most <see cref="Limit"/> uploads move at
/// once, and the rest wait in one line, privileged users first and
/// otherwise first come, first served. Soulseek.NET calls
/// <see cref="Wait"/> (its <c>slotAwaiter</c>) before an upload starts and
/// <see cref="Release"/> (<c>slotReleased</c>) when it ends. Pure, so
/// tools/UploadSlotsTest runs it on the Mac.
/// </summary>
sealed class UploadSlots
{
    sealed class Waiter(string user, string file, bool privileged)
    {
        public readonly string User = user;
        public readonly string File = file;
        public readonly bool Privileged = privileged;
        public readonly TaskCompletionSource Granted = new(TaskCreationOptions.RunContinuationsAsynchronously);
    }

    readonly object _lock = new();
    readonly LinkedList<Waiter> _line = new();
    int _running;
    int _limit;

    public UploadSlots(int limit) => _limit = Math.Max(1, limit);

    public int Limit
    {
        get { lock (_lock) return _limit; }
    }

    public int Running
    {
        get { lock (_lock) return _running; }
    }

    /// <summary>Uploads waiting for a slot.</summary>
    public int QueueLength
    {
        get { lock (_lock) return _line.Count; }
    }

    public bool HasFreeSlot
    {
        get { lock (_lock) return _running < _limit && _line.Count == 0; }
    }

    /// <summary>
    /// A new limit (the network changed, or Mai-An's setting). Raising it
    /// starts waiting uploads; lowering it lets running ones finish.
    /// </summary>
    public void SetLimit(int limit)
    {
        List<Waiter> start;
        lock (_lock)
        {
            _limit = Math.Max(1, limit);
            start = TakeStartable();
        }
        foreach (var w in start) w.Granted.TrySetResult();
    }

    /// <summary>Completes when this upload may start. Cancelling leaves the line.</summary>
    public Task Wait(string user, string file, bool privileged, CancellationToken ct)
    {
        var w = new Waiter(user, file, privileged);
        LinkedListNode<Waiter> node;
        List<Waiter> start;
        lock (_lock)
        {
            if (privileged)
            {
                // After the other privileged ones, before everyone else.
                var at = _line.First;
                while (at != null && at.Value.Privileged) at = at.Next;
                node = at == null ? _line.AddLast(w) : _line.AddBefore(at, w);
            }
            else
            {
                node = _line.AddLast(w);
            }
            start = TakeStartable();
        }
        foreach (var s in start) s.Granted.TrySetResult();
        if (ct.CanBeCanceled && !w.Granted.Task.IsCompleted)
        {
            ct.Register(() =>
            {
                bool removed;
                lock (_lock)
                {
                    removed = node.List != null;
                    if (removed) _line.Remove(node);
                }
                if (removed) w.Granted.TrySetCanceled(ct);
            });
        }
        return w.Granted.Task;
    }

    /// <summary>An upload that had a slot ended, however it ended.</summary>
    public void Release()
    {
        List<Waiter> start;
        lock (_lock)
        {
            if (_running > 0) _running--;
            start = TakeStartable();
        }
        foreach (var w in start) w.Granted.TrySetResult();
    }

    /// <summary>1-based place of this user's file in the line, or null when it isn't waiting.</summary>
    public int? PlaceOf(string user, string file)
    {
        lock (_lock)
        {
            var i = 1;
            for (var n = _line.First; n != null; n = n.Next, i++)
                if (n.Value.User == user && n.Value.File == file) return i;
            return null;
        }
    }

    /// <summary>Under the lock: the waiters that now get a slot (completed outside it).</summary>
    List<Waiter> TakeStartable()
    {
        var start = new List<Waiter>();
        while (_running < _limit && _line.First is { } first)
        {
            _line.RemoveFirst();
            _running++;
            start.Add(first.Value);
        }
        return start;
    }
}
