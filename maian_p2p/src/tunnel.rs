//! The tunnel: TCP streams carried over one iroh (QUIC) connection.
//!
//! Two roles, the same way round as the rest of the companion link: the
//! phone dials, the Mac serves.
//!
//! * **dial** (phone): listens on a local TCP port. Each TCP connection made
//!   to it becomes one bidirectional QUIC stream to the Mac. The phone's
//!   existing HTTP and WebSocket client simply connects to that port.
//! * **serve** (Mac): accepts connections only from the paired phone's key,
//!   and pipes each stream into a local TCP port: the Companion server's
//!   untrusted listener, never the loopback-trusted one.
//! * **pairing** (Mac, while its QR code is shown): a key that isn't paired
//!   yet is let in, but its streams reach only the pairing socket, which
//!   first reads `peer <id>\n` (who is calling, as iroh authenticated it).
//!   Once the Mac pins that key, its next stream reaches the server.
//!
//! iroh supplies everything else: dialing by public key, hole punching,
//! relays, and QUIC's TLS 1.3 with both keys authenticated. There is no
//! crypto of our own here.

use std::{
    collections::{HashMap, HashSet},
    net::{IpAddr, SocketAddr},
    sync::{
        Arc, Mutex,
        atomic::{AtomicU64, Ordering},
    },
    time::{Duration, Instant},
};

use iroh::{
    Endpoint, EndpointAddr, EndpointId, RelayMap, RelayMode, RelayUrl, SecretKey,
    endpoint::{Connection, RecvStream, SendStream, presets},
};
use serde_json::{Value, json};

use crate::paths::{self, Log};
use tokio::{
    io::AsyncWriteExt,
    net::{TcpListener, TcpStream},
    sync::{Notify, watch},
    task::{JoinHandle, JoinSet},
};

/// The protocol name exchanged in the QUIC handshake. Bump the trailing
/// number if the stream framing below changes.
pub const ALPN: &[u8] = b"maian/tunnel/1";

/// The first byte on every stream: what the stream is. Only TCP forwarding
/// exists today. It also makes the stream visible to the peer at once,
/// since QUIC announces a stream only when it carries data.
const KIND_TCP: u8 = 1;

const CONNECT_TIMEOUT: Duration = Duration::from_secs(20);

/// How long after a connect or a network change a direct path is waited
/// for before the wait is logged as "still relayed".
const DIRECT_WAIT: Duration = Duration::from_secs(60);

/// With several computers dialled at once: how long one the app prefers may
/// still answer after another did. A connection made over a relay takes a
/// second or so, and the choice then stands for as long as the tunnel does.
const PREFER_WAIT: Duration = Duration::from_secs(2);

/// A connection closed with "not paired" this soon was refused outright.
const REFUSED_WITHIN: Duration = Duration::from_secs(5);

/// The most known addresses a dial carries (5.3 direct first).
pub const MAX_KNOWN: usize = 16;

/// How long a key that isn't paired may stay connected for pairing.
const PAIRING_WINDOW: Duration = Duration::from_secs(120);

/// Who the serve side lets in, changeable while it runs ([Tunnel::set]).
#[derive(Clone, Debug, Default)]
pub struct Gate {
    /// Paired keys: their streams reach the target. Empty admits none.
    pub allow: HashSet<EndpointId>,
    /// Any key (the CLI's tests only).
    pub any: bool,
    /// While pairing is open: where other keys' streams go.
    pub pairing: Option<SocketAddr>,
    /// Keys always refused, even while pairing is open: friends' device
    /// keys (Friends plan, section 5). Adding a friend never opens the
    /// tunnel.
    pub deny: HashSet<EndpointId>,
    /// Let in like `allow`, but never the connection [Tunnel::status] tells
    /// of: the household's other computers, beside its phone (5.3).
    pub aside: HashSet<EndpointId>,
}

impl Gate {
    fn admits(&self, id: &EndpointId) -> bool {
        !self.deny.contains(id) && (self.any || self.allow.contains(id) || self.aside.contains(id))
    }

    /// Whether `id` is let in beside the phone.
    fn beside(&self, id: &EndpointId) -> bool {
        self.aside.contains(id) && !self.allow.contains(id)
    }

    /// Whether `id` may reach the pairing socket.
    fn may_pair(&self, id: &EndpointId) -> bool {
        self.pairing.is_some() && !self.deny.contains(id)
    }
}

#[derive(Clone, Debug)]
pub enum Role {
    /// Phone side: carry TCP connections made to `listen` to `peer`.
    /// `also`: the household's other computers, best first after `peer`,
    /// each with its known addresses. All are dialled at once, and the
    /// first that answers (a better one gets [PREFER_WAIT]) is the peer
    /// from then on: the app talks to one computer with that computer's
    /// token, so the tunnel never changes computers under it.
    Dial { peer: EndpointId, also: Vec<(EndpointId, Vec<SocketAddr>)>, listen: SocketAddr },
    /// Mac side: let in whom `gate` admits and pipe their streams to
    /// `target`.
    Serve { gate: Gate, target: SocketAddr },
}

#[derive(Default)]
struct Shared {
    gate: Mutex<Gate>,
    conn: Mutex<Option<Connection>>,
    /// The connections let in beside it ([Gate::aside]), by their id.
    beside: Mutex<HashMap<usize, Connection>>,
    connected_since: Mutex<Option<Instant>>,
    last_error: Mutex<Option<String>>,
    streams_total: AtomicU64,
    streams_open: AtomicU64,
    bytes_up: AtomicU64,
    bytes_down: AtomicU64,
    connects: AtomicU64,
    /// The peer's IP addresses as iroh knows them (5.3 R2): when one shares
    /// our public address but the path stays relayed, the network keeps
    /// devices apart (client isolation).
    peer_addrs: Mutex<Vec<String>>,
    /// Dial side (5.3 direct first): the peer's addresses as the app last
    /// heard them from the peer itself, over the encrypted link. Every dial
    /// carries them, so the first packet can go straight to the peer and the
    /// relay is only the fallback. Never published anywhere.
    known: Mutex<Vec<SocketAddr>>,
    /// Wakes the dial loop at once (network change): no backoff wait.
    kick: Notify,
    /// When the OS last said the network changed.
    changed_at: Mutex<Option<Instant>>,
    /// The last time-to-direct measurement: `{after_ms, from, addr}` or
    /// `{relayed: true, from, waited_ms}`.
    direct: Mutex<Option<Value>>,
    /// Bumped on every connect and network change: a measurement only
    /// reports for the round it started in.
    round: watch::Sender<u64>,
    /// Dial side: how many computers the next dial calls at once.
    dials: AtomicU64,
    /// Path events (plan 5.1 N1), read through `maian_p2p_events`.
    log: Arc<Log>,
}

impl Shared {
    fn error(&self, e: impl std::fmt::Display) {
        *self.last_error.lock().unwrap() = Some(e.to_string());
    }
}

