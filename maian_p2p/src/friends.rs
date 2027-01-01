//! The friend endpoint (Friends plan, 5.3): small request/reply messages
//! between households, over its own iroh endpoint and its own ALPN.
//!
//! It is not the tunnel. It runs with the device's *friend* key (never the
//! tunnel key), advertises only `maian/friends/1`, and forwards nothing to
//! any socket: each request is handed to Dart ([Friends::next]), which
//! answers it ([Friends::reply]) after checking it against the friend
//! protocol's allowlist. There is no route from here to the household HTTP
//! API.
//!
//! Framing, one QUIC stream per request: `u32` big-endian length, then the
//! body; the reply comes back the same way on the same stream. Bodies are
//! at most [MAX_BODY] bytes.
//!
//! Who gets in: keys on a friend's roster ([FriendGate::allow]); while an
//! invite is active ([FriendGate::open]), any key within the stranger budget
//! ([MAX_STRANGERS] concurrent, [STRANGER_TTL] per connection, and
//! [STRANGER_RATE_PER_MIN] requests/minute globally). Dart only accepts an
//! `add_request` from strangers.

use std::{
    collections::{HashMap, HashSet, VecDeque},
    sync::{
        Arc, Condvar, Mutex,
        atomic::{AtomicU64, Ordering},
    },
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};

use iroh::{
    Endpoint, EndpointAddr, EndpointId, RelayMap, RelayMode, RelayUrl, SecretKey, Watcher,
    address_lookup::{DnsAddressLookup, PkarrResolver},
    endpoint::{Connection, RecvStream, SendStream, presets},
};
use serde_json::{Value, json};
use tokio::{
    sync::{OwnedSemaphorePermit, Semaphore, oneshot},
    task::JoinHandle,
};

use crate::paths::Log;

pub const ALPN: &[u8] = b"maian/friends/1";

/// The largest request or reply.
pub const MAX_BODY: usize = 256 * 1024;

/// Requests handed to Dart and not yet answered, at most.
const PENDING_MAX: usize = 64;

/// Requests one connection may have in flight at once.
const PER_CONN: usize = 4;

/// How long Dart has to answer a request.
const REPLY_TIMEOUT: Duration = Duration::from_secs(15);
const CONNECT_TIMEOUT: Duration = Duration::from_secs(20);
/// How long to wait before dialing a key discovery didn't know yet.
const DIAL_RETRY: Duration = Duration::from_millis(750);

/// How long a key that isn't a friend's may stay connected while an invite
/// is active (P1 stranger budget).
const STRANGER_TTL: Duration = Duration::from_secs(30);

/// Concurrent non-admitted connections allowed at once so a leaked link
/// cannot starve existing friends.
const MAX_STRANGERS: usize = 8;

/// Global cap on stranger requests per rolling minute.
const STRANGER_RATE_PER_MIN: usize = 20;

/// Maximum per-peer dial entries retained for diagnostics.
const MAX_DIAL_HISTORY: usize = 64;

#[derive(Clone, Debug, Default)]
pub struct FriendGate {
    pub allow: HashSet<EndpointId>,
    pub open: bool,
}

impl FriendGate {
    fn admits(&self, id: &EndpointId) -> bool {
        self.allow.contains(id)
    }
}

struct Waiting {
    id: u64,
    peer: EndpointId,
    body: Vec<u8>,
    reply: oneshot::Sender<Vec<u8>>,
}

#[derive(Clone, Debug)]
struct LastDial {
    peer: String,
    at: u64,
    ms: u64,
    result: &'static str,
}

impl LastDial {
    fn to_json(&self) -> Value {
        json!({
            "peer": self.peer,
            "at": self.at,
            "ms": self.ms,
            "result": self.result,
        })
    }
}

struct InboundConn {
    conn: Connection,
    stranger_permit: Option<Arc<Mutex<Option<OwnedSemaphorePermit>>>>,
}

struct Shared {
    gate: Mutex<FriendGate>,
    queue: Mutex<VecDeque<Waiting>>,
    ready: Condvar,
    taken: Mutex<HashMap<u64, oneshot::Sender<Vec<u8>>>>,
    inbound: Mutex<HashMap<EndpointId, InboundConn>>,
    outbound: tokio::sync::Mutex<HashMap<EndpointId, Connection>>,
    strangers: Arc<Semaphore>,
    stranger_ttl: Duration,
    stranger_reqs: Mutex<VecDeque<Instant>>,
    last_dial: Mutex<Option<LastDial>>,
    dials: Mutex<HashMap<EndpointId, LastDial>>,
    next_id: AtomicU64,
    requests_in: AtomicU64,
    requests_out: AtomicU64,
    refused: AtomicU64,
    last_error: Mutex<Option<String>>,
    stopped: std::sync::atomic::AtomicBool,
    log: Arc<Log>,
}

