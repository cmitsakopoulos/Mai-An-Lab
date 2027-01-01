//! maian_p2p: the phone ↔ Mac link over iroh, for Dart through `dart:ffi`.
//!
//! The tunnel's C surface is twelve calls; the friend endpoint adds eight, and
//! Opus copies three. Every string crosses as UTF-8 JSON; every string this library returns is freed with `maian_p2p_free`. A panic
//! inside a call comes back as `{"error"}` (or -2), never as a crash.
//!
//! ```c
//! char* maian_p2p_keygen(void);                 // {"secret": hex, "id": str}
//! char* maian_p2p_start(const char* config);    // {"handle": n, "id", "local"} | {"error"}
//! char* maian_p2p_status(int64_t handle);       // see Tunnel::status | {"error"}
//! char* maian_p2p_set(int64_t handle, const char* gate); // {"ok": true} | {"error"}
//! char* maian_p2p_events(int64_t handle, int64_t since, int32_t wait_ms);
//!                                               // {"events", "next", "missed"?, "stopped"?}
//! int32_t maian_p2p_network_change(int64_t handle); // 0, -1 unknown
//! char* maian_p2p_set_known(int64_t handle, const char* addrs);
//!                                               // ["ip:port", …] → {"ok"} | {"error"}
//! int32_t maian_p2p_stop(int64_t handle);       // 0, -1 for an unknown handle
//! int32_t maian_p2p_stop_all(void);             // how many tunnels were running
//!                                               // (both -2 if they failed);
//!                                               // friend endpoints keep running
//! char* maian_p2p_qr_svg(const char* text);     // {"svg"} | {"error"}
//! char* maian_p2p_qr_scan(const uint8_t* luma, int32_t w, int32_t h, int32_t stride);
//!                                               // {"text"} | {}
//! void  maian_p2p_free(char* s);
//!
//! // The friend endpoint (5.3, src/friends.rs): its own key and ALPN.
//! char* maian_friends_start(const char* config);  // {"handle", "id"} | {"error"}
//! char* maian_friends_set(int64_t h, const char* gate); // {"ok"} | {"error"}
//! char* maian_friends_status(int64_t h);
//! char* maian_friends_next(int64_t h, int32_t wait_ms); // {"id","peer","body"} | {}
//! int32_t maian_friends_reply(int64_t h, int64_t id, const char* body);
//! char* maian_friends_request(int64_t h, const char* req); // {"body"} | {"error"}
//! int32_t maian_friends_network_change(int64_t h);
//! int32_t maian_friends_stop(int64_t h);
//!
//! // Opus copies (5.3, src/opus.rs): only with the `opus` feature, on Android.
//! char* maian_opus_open(const char* path);        // {"handle", "samples"} | {"error"}
//! int32_t maian_opus_next(int64_t h, uint8_t* buf, int32_t len);
//!                                                 // bytes of whole packets, 0 at the end, < 0 failed
//! void maian_opus_close(int64_t h);
//! ```
//!
//! A serving tunnel's gate may also list `"deny": [ids]`: keys refused even
//! while pairing is open (friends' device keys).
//! `"aside": [ids]`: the household's other computers, let in beside the phone;
//! the status stays the phone's and lists them under `beside`.
//!
//! `config` for the phone: `{"secret": hex, "dial": "<mac id>", "listen":
//! "127.0.0.1:0", "addrs": ["ip:port", …]}`: `addrs` are the Mac's own
//! addresses as it last reported them over the link (5.3 direct first);
//! every dial carries them, so the connection can start direct. `"also":
//! [{"id": …, "addrs": […]}, …]` names the household's other computers, best
//! first: all are dialled at once and the first that answers is kept
//! ([tunnel::Role::Dial]). For the Mac: `{"secret": hex, "serve": "127.0.0.1:<port>"}`
//! plus a gate: `"allow": ["<phone id>"]` (empty admits no one) and, while
//! pairing is open, `"pairing": "127.0.0.1:<port>"`. `maian_p2p_set` takes
//! a gate alone. Either side may add `"relay": "https://…"`, a self-hosted
//! iroh-relay used instead of n0's (both sides must name the same one).

