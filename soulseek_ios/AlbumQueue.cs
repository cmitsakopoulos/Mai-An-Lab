// <copyright file="AlbumQueue.cs" company="Mai-An contributors">
//     Copyright (c) 2026 Mai-An contributors.
//
//     This program is free software: you can redistribute it and/or modify
//     it under the terms of the GNU General Public License as published by
//     the Free Software Foundation, version 3.
//
//     This program is distributed in the hope that it will be useful,
//     but WITHOUT ANY WARRANTY; without even the implied warranty of
//     MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
//     GNU General Public License for more details.
//
//     You should have received a copy of the GNU General Public License
//     along with this program.  If not, see https://www.gnu.org/licenses/.
//
//     SPDX-FileCopyrightText: Mai-An contributors
//     SPDX-License-Identifier: GPL-3.0-only
// </copyright>

using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Disk = System.IO.File;

namespace MaiAn.SoulseekEngine;

/// <summary>
/// The one confirmed download queue for an account, in Application Support
/// beside the per-file receipts. queue.json is the commit point: it holds
/// every confirmed identity verbatim, in order, so receipts can be
/// recreated after a crash and nothing outside a confirmation is ever
/// added. One item at most is active. Terminal items (completed, refused,
/// failed, cancelled) are never retried by Resume.
/// </summary>
sealed class AlbumQueue
{
    public static class States
    {
        public const string Pending = "pending", Active = "active", Completed = "completed",
            Refused = "refused", Failed = "failed", Cancelled = "cancelled";
        public static bool Terminal(string s) => s is Completed or Refused or Failed or Cancelled;
    }

    public static class Reasons
    {
        public const string User = "user", LeftApp = "leftApp", ExecutionEnded = "executionEnded",
            Relaunch = "relaunch", Connection = "connection", VpnLost = "vpnLost", VpnChanged = "vpnChanged",
            VpnUnverified = "vpnUnverified", SessionEnded = "sessionEnded", Kicked = "kicked",
            EngineError = "engineError";
    }

    readonly DownloadJournal journal;
    readonly string directory;
    JsonObject data;

    AlbumQueue(DownloadJournal journal, string directory, JsonObject data)
    {
        this.journal = journal;
        this.directory = directory;
        this.data = data;
    }

    public static string FileIn(string directory) => Path.Combine(directory, "queue.json");
    string File => FileIn(directory);

    /// <summary>
    /// Reads the saved queue. A queue that was running when the process
    /// ended comes back paused (relaunch); its active item is pending again
    /// with its partial intact. <paramref name="persist"/> false reads only.
    /// </summary>
    public static AlbumQueue Load(DownloadJournal journal, string directory, bool persist = true)
    {
        DownloadJournal.CheckPath(directory, FileIn(directory));
        var data = Disk.Exists(FileIn(directory))
            ? JsonNode.Parse(Disk.ReadAllText(FileIn(directory)))!.AsObject()
            : new JsonObject { ["version"] = 1, ["state"] = "finished", ["items"] = new JsonArray(), ["nextBatch"] = 1 };
        var queue = new AlbumQueue(journal, directory, data);
        var changed = false;
        foreach (var item in queue.Items)
            if ((string)item["state"]! == States.Active)
            {
                item["state"] = States.Pending;
                changed = true;
            }
        if (queue.State == "running")
        {
            queue.SetPause(Reasons.Relaunch, "Mai-An was closed while the album was downloading. Tap Resume album to continue.");
            changed = true;
        }
        if (persist)
        {
            // Missing receipts for confirmed, unfinished items are recreated.
            foreach (var item in queue.Items)
                if (!States.Terminal((string)item["state"]!))
                {
                    var entry = queue.EntryOf(item);
                    if (!Disk.Exists(entry.Metadata)) entry.Prepare();
                }
            if (changed) queue.Save();
        }
        return queue;
    }

    IEnumerable<JsonObject> Items => data["items"]!.AsArray().Select(n => n!.AsObject());
    public string State => (string)data["state"]!;
    public string? Policy => (string?)data["policy"];
    public string? PauseReason => (string?)data["pause"]?["reason"];

    public DownloadJournal.Entry EntryOf(JsonObject item) => journal.Reopen(item["file"]!.AsObject());

    /// <summary>
    /// Adds exactly these confirmed files as one batch. Already queued or
    /// completed files are skipped; a cancelled or refused file confirmed
    /// again is a new request. Returns how many were added.
    /// </summary>
    public int Append(IReadOnlyList<DownloadJournal.Entry> entries, string policy)
    {
        var batch = (int)data["nextBatch"]!;
        var added = 0;
        var items = data["items"]!.AsArray();
        foreach (var entry in entries)
        {
            var key = Path.GetFileNameWithoutExtension(entry.Metadata);
            var existing = Items.FirstOrDefault(i => (string)i["key"]! == key);
            if (IsReserved(key)) continue;
            if (existing != null)
            {
                var state = (string)existing["state"]!;
                if (state is States.Cancelled or States.Refused or States.Failed)
                {
                    items.Remove(existing);
                }
                else continue;
            }
            // A new confirmation may reuse the same receipt.
            data["dismissed"]?.AsObject().Remove(key);
            items.Add((JsonNode)new JsonObject
            {
                ["key"] = key, ["file"] = entry.Identity, ["state"] = States.Pending, ["batch"] = batch,
            });
            added++;
        }
        if (added == 0) return 0;
        data["nextBatch"] = batch + 1;
        data["policy"] = policy;
        data["state"] = "running";
        data.Remove("pause");
        Save(); // commit point
        foreach (var entry in entries)
        {
            entry.Prepare();
            entry.Retry();
        }
        return added;
    }