impl Default for Shared {
    fn default() -> Self {
        Self {
            gate: Default::default(),
            queue: Default::default(),
            ready: Default::default(),
            taken: Default::default(),
            inbound: Default::default(),
            outbound: Default::default(),
            strangers: Arc::new(Semaphore::new(MAX_STRANGERS)),
            stranger_ttl: STRANGER_TTL,
            stranger_reqs: Default::default(),
            last_dial: Default::default(),
            dials: Default::default(),
            next_id: Default::default(),
            requests_in: Default::default(),
            requests_out: Default::default(),
            refused: Default::default(),
            last_error: Default::default(),
            stopped: Default::default(),
            log: Default::default(),
        }
    }
}

impl Shared {
    fn error(&self, e: impl std::fmt::Display) {
        *self.last_error.lock().unwrap() = Some(e.to_string());
    }

    fn pending(&self) -> usize {
        let q = self.queue.lock().unwrap().len();
        let t = self.taken.lock().unwrap().len();
        q + t
    }

    fn take_stranger_rate(&self) -> bool {
        let now = Instant::now();
        let mut q = self.stranger_reqs.lock().unwrap();
        if let Some(cutoff) = now.checked_sub(Duration::from_secs(60)) {
            while q.front().is_some_and(|t| *t < cutoff) {
                q.pop_front();
            }
        }
        if q.len() >= STRANGER_RATE_PER_MIN {
            return false;
        }
        q.push_back(now);
        true
    }

    fn record_dial(&self, peer: EndpointId, elapsed: Duration, result: &'static str) {
        let at = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|d| d.as_millis() as u64)
            .unwrap_or(0);
        let entry = LastDial {
            peer: peer.to_string(),
            at,
            ms: elapsed.as_millis() as u64,
            result,
        };
        *self.last_dial.lock().unwrap() = Some(entry.clone());
        let mut dials = self.dials.lock().unwrap();
        if dials.len() >= MAX_DIAL_HISTORY && !dials.contains_key(&peer) {
            if let Some(oldest) = dials.iter().min_by_key(|(_, d)| d.at).map(|(k, _)| *k) {
                dials.remove(&oldest);
            }
        }
        dials.insert(peer, entry);
    }
}

fn classify_dial_error(err: &str) -> &'static str {
    if err.contains("timed out") || err.contains("timeout") {
        "timeout"
    } else if err.contains("not a friend") || err.contains("add window over") || err.contains("busy") {
        "refused"
    } else if err.contains("addressing") || err.contains("no address") {
        "no_address"
    } else {
        "closed"
    }
}

pub struct Friends {
    endpoint: Endpoint,
    relay: Option<RelayUrl>,
    relay_only: bool,
    shared: Arc<Shared>,
    tasks: Vec<JoinHandle<()>>,
}

fn reply_error(reason: &str) -> Vec<u8> {
    json!({ "v": 1, "type": "error", "body": { "reason": reason } }).to_string().into_bytes()
}

impl Friends {
    /// `relay`: a self-hosted relay, or None for n0's. `relay_only`: no IP
    /// transports at all, so friends never learn this device's addresses
    /// (Q10). iroh 1.5 can't keep one connection on the relay while others
    /// go direct, so this is the whole endpoint's setting.
    pub async fn start(
        secret: SecretKey,
        gate: FriendGate,
        relay: Option<RelayUrl>,
        relay_only: bool,
    ) -> Result<Friends, String> {
        let mut b = match &relay {
            None => Endpoint::builder(presets::N0),
            // F18: keep n0 address resolvers even with a custom relay so a
            // self-hosted household can still reach n0-hosted friends without
            // publishing its own address to n0.
            Some(u) => Endpoint::builder(presets::Minimal)
                .address_lookup(PkarrResolver::n0_dns())
                .address_lookup(DnsAddressLookup::n0_dns())
                .relay_mode(RelayMode::Custom(RelayMap::from(u.clone()))),
        }
        .crypto_provider(crate::pq_provider())
        .secret_key(secret)
        .alpns(vec![ALPN.to_vec()]);
        if relay_only {
            b = b.clear_ip_transports();
        }
        let endpoint = b.bind().await.map_err(|e| format!("bind: {e}"))?;
        let shared = Arc::new(Shared::default());
        *shared.gate.lock().unwrap() = gate;
        let tasks = vec![tokio::spawn(serve(endpoint.clone(), shared.clone()))];
        Ok(Friends { endpoint, relay, relay_only, shared, tasks })
    }