#[cfg(target_os = "android")]
mod android;
#[cfg(feature = "opus")]
mod opus;
pub mod friends;
#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub mod nearest;
pub mod paths;
#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub mod portmap;
pub mod qr;
pub mod tunnel;

use std::{
    collections::HashMap,
    ffi::{CStr, CString, c_char},
    net::SocketAddr,
    panic::{AssertUnwindSafe, catch_unwind},
    str::FromStr,
    sync::{
        Arc, Mutex, MutexGuard, OnceLock,
        atomic::{AtomicI64, Ordering},
    },
};

use iroh::{EndpointId, RelayUrl, SecretKey};
use serde_json::{Value, json};
use tunnel::{Gate, Role, Tunnel};

#[cfg(target_os = "android")]
#[link(name = "log")]
unsafe extern "C" {
    fn __android_log_write(prio: i32, tag: *const c_char, text: *const c_char) -> i32;
}

/// Writes to logcat (tag `maian-p2p`) on Android; nothing elsewhere.
#[allow(unused_variables)]
fn log(prio: i32, text: &str) {
    #[cfg(target_os = "android")]
    {
        let msg = CString::new(text.replace('\0', " ")).unwrap_or_default();
        unsafe { __android_log_write(prio, c"maian-p2p".as_ptr(), msg.as_ptr()) };
    }
}

/// On Android a panic's message goes to stderr, which nobody reads: send it
/// to logcat (tag `maian-p2p`) before the process aborts.
fn log_panics() {
    static ONCE: std::sync::Once = std::sync::Once::new();
    ONCE.call_once(|| {
        let prev = std::panic::take_hook();
        std::panic::set_hook(Box::new(move |info| {
            let t = std::thread::current();
            // 6 = ANDROID_LOG_ERROR.
            log(6, &format!("panic on {}: {info}", t.name().unwrap_or("?")));
            prev(info);
        }));
    });
}

fn runtime() -> &'static tokio::runtime::Runtime {
    static RT: OnceLock<tokio::runtime::Runtime> = OnceLock::new();
    log_panics();
    RT.get_or_init(|| {
        #[cfg(target_os = "android")]
        if let Err(e) = android::install() {
            // 5 = ANDROID_LOG_WARN.
            log(5, &format!("no Android context, iroh uses public DNS: {e}"));
        }
        tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .thread_name("maian-p2p")
            .enable_all()
            .build()
            .expect("tokio runtime")
    })
}

/// The running tunnels. A panic while the lock was held doesn't poison it
/// for good: the map itself is always consistent.
fn tunnels() -> MutexGuard<'static, HashMap<i64, Tunnel>> {
    static T: OnceLock<Mutex<HashMap<i64, Tunnel>>> = OnceLock::new();
    log_panics();
    T.get_or_init(Default::default).lock().unwrap_or_else(|e| e.into_inner())
}

fn panic_text(p: &(dyn std::any::Any + Send)) -> String {
    p.downcast_ref::<&str>()
        .map(|s| s.to_string())
        .or_else(|| p.downcast_ref::<String>().cloned())
        .unwrap_or_else(|| "unknown".into())
}

/// Runs an FFI call; a panic becomes `{"error"}` instead of unwinding into
/// Dart (which would abort the app).
fn guard(f: impl FnOnce() -> *mut c_char) -> *mut c_char {
    log_panics();
    catch_unwind(AssertUnwindSafe(f)).unwrap_or_else(|p| err(format!("maian_p2p failed: {}", panic_text(&*p))))
}

/// [guard] for the calls that return a number: [failed] on a panic.
fn guard_i32(failed: i32, f: impl FnOnce() -> i32) -> i32 {
    log_panics();
    catch_unwind(AssertUnwindSafe(f)).unwrap_or(failed)
}