pub struct Tunnel {
    endpoint: Endpoint,
    role: Role,
    relay: Option<RelayUrl>,
    /// Where the dial side actually listens (the port may have been 0).
    pub local: Option<SocketAddr>,
    /// Why the fixed UDP port asked for couldn't be used (5.3 R3).
    pub port_error: Option<String>,
    shared: Arc<Shared>,
    tasks: Vec<JoinHandle<()>>,
    /// Serve side on a desktop: the router port mapping ([crate::portmap]).
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    portmap: Option<crate::portmap::Portmap>,
    /// Serve side on a desktop: a nearer relay than iroh's ([crate::nearest]).
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    nearest: Option<crate::nearest::Nearest>,
}

impl Tunnel {
    /// `relay`: a self-hosted iroh-relay (plan A6, D1), or None for n0's
    /// public relays. With one, nothing of n0's is used: the endpoint homes
    /// on that relay alone and publishes nothing to n0's DNS. The dial side
    /// then can't look the Mac up by key, so it dials the Mac at that relay
    /// (both sides are given the same URL: the pairing code carries it).
    ///
    /// `port`: a fixed UDP port for the endpoint (5.3 R3), so a router can
    /// forward it; None or 0 lets the system choose. When it is taken the
    /// endpoint starts on a free one and [Tunnel::port_error] says why.
    ///
    /// `known`: dial side, the peer's addresses the app already knows (its
    /// LAN and public ones, as the peer itself reported them). Each dial
    /// carries them next to the key, so the connection can start direct.
    pub async fn start(
        secret: SecretKey,
        role: Role,
        relay: Option<RelayUrl>,
        port: Option<u16>,
        known: Vec<SocketAddr>,
    ) -> Result<Tunnel, String> {
        let builder = || {
            let mut b = match &relay {
                None => Endpoint::builder(presets::N0),
                Some(u) => Endpoint::builder(presets::Minimal)
                    .relay_mode(RelayMode::Custom(RelayMap::from(u.clone()))),
            }
            .crypto_provider(crate::pq_provider())
            .secret_key(secret.clone());
            if matches!(role, Role::Serve { .. }) {
                b = b.alpns(vec![ALPN.to_vec()]);
                // Our own mapper runs instead, so the status can say
                // whether the router opened a port ([crate::portmap]).
                #[cfg(not(any(target_os = "android", target_os = "ios")))]
                {
                    b = b.portmapper_config(iroh::endpoint::PortmapperConfig::Disabled);
                }
            }
            b
        };
        let mut port_error = None;
        let endpoint = match port.filter(|p| *p != 0) {
            None => builder().bind().await.map_err(|e| format!("bind: {e}"))?,
            Some(p) => {
                let fixed = builder()
                    .bind_addr(SocketAddr::from(([0, 0, 0, 0], p)))
                    .map_err(|e| format!("bind: {e}"));
                let bound = match fixed {
                    Ok(b) => b.bind().await.map_err(|e| format!("{e}")),
                    Err(e) => Err(e),
                };
                match bound {
                    Ok(ep) => ep,
                    Err(e) => {
                        port_error = Some(format!("UDP port {p} isn't free ({e})"));
                        builder().bind().await.map_err(|e| format!("bind: {e}"))?
                    }
                }
            }
        };
        let shared = Arc::new(Shared::default());
        *shared.known.lock().unwrap() = clean_known(known);
        let mut tasks = vec![tokio::spawn(watch_own_addrs(endpoint.clone(), shared.log.clone()))];
        let mut local = None;
        #[cfg(not(any(target_os = "android", target_os = "ios")))]
        let mut portmap = None;
        #[cfg(not(any(target_os = "android", target_os = "ios")))]
        let mut nearest = None;
        match &role {
            Role::Dial { peer, also, listen } => {
                let l = TcpListener::bind(listen)
                    .await
                    .map_err(|e| format!("listen on {listen}: {e}"))?;
                local = l.local_addr().ok();
                let first = Peer { id: *peer, relay: relay.clone(), known: vec![] };
                let mut peers = vec![first];
                for (id, known) in also {
                    if !peers.iter().any(|p| p.id == *id) {
                        peers.push(Peer { id: *id, relay: relay.clone(), known: clean_known(known.clone()) });
                    }
                }
                shared.dials.store(peers.len() as u64, Ordering::Relaxed);
                tasks.push(tokio::spawn(hold(endpoint.clone(), peers, shared.clone())));
                tasks.push(tokio::spawn(dial_accept(l, shared.clone())));
            }
            Role::Serve { gate, target } => {
                *shared.gate.lock().unwrap() = gate.clone();
                tasks.push(tokio::spawn(serve(endpoint.clone(), *target, shared.clone())));
                #[cfg(not(any(target_os = "android", target_os = "ios")))]
                {
                    let (pm, task) = crate::portmap::Portmap::start(endpoint.clone(), shared.log.clone());
                    portmap = Some(pm);
                    tasks.push(task);
                    if relay.is_none() {
                        let (n, task) = crate::nearest::Nearest::start(endpoint.clone(), shared.log.clone());
                        nearest = Some(n);
                        tasks.push(task);
                    }
                }
            }
        }
        Ok(Tunnel {
            endpoint,
            role,
            relay,
            local,
            port_error,
            shared,
            tasks,
            #[cfg(not(any(target_os = "android", target_os = "ios")))]
            portmap,
            #[cfg(not(any(target_os = "android", target_os = "ios")))]
            nearest,
        })
    }

    pub fn id(&self) -> EndpointId {
        self.endpoint.id()
    }

    /// The tunnel's event log ([paths::Log]).
    pub fn log(&self) -> Arc<Log> {
        self.shared.log.clone()
    }

    /// The OS says the network changed (Wi-Fi joined or lost, mobile data):
    /// iroh re-checks its addresses and paths now rather than on its timer.
    ///
    /// The dial side also stops any backoff wait and dials again with the
    /// known addresses, and the time to a direct path is measured from now.
    pub async fn network_change(&self) {
        let s = &self.shared;
        s.log.push("net.change", json!({}));
        *s.changed_at.lock().unwrap() = Some(Instant::now());
        self.endpoint.network_change().await;
        #[cfg(not(any(target_os = "android", target_os = "ios")))]
        if let Some(pm) = &self.portmap {
            pm.network_change();
        }
        #[cfg(not(any(target_os = "android", target_os = "ios")))]
        if let Some(n) = &self.nearest {
            n.network_change();
        }
        let conn = s.conn.lock().unwrap().clone();
        match conn {
            Some(c) => {
                tokio::spawn(measure_direct(c, Instant::now(), "net.change", s.clone()));
            }
            None => s.kick.notify_one(),
        }
    }

    /// Dial side: the peer's addresses changed (it told us over the link).
    /// The next dial carries them; a working connection is left alone, since
    /// iroh swaps candidates inside it by itself.
    pub fn set_known(&self, addrs: Vec<SocketAddr>) -> Result<(), String> {
        if !matches!(self.role, Role::Dial { .. }) {
            return Err("only a dialling tunnel knows its peer's addresses".into());
        }
        let next = clean_known(addrs);
        let mut cur = self.shared.known.lock().unwrap();
        if *cur != next {
            self.shared.log.push("known.addrs", json!({ "addrs": next.iter().map(|a| a.to_string()).collect::<Vec<_>>() }));
            *cur = next;
        }
        Ok(())
    }