    pub fn id(&self) -> EndpointId {
        self.endpoint.id()
    }

    pub fn log(&self) -> Arc<Log> {
        self.shared.log.clone()
    }

    pub async fn network_change(&self) {
        self.endpoint.network_change().await;
    }

    /// Changes who gets in; a connection of a key no longer let in closes,
    /// and a stranger promoted to an admitted friend frees its stranger slot.
    pub fn set(&self, gate: FriendGate) {
        // Update `gate` first and drop its lock before touching `inbound` so
        // `set()` and `status()` can never invert lock order (B2).
        let open = gate.open;
        let allow = gate.allow.clone();
        *self.shared.gate.lock().unwrap() = gate;

        let mut inbound = self.shared.inbound.lock().unwrap();
        inbound.retain(|id, entry| {
            let admitted = allow.contains(id);
            if admitted {
                if let Some(slot) = &entry.stranger_permit {
                    slot.lock().unwrap().take();
                }
            }
            let keep = admitted || open;
            if !keep {
                entry.conn.close(1u32.into(), b"not a friend");
            }
            keep
        });
    }

    /// The next request from a friend, waiting up to `wait`: `{"id", "peer",
    /// "body"}`, or `{}` when none came. Blocks: call from a helper thread.
    pub fn next(&self, wait: Duration) -> Value {
        let s = &self.shared;
        let mut q = s.queue.lock().unwrap();
        if q.is_empty() && !s.stopped.load(Ordering::Relaxed) {
            q = s.ready.wait_timeout(q, wait).unwrap().0;
        }
        if s.stopped.load(Ordering::Relaxed) {
            return json!({ "stopped": true });
        }
        let Some(w) = q.pop_front() else { return json!({}) };
        drop(q);
        s.taken.lock().unwrap().insert(w.id, w.reply);
        // Bodies were checked to be UTF-8 when they arrived.
        json!({
            "id": w.id,
            "peer": w.peer.to_string(),
            "body": String::from_utf8_lossy(&w.body),
        })
    }

    /// Answers request `id`. False when it timed out or is unknown.
    pub fn reply(&self, id: u64, body: Vec<u8>) -> bool {
        let tx = self.shared.taken.lock().unwrap().remove(&id);
        match tx {
            Some(tx) => tx.send(body).is_ok(),
            None => false,
        }
    }

    /// Sends `body` to friend device `peer` and returns its reply.
    /// When `wait_online` is set and the home relay is not connected yet,
    /// waits up to `wait_online` for the endpoint to come online before
    /// dialing (fixes cold-start cellular timeouts, F10).
    pub async fn request(
        &self,
        peer: EndpointId,
        relay: Option<RelayUrl>,
        body: Vec<u8>,
        timeout: Duration,
        wait_online: Option<Duration>,
    ) -> Result<Vec<u8>, String> {
        if body.len() > MAX_BODY {
            return Err("too large".into());
        }
        self.shared.requests_out.fetch_add(1, Ordering::Relaxed);
        let started = Instant::now();
        if let Some(wait) = wait_online
            && !wait.is_zero()
            && !self.is_online()
        {
            let _ = tokio::time::timeout(wait, self.endpoint.online()).await;
        }
        // F18: never substitute our own self-hosted relay for a peer whose
        // roster has none (they live on n0 and are resolved via Pkarr/DNS).
        let conn = match self.connection(peer, relay, timeout.min(CONNECT_TIMEOUT)).await {
            Ok(c) => c,
            Err(e) => {
                self.shared.record_dial(peer, started.elapsed(), classify_dial_error(&e));
                return Err(e);
            }
        };
        let r = tokio::time::timeout(timeout, async {
            let (mut send, mut recv) = conn.open_bi().await.map_err(|e| format!("open: {e}"))?;
            write_frame(&mut send, &body).await?;
            let _ = send.finish();
            read_frame(&mut recv).await
        })
        .await
        .map_err(|_| "timed out".to_string())
        .and_then(|r| r);
        match &r {
            Ok(_) => self.shared.record_dial(peer, started.elapsed(), "ok"),
            Err(e) => {
                // A broken connection is dialed afresh next time.
                self.shared.outbound.lock().await.remove(&peer);
                let detail = conn
                    .close_reason()
                    .map(|r| format!("{e} ({r})"))
                    .unwrap_or_else(|| e.clone());
                self.shared.record_dial(peer, started.elapsed(), classify_dial_error(&detail));
            }
        }
        r
    }