static NEXT: AtomicI64 = AtomicI64::new(1);

fn out(v: Value) -> *mut c_char {
    CString::new(v.to_string()).unwrap_or_default().into_raw()
}

fn err(e: impl std::fmt::Display) -> *mut c_char {
    out(json!({ "error": e.to_string() }))
}

pub fn hex(b: &[u8]) -> String {
    b.iter().map(|x| format!("{x:02x}")).collect()
}

pub fn parse_secret(s: &str) -> Result<SecretKey, String> {
    let s = s.trim();
    if s.len() != 64 {
        return Err("secret must be 64 hex characters".into());
    }
    let mut b = [0u8; 32];
    for (i, chunk) in s.as_bytes().chunks(2).enumerate() {
        let h = std::str::from_utf8(chunk).map_err(|_| "bad hex")?;
        b[i] = u8::from_str_radix(h, 16).map_err(|_| "bad hex")?;
    }
    Ok(SecretKey::from_bytes(&b))
}

pub fn parse_id(s: &str) -> Result<EndpointId, String> {
    EndpointId::from_str(s.trim()).map_err(|e| format!("bad endpoint id {s:?}: {e}"))
}

/// TLS 1.3 crypto provider preferring post-quantum hybrid key exchange
/// (`X25519MLKEM768`) with classical fallbacks for n0 relays and older peers.
pub(crate) fn pq_provider() -> Arc<rustls::crypto::CryptoProvider> {
    static PROVIDER: OnceLock<Arc<rustls::crypto::CryptoProvider>> = OnceLock::new();
    PROVIDER
        .get_or_init(|| {
            use rustls::crypto::aws_lc_rs::{self, kx_group};
            let mut p = aws_lc_rs::default_provider();
            p.kx_groups = vec![
                kx_group::X25519MLKEM768,
                kx_group::X25519,
                kx_group::SECP256R1,
                kx_group::SECP384R1,
            ];
            Arc::new(p)
        })
        .clone()
}

fn is_local_or_private_host(host: &str) -> bool {
    let h = host.trim_start_matches('[').trim_end_matches(']');
    if h.eq_ignore_ascii_case("localhost") {
        return true;
    }
    match h.parse::<std::net::IpAddr>() {
        Ok(std::net::IpAddr::V4(ip)) => ip.is_loopback() || ip.is_private() || ip.is_link_local(),
        Ok(std::net::IpAddr::V6(ip)) => ip.is_loopback() || ip.is_unique_local() || ip.is_unicast_link_local(),
        Err(_) => false,
    }
}

/// A self-hosted relay's URL: https:// (or http:// on loopback/LAN only)
/// with a host. None for n0's relays.
pub fn parse_relay(v: &Value) -> Result<Option<RelayUrl>, String> {
    let Some(s) = v["relay"].as_str().map(str::trim).filter(|s| !s.is_empty()) else {
        return Ok(None);
    };
    let u = RelayUrl::from_str(s).map_err(|e| format!("bad relay URL {s:?}: {e}"))?;
    let host = u.host_str().unwrap_or("");
    if host.is_empty() || !matches!(u.scheme(), "https" | "http") {
        return Err(format!("bad relay URL {s:?}: needs https:// and a host"));
    }
    if u.scheme() == "http" && !is_local_or_private_host(host) {
        return Err(format!("bad relay URL {s:?}: public relays must use https://"));
    }
    Ok(Some(u))
}