    // The old receipt is deliberately not a second pending album track.
    // A restart must not adopt its partial as an unrelated download.
    public bool IsReserved(string key) => Items.Any(i => (string?)i["saved"]?["key"] == key);

    /// Commit the new peer in the same slot before releasing the old socket.
    /// Never rename a partial. The journal key includes the peer, path and size.
    public void Replace(string key, DownloadJournal.Entry entry, string policy)
    {
        var original = Find(key) ?? throw new InvalidOperationException("The album changed.");
        var state = (string)original["state"]!;
        var next = Path.GetFileNameWithoutExtension(entry.Metadata);
        var peer = (string)entry.Identity["username"]!;
        var previous = (string)original["file"]!["username"]!;
        var tried = original["triedPeers"]?.DeepClone().AsArray() ?? new JsonArray();
        if (State == "paused" || state is not (States.Active or States.Refused or States.Failed)
            || original["saved"] != null || original["transfer"]?.ToString() == "completed"
            || (state == States.Active && EntryOf(original).View(refresh: true)["localPath"] != null))
            throw new InvalidOperationException("This track has changed. Check the album before trying again.");
        if (next == key || Find(next) != null || IsReserved(next) || entry.Size <= 0 ||
            Disk.Exists(entry.Metadata) || peer.Equals(previous, StringComparison.OrdinalIgnoreCase) ||
            tried.Any(t => peer.Equals((string?)t, StringComparison.OrdinalIgnoreCase)))
            throw new InvalidOperationException("That source was already tried or queued.");
        if (tried.Count == 0) tried.Add((JsonNode)previous);
        tried.Add((JsonNode)peer);
        var replacement = new JsonObject {
            ["key"] = next, ["file"] = entry.Identity, ["state"] = States.Pending,
            ["batch"] = original["batch"]?.DeepClone(), ["saved"] = original.DeepClone(),
            ["triedPeers"] = tried, ["sourceNote"] = $"Trying {peer} instead of {previous}.",
        };
        var items = data["items"]!.AsArray();
        var index = items.IndexOf(original);
        var oldState = State;
        var oldPolicy = Policy;
        items[index] = replacement;
        try { Run(policy); }
        catch
        {
            items[index] = original;
            data["state"] = oldState;
            data["policy"] = oldPolicy;
            throw;
        }
    }

    /// A failed attempt never automatically requests another copy. Restore
    /// the old slot, paused if it was in progress, for an explicit Resume.
    public bool Restore(JsonObject item, string? why, bool closing = false)
    {
        if (item["saved"] is not JsonObject saved) return false;
        var original = saved.DeepClone().AsObject();
        var peer = (string)item["file"]!["username"]!;
        var previous = (string)original["file"]!["username"]!;
        var resume = (string)original["state"]! == States.Active;
        var note = $"{peer}: {why ?? "Could not get this copy."} " +
            (resume ? $"Your place with {previous} is saved. Tap Resume to continue." : $"Kept the original request to {previous}.");
        if (resume) original["state"] = States.Pending;
        original["triedPeers"] = item["triedPeers"]!.DeepClone();
        original["sourceNote"] = note;
        var items = data["items"]!.AsArray();
        var index = items.IndexOf(item);
        var oldState = State;
        var pause = data["pause"]?.DeepClone();
        items[index] = original;
        if (resume) SetPause(Reasons.Connection, note);
        try { Save(); }
        catch
        {
            items[index] = item;
            data["state"] = oldState;
            data["pause"] = pause;
            throw;
        }
        if (!closing) EntryOf(item).Discard();
        return true;
    }

    public JsonObject? Next() => Items.FirstOrDefault(i => (string)i["state"]! == States.Pending);
    public JsonObject? Active => Items.FirstOrDefault(i => (string)i["state"]! == States.Active);
    public JsonObject? Find(string key) => Items.FirstOrDefault(i => (string)i["key"]! == key);
    public bool HasUnfinished => Items.Any(i => !States.Terminal((string)i["state"]!));

    public void Set(JsonObject item, string state, string? message = null)
    {
        if (state is States.Refused or States.Failed && Restore(item, message)) return;
        item["state"] = state;
        if (state == States.Active && item["saved"] == null) item.Remove("sourceNote");
        if (state == States.Completed && item["saved"] != null)
            item["sourceNote"] = $"Received from {item["file"]!["username"]}.";
        if (state == States.Cancelled) item.Remove("sourceNote");
        if (message == null) item.Remove("message"); else item["message"] = message;
        Save();
        if (state is States.Completed or States.Cancelled && item["saved"] is JsonObject saved)
            EntryOf(saved).Discard();
    }