    /// Serve side: change who is let in. The connection of a key no longer
    /// admitted is closed at once (unpair revokes).
    pub fn set(&self, gate: Gate) -> Result<(), String> {
        if !matches!(self.role, Role::Serve { .. }) {
            return Err("only a serving tunnel has a gate".into());
        }
        if let Some(p) = gate.pairing
            && !p.ip().is_loopback()
        {
            return Err(format!("{p} is not a loopback address"));
        }
        let mut cur = self.shared.conn.lock().unwrap();
        if let Some(c) = cur.as_ref()
            && !gate.admits(&c.remote_id())
        {
            c.close(1u32.into(), b"not paired");
            *cur = None;
            *self.shared.connected_since.lock().unwrap() = None;
        }
        drop(cur);
        self.shared.beside.lock().unwrap().retain(|_, c| {
            let stays = gate.admits(&c.remote_id());
            if !stays {
                c.close(1u32.into(), b"not paired");
            }
            stays
        });
        *self.shared.gate.lock().unwrap() = gate;
        Ok(())
    }

    /// A JSON snapshot: identity, the path in use, and traffic counters.
    pub fn status(&self) -> Value {
        let s = &self.shared;
        let addr = self.endpoint.addr();
        let conn = s.conn.lock().unwrap().clone();
        let path = conn.as_ref().map(path_summary).unwrap_or(json!(null));
        json!({
            "id": self.endpoint.id().to_string(),
            "pq": true,
            "pairing": self.shared.gate.lock().unwrap().pairing.is_some(),
            "role": match self.role { Role::Dial { .. } => "dial", Role::Serve { .. } => "serve" },
            "local": self.local.map(|a| a.to_string()),
            "relay": self.relay.as_ref().map(|u| u.to_string()),
            "home_relay": addr.relay_urls().next().map(|u| u.to_string()),
            "my_addrs": addr.ip_addrs().map(|a| a.to_string()).collect::<Vec<_>>(),
            "share_addrs": shareable(addr.ip_addrs().copied()).iter().map(|a| a.to_string()).collect::<Vec<_>>(),
            "known_addrs": s.known.lock().unwrap().iter().map(|a| a.to_string()).collect::<Vec<_>>(),
            "direct": s.direct.lock().unwrap().clone(),
            // How many computers are dialled at once; a library from before
            // that could be done says nothing.
            "dials": s.dials.load(Ordering::Relaxed),
            "connected": conn.is_some(),
            "peer": conn.as_ref().map(|c| c.remote_id().to_string()),
            "connected_secs": s.connected_since.lock().unwrap().map(|t| t.elapsed().as_secs()),
            "path": path,
            "peer_addrs": s.peer_addrs.lock().unwrap().clone(),
            "beside": s.beside.lock().unwrap().values().map(|c| json!({ "peer": c.remote_id().to_string(), "path": path_summary(c) })).collect::<Vec<_>>(),
            "connects": s.connects.load(Ordering::Relaxed),
            "streams_open": s.streams_open.load(Ordering::Relaxed),
            "streams_total": s.streams_total.load(Ordering::Relaxed),
            "bytes_up": s.bytes_up.load(Ordering::Relaxed),
            "bytes_down": s.bytes_down.load(Ordering::Relaxed),
            "last_error": s.last_error.lock().unwrap().clone(),
            "udp_ports": self.endpoint.bound_sockets().iter().map(|a| a.port()).collect::<Vec<_>>(),
            "port_error": self.port_error,
            "net": self.net(),
            "portmap": self.portmap_status(),
        })
    }

    /// [net_summary], or what it found before a nearer relay was picked.
    fn net(&self) -> Value {
        #[cfg(not(any(target_os = "android", target_os = "ios")))]
        if let Some(f) = self.nearest.as_ref().and_then(|n| n.facts()) {
            return f;
        }
        net_summary(&self.endpoint)
    }

    /// Null where no mapping is tried (phones, the dial side).
    fn portmap_status(&self) -> Value {
        #[cfg(not(any(target_os = "android", target_os = "ios")))]
        if let Some(pm) = &self.portmap {
            return pm.status();
        }
        Value::Null
    }

    pub async fn stop(self) {
        self.shared.log.stop();
        for t in &self.tasks {
            t.abort();
        }
        if let Some(c) = self.shared.conn.lock().unwrap().take() {
            c.close(0u32.into(), b"stopped");
        }
        for (_, c) in self.shared.beside.lock().unwrap().drain() {
            c.close(0u32.into(), b"stopped");
        }
        self.endpoint.close().await;
    }
}

/// What iroh's last network check found (5.3 R1/R2): whether UDP works,
/// whether the router changes the public port per destination (symmetric
/// NAT: no hole punching), the public addresses seen, a captive portal,
/// the nearest relay and the latency to each relay. Null before the first
/// check.
pub(crate) fn net_summary(endpoint: &Endpoint) -> Value {
    use iroh::Watcher as _;
    let Some(r) = endpoint.net_report().get() else {
        return Value::Null;
    };
    let mut relays = serde_json::Map::new();
    for (_, url, d) in r.relay_latency.iter() {
        let ms = d.as_secs_f64() * 1000.0;
        let k = url.to_string();
        let keep = relays.get(&k).and_then(|v| v.as_f64()).is_none_or(|o| ms < o);
        if keep {
            relays.insert(k, json!((ms * 10.0).round() / 10.0));
        }
    }
    json!({
        "udp_v4": r.udp_v4,
        "udp_v6": r.udp_v6,
        "symmetric": r.mapping_varies_by_dest(),
        "global_v4": r.global_v4.map(|a| a.to_string()),
        "global_v6": r.global_v6.map(|a| a.to_string()),
        "captive_portal": r.captive_portal,
        "preferred_relay": r.preferred_relay.as_ref().map(|u| u.to_string()),
        "relay_ms": relays,
    })
}

/// Which path the connection uses now: "direct" (UDP, hole-punched or on
/// the LAN) or "relay", with its round-trip time.
fn path_summary(conn: &Connection) -> Value {
    let list = conn.paths();
    let mut all = Vec::new();
    let mut selected = json!(null);
    for p in list.iter() {
        let kind = if p.is_relay() {
            "relay"
        } else if p.is_ip() {
            "direct"
        } else {
            "other"
        };
        let v = json!({
            "kind": kind,
            "addr": format!("{:?}", p.remote_addr()),
            "rtt_ms": (p.rtt().as_secs_f64() * 10000.0).round() / 10.0,
            "selected": p.is_selected(),
        });
        if p.is_selected() {
            selected = v.clone();
        }
        all.push(v);
    }
    json!({ "selected": selected, "all": all })
}

/// Who the dial side calls: the key, the self-hosted relay if any, and the
/// addresses the app knows.
struct Peer {
    id: EndpointId,
    relay: Option<RelayUrl>,
    known: Vec<SocketAddr>,
}