/// Parses a start config (see the crate docs) into a key, a role and the
/// relay.
pub fn parse_config(v: &Value) -> Result<(SecretKey, Role, Option<RelayUrl>), String> {
    let secret = parse_secret(v["secret"].as_str().ok_or("missing secret")?)?;
    let addr = |k: &str, d: &str| -> Result<SocketAddr, String> {
        let s = v[k].as_str().unwrap_or(d);
        s.parse().map_err(|e| format!("bad {k} address {s:?}: {e}"))
    };
    let role = if let Some(peer) = v["dial"].as_str() {
        let also = v["also"].as_array().into_iter().flatten();
        let also = also
            .map(|o| Ok((parse_id(o["id"].as_str().ok_or("missing id in also")?)?, parse_addrs(&o["addrs"]))))
            .collect::<Result<_, String>>()?;
        Role::Dial { peer: parse_id(peer)?, also, listen: addr("listen", "127.0.0.1:0")? }
    } else if v["serve"].is_string() {
        Role::Serve { gate: parse_gate(v)?, target: addr("serve", "")? }
    } else {
        return Err("config needs \"dial\" or \"serve\"".into());
    };
    let (Role::Dial { listen: a, .. } | Role::Serve { target: a, .. }) = &role;
    if !a.ip().is_loopback() {
        return Err(format!("{a} is not a loopback address"));
    }
    Ok((secret, role, parse_relay(v)?))
}

/// A list of `"ip:port"` strings; entries that aren't one are skipped (an
/// address the other side reported wrongly must not stop the dial).
pub fn parse_addrs(v: &Value) -> Vec<SocketAddr> {
    v.as_array()
        .map(|a| a.iter().filter_map(|x| x.as_str()?.trim().parse().ok()).collect())
        .unwrap_or_default()
}

/// Who a serving tunnel lets in: `{"allow": [ids], "pairing": addr|null}`.
/// "*" in `allow` admits any key (the CLI's tests only); an empty list
/// admits none.
pub fn parse_gate(v: &Value) -> Result<Gate, String> {
    let ids: Vec<&str> = v["allow"]
        .as_array()
        .map(|a| a.iter().filter_map(|x| x.as_str()).collect())
        .unwrap_or_default();
    let any = ids.contains(&"*");
    let allow = ids.into_iter().filter(|x| *x != "*").map(parse_id).collect::<Result<_, _>>()?;
    let pairing = match v["pairing"].as_str() {
        None => None,
        Some(p) => {
            let a: SocketAddr = p.parse().map_err(|e| format!("bad pairing address {p:?}: {e}"))?;
            if !a.ip().is_loopback() {
                return Err(format!("{a} is not a loopback address"));
            }
            Some(a)
        }
    };
    let keys = |k: &str| -> Result<_, String> {
        let list = v[k].as_array().into_iter().flatten();
        list.filter_map(|x| x.as_str()).map(parse_id).collect()
    };
    Ok(Gate { allow, any, pairing, deny: keys("deny")?, aside: keys("aside")? })
}

/// The friend endpoint's gate: `{"allow": [ids], "open": bool}`.
pub fn parse_friend_gate(v: &Value) -> Result<friends::FriendGate, String> {
    let allow = v["allow"]
        .as_array()
        .map(|a| a.iter().filter_map(|x| x.as_str()).map(parse_id).collect::<Result<_, _>>())
        .transpose()?
        .unwrap_or_default();
    Ok(friends::FriendGate { allow, open: v["open"].as_bool().unwrap_or(false) })
}

unsafe fn arg<'a>(p: *const c_char) -> Result<&'a str, String> {
    if p.is_null() {
        return Err("null argument".into());
    }
    unsafe { CStr::from_ptr(p) }.to_str().map_err(|_| "argument is not UTF-8".into())
}

#[unsafe(no_mangle)]
pub extern "C" fn maian_p2p_keygen() -> *mut c_char {
    guard(|| {
        let k = SecretKey::generate();
        out(json!({ "secret": hex(&k.to_bytes()), "id": k.public().to_string() }))
    })
}

/// The peer's addresses changed: the next dial carries `addrs` (a JSON
/// list of "ip:port").
///
/// # Safety
/// `addrs` is a NUL-terminated UTF-8 string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn maian_p2p_set_known(handle: i64, addrs: *const c_char) -> *mut c_char {
    guard(|| {
        let r = (|| {
            let v: Value = serde_json::from_str(unsafe { arg(addrs) }?).map_err(|e| e.to_string())?;
            let _rt = runtime().enter();
            match tunnels().get(&handle) {
                Some(t) => t.set_known(parse_addrs(&v)),
                None => Err("unknown handle".into()),
            }
        })();
        match r {
            Ok(()) => out(json!({ "ok": true })),
            Err(e) => err(e),
        }
    })
}