    public void Run(string policy)
    {
        data["state"] = "running";
        data["policy"] = policy;
        data.Remove("pause");
        Save();
    }

    public void Pause(string reason, string message)
    {
        if (State != "running") return;
        foreach (var item in Items)
            if ((string)item["state"]! == States.Active) item["state"] = States.Pending;
        SetPause(reason, message);
        Save();
    }

    void SetPause(string reason, string message)
    {
        data["state"] = "paused";
        data["pause"] = new JsonObject { ["reason"] = reason, ["message"] = message };
    }

    public void Finish()
    {
        data["state"] = "finished";
        data.Remove("pause");
        Save();
    }

    // Poll and FFI can deliver snapshots out of order. No event from
    // this process can survive a relaunch, so this counter stays in memory.
    static long nextSnapshot;

    // Removing rows and suppressing their receipts at login share queue.json's
    // atomic commit. Never discard a file, a partial, or a publication receipt.
    public void ClearTerminal(JsonElement targets)
    {
        var selected = targets.EnumerateObject().ToDictionary(p => p.Name,
            p => p.Value.ValueKind == JsonValueKind.Null ? (int?)null : p.Value.GetInt32());
        var before = data;
        data = before.DeepClone().AsObject();
        try
        {
            var items = data["items"]!.AsArray();
            var dismissed = (data["dismissed"] ??= new JsonObject()).AsObject();
            foreach (var item in Items.ToList())
            {
                var key = (string)item["key"]!;
                if (!selected.Remove(key, out var batch) || batch != (int?)item["batch"] ||
                    !States.Terminal((string)item["state"]!)) continue;
                if (Disk.Exists(EntryOf(item).Metadata)) dismissed[key] = true;
                items.Remove(item);
            }
            // Older receipts can predate the album queue.
            foreach (var (key, batch) in selected)
                if (batch == null) dismissed[key] = true;
            if (items.Count == 0) data["state"] = "finished";
            Save();
        }
        catch { data = before; throw; }
    }

    public JsonArray SavedDownloads()
    {
        var rows = journal.List();
        foreach (var row in rows.ToList())
        {
            var key = (string)row!["key"]!;
            if (data["dismissed"]?[key] == null) continue;
            // A crash after publication must not lose the pending library import.
            if (row["localPath"] != null && (bool?)row["imported"] != true) row["dismissed"] = true;
            else rows.Remove(row);
        }
        return rows;
    }

    /// <summary>The view for Dart: each item with its receipt's bytes and outcome.</summary>
    public JsonObject Snapshot(Func<string, long>? liveBytes = null)
    {
        var snapshotId = Interlocked.Increment(ref nextSnapshot);
        var rows = new JsonArray();
        long done = 0, total = 0;
        var position = 0;
        foreach (var item in Items)
        {
            var file = item["file"]!.AsObject();
            var entry = EntryOf(item);
            var key = (string)item["key"]!;
            var state = (string)item["state"]!;
            var row = Disk.Exists(entry.Metadata) ? entry.View(refresh: state == States.Completed) : file.DeepClone().AsObject();
            row["key"] = key;
            row["position"] = ++position;
            row["batch"] = item["batch"]?.DeepClone();
            row["queueState"] = state;
            if (item["triedPeers"] is JsonNode tried) row["triedPeers"] = tried.DeepClone();
            if (item["sourceNote"] is JsonNode note) row["sourceNote"] = note.DeepClone();
            if (item["saved"] is JsonObject saved)
            {
                row["replaces"] = $"{saved["file"]!["username"]}|{saved["file"]!["filename"]}";
                if (!States.Terminal(state)) row["hasOriginal"] = true;
            }
            if (item["message"] is JsonNode message) row["queueMessage"] = message.DeepClone();
            // The active file's live transfer state (requested, queuedRemotely, transferring).
            if (state == States.Active && item["transfer"] is JsonNode transfer) row["transfer"] = transfer.DeepClone();
            var bytes = row["bytes"] is JsonNode b ? (long)b : 0;
            if (state == States.Active && liveBytes != null) row["bytes"] = bytes = Math.Max(bytes, liveBytes(key));
            if (state != States.Cancelled && state != States.Refused && state != States.Failed)
            {
                total += entry.Size;
                done += state == States.Completed ? entry.Size : bytes;
            }
            rows.Add((JsonNode)row);
        }
        return new JsonObject
        {
            ["state"] = State, ["policy"] = Policy, ["pause"] = data["pause"]?.DeepClone(),
            ["snapshotId"] = snapshotId,
            ["items"] = rows, ["bytesDone"] = done, ["bytesTotal"] = total,
        };
    }

    void Save()
    {
        System.IO.Directory.CreateDirectory(directory);
        var tmp = File + ".new";
        DownloadJournal.CheckPath(directory, tmp);
        using (var output = new FileStream(tmp, FileMode.Create, FileAccess.Write, FileShare.None))
        {
            output.Write(Encoding.UTF8.GetBytes(data.ToJsonString()));
            output.Flush(true);
        }
        Disk.Move(tmp, File, true);
    }
}