impl Peer {
    /// The key, the relay when self-hosted, and every address the app knows
    /// (5.3 direct first). iroh still looks the key up on n0's DNS for the
    /// home relay alongside: a stale address costs nothing.
    fn addr(&self) -> EndpointAddr {
        let mut to = EndpointAddr::new(self.id);
        if let Some(u) = &self.relay {
            to = to.with_relay_url(u.clone());
        }
        for a in &self.known {
            to = to.with_ip_addr(*a);
        }
        to
    }
}

/// Dials all of `peers` at once, best first, but for the `refused` ones:
/// the first to answer, or a better one that does within [PREFER_WAIT] of
/// it. The other calls are dropped. The error is the best peer's.
async fn first_of(
    endpoint: &Endpoint,
    peers: &[Peer],
    refused: &HashSet<EndpointId>,
) -> Result<(usize, Connection), String> {
    let mut calls = JoinSet::new();
    let mut waiting = Vec::new();
    for (i, p) in peers.iter().enumerate().filter(|(_, p)| !refused.contains(&p.id)) {
        let (ep, to) = (endpoint.clone(), p.addr());
        waiting.push(i);
        calls.spawn(async move { (i, tokio::time::timeout(CONNECT_TIMEOUT, ep.connect(to, ALPN)).await) });
    }
    let mut best: Option<(usize, Connection)> = None;
    let mut until = None;
    let mut error: Option<(usize, String)> = None;
    while best.as_ref().is_none_or(|(b, _)| waiting.iter().any(|i| i < b)) {
        let next = match until {
            None => calls.join_next().await,
            Some(t) => match tokio::time::timeout_at(t, calls.join_next()).await {
                Ok(n) => n,
                Err(_) => break,
            },
        };
        let Some(done) = next else { break };
        let Ok((i, r)) = done else { continue };
        waiting.retain(|w| *w != i);
        let why = match r {
            Ok(Ok(conn)) => {
                until.get_or_insert_with(|| tokio::time::Instant::now() + PREFER_WAIT);
                let spare = match &best {
                    Some((b, _)) if *b < i => Some(conn),
                    _ => best.replace((i, conn)).map(|(_, c)| c),
                };
                if let Some(c) = spare {
                    c.close(0u32.into(), b"another computer answered");
                }
                continue;
            }
            Ok(Err(e)) => format!("connect: {e}"),
            Err(_) => "connect: timed out".into(),
        };
        if error.as_ref().is_none_or(|(j, _)| i < *j) {
            error = Some((i, why));
        }
    }
    best.ok_or_else(|| error.map(|(_, e)| e).unwrap_or_else(|| "connect: failed".into()))
}

/// Dial side: keep one connection to a peer, reconnecting with backoff.
/// Holding it is what makes the phone reachable ("Live"); stopping the
/// tunnel is how the phone stops being reachable. A network change ends a
/// backoff wait at once.
///
/// With several `peers` the first round is a race ([first_of]); once one
/// has let the phone in, only that one is dialled again.
async fn hold(endpoint: Endpoint, mut peers: Vec<Peer>, s: Arc<Shared>) {
    let mut backoff = Duration::from_secs(1);
    let mut refused = HashSet::new();
    loop {
        // What the app says later ([Tunnel::set_known]) is about the first,
        // or the one that answered.
        peers[0].known = s.known.lock().unwrap().clone();
        let dialled = Instant::now();
        match first_of(&endpoint, &peers, &refused).await {
            Ok((i, conn)) => {
                let known = peers[i].known.len();
                *s.known.lock().unwrap() = peers[i].known.clone();
                let since = Instant::now();
                s.connects.fetch_add(1, Ordering::Relaxed);
                *s.connected_since.lock().unwrap() = Some(Instant::now());
                *s.conn.lock().unwrap() = Some(conn.clone());
                up(&s, &conn);
                s.log.push(
                    "dial.done",
                    json!({ "known": known, "ms": dialled.elapsed().as_millis() as u64 }),
                );
                tokio::spawn(measure_direct(conn.clone(), dialled, "connect", s.clone()));
                tokio::spawn(learn_peer(endpoint.clone(), conn.clone(), s.clone()));
                let why = conn.closed().await;
                *s.conn.lock().unwrap() = None;
                *s.connected_since.lock().unwrap() = None;
                s.error(format!("connection closed: {why}"));
                s.log.push("conn.down", json!({ "peer": conn.remote_id().to_string(), "why": why.to_string() }));
                if peers.len() > 1 {
                    if since.elapsed() < REFUSED_WITHIN && why.to_string().contains("not paired") {
                        // Not this one: the others, at once.
                        refused.insert(peers[i].id);
                        *s.known.lock().unwrap() = peers[0].known.clone();
                        if refused.len() < peers.len() {
                            continue;
                        }
                        refused.clear();
                    } else {
                        peers = vec![peers.swap_remove(i)];
                        s.dials.store(1, Ordering::Relaxed);
                    }
                }
                // A connection that lasted resets the backoff; one closed at
                // once (refused: not paired) keeps backing off.
                if since.elapsed() > Duration::from_secs(30) {
                    backoff = Duration::from_secs(1);
                }
            }
            Err(e) => s.error(e),
        }
        tokio::select! {
            _ = tokio::time::sleep(backoff) => {
                backoff = (backoff * 2).min(Duration::from_secs(30));
            }
            _ = s.kick.notified() => {
                backoff = Duration::from_secs(1);
            }
        }
    }
}

/// Time to direct (5.3 direct first): from `t0` (the dial, or a network
/// change) until the selected path is direct, logged as `path.direct`.
/// After [DIRECT_WAIT] still relayed, `path.relayed` is logged and the
/// watch goes on: iroh keeps trying to punch through every few seconds
/// while a connection is relayed, and a late success is logged too (with
/// `late: true`). A later round (another connect or network change)
/// supersedes this one.
///
/// It sleeps until iroh reports a change of path: a phone that stays on
/// the relay for hours isn't woken by it.
async fn measure_direct(conn: Connection, t0: Instant, from: &'static str, s: Arc<Shared>) {
    let mut round = 0;
    s.round.send_modify(|r| {
        *r += 1;
        round = *r;
    });
    let mut rounds = s.round.subscribe();
    let mut list = conn.paths_stream();
    let mut relayed_logged = false;
    loop {
        tokio::select! {
            _ = rounds.wait_for(|r| *r != round) => return,
            p = list.wait_any(|p| p.is_selected() && p.is_ip()) => {
                let Some(p) = p else { return }; // the connection closed
                let to = paths::addr(p.remote_addr()).1;
                let mut v = json!({ "after_ms": t0.elapsed().as_millis() as u64, "from": from, "addr": to });
                if relayed_logged {
                    v["late"] = json!(true);
                }
                s.log.push("path.direct", v.clone());
                *s.direct.lock().unwrap() = Some(v);
                return;
            }
            _ = tokio::time::sleep(DIRECT_WAIT.saturating_sub(t0.elapsed())), if !relayed_logged => {
                let v = json!({ "relayed": true, "from": from, "waited_ms": t0.elapsed().as_millis() as u64 });
                s.log.push("path.relayed", v.clone());
                *s.direct.lock().unwrap() = Some(v);
                relayed_logged = true;
            }
        }
    }
}