/// # Safety
/// `config` is a NUL-terminated UTF-8 string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn maian_p2p_start(config: *const c_char) -> *mut c_char {
    guard(|| {
        let r = (|| {
            let v: Value = serde_json::from_str(unsafe { arg(config) }?).map_err(|e| e.to_string())?;
            let (secret, role, relay) = parse_config(&v)?;
            let port = v["port"].as_u64().and_then(|p| u16::try_from(p).ok());
            let known = parse_addrs(&v["addrs"]);
            let t = runtime().block_on(Tunnel::start(secret, role, relay, port, known))?;
            let mut reply = json!({
                "id": t.id().to_string(),
                "local": t.local.map(|a| a.to_string()),
                "port_error": t.port_error,
            });
            let h = NEXT.fetch_add(1, Ordering::Relaxed);
            tunnels().insert(h, t);
            reply["handle"] = json!(h);
            Ok::<_, String>(reply)
        })();
        match r {
            Ok(v) => out(v),
            Err(e) => err(e),
        }
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn maian_p2p_status(handle: i64) -> *mut c_char {
    guard(|| {
        let _rt = runtime().enter();
        match tunnels().get(&handle) {
            Some(t) => out(t.status()),
            None => err("unknown handle"),
        }
    })
}

/// The tunnel's events from `since` on (see [paths::Log::read]), waiting
/// up to `wait_ms` for one when there are none yet. Blocks: call it from a
/// helper thread. A stopped or unknown tunnel answers at once.
#[unsafe(no_mangle)]
pub extern "C" fn maian_p2p_events(handle: i64, since: i64, wait_ms: i32) -> *mut c_char {
    guard(|| {
        // The map's lock is not held while waiting.
        let log = tunnels().get(&handle).map(|t| t.log());
        match log {
            Some(l) => out(l.read(since.max(0) as u64, std::time::Duration::from_millis(wait_ms.clamp(0, 60_000) as u64))),
            None => out(json!({ "events": [], "next": since, "stopped": true, "error": "unknown handle" })),
        }
    })
}

/// The OS reports a network change: iroh looks again at once. 0, -1 for
/// an unknown handle, -2 if it failed.
#[unsafe(no_mangle)]
pub extern "C" fn maian_p2p_network_change(handle: i64) -> i32 {
    guard_i32(-2, || {
        let t = tunnels();
        match t.get(&handle) {
            Some(t) => {
                runtime().block_on(t.network_change());
                0
            }
            None => -1,
        }
    })
}

/// # Safety
/// `gate` is a NUL-terminated UTF-8 string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn maian_p2p_set(handle: i64, gate: *const c_char) -> *mut c_char {
    guard(|| {
        let r = (|| {
            let v: Value = serde_json::from_str(unsafe { arg(gate) }?).map_err(|e| e.to_string())?;
            let g = parse_gate(&v)?;
            let _rt = runtime().enter();
            match tunnels().get(&handle) {
                Some(t) => t.set(g),
                None => Err("unknown handle".into()),
            }
        })();
        match r {
            Ok(()) => out(json!({ "ok": true })),
            Err(e) => err(e),
        }
    })
}

/// # Safety
/// `text` is a NUL-terminated UTF-8 string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn maian_p2p_qr_svg(text: *const c_char) -> *mut c_char {
    guard(|| match unsafe { arg(text) }.and_then(qr::svg) {
        Ok(svg) => out(json!({ "svg": svg })),
        Err(e) => err(e),
    })
}

