// The Soulseek engine's service, as Mai-An binds to it
// (docs/SOULSEEK_ENGINE_CONTRACT.md). The engine APK compiles this same file.
// Change it only together with API_VERSION on both sides.
package com.maian.soulseek_engine.api;

import com.maian.soulseek_engine.api.ISoulseekEngineCallback;

interface ISoulseekEngine {
    /** The contract version the engine implements. Mai-An refuses a mismatch. */
    int apiVersion();

    /**
     * Mai-An's callback. Replaces any earlier one. The engine links to its
     * binder's death and disconnects at once when Mai-An dies.
     */
    void attach(ISoulseekEngineCallback callback);

    /**
     * Log in through the VPN Network whose handle is [networkId], and bind
     * the engine's process to it. Blocks until logged in. Returns null or ""
     * on success, else why not (including "this engine's default network is
     * not that VPN").
     */
    String connect(String username, String password, int listenPort, String networkId);

    /** Log out and drop every peer. Safe to call twice. Ends every search and download. */
    void disconnect();

    /** On: disconnect by itself once no transfer is moving (then onEnded("drained")). */
    void setDraining(boolean on);

    /** Start search [id]: onSearchResponse for each peer, then onSearchDone once. */
    void search(int id, String query);
    void cancelSearch(int id);

    /** Start download [id]: onTransfer until a final state (completed, failed, cancelled). */
    void download(int id, String username, String filename, long size);
    void cancelDownload(int id);

    // ── API version 2 ──

    /**
     * Every newer feature, by name (the contract's §6). [argsJson] is a
     * JSON object of at most 64 KB. Returns a JSON object: the result, or
     * {"error": "why"}. Returns within seconds; network-bound methods
     * time out on the engine's side.
     */
    String call(String method, String argsJson);
}