/// Addresses worth telling the other device about: not loopback, not
/// unspecified, not link-local (useless without the interface). LAN and
/// public ones stay. Only ever sent to the household's own devices.
pub fn shareable(addrs: impl IntoIterator<Item = SocketAddr>) -> Vec<SocketAddr> {
    let mut out: Vec<SocketAddr> = addrs
        .into_iter()
        .filter(|a| a.port() != 0)
        .filter(|a| match a.ip() {
            IpAddr::V4(ip) => !(ip.is_loopback() || ip.is_unspecified() || ip.is_link_local() || ip.is_broadcast()),
            IpAddr::V6(ip) => {
                !(ip.is_loopback() || ip.is_unspecified() || ip.is_unicast_link_local() || ip.is_multicast())
            }
        })
        .collect();
    out.sort();
    out.dedup();
    out
}

/// The known addresses a dial uses: no port 0 or unspecified address, no
/// duplicates, at most [MAX_KNOWN]. Loopback is allowed (tests, and a
/// computer that is this machine).
fn clean_known(addrs: Vec<SocketAddr>) -> Vec<SocketAddr> {
    let mut out = Vec::new();
    for a in addrs {
        if a.port() != 0 && !a.ip().is_unspecified() && !out.contains(&a) {
            out.push(a);
        }
        if out.len() >= MAX_KNOWN {
            break;
        }
    }
    out
}

/// Logs `own.addrs` whenever this endpoint's shareable addresses change
/// (a new public address, Wi-Fi joined), so the app can tell the paired
/// device over the link at once.
async fn watch_own_addrs(endpoint: Endpoint, log: Arc<Log>) {
    use iroh::Watcher as _;
    let mut w = endpoint.watch_addr();
    let mut last: Vec<SocketAddr> = Vec::new();
    loop {
        let now = shareable(w.get().ip_addrs().copied());
        if now != last {
            log.push("own.addrs", json!({ "addrs": now.iter().map(|a| a.to_string()).collect::<Vec<_>>() }));
            last = now;
        }
        if w.updated().await.is_err() {
            return;
        }
    }
}

async fn dial_accept(l: TcpListener, s: Arc<Shared>) {
    loop {
        let Ok((tcp, _)) = l.accept().await else { continue };
        let s = s.clone();
        tokio::spawn(async move {
            // Wait briefly for the held connection if it is (re)connecting.
            let mut conn = None;
            for _ in 0..50 {
                conn = s.conn.lock().unwrap().clone();
                if conn.is_some() {
                    break;
                }
                tokio::time::sleep(Duration::from_millis(200)).await;
            }
            let Some(conn) = conn else { return }; // dropping tcp refuses it
            match conn.open_bi().await {
                Ok((mut send, recv)) => {
                    if send.write_all(&[KIND_TCP]).await.is_ok() {
                        pipe(tcp, send, recv, &s, true).await;
                    }
                }
                Err(e) => s.error(format!("open stream: {e}")),
            }
        });
    }
}

/// The peer's addresses as iroh learned them over the link: at the same
/// public address yet relayed means the network keeps the two apart.
async fn learn_peer(ep: Endpoint, conn: Connection, s: Arc<Shared>) {
    tokio::time::sleep(Duration::from_secs(4)).await;
    if conn.close_reason().is_some() {
        return;
    }
    if let Some(info) = ep.remote_info(conn.remote_id()).await {
        let ips = info
            .addrs()
            .filter_map(|a| match a.addr() {
                iroh::TransportAddr::Ip(ip) => Some(ip.to_string()),
                _ => None,
            })
            .collect();
        *s.peer_addrs.lock().unwrap() = ips;
    }
}

/// Serve side: let in paired keys (and, while pairing is open, others),
/// then route each stream by what the gate says *now*.
async fn serve(endpoint: Endpoint, target: SocketAddr, s: Arc<Shared>) {
    while let Some(incoming) = endpoint.accept().await {
        let (s, ep) = (s.clone(), endpoint.clone());
        tokio::spawn(async move {
            let conn = match incoming.await {
                Ok(c) => c,
                Err(e) => return s.error(format!("handshake: {e}")),
            };
            let peer = conn.remote_id();
            let (admitted, pairing, beside) = {
                let g = s.gate.lock().unwrap();
                (g.admits(&peer), g.may_pair(&peer), g.beside(&peer))
            };
            if !admitted && !pairing {
                s.error(format!("refused unpaired key {}", peer.fmt_short()));
                conn.close(1u32.into(), b"not paired");
                return;
            }
            let mut learned = admitted;
            if beside && admitted {
                s.beside.lock().unwrap().insert(conn.stable_id(), conn.clone());
            } else if admitted {
                current_measured(&s, &conn);
                tokio::spawn(learn_peer(ep.clone(), conn.clone(), s.clone()));
            } else {
                // A pairing caller gets a while to pair, not a standing line.
                let c = conn.clone();
                let s2 = s.clone();
                tokio::spawn(async move {
                    tokio::time::sleep(PAIRING_WINDOW).await;
                    if !s2.gate.lock().unwrap().admits(&c.remote_id()) {
                        c.close(1u32.into(), b"pairing timed out");
                    }
                });
            }
            loop {
                match conn.accept_bi().await {
                    Ok((send, mut recv)) => {
                        let (admitted, pairing) = {
                            let g = s.gate.lock().unwrap();
                            (g.admits(&peer), if g.may_pair(&peer) { g.pairing } else { None })
                        };
                        if admitted && !beside {
                            current_measured(&s, &conn);
                            if !learned {
                                learned = true;
                                tokio::spawn(learn_peer(ep.clone(), conn.clone(), s.clone()));
                            }
                        }
                        let (to, header) = match (admitted, pairing) {
                            (true, _) => (target, None),
                            (false, Some(p)) => (p, Some(format!("peer {peer}\n"))),
                            (false, None) => {
                                conn.close(1u32.into(), b"not paired");
                                break;
                            }
                        };
                        let s = s.clone();
                        tokio::spawn(async move {
                            let mut kind = [0u8];
                            if recv.read_exact(&mut kind).await.is_err() || kind[0] != KIND_TCP {
                                return;
                            }
                            match TcpStream::connect(to).await {
                                Ok(mut tcp) => {
                                    if let Some(h) = header
                                        && tcp.write_all(h.as_bytes()).await.is_err()
                                    {
                                        return;
                                    }
                                    pipe(tcp, send, recv, &s, false).await
                                }
                                Err(e) => s.error(format!("connect {to}: {e}")),
                            }
                        });
                    }
                    Err(e) => {
                        if !beside && (admitted || s.gate.lock().unwrap().admits(&peer)) {
                            s.error(format!("connection closed: {e}"));
                        }
                        break;
                    }
                }
            }
            s.beside.lock().unwrap().remove(&conn.stable_id());
            let mut cur = s.conn.lock().unwrap();
            if cur.as_ref().map(|c| c.stable_id()) == Some(conn.stable_id()) {
                *cur = None;
                *s.connected_since.lock().unwrap() = None;
                drop(cur);
                let why = conn.close_reason().map(|r| r.to_string()).unwrap_or_default();
                s.log.push("conn.down", json!({ "peer": peer.to_string(), "why": why }));
            }
        });
    }
}