/// # Safety
/// `luma` points to at least `stride * (h - 1) + w` readable bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn maian_p2p_qr_scan(luma: *const u8, w: i32, h: i32, stride: i32) -> *mut c_char {
    guard(|| {
        if luma.is_null() || w <= 0 || h <= 0 || stride < w {
            return out(json!({}));
        }
        let (w, h, stride) = (w as usize, h as usize, stride as usize);
        let data = unsafe { std::slice::from_raw_parts(luma, stride * (h - 1) + w) };
        match qr::scan(data, w, h, stride) {
            Some(t) => out(json!({ "text": t })),
            None => out(json!({})),
        }
    })
}

/// 0, -1 for an unknown handle, -2 if stopping failed.
#[unsafe(no_mangle)]
pub extern "C" fn maian_p2p_stop(handle: i64) -> i32 {
    guard_i32(-2, || {
        let t = tunnels().remove(&handle);
        match t {
            Some(t) => {
                runtime().block_on(t.stop());
                0
            }
            None => -1,
        }
    })
}

/// Stops every tunnel in this process. A new Dart engine calls it first: on
/// Android the engine can be destroyed and started again while the process
/// (and this library) lives on, and a tunnel left behind by the old one
/// would hold the same key and fight the new one at the relay. -2 if
/// stopping failed.
///
/// Tunnels only: the remote link sweeps when it first starts, which can be
/// long after this engine's friend endpoint came up (falling back from the
/// LAN, pairing), and stopping that would leave Friends holding a dead
/// handle. A friend endpoint is stopped by its own `maian_friends_stop`.
#[unsafe(no_mangle)]
pub extern "C" fn maian_p2p_stop_all() -> i32 {
    guard_i32(-2, || {
        let all: Vec<Tunnel> = tunnels().drain().map(|(_, t)| t).collect();
        let n = all.len() as i32;
        for t in all {
            runtime().block_on(t.stop());
        }
        n
    })
}

// ── Friend endpoint (5.3) ──

fn friend_map() -> MutexGuard<'static, HashMap<i64, Arc<friends::Friends>>> {
    static F: OnceLock<Mutex<HashMap<i64, Arc<friends::Friends>>>> = OnceLock::new();
    log_panics();
    F.get_or_init(Default::default).lock().unwrap_or_else(|e| e.into_inner())
}

fn friend(handle: i64) -> Option<Arc<friends::Friends>> {
    friend_map().get(&handle).cloned()
}

/// `config`: `{"secret": hex (the device friend key), "allow": [ids],
/// "open": bool, "relay": url?, "relay_only": bool (default true)}`.
/// Returns `{"handle", "id"}`.
///
/// # Safety
/// `config` is a NUL-terminated UTF-8 string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn maian_friends_start(config: *const c_char) -> *mut c_char {
    guard(|| {
        let r = (|| {
            let v: Value = serde_json::from_str(unsafe { arg(config) }?).map_err(|e| e.to_string())?;
            let secret = parse_secret(v["secret"].as_str().ok_or("missing secret")?)?;
            let gate = parse_friend_gate(&v)?;
            let relay = parse_relay(&v)?;
            let relay_only = v["relay_only"].as_bool().unwrap_or(true);
            let f = runtime().block_on(friends::Friends::start(secret, gate, relay, relay_only))?;
            let h = NEXT.fetch_add(1, Ordering::Relaxed);
            let id = f.id().to_string();
            friend_map().insert(h, Arc::new(f));
            Ok::<_, String>(json!({ "handle": h, "id": id }))
        })();
        match r {
            Ok(v) => out(v),
            Err(e) => err(e),
        }
    })
}