    fn is_online(&self) -> bool {
        self.endpoint
            .home_relay_status()
            .get()
            .into_iter()
            .any(|r| r.is_connected())
    }

    /// A cached connection to `peer`, or a new one. A key that discovery
    /// doesn't know yet (an endpoint that only just started publishing) is
    /// tried again until `limit`; the cache isn't locked while dialing, so
    /// one slow friend doesn't hold up the others.
    async fn connection(
        &self,
        peer: EndpointId,
        relay: Option<RelayUrl>,
        limit: Duration,
    ) -> Result<Connection, String> {
        if let Some(c) = self.shared.outbound.lock().await.get(&peer)
            && c.close_reason().is_none()
        {
            return Ok(c.clone());
        }
        let mut to = EndpointAddr::new(peer);
        if let Some(u) = relay {
            to = to.with_relay_url(u);
        }
        let deadline = tokio::time::Instant::now() + limit;
        let c = loop {
            let left = deadline.saturating_duration_since(tokio::time::Instant::now());
            match tokio::time::timeout(left, self.endpoint.connect(to.clone(), ALPN)).await {
                Err(_) => return Err("connect: timed out".into()),
                Ok(Ok(c)) => break c,
                Ok(Err(e)) => {
                    let e = e.to_string();
                    if !e.contains("addressing") || left < DIAL_RETRY {
                        return Err(format!("connect: {e}"));
                    }
                    tokio::time::sleep(DIAL_RETRY).await;
                }
            }
        };
        self.shared.log.push("friend.up", json!({ "peer": peer.to_string(), "dir": "out" }));
        let mut out = self.shared.outbound.lock().await;
        if let Some(old) = out.insert(peer, c.clone()) {
            old.close(0u32.into(), b"replaced");
        }
        Ok(c)
    }

    pub fn status(&self) -> Value {
        let s = &self.shared;
        let addr = self.endpoint.addr();
        let (open, allowed) = {
            let g = s.gate.lock().unwrap();
            (g.open, g.allow.len())
        };
        let last_dial = s.last_dial.lock().unwrap().as_ref().map(LastDial::to_json);
        let dials: serde_json::Map<String, Value> = s
            .dials
            .lock()
            .unwrap()
            .iter()
            .map(|(k, v)| (k.to_string(), v.to_json()))
            .collect();
        let inbound = s.inbound.lock().unwrap().len();
        let pending = s.pending();
        let last_error = s.last_error.lock().unwrap().clone();
        json!({
            "id": self.endpoint.id().to_string(),
            "pq": true,
            "relay": self.relay.as_ref().map(|u| u.to_string()),
            "relay_only": self.relay_only,
            "online": self.is_online(),
            "home_relay": addr.relay_urls().next().map(|u| u.to_string()),
            "open": open,
            "allowed": allowed,
            "inbound": inbound,
            "strangers": MAX_STRANGERS.saturating_sub(s.strangers.available_permits()),
            "pending": pending,
            "requests_in": s.requests_in.load(Ordering::Relaxed),
            "requests_out": s.requests_out.load(Ordering::Relaxed),
            "refused": s.refused.load(Ordering::Relaxed),
            "last_error": last_error,
            "last_dial": last_dial,
            "dials": dials,
        })
    }

    /// Wakes a blocked [Friends::next] for good, before [Friends::stop].
    pub fn halt(&self) {
        self.shared.stopped.store(true, Ordering::Relaxed);
        self.shared.ready.notify_all();
    }

    pub async fn stop(self) {
        self.halt();
        let s = &self.shared;
        s.log.stop();
        for t in &self.tasks {
            t.abort();
        }
        for (_, entry) in s.inbound.lock().unwrap().drain() {
            if let Some(slot) = &entry.stranger_permit {
                slot.lock().unwrap().take();
            }
            entry.conn.close(0u32.into(), b"stopped");
        }
        for (_, c) in s.outbound.lock().await.drain() {
            c.close(0u32.into(), b"stopped");
        }
        self.endpoint.close().await;
    }
}