/// The paired phone's connection is the one the status reports.
fn current(s: &Shared, conn: &Connection) {
    let mut cur = s.conn.lock().unwrap();
    if cur.as_ref().map(|c| c.stable_id()) != Some(conn.stable_id()) {
        *cur = Some(conn.clone());
        *s.connected_since.lock().unwrap() = Some(Instant::now());
        s.connects.fetch_add(1, Ordering::Relaxed);
        drop(cur);
        up(s, conn);
    }
}

/// Serve side: as [current], and measure the new connection's time to a
/// direct path.
fn current_measured(s: &Arc<Shared>, conn: &Connection) {
    let fresh = s.conn.lock().unwrap().as_ref().map(|c| c.stable_id()) != Some(conn.stable_id());
    current(s, conn);
    if fresh {
        tokio::spawn(measure_direct(conn.clone(), Instant::now(), "connect", s.clone()));
    }
}

/// A connection is up: say so, with its path, and log its path changes.
fn up(s: &Shared, conn: &Connection) {
    let sel = conn.paths().iter().find(|p| p.is_selected()).map(|p| {
        let (kind, a) = paths::addr(p.remote_addr());
        json!({ "path": kind, "addr": a, "rtt_ms": paths::rtt_ms(p.rtt()) })
    });
    let mut d = json!({ "peer": conn.remote_id().to_string(), "connects": s.connects.load(Ordering::Relaxed) });
    if let Some(Value::Object(m)) = sel {
        d.as_object_mut().unwrap().extend(m);
    }
    s.log.push("conn.up", d);
    tokio::spawn(paths::watch(conn.clone(), s.log.clone()));
}

/// The code a stream is reset with when the program using it gave up.
const GAVE_UP: u32 = 1;

