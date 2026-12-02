//! maian_p2p: the phone ↔ Mac link over iroh, for Dart through `dart:ffi`.
//!
//! The C surface is nine calls. Every string crosses as UTF-8 JSON; every
//! string this library returns is freed with `maian_p2p_free`.
//!
//! ```c
//! char* maian_p2p_keygen(void);                 // {"secret": hex, "id": str}
//! char* maian_p2p_start(const char* config);    // {"handle": n, "id", "local"} | {"error"}
//! char* maian_p2p_status(int64_t handle);       // see Tunnel::status | {"error"}
//! char* maian_p2p_set(int64_t handle, const char* gate); // {"ok": true} | {"error"}
//! int32_t maian_p2p_stop(int64_t handle);       // 0, or -1 for an unknown handle
//! int32_t maian_p2p_stop_all(void);             // how many were running
//! char* maian_p2p_qr_svg(const char* text);     // {"svg"} | {"error"}
//! char* maian_p2p_qr_scan(const uint8_t* luma, int32_t w, int32_t h, int32_t stride);
//!                                               // {"text"} | {}
//! void  maian_p2p_free(char* s);
//! ```
//!
//! `config` for the phone: `{"secret": hex, "dial": "<mac id>", "listen":
//! "127.0.0.1:0"}`. For the Mac: `{"secret": hex, "serve": "127.0.0.1:<port>"}`
//! plus a gate: `"allow": ["<phone id>"]` (empty admits no one) and, while
//! pairing is open, `"pairing": "127.0.0.1:<port>"`. `maian_p2p_set` takes
//! a gate alone. Either side may add `"relay": "https://…"`, a self-hosted
//! iroh-relay used instead of n0's (both sides must name the same one).

pub mod qr;
pub mod tunnel;

use std::{
    collections::HashMap,
    ffi::{CStr, CString, c_char},
    net::SocketAddr,
    str::FromStr,
    sync::{
        Mutex, OnceLock,
        atomic::{AtomicI64, Ordering},
    },
};

use iroh::{EndpointId, RelayUrl, SecretKey};
use serde_json::{Value, json};
use tunnel::{Gate, Role, Tunnel};

fn runtime() -> &'static tokio::runtime::Runtime {
    static RT: OnceLock<tokio::runtime::Runtime> = OnceLock::new();
    RT.get_or_init(|| {
        tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .thread_name("maian-p2p")
            .enable_all()
            .build()
            .expect("tokio runtime")
    })
}

fn tunnels() -> &'static Mutex<HashMap<i64, Tunnel>> {
    static T: OnceLock<Mutex<HashMap<i64, Tunnel>>> = OnceLock::new();
    T.get_or_init(Default::default)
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

/// A self-hosted relay's URL: http(s) with a host. None for n0's relays.
pub fn parse_relay(v: &Value) -> Result<Option<RelayUrl>, String> {
    let Some(s) = v["relay"].as_str().map(str::trim).filter(|s| !s.is_empty()) else {
        return Ok(None);
    };
    let u = RelayUrl::from_str(s).map_err(|e| format!("bad relay URL {s:?}: {e}"))?;
    if !matches!(u.scheme(), "https" | "http") || u.host_str().unwrap_or("").is_empty() {
        return Err(format!("bad relay URL {s:?}: needs https:// and a host"));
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
        Role::Dial { peer: parse_id(peer)?, listen: addr("listen", "127.0.0.1:0")? }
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
    Ok(Gate { allow, any, pairing })
}

unsafe fn arg<'a>(p: *const c_char) -> Result<&'a str, String> {
    if p.is_null() {
        return Err("null argument".into());
    }
    unsafe { CStr::from_ptr(p) }.to_str().map_err(|_| "argument is not UTF-8".into())
}

#[unsafe(no_mangle)]
pub extern "C" fn maian_p2p_keygen() -> *mut c_char {
    let k = SecretKey::generate();
    out(json!({ "secret": hex(&k.to_bytes()), "id": k.public().to_string() }))
}

/// # Safety
/// `config` is a NUL-terminated UTF-8 string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn maian_p2p_start(config: *const c_char) -> *mut c_char {
    let r = (|| {
        let v: Value = serde_json::from_str(unsafe { arg(config) }?).map_err(|e| e.to_string())?;
        let (secret, role, relay) = parse_config(&v)?;
        let t = runtime().block_on(Tunnel::start(secret, role, relay))?;
        let reply = json!({
            "id": t.id().to_string(),
            "local": t.local.map(|a| a.to_string()),
        });
        let h = NEXT.fetch_add(1, Ordering::Relaxed);
        tunnels().lock().unwrap().insert(h, t);
        let mut reply = reply;
        reply["handle"] = json!(h);
        Ok::<_, String>(reply)
    })();
    match r {
        Ok(v) => out(v),
        Err(e) => err(e),
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn maian_p2p_status(handle: i64) -> *mut c_char {
    let _rt = runtime().enter();
    match tunnels().lock().unwrap().get(&handle) {
        Some(t) => out(t.status()),
        None => err("unknown handle"),
    }
}

/// # Safety
/// `gate` is a NUL-terminated UTF-8 string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn maian_p2p_set(handle: i64, gate: *const c_char) -> *mut c_char {
    let r = (|| {
        let v: Value = serde_json::from_str(unsafe { arg(gate) }?).map_err(|e| e.to_string())?;
        let g = parse_gate(&v)?;
        let _rt = runtime().enter();
        match tunnels().lock().unwrap().get(&handle) {
            Some(t) => t.set(g),
            None => Err("unknown handle".into()),
        }
    })();
    match r {
        Ok(()) => out(json!({ "ok": true })),
        Err(e) => err(e),
    }
}

/// # Safety
/// `text` is a NUL-terminated UTF-8 string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn maian_p2p_qr_svg(text: *const c_char) -> *mut c_char {
    match unsafe { arg(text) }.and_then(qr::svg) {
        Ok(svg) => out(json!({ "svg": svg })),
        Err(e) => err(e),
    }
}

/// # Safety
/// `luma` points to at least `stride * (h - 1) + w` readable bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn maian_p2p_qr_scan(luma: *const u8, w: i32, h: i32, stride: i32) -> *mut c_char {
    if luma.is_null() || w <= 0 || h <= 0 || stride < w {
        return out(json!({}));
    }
    let (w, h, stride) = (w as usize, h as usize, stride as usize);
    let data = unsafe { std::slice::from_raw_parts(luma, stride * (h - 1) + w) };
    match qr::scan(data, w, h, stride) {
        Some(t) => out(json!({ "text": t })),
        None => out(json!({})),
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn maian_p2p_stop(handle: i64) -> i32 {
    let t = tunnels().lock().unwrap().remove(&handle);
    match t {
        Some(t) => {
            runtime().block_on(t.stop());
            0
        }
        None => -1,
    }
}

/// Stops every tunnel in this process. A new Dart engine calls it first: on
/// Android the engine can be destroyed and started again while the process
/// (and this library) lives on, and a tunnel left behind by the old one
/// would hold the same key and fight the new one at the relay.
#[unsafe(no_mangle)]
pub extern "C" fn maian_p2p_stop_all() -> i32 {
    let all: Vec<Tunnel> = tunnels().lock().unwrap().drain().map(|(_, t)| t).collect();
    let n = all.len() as i32;
    for t in all {
        runtime().block_on(t.stop());
    }
    n
}

/// # Safety
/// `s` came from this library and is freed once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn maian_p2p_free(s: *mut c_char) {
    if !s.is_null() {
        drop(unsafe { CString::from_raw(s) });
    }
}
