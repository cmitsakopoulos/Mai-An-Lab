// Mai-An's side of the Soulseek engine contract (docs/SOULSEEK_ENGINE_CONTRACT.md).
// One-way: the engine never waits on Mai-An.
package com.maian.soulseek_engine.api;

oneway interface ISoulseekEngineCallback {
    /** One peer's answer to search [id], as JSON (see the contract). */
    void onSearchResponse(int id, String responseJson);

    /** Search [id] is over. [error] is null or "" when it simply ended. */
    void onSearchDone(int id, String error);

    /** Download [id] changed, as JSON (see the contract). */
    void onTransfer(int id, String updateJson);

    /** The session ended from the engine's side: network, disconnected, kicked or drained. */
    void onEnded(String reason, String message);

    // ── API version 2 ──

    /** Every newer event, by type (the contract's §6). [json] is an object under ~64 KB. */
    void onEvent(String type, String json);
}