/// Copy both ways until each side has finished, counting bytes.
/// "up" is TCP → QUIC, "down" is QUIC → TCP, on either side. [dialled]:
/// the TCP side is the program that opened the stream.
///
/// A program that gives up on a request closes its socket with a reset.
/// The stream is then reset too, so what it had already handed over is
/// dropped: up to a whole song part waits here on a weak link, and it
/// would go on holding up whatever is asked next.
async fn pipe(tcp: TcpStream, mut send: SendStream, mut recv: RecvStream, s: &Arc<Shared>, dialled: bool) {
    let _ = tcp.set_nodelay(true);
    s.streams_total.fetch_add(1, Ordering::Relaxed);
    s.streams_open.fetch_add(1, Ordering::Relaxed);
    let (mut tr, mut tw) = tcp.into_split();
    // An OS error is the TCP side's, any other the stream's. Only the end
    // that asked can call it off: a server that answers early and closes
    // still has its answer delivered.
    let up = async {
        match tokio::io::copy(&mut tr, &mut send).await {
            Err(e) if dialled && e.raw_os_error().is_some() => Err(()),
            r => {
                let _ = send.finish();
                Ok(r.unwrap_or(0))
            }
        }
    };
    let down = async {
        match tokio::io::copy(&mut recv, &mut tw).await {
            Err(e) if !dialled && e.raw_os_error().is_none() => Err(()),
            r => {
                let _ = tw.shutdown().await;
                Ok(r.unwrap_or(0))
            }
        }
    };
    match tokio::try_join!(up, down) {
        Ok((u, d)) => {
            s.bytes_up.fetch_add(u, Ordering::Relaxed);
            s.bytes_down.fetch_add(d, Ordering::Relaxed);
        }
        Err(()) => {
            let _ = send.reset(GAVE_UP.into());
            let _ = recv.stop(GAVE_UP.into());
            // The server learns it was called off, not that it ended.
            let _ = tw.as_ref().set_zero_linger();
            tw.forget(); // dropped as it is, it would end it cleanly first
        }
    }
    s.streams_open.fetch_sub(1, Ordering::Relaxed);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn denied_keys_never_pair_or_pass() {
        let friend = SecretKey::generate().public();
        let other = SecretKey::generate().public();
        let g = Gate {
            allow: [friend].into_iter().collect(),
            any: true,
            pairing: Some("127.0.0.1:9".parse().unwrap()),
            deny: [friend].into_iter().collect(),
            aside: [friend].into_iter().collect(),
        };
        assert!(!g.admits(&friend));
        assert!(!g.may_pair(&friend));
        assert!(g.admits(&other));
        assert!(g.may_pair(&other));
    }

    // A relay nobody runs: with it the endpoint uses no n0 service at all
    // (no DNS lookup, no publishing), so only a known address can connect.
    const DEAD_RELAY: &str = "http://127.0.0.1:9";

    /// Echoes whatever it reads, once per connection.
    async fn echo_server() -> SocketAddr {
        let l = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let a = l.local_addr().unwrap();
        tokio::spawn(async move {
            while let Ok((mut t, _)) = l.accept().await {
                tokio::spawn(async move {
                    let (mut r, mut w) = t.split();
                    let _ = tokio::io::copy(&mut r, &mut w).await;
                });
            }
        });
        a
    }

    /// A serving tunnel that admits `phone`, and its loopback UDP address.
    async fn mac(phone: EndpointId) -> (Tunnel, SocketAddr) {
        let target = echo_server().await;
        let gate = Gate { allow: [phone].into_iter().collect(), ..Gate::default() };
        let relay: RelayUrl = DEAD_RELAY.parse().unwrap();
        let t = Tunnel::start(SecretKey::generate(), Role::Serve { gate, target }, Some(relay), None, vec![])
            .await
            .unwrap();
        let port = t.endpoint.bound_sockets().iter().find(|a| a.is_ipv4()).unwrap().port();
        (t, SocketAddr::from(([127, 0, 0, 1], port)))
    }

    async fn phone(secret: SecretKey, mac: EndpointId, known: Vec<SocketAddr>) -> Tunnel {
        let relay: RelayUrl = DEAD_RELAY.parse().unwrap();
        let role = Role::Dial { peer: mac, also: vec![], listen: "127.0.0.1:0".parse().unwrap() };
        Tunnel::start(secret, role, Some(relay), None, known).await.unwrap()
    }

    /// As [phone], calling several computers at once, best first.
    async fn phone_of(secret: SecretKey, macs: &[(EndpointId, SocketAddr)]) -> Tunnel {
        let relay: RelayUrl = DEAD_RELAY.parse().unwrap();
        let also = macs[1..].iter().map(|(id, at)| (*id, vec![*at])).collect();
        let role = Role::Dial { peer: macs[0].0, also, listen: "127.0.0.1:0".parse().unwrap() };
        Tunnel::start(secret, role, Some(relay), None, vec![macs[0].1]).await.unwrap()
    }

    /// Where nothing answers.
    fn nowhere() -> (EndpointId, SocketAddr) {
        (SecretKey::generate().public(), "127.0.0.1:9".parse().unwrap())
    }

    async fn wait_connected(t: &Tunnel, within: Duration) -> bool {
        let t0 = Instant::now();
        while t0.elapsed() < within {
            if t.status()["connected"] == true {
                return true;
            }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        false
    }

    /// 5.3 direct first: the key plus a known address is enough. The relay
    /// is dead, so the connection can only be the direct one.
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn dials_by_key_and_known_address_without_a_relay() {
        use tokio::io::AsyncReadExt;
        let key = SecretKey::generate();
        let (m, at) = mac(key.public()).await;
        let p = phone(key, m.id(), vec![at]).await;
        assert!(wait_connected(&p, Duration::from_secs(10)).await, "{}", p.status());
        assert_eq!(p.status()["path"]["selected"]["kind"], "direct", "{}", p.status());
        assert_eq!(p.status()["known_addrs"][0], at.to_string());

        let mut tcp = TcpStream::connect(p.local.unwrap()).await.unwrap();
        tcp.write_all(b"hello").await.unwrap();
        let mut buf = [0u8; 5];
        tokio::time::timeout(Duration::from_secs(5), tcp.read_exact(&mut buf)).await.unwrap().unwrap();
        assert_eq!(&buf, b"hello");

        // Time to direct is measured and logged: no relay phase at all.
        let t0 = Instant::now();
        while p.status()["direct"].is_null() && t0.elapsed() < Duration::from_secs(5) {
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        let d = p.status()["direct"].clone();
        assert_eq!(d["from"], "connect", "{d}");
        assert!(d["after_ms"].as_u64().unwrap() < 5000, "{d}");
        let ev = p.log().read(0, Duration::ZERO);
        let kinds: Vec<_> = ev["events"].as_array().unwrap().iter().map(|e| e["kind"].clone()).collect();
        assert!(kinds.contains(&json!("dial.done")), "{kinds:?}");
        assert!(kinds.contains(&json!("path.direct")), "{kinds:?}");
        p.stop().await;
        m.stop().await;
    }

    /// A computer let in beside the phone: both are served at once, the
    /// status stays the phone's, and dropping the computer cuts only it.
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn a_computer_beside_the_phone() {
        use tokio::io::AsyncReadExt;
        async fn echoes(t: &Tunnel) -> bool {
            let Ok(mut tcp) = TcpStream::connect(t.local.unwrap()).await else { return false };
            if tcp.write_all(b"hello").await.is_err() {
                return false;
            }
            let mut buf = [0u8; 5];
            matches!(tokio::time::timeout(Duration::from_secs(3), tcp.read_exact(&mut buf)).await, Ok(Ok(_)))
        }
        let (pk, ck) = (SecretKey::generate(), SecretKey::generate());
        let (m, at) = mac(pk.public()).await;
        let gate = |aside: Vec<EndpointId>| Gate {
            allow: [pk.public()].into_iter().collect(),
            aside: aside.into_iter().collect(),
            ..Gate::default()
        };
        m.set(gate(vec![ck.public()])).unwrap();
        let p = phone(pk.clone(), m.id(), vec![at]).await;
        assert!(wait_connected(&p, Duration::from_secs(10)).await, "{}", p.status());
        let c = phone(ck.clone(), m.id(), vec![at]).await;
        assert!(wait_connected(&c, Duration::from_secs(10)).await, "{}", c.status());
        assert!(echoes(&c).await && echoes(&p).await && echoes(&c).await);
        let s = m.status();
        assert_eq!(s["peer"], pk.public().to_string(), "{s}");
        assert_eq!(s["beside"][0]["peer"], ck.public().to_string(), "{s}");

        m.set(gate(vec![])).unwrap();
        tokio::time::sleep(Duration::from_millis(300)).await;
        assert!(!echoes(&c).await);
        assert!(echoes(&p).await);
        assert_eq!(m.status()["beside"], json!([]));
        assert_eq!(m.status()["peer"], pk.public().to_string());
        c.stop().await;
        p.stop().await;
        m.stop().await;
    }

    /// The best computer is off: the next one answers in seconds, not
    /// after rounds of waiting, and stays the one the tunnel holds.
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn several_computers_are_dialled_at_once() {
        let key = SecretKey::generate();
        let (m, at) = mac(key.public()).await;
        let p = phone_of(key, &[nowhere(), (m.id(), at)]).await;
        assert_eq!(p.status()["dials"], 2);
        assert!(wait_connected(&p, Duration::from_secs(6)).await, "{}", p.status());
        assert_eq!(p.status()["peer"], m.id().to_string());
        m.stop().await;
        let t0 = Instant::now();
        while p.status()["dials"] != 1 && t0.elapsed() < Duration::from_secs(10) {
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        assert_eq!(p.status()["dials"], 1, "only the one it was on is dialled again");
        assert_eq!(p.status()["known_addrs"], json!([at.to_string()]));
        p.stop().await;
    }

    /// Both answer: the preferred one it is.
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn the_preferred_computer_wins_when_both_answer() {
        let key = SecretKey::generate();
        let (a, at_a) = mac(key.public()).await;
        let (b, at_b) = mac(key.public()).await;
        let p = phone_of(key, &[(a.id(), at_a), (b.id(), at_b)]).await;
        assert!(wait_connected(&p, Duration::from_secs(10)).await, "{}", p.status());
        assert_eq!(p.status()["peer"], a.id().to_string());
        p.stop().await;
        a.stop().await;
        b.stop().await;
    }

    /// A computer that no longer knows the phone answers first, and only
    /// to refuse: the other one is used.
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn a_refusal_leaves_the_others() {
        let key = SecretKey::generate();
        let (a, at_a) = mac(SecretKey::generate().public()).await;
        let (b, at_b) = mac(key.public()).await;
        let p = phone_of(key, &[(a.id(), at_a), (b.id(), at_b)]).await;
        let t0 = Instant::now();
        while p.status()["peer"] != b.id().to_string() && t0.elapsed() < Duration::from_secs(10) {
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
        tokio::time::sleep(Duration::from_millis(300)).await;
        assert_eq!(p.status()["peer"], b.id().to_string(), "{}", p.status());
        p.stop().await;
        a.stop().await;
        b.stop().await;
    }

    /// Without an address (and no relay that answers) there is nothing to
    /// dial: the address is what made the test above connect.
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn no_known_address_and_no_relay_means_no_connection() {
        let key = SecretKey::generate();
        let (m, _) = mac(key.public()).await;
        let p = phone(key, m.id(), vec![]).await;
        assert!(!wait_connected(&p, Duration::from_secs(3)).await);
        p.stop().await;
        m.stop().await;
    }

    /// A server that reads all it gets, and says how each connection ended.
    async fn listening_server() -> (SocketAddr, tokio::sync::mpsc::UnboundedReceiver<(usize, bool)>) {
        let l = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let a = l.local_addr().unwrap();
        let (tx, rx) = tokio::sync::mpsc::unbounded_channel();
        tokio::spawn(async move {
            while let Ok((mut t, _)) = l.accept().await {
                let tx = tx.clone();
                tokio::spawn(async move {
                    use tokio::io::AsyncReadExt;
                    let (mut got, mut buf) = (0, [0u8; 4096]);
                    let clean = loop {
                        match t.read(&mut buf).await {
                            Ok(0) => break true,
                            Ok(n) => got += n,
                            Err(_) => break false,
                        }
                    };
                    let _ = t.write_all(b"done").await;
                    let _ = tx.send((got, clean));
                });
            }
        });
        (a, rx)
    }

    /// An upload called off (its socket reset) is called off at the other
    /// end too, and one that only finished sending still gets its answer.
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn a_request_called_off_is_called_off_at_the_other_end() {
        use tokio::io::AsyncReadExt;
        let key = SecretKey::generate();
        let (target, mut ended) = listening_server().await;
        let gate = Gate { allow: [key.public()].into_iter().collect(), ..Gate::default() };
        let relay: RelayUrl = DEAD_RELAY.parse().unwrap();
        let m = Tunnel::start(SecretKey::generate(), Role::Serve { gate, target }, Some(relay), None, vec![])
            .await
            .unwrap();
        let port = m.endpoint.bound_sockets().iter().find(|a| a.is_ipv4()).unwrap().port();
        let p = phone(key, m.id(), vec![SocketAddr::from(([127, 0, 0, 1], port))]).await;
        assert!(wait_connected(&p, Duration::from_secs(10)).await, "{}", p.status());
        let within = Duration::from_secs(5);

        let mut tcp = TcpStream::connect(p.local.unwrap()).await.unwrap();
        tcp.write_all(b"whole").await.unwrap();
        tcp.shutdown().await.unwrap();
        let mut answer = String::new();
        tokio::time::timeout(within, tcp.read_to_string(&mut answer)).await.unwrap().unwrap();
        assert_eq!(answer, "done");
        assert_eq!(tokio::time::timeout(within, ended.recv()).await.unwrap(), Some((5, true)));

        let mut tcp = TcpStream::connect(p.local.unwrap()).await.unwrap();
        tcp.write_all(b"part of it").await.unwrap();
        tokio::time::sleep(Duration::from_millis(200)).await;
        tcp.set_zero_linger().unwrap();
        drop(tcp);
        let (_, clean) = tokio::time::timeout(within, ended.recv()).await.unwrap().unwrap();
        assert!(!clean, "the server must not take it for a finished request");
        let t0 = Instant::now();
        while (p.status()["streams_open"] != 0 || m.status()["streams_open"] != 0) && t0.elapsed() < within {
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
        assert_eq!(p.status()["streams_open"], 0, "{}", p.status());
        assert_eq!(m.status()["streams_open"], 0, "{}", m.status());
        p.stop().await;
        m.stop().await;
    }

    /// Addresses learned later reach the next dial, and a network change
    /// skips the backoff wait.
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn known_addresses_set_later_are_dialled_after_a_network_change() {
        let key = SecretKey::generate();
        let (m, at) = mac(key.public()).await;
        let p = phone(key, m.id(), vec![]).await;
        // Let the first dial fail and the loop back off.
        assert!(!wait_connected(&p, Duration::from_secs(2)).await);
        p.set_known(vec![at, "0.0.0.0:1".parse().unwrap(), at]).unwrap();
        assert_eq!(p.status()["known_addrs"], json!([at.to_string()]));
        p.network_change().await;
        assert!(wait_connected(&p, Duration::from_secs(25)).await, "{}", p.status());
        assert!(m.set_known(vec![at]).is_err(), "a serving tunnel dials no one");
        p.stop().await;
        m.stop().await;
    }

    /// 5.3 direct first, point 2: the serving side on a desktop says
    /// whether the router mapped its port; the dialling side tries nothing.
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn the_serving_side_reports_its_port_mapping() {
        let key = SecretKey::generate();
        let (m, at) = mac(key.public()).await;
        // The mapping task fills it in just after the start.
        let t0 = Instant::now();
        while m.status()["portmap"]["local_port"].is_null() && t0.elapsed() < Duration::from_secs(5) {
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
        let pm = m.status()["portmap"].clone();
        assert!(pm.is_object(), "{pm}");
        assert_eq!(pm["local_port"], at.port(), "{pm}");
        assert!(pm["mapped"].is_boolean(), "{pm}");
        assert!(pm["external"].is_null() || pm["mapped"] == true, "{pm}");
        let p = phone(key, m.id(), vec![]).await;
        assert!(p.status()["portmap"].is_null());
    }

    /// By hand, on a real network: what this router says about mapping.
    /// `cargo test this_routers_port_mapping -- --ignored --nocapture`
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    #[ignore]
    async fn this_routers_port_mapping() {
        let gate = Gate::default();
        let target = echo_server().await;
        let t = Tunnel::start(SecretKey::generate(), Role::Serve { gate, target }, None, None, vec![])
            .await
            .unwrap();
        let t0 = Instant::now();
        while t.status()["portmap"]["mapped"] != true && t0.elapsed() < Duration::from_secs(20) {
            tokio::time::sleep(Duration::from_millis(250)).await;
        }
        println!("after {:?}: {}", t0.elapsed(), t.status()["portmap"]);
        println!("share_addrs: {}", t.status()["share_addrs"]);
        t.stop().await;
    }

    #[test]
    fn only_useful_addresses_are_shared() {
        let a = |s: &str| s.parse::<SocketAddr>().unwrap();
        let got = shareable([
            a("127.0.0.1:48945"),
            a("0.0.0.0:48945"),
            a("169.254.3.4:48945"),
            a("[fe80::1]:48945"),
            a("[::1]:48945"),
            a("192.168.1.20:48945"),
            a("46.193.1.23:48945"),
            a("[2a01:e0a::5]:48945"),
            a("46.193.1.23:48945"),
            a("46.193.1.23:0"),
        ]);
        assert_eq!(got, vec![a("46.193.1.23:48945"), a("192.168.1.20:48945"), a("[2a01:e0a::5]:48945")]);
    }

    /// The user's rule: never publish anyone's address. iroh's N0 preset
    /// publishes with `AddrFilter::relay_only()`; this trips if the link's
    /// code ever changes the filter or adds a publisher of its own.
    #[test]
    fn nothing_here_publishes_addresses() {
        for (name, src) in [("tunnel.rs", include_str!("tunnel.rs")), ("friends.rs", include_str!("friends.rs")), ("lib.rs", include_str!("lib.rs"))] {
            let code: String = src.split("#[cfg(test)]").next().unwrap().to_string();
            // Resolvers (PkarrResolver, DnsAddressLookup) only look others
            // up; what publishes is a publisher or a changed filter.
            for bad in [".addr_filter(", "clear_addr_filter", "ip_only", "PkarrPublisher", "publish("] {
                assert!(!code.contains(bad), "{name} uses {bad}: addresses must stay unpublished");
            }
        }
    }
}
