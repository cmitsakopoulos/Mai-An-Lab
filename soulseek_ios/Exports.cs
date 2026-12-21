// <copyright file="Exports.cs" company="Mai-An contributors">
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
//     This program is distributed with Additional Terms pursuant to Section 7
//     of the GPLv3.  See the LICENSE file in the root directory of this
//     project for the complete terms and conditions.
//
//     SPDX-FileCopyrightText: Mai-An contributors
//     SPDX-License-Identifier: GPL-3.0-only
// </copyright>

using System.Collections.Concurrent;
using System.Runtime.InteropServices;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace MaiAn.SoulseekEngine;

// Every bind owns a separate handle. Late work from a previous login can
// only write to its own discarded event queue.
static class Exports
{
    static readonly ConcurrentDictionary<int, DirectSession> Sessions = new();
    // UIKit and Flutter complete independently. Keep the terminal status until
    // the system task observes it, even if Dart has already closed its handle.
    internal sealed class Progress(long bytes) { public long Bytes = bytes; }
    internal static readonly ConcurrentDictionary<(int, int), Progress> Status = new();
    static int next;

    [UnmanagedCallersOnly(EntryPoint = "maian_direct_open")]
    public static int Open()
    {
        var id = Interlocked.Increment(ref next);
        Sessions[id] = new DirectSession(id);
        return id;
    }

    [UnmanagedCallersOnly(EntryPoint = "maian_direct_command")]
    public static IntPtr Command(int id, IntPtr raw)
    {
        string reply;
        try
        {
            using var doc = JsonDocument.Parse(Marshal.PtrToStringUTF8(raw)!);
            var arg = doc.RootElement;
            var method = arg.GetProperty("command").GetString();
            if (method is "inspectQueue" or "clearSavedQueue")
            {
                // Offline access to the saved account without a session or login.
                reply = InspectForHost(arg.GetProperty("queueRoot").GetString()!,
                    arg.TryGetProperty("fixtureHost", out var f) ? f.GetString()! : "server.slsknet.org",
                    arg.GetProperty("username").GetString()!, arg.GetProperty("music").GetString()!,
                    arg.GetProperty("downloadsRoot").GetString()!,
                    method == "clearSavedQueue" ? arg.GetProperty("targets") : null).ToJsonString();
            }
            else if (method == "verifyRoute")
            {
                // An explicit check from Settings, without a session or login.
                var (guard, why) = RouteGuard.OpenAsync(new SystemNetView(), "server.slsknet.org",
                    (_, _, _) => { }, CancellationToken.None).GetAwaiter().GetResult();
                using (guard)
                    reply = new System.Text.Json.Nodes.JsonObject { ["verified"] = guard != null,
                        ["evidence"] = guard?.Evidence.Json(), ["reason"] = why }.ToJsonString();
            }
            else if (method == "close")
            {
                if (Sessions.TryRemove(id, out var old)) old.Stop().GetAwaiter().GetResult();
                reply = "{}";
            }
            else
            {
                if (!Sessions.TryGetValue(id, out var session)) throw new InvalidOperationException("Session ended.");
                reply = session.Command(method, arg)?.ToJsonString() ?? "{}";
            }
        }
        catch (Exception e) when (e.GetBaseException() is RouteRefusedException refused)
        {
            // Dart tells an unverified VPN route apart from other failures.
            reply = Calls.Write(w => { w.WriteString("error", refused.Message); w.WriteString("code", "vpn"); });
        }
        catch (Exception e) { reply = Calls.Error(e.GetBaseException().Message); }
        return Marshal.StringToCoTaskMemUTF8(reply);
    }

    // Called synchronously by UIKit before Runner can be suspended.
    [UnmanagedCallersOnly(EntryPoint = "maian_direct_background")]
    public static void Background(int hidden)
    {
        foreach (var session in Sessions.Values) session.Visibility(hidden != 0);
    }

    [UnmanagedCallersOnly(EntryPoint = "maian_direct_download_status")]
    public static long DownloadStatus(int handle, int job)
    {
        if (!Status.TryGetValue((handle, job), out var progress)) return -1;
        var value = Interlocked.Read(ref progress.Bytes);
        if (value < 0) Status.TryRemove((handle, job), out _);
        return value;
    }

    [UnmanagedCallersOnly(EntryPoint = "maian_direct_pause_download")]
    public static void Pause(int handle, int job)
    {
        Status.TryRemove((handle, job), out _);
        if (Sessions.TryGetValue(handle, out var s)) s.Pause(job);
    }

    internal static JsonObject InspectForHost(string queueRoot, string host, string user, string music, string downloads,
        JsonElement? clear = null)
    {
        var directory = Path.Combine(queueRoot, DownloadJournal.Key(host, user));
        var journal = new DownloadJournal(directory, Path.GetFullPath(music), downloads);
        if (clear is JsonElement targets)
        {
            var queue = AlbumQueue.Load(journal, directory, persist: false);
            queue.ClearTerminal(targets);
            return queue.Snapshot();
        }
        return System.IO.File.Exists(AlbumQueue.FileIn(directory))
            ? AlbumQueue.Load(journal, directory, persist: false).Snapshot()
            : new JsonObject { ["state"] = "none", ["items"] = new JsonArray() };
    }

    // The album queue's system activity. Bytes so far, -1 paused or stopped, -2 finished.
    [UnmanagedCallersOnly(EntryPoint = "maian_direct_queue_status")]
    public static long QueueStatus(int handle) =>
        Sessions.TryGetValue(handle, out var s) ? s.QueueBytes() : -1;

    [UnmanagedCallersOnly(EntryPoint = "maian_direct_queue_total")]
    public static long QueueTotal(int handle) =>
        Sessions.TryGetValue(handle, out var s) ? s.QueueTotal() : 0;

    [UnmanagedCallersOnly(EntryPoint = "maian_direct_pause_queue")]
    public static void PauseQueue(int handle)
    {
        if (Sessions.TryGetValue(handle, out var s)) s.PauseForExecution();
    }

    // NWPathMonitor: re-verify the VPN route of every session now.
    [UnmanagedCallersOnly(EntryPoint = "maian_direct_network_changed")]
    public static void NetworkChanged()
    {
        foreach (var session in Sessions.Values) session.NetworkChanged();
    }

    [UnmanagedCallersOnly(EntryPoint = "maian_direct_free")]
    public static void Free(IntPtr p) => Marshal.FreeCoTaskMem(p);
}
