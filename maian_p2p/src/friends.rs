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
//! Who gets in: keys on a friend's roster ([FriendGate::allow]); while the
//! add window is open ([FriendGate::open]), any key, for [ADD_WINDOW] per
//! connection (Dart only accepts an add request from them).

use std::{
    collections::{HashMap, HashSet, VecDeque},
    sync::{
        Arc, Condvar, Mutex,
        atomic::{AtomicU64, Ordering},
    },
    time::Duration,
};

use iroh::{
    Endpoint, EndpointAddr, EndpointId, RelayMap, RelayMode, RelayUrl, SecretKey,
    endpoint::{Connection, RecvStream, SendStream, presets},
};
use serde_json::{Value, json};
use tokio::{sync::{Semaphore, oneshot}, task::JoinHandle};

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

/// How long a key that isn't a friend's may stay connected while the add
/// window is open.
const ADD_WINDOW: Duration = Duration::from_secs(120);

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

#[derive(Default)]
struct Shared {
    gate: Mutex<FriendGate>,
    queue: Mutex<VecDeque<Waiting>>,
    ready: Condvar,
    taken: Mutex<HashMap<u64, oneshot::Sender<Vec<u8>>>>,
    inbound: Mutex<HashMap<EndpointId, Connection>>,
    outbound: tokio::sync::Mutex<HashMap<EndpointId, Connection>>,
    next_id: AtomicU64,
    requests_in: AtomicU64,
    requests_out: AtomicU64,
    refused: AtomicU64,
    last_error: Mutex<Option<String>>,
    stopped: std::sync::atomic::AtomicBool,
    log: Arc<Log>,
}

impl Shared {
    fn error(&self, e: impl std::fmt::Display) {
        *self.last_error.lock().unwrap() = Some(e.to_string());
    }

    fn pending(&self) -> usize {
        self.queue.lock().unwrap().len() + self.taken.lock().unwrap().len()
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
            Some(u) => Endpoint::builder(presets::Minimal)
                .relay_mode(RelayMode::Custom(RelayMap::from(u.clone()))),
        }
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

    /// Changes who gets in; a connection of a key no longer let in closes.
    pub fn set(&self, gate: FriendGate) {
        let mut inbound = self.shared.inbound.lock().unwrap();
        inbound.retain(|id, c| {
            let keep = gate.admits(id) || gate.open;
            if !keep {
                c.close(1u32.into(), b"not a friend");
            }
            keep
        });
        *self.shared.gate.lock().unwrap() = gate;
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
    pub async fn request(
        &self,
        peer: EndpointId,
        relay: Option<RelayUrl>,
        body: Vec<u8>,
        timeout: Duration,
    ) -> Result<Vec<u8>, String> {
        if body.len() > MAX_BODY {
            return Err("too large".into());
        }
        self.shared.requests_out.fetch_add(1, Ordering::Relaxed);
        let conn = self
            .connection(peer, relay.or_else(|| self.relay.clone()), timeout.min(CONNECT_TIMEOUT))
            .await?;
        let r = tokio::time::timeout(timeout, async {
            let (mut send, mut recv) = conn.open_bi().await.map_err(|e| format!("open: {e}"))?;
            write_frame(&mut send, &body).await?;
            let _ = send.finish();
            read_frame(&mut recv).await
        })
        .await
        .map_err(|_| "timed out".to_string())
        .and_then(|r| r);
        if r.is_err() {
            // A broken connection is dialed afresh next time.
            self.shared.outbound.lock().await.remove(&peer);
        }
        r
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
        let g = s.gate.lock().unwrap();
        json!({
            "id": self.endpoint.id().to_string(),
            "relay": self.relay.as_ref().map(|u| u.to_string()),
            "relay_only": self.relay_only,
            "home_relay": addr.relay_urls().next().map(|u| u.to_string()),
            "open": g.open,
            "allowed": g.allow.len(),
            "inbound": s.inbound.lock().unwrap().len(),
            "pending": s.pending(),
            "requests_in": s.requests_in.load(Ordering::Relaxed),
            "requests_out": s.requests_out.load(Ordering::Relaxed),
            "refused": s.refused.load(Ordering::Relaxed),
            "last_error": s.last_error.lock().unwrap().clone(),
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
        for (_, c) in s.inbound.lock().unwrap().drain() {
            c.close(0u32.into(), b"stopped");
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
            if !admitted {
                let c = conn.clone();
                let s2 = s.clone();
                tokio::spawn(async move {
                    tokio::time::sleep(ADD_WINDOW).await;
                    if !s2.gate.lock().unwrap().admits(&c.remote_id()) {
                        c.close(1u32.into(), b"add window over");
                    }
                });
            }
            s.inbound.lock().unwrap().insert(peer, conn.clone());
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
            let mut inbound = s.inbound.lock().unwrap();
            if inbound.get(&peer).map(|c| c.stable_id()) == Some(conn.stable_id()) {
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
        a.request(to.id, None, body.as_bytes().to_vec(), Duration::from_secs(10)).await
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
        assert!(a.request(addr.id, None, b"2".to_vec(), Duration::from_secs(5)).await.is_err());
    }
}