/// # Safety
/// `gate` is a NUL-terminated UTF-8 string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn maian_friends_set(handle: i64, gate: *const c_char) -> *mut c_char {
    guard(|| {
        let r = (|| {
            let v: Value = serde_json::from_str(unsafe { arg(gate) }?).map_err(|e| e.to_string())?;
            let g = parse_friend_gate(&v)?;
            let f = friend(handle).ok_or("unknown handle")?;
            let _rt = runtime().enter();
            f.set(g);
            Ok::<_, String>(())
        })();
        match r {
            Ok(()) => out(json!({ "ok": true })),
            Err(e) => err(e),
        }
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn maian_friends_status(handle: i64) -> *mut c_char {
    guard(|| {
        let _rt = runtime().enter();
        match friend(handle) {
            Some(f) => out(f.status()),
            None => err("unknown handle"),
        }
    })
}

/// The next request from a friend: `{"id", "peer", "body"}`, `{}` when none
/// came within `wait_ms`, `{"stopped": true}` once stopped. Blocks: call
/// it from a helper thread.
#[unsafe(no_mangle)]
pub extern "C" fn maian_friends_next(handle: i64, wait_ms: i32) -> *mut c_char {
    guard(|| match friend(handle) {
        Some(f) => out(f.next(std::time::Duration::from_millis(wait_ms.clamp(0, 60_000) as u64))),
        None => out(json!({ "stopped": true, "error": "unknown handle" })),
    })
}

/// Answers request `id` with `body`. 0, -1 when unknown or timed out.
///
/// # Safety
/// `body` is a NUL-terminated UTF-8 string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn maian_friends_reply(handle: i64, id: i64, body: *const c_char) -> i32 {
    guard_i32(-2, || {
        let Ok(b) = (unsafe { arg(body) }) else { return -1 };
        match friend(handle) {
            Some(f) if f.reply(id as u64, b.as_bytes().to_vec()) => 0,
            _ => -1,
        }
    })
}

/// `req`: `{"peer": id, "relay": url?, "body": string, "timeout_ms": n,
/// "wait_online_ms": n?}`.
/// Returns `{"body"}` or `{"error"}`. Blocks: call it from a helper thread.
///
/// # Safety
/// `req` is a NUL-terminated UTF-8 string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn maian_friends_request(handle: i64, req: *const c_char) -> *mut c_char {
    guard(|| {
        let r = (|| {
            let v: Value = serde_json::from_str(unsafe { arg(req) }?).map_err(|e| e.to_string())?;
            let peer = parse_id(v["peer"].as_str().ok_or("missing peer")?)?;
            let relay = parse_relay(&v)?;
            let body = v["body"].as_str().ok_or("missing body")?.as_bytes().to_vec();
            let t = std::time::Duration::from_millis(v["timeout_ms"].as_u64().unwrap_or(15_000).clamp(100, 60_000));
            let wait_online = v["wait_online_ms"]
                .as_u64()
                .filter(|ms| *ms > 0)
                .map(|ms| std::time::Duration::from_millis(ms.min(5_000)));
            let f = friend(handle).ok_or("unknown handle")?;
            let reply = runtime().block_on(f.request(peer, relay, body, t, wait_online))?;
            String::from_utf8(reply).map_err(|_| "reply is not UTF-8".to_string())
        })();
        match r {
            Ok(b) => out(json!({ "body": b })),
            Err(e) => err(e),
        }
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn maian_friends_network_change(handle: i64) -> i32 {
    guard_i32(-2, || match friend(handle) {
        Some(f) => {
            runtime().block_on(f.network_change());
            0
        }
        None => -1,
    })
}

/// 0, -1 for an unknown handle. Requests in flight finish with an error.
#[unsafe(no_mangle)]
pub extern "C" fn maian_friends_stop(handle: i64) -> i32 {
    guard_i32(-2, || {
        let f = friend_map().remove(&handle);
        match f {
            Some(f) => {
                stop_friend(f);
                0
            }
            None => -1,
        }
    })
}

fn stop_friend(f: Arc<friends::Friends>) {
    f.halt();
    // Another thread may still hold it (a blocked next or request) for a
    // moment; it is stopped once the last holder lets go.
    match Arc::try_unwrap(f) {
        Ok(f) => runtime().block_on(f.stop()),
        Err(f) => {
            std::thread::spawn(move || {
                let mut f = f;
                for _ in 0..200 {
                    match Arc::try_unwrap(f) {
                        Ok(inner) => return runtime().block_on(inner.stop()),
                        Err(back) => f = back,
                    }
                    std::thread::sleep(std::time::Duration::from_millis(50));
                }
            });
        }
    }
}

/// # Safety
/// `s` came from this library and is freed once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn maian_p2p_free(s: *mut c_char) {
    if !s.is_null() {
        drop(unsafe { CString::from_raw(s) });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Reads and frees a string this library returned.
    fn call(p: *mut c_char) -> Value {
        let s = unsafe { CStr::from_ptr(p) }.to_str().unwrap().to_string();
        unsafe { maian_p2p_free(p) };
        serde_json::from_str(&s).unwrap()
    }

    fn with(v: Value, f: impl FnOnce(*const c_char) -> *mut c_char) -> Value {
        let c = CString::new(v.to_string()).unwrap();
        call(f(c.as_ptr()))
    }

    // A relay nobody runs: nothing here needs the network.
    const RELAY: &str = "http://127.0.0.1:9";

    #[test]
    fn pq_provider_prefers_x25519mlkem768_and_keeps_classical_fallback() {
        let p = pq_provider();
        let names: Vec<_> = p.kx_groups.iter().map(|g| g.name()).collect();
        assert_eq!(names.first().copied(), Some(rustls::NamedGroup::X25519MLKEM768));
        assert!(names.contains(&rustls::NamedGroup::X25519));
    }

    #[test]
    fn public_http_relays_are_refused_while_local_ones_work() {
        assert!(parse_relay(&json!({ "relay": "https://relay.example.com" })).unwrap().is_some());
        assert!(parse_relay(&json!({ "relay": "http://127.0.0.1:9" })).unwrap().is_some());
        assert!(parse_relay(&json!({ "relay": "http://10.0.0.2:3340" })).unwrap().is_some());
        assert!(parse_relay(&json!({ "relay": "http://relay.example.com" })).is_err());
    }

    #[test]
    fn sweeping_tunnels_leaves_friend_endpoints_running() {
        let fk = call(maian_p2p_keygen());
        let started = with(
            json!({ "secret": fk["secret"], "allow": [], "open": true, "relay": RELAY, "relay_only": false }),
            |c| unsafe { maian_friends_start(c) },
        );
        let h = started["handle"].as_i64().unwrap_or_else(|| panic!("friends start: {started}"));

        let tk = call(maian_p2p_keygen());
        let tunnel = with(
            json!({ "secret": tk["secret"], "serve": "127.0.0.1:9", "allow": [], "relay": RELAY }),
            |c| unsafe { maian_p2p_start(c) },
        );
        let t = tunnel["handle"].as_i64().unwrap_or_else(|| panic!("tunnel start: {tunnel}"));

        // What RemoteLink._start does once per engine.
        assert!(maian_p2p_stop_all() >= 1);
        assert_eq!(maian_p2p_stop(t), -1, "the tunnel was swept");

        // The friend endpoint is still there and still serving.
        assert!(call(maian_friends_status(h)).get("error").is_none());
        assert_ne!(call(maian_friends_next(h, 0))["stopped"], true);
        let set = with(json!({ "allow": [], "open": false }), |c| unsafe { maian_friends_set(h, c) });
        assert_eq!(set["ok"], true, "{set}");
        assert_eq!(maian_friends_network_change(h), 0);

        // Until stopped on purpose; then its handle is unknown.
        assert_eq!(maian_friends_stop(h), 0);
        let next = call(maian_friends_next(h, 0));
        assert_eq!(next["stopped"], true);
        assert_eq!(next["error"], "unknown handle");
        let set = with(json!({ "allow": [], "open": false }), |c| unsafe { maian_friends_set(h, c) });
        assert_eq!(set["error"], "unknown handle");
        assert_eq!(maian_friends_network_change(h), -1);
    }
}