async fn write_frame(send: &mut SendStream, body: &[u8]) -> Result<(), String> {
    send.write_all(&(body.len() as u32).to_be_bytes()).await.map_err(|e| format!("write: {e}"))?;
    send.write_all(body).await.map_err(|e| format!("write: {e}"))
}

async fn read_frame(recv: &mut RecvStream) -> Result<Vec<u8>, String> {
    let mut len = [0u8; 4];
    recv.read_exact(&mut len).await.map_err(|e| format!("read: {e}"))?;
    let n = u32::from_be_bytes(len) as usize;
    if n > MAX_BODY {
        return Err("too large".into());
    }
    let mut body = vec![0u8; n];
    recv.read_exact(&mut body).await.map_err(|e| format!("read: {e}"))?;
    Ok(body)
}

async fn serve(endpoint: Endpoint, s: Arc<Shared>) {
    while let Some(incoming) = endpoint.accept().await {
        let s = s.clone();
        tokio::spawn(async move {
            let conn = match incoming.await {
                Ok(c) => c,
                Err(e) => return s.error(format!("handshake: {e}")),
            };
            let peer = conn.remote_id();
            let (admitted, open) = {
                let g = s.gate.lock().unwrap();
                (g.admits(&peer), g.open)
            };
            if !admitted && !open {
                s.refused.fetch_add(1, Ordering::Relaxed);
                s.log.push("friend.refused", json!({ "peer": peer.to_string() }));
                conn.close(1u32.into(), b"not a friend");
                return;
            }
            let stranger_permit = if !admitted {
                let Ok(permit) = s.strangers.clone().try_acquire_owned() else {
                    s.refused.fetch_add(1, Ordering::Relaxed);
                    s.log.push("friend.busy", json!({ "peer": peer.to_string() }));
                    conn.close(2u32.into(), b"busy");
                    return;
                };
                let slot = Arc::new(Mutex::new(Some(permit)));
                let c = conn.clone();
                let s2 = s.clone();
                let ttl = s.stranger_ttl;
                let slot_ttl = slot.clone();
                tokio::spawn(async move {
                    tokio::time::sleep(ttl).await;
                    if s2.gate.lock().unwrap().admits(&c.remote_id()) {
                        slot_ttl.lock().unwrap().take();
                    } else {
                        c.close(1u32.into(), b"add window over");
                    }
                });
                Some(slot)
            } else {
                None
            };
            s.inbound.lock().unwrap().insert(
                peer,
                InboundConn { conn: conn.clone(), stranger_permit: stranger_permit.clone() },
            );
            // Re-check gate after registering in `inbound` in case `set()` promoted
            // or evicted this peer concurrently between the initial gate check and insert.
            let (admitted_now, open_now) = {
                let g = s.gate.lock().unwrap();
                (g.admits(&peer), g.open)
            };
            if admitted_now {
                if let Some(slot) = &stranger_permit {
                    slot.lock().unwrap().take();
                }
            } else if !open_now {
                let mut inbound = s.inbound.lock().unwrap();
                if inbound.get(&peer).map(|e| e.conn.stable_id()) == Some(conn.stable_id()) {
                    inbound.remove(&peer);
                }
                drop(inbound);
                if let Some(slot) = &stranger_permit {
                    slot.lock().unwrap().take();
                }
                conn.close(1u32.into(), b"not a friend");
                return;
            }
            s.log.push("friend.up", json!({ "peer": peer.to_string(), "dir": "in" }));
            let slots = Arc::new(Semaphore::new(PER_CONN));
            loop {
                let Ok(permit) = slots.clone().acquire_owned().await else { break };
                match conn.accept_bi().await {
                    Ok((send, recv)) => {
                        let s = s.clone();
                        tokio::spawn(async move {
                            one(peer, send, recv, &s).await;
                            drop(permit);
                        });
                    }
                    Err(_) => break,
                }
            }
            if let Some(slot) = &stranger_permit {
                slot.lock().unwrap().take();
            }
            let mut inbound = s.inbound.lock().unwrap();
            if inbound.get(&peer).map(|e| e.conn.stable_id()) == Some(conn.stable_id()) {
                inbound.remove(&peer);
            }
        });
    }
}

/// One request: read it, hand it to Dart, write the answer.
async fn one(peer: EndpointId, mut send: SendStream, mut recv: RecvStream, s: &Arc<Shared>) {
    let body = match tokio::time::timeout(REPLY_TIMEOUT, read_frame(&mut recv)).await {
        Ok(Ok(b)) => b,
        _ => return,
    };
    s.requests_in.fetch_add(1, Ordering::Relaxed);
    let answer = if std::str::from_utf8(&body).is_err() {
        reply_error("malformed")
    } else if !s.gate.lock().unwrap().admits(&peer) && !s.take_stranger_rate() {
        reply_error("busy")
    } else if s.pending() >= PENDING_MAX {
        reply_error("busy")
    } else {
        let (tx, rx) = oneshot::channel();
        let id = s.next_id.fetch_add(1, Ordering::Relaxed) + 1;
        s.queue.lock().unwrap().push_back(Waiting { id, peer, body, reply: tx });
        s.ready.notify_one();
        match tokio::time::timeout(REPLY_TIMEOUT, rx).await {
            Ok(Ok(b)) if b.len() <= MAX_BODY => b,
            _ => {
                s.queue.lock().unwrap().retain(|w| w.id != id);
                s.taken.lock().unwrap().remove(&id);
                reply_error("timeout")
            }
        }
    };
    if write_frame(&mut send, &answer).await.is_ok() {
        let _ = send.finish();
        // Let the reply reach the peer before the stream is dropped.
        let _ = tokio::time::timeout(Duration::from_secs(5), send.stopped()).await;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn gate(allow: &[EndpointId], open: bool) -> FriendGate {
        FriendGate { allow: allow.iter().copied().collect(), open }
    }

    /// Answers every request with "echo:" + body, from a thread like Dart's.
    fn echo(f: Arc<Friends>) {
        std::thread::spawn(move || {
            loop {
                let v = f.next(Duration::from_millis(200));
                if v["stopped"] == true {
                    break;
                }
                if let Some(id) = v["id"].as_u64() {
                    let b = format!("echo:{}", v["body"].as_str().unwrap());
                    f.reply(id, b.into_bytes());
                }
            }
        });
    }

    async fn pair(open: bool, allow_a: bool) -> (Arc<Friends>, Arc<Friends>, EndpointAddr) {
        let ka = SecretKey::generate();
        let kb = SecretKey::generate();
        // Local only: no relay, direct on loopback.
        let start = |k: SecretKey, g: FriendGate| async move {
            let ep = Endpoint::builder(presets::Minimal)
                .secret_key(k)
                .alpns(vec![ALPN.to_vec()])
                .relay_mode(RelayMode::Disabled)
                .bind()
                .await
                .unwrap();
            let shared = Arc::new(Shared::default());
            *shared.gate.lock().unwrap() = g;
            let tasks = vec![tokio::spawn(serve(ep.clone(), shared.clone()))];
            Arc::new(Friends { endpoint: ep, relay: None, relay_only: false, shared, tasks })
        };
        let a = start(ka.clone(), gate(&[], false)).await;
        let allow: Vec<EndpointId> = if allow_a { vec![ka.public()] } else { vec![] };
        let b = start(kb, gate(&allow, open)).await;
        let addr = b.endpoint.addr();
        (a, b, addr)
    }

    async fn ask(a: &Friends, to: &EndpointAddr, body: &str) -> Result<Vec<u8>, String> {
        let conn = tokio::time::timeout(CONNECT_TIMEOUT, a.endpoint.connect(to.clone(), ALPN))
            .await
            .map_err(|_| "timeout".to_string())?
            .map_err(|e| e.to_string())?;
        a.shared.outbound.lock().await.insert(to.id, conn);
        a.request(to.id, None, body.as_bytes().to_vec(), Duration::from_secs(10), None).await
    }

    async fn local_ep(k: SecretKey, g: FriendGate, ttl: Duration) -> Arc<Friends> {
        let ep = Endpoint::builder(presets::Minimal)
            .secret_key(k)
            .alpns(vec![ALPN.to_vec()])
            .relay_mode(RelayMode::Disabled)
            .bind()
            .await
            .unwrap();
        let shared = Arc::new(Shared { stranger_ttl: ttl, ..Shared::default() });
        *shared.gate.lock().unwrap() = g;
        let tasks = vec![tokio::spawn(serve(ep.clone(), shared.clone()))];
        Arc::new(Friends { endpoint: ep, relay: None, relay_only: false, shared, tasks })
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn friend_gets_answer() {
        let (a, b, addr) = pair(false, true).await;
        echo(b.clone());
        let r = ask(&a, &addr, "{\"x\":1}").await.unwrap();
        assert_eq!(String::from_utf8(r).unwrap(), "echo:{\"x\":1}");
        assert_eq!(b.status()["requests_in"], 1);
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn stranger_refused_unless_open() {
        let (a, b, addr) = pair(false, false).await;
        echo(b.clone());
        assert!(ask(&a, &addr, "hi").await.is_err());
        let (a, b, addr) = pair(true, false).await;
        echo(b.clone());
        assert!(ask(&a, &addr, "hi").await.is_ok());
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn tunnel_alpn_is_not_served() {
        let (a, _b, addr) = pair(true, true).await;
        let r = tokio::time::timeout(
            Duration::from_secs(10),
            a.endpoint.connect(addr, crate::tunnel::ALPN),
        )
        .await;
        // Refused, or never completed: either way no tunnel connection.
        assert!(!matches!(r, Ok(Ok(_))));
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn unanswered_and_bad_utf8_get_errors() {
        let (a, b, addr) = pair(false, true).await;
        // Nobody calls next: the request times out on b's side... shortened
        // here by answering malformed bytes, which never reach Dart.
        let conn = a.endpoint.connect(addr.clone(), ALPN).await.unwrap();
        let (mut send, mut recv) = conn.open_bi().await.unwrap();
        write_frame(&mut send, &[0xff, 0xfe]).await.unwrap();
        let _ = send.finish();
        let r = read_frame(&mut recv).await.unwrap();
        assert!(String::from_utf8(r).unwrap().contains("malformed"));
        assert_eq!(b.status()["pending"], 0);
        // Oversized frames are cut off.
        let (mut send, mut recv) = conn.open_bi().await.unwrap();
        send.write_all(&((MAX_BODY as u32) + 1).to_be_bytes()).await.unwrap();
        let _ = send.finish();
        assert!(read_frame(&mut recv).await.is_err());
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn removing_from_gate_closes() {
        let (a, b, addr) = pair(false, true).await;
        echo(b.clone());
        ask(&a, &addr, "1").await.unwrap();
        b.set(gate(&[], false));
        assert_eq!(b.status()["inbound"], 0);
        assert!(a.request(addr.id, None, b"2".to_vec(), Duration::from_secs(5), None).await.is_err());
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn stranger_budget_refuses_ninth_and_keeps_friends_served() {
        let friend_key = SecretKey::generate();
        let host = local_ep(
            SecretKey::generate(),
            gate(&[friend_key.public()], true),
            Duration::from_secs(30),
        )
        .await;
        echo(host.clone());
        let addr = host.endpoint.addr();

        // Fill all MAX_STRANGERS (8) concurrent stranger slots.
        let mut held = Vec::new();
        for i in 0..MAX_STRANGERS {
            let s = local_ep(SecretKey::generate(), gate(&[], false), STRANGER_TTL).await;
            let reply = ask(&s, &addr, &format!("s{i}")).await.unwrap();
            assert_eq!(String::from_utf8(reply).unwrap(), format!("echo:s{i}"));
            held.push(s);
        }
        assert_eq!(host.status()["strangers"], MAX_STRANGERS);

        // 9th stranger is closed with "busy" over budget.
        let ninth = local_ep(SecretKey::generate(), gate(&[], false), STRANGER_TTL).await;
        assert!(ask(&ninth, &addr, "overflow").await.is_err());
        assert!(host.status()["refused"].as_u64().unwrap() >= 1);

        // An admitted friend is never starved by the stranger flood.
        let friend = local_ep(friend_key, gate(&[], false), STRANGER_TTL).await;
        let reply = ask(&friend, &addr, "friend").await.unwrap();
        assert_eq!(String::from_utf8(reply).unwrap(), "echo:friend");
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn stranger_ttl_closes_connection_and_frees_slot() {
        let host = local_ep(
            SecretKey::generate(),
            gate(&[], true),
            Duration::from_millis(200),
        )
        .await;
        echo(host.clone());
        let addr = host.endpoint.addr();

        let stranger = local_ep(SecretKey::generate(), gate(&[], false), STRANGER_TTL).await;
        let conn = stranger.endpoint.connect(addr.clone(), ALPN).await.unwrap();
        stranger.shared.outbound.lock().await.insert(addr.id, conn.clone());
        let reply = stranger
            .request(addr.id, None, b"hi".to_vec(), Duration::from_secs(5), None)
            .await
            .unwrap();
        assert_eq!(String::from_utf8(reply).unwrap(), "echo:hi");
        assert_eq!(host.status()["strangers"], 1);

        // Once the stranger TTL passes, the connection closes with "add window over"
        // and frees its stranger budget slot.
        let reason = tokio::time::timeout(Duration::from_secs(2), conn.closed())
            .await
            .expect("stranger connection should close after TTL");
        assert!(
            reason.to_string().contains("add window over"),
            "unexpected close reason: {reason}"
        );
        // Give serve() a moment to exit its accept_bi loop and drop the permit.
        for _ in 0..20 {
            if host.status()["strangers"] == 0 {
                break;
            }
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
        assert_eq!(host.status()["strangers"], 0);
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn status_reports_online_and_last_dial() {
        let (a, b, addr) = pair(false, true).await;
        echo(b.clone());

        let initial = a.status();
        assert_eq!(initial["online"], false);
        assert!(initial["last_dial"].is_null());

        ask(&a, &addr, "ping").await.unwrap();
        let after_ok = a.status();
        assert_eq!(after_ok["last_dial"]["peer"], addr.id.to_string());
        assert_eq!(after_ok["last_dial"]["result"], "ok");
        assert!(after_ok["last_dial"]["at"].as_u64().unwrap() > 0);
        assert_eq!(after_ok["dials"][addr.id.to_string()]["result"], "ok");

        // Removing from the gate causes the next dial to fail and update last_dial.
        b.set(gate(&[], false));
        let _ = a
            .request(addr.id, None, b"blocked".to_vec(), Duration::from_secs(3), None)
            .await;
        let after_err = a.status();
        assert_eq!(after_err["last_dial"]["peer"], addr.id.to_string());
        assert_ne!(after_err["last_dial"]["result"], "ok");
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn concurrent_set_and_status_do_not_deadlock() {
        let (a, b, addr) = pair(true, true).await;
        echo(b.clone());
        ask(&a, &addr, "hi").await.unwrap();
        let peer_id = a.id();

        let mut threads = Vec::new();
        for t in 0..2 {
            let b = b.clone();
            threads.push(std::thread::spawn(move || {
                for i in 0..2000 {
                    let open = (i + t) % 2 == 0;
                    b.set(gate(&[peer_id], open));
                }
            }));
        }
        for _ in 0..2 {
            let b = b.clone();
            threads.push(std::thread::spawn(move || {
                for _ in 0..2000 {
                    let st = b.status();
                    assert!(st["allowed"].as_u64().is_some());
                }
            }));
        }

        let (done_tx, done_rx) = tokio::sync::oneshot::channel();
        std::thread::spawn(move || {
            for h in threads {
                h.join().unwrap();
            }
            let _ = done_tx.send(());
        });
        tokio::time::timeout(Duration::from_secs(10), done_rx)
            .await
            .expect("concurrent set() + status() deadlocked")
            .unwrap();
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn promoted_stranger_releases_stranger_permit() {
        let host = local_ep(
            SecretKey::generate(),
            gate(&[], true),
            Duration::from_millis(200),
        )
        .await;
        echo(host.clone());
        let addr = host.endpoint.addr();

        let stranger = local_ep(SecretKey::generate(), gate(&[], false), STRANGER_TTL).await;
        let reply = ask(&stranger, &addr, "add_request").await.unwrap();
        assert_eq!(String::from_utf8(reply).unwrap(), "echo:add_request");
        assert_eq!(host.status()["strangers"], 1);

        // Promoting the stranger to an admitted friend frees its stranger slot
        // immediately while keeping the cached QUIC connection open.
        host.set(gate(&[stranger.id()], true));
        assert_eq!(host.status()["strangers"], 0);

        // Even past the stranger TTL, the promoted connection stays alive and
        // consumes zero stranger slots.
        tokio::time::sleep(Duration::from_millis(300)).await;
        assert_eq!(host.status()["strangers"], 0);
        let reply2 = stranger
            .request(addr.id, None, b"hello".to_vec(), Duration::from_secs(5), None)
            .await
            .unwrap();
        assert_eq!(String::from_utf8(reply2).unwrap(), "echo:hello");
        assert_eq!(host.status()["strangers"], 0);
    }
}
