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
    collections::HashSet,
    net::SocketAddr,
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
    task::JoinHandle,
};

/// The protocol name exchanged in the QUIC handshake. Bump the trailing
/// number if the stream framing below changes.
pub const ALPN: &[u8] = b"maian/tunnel/1";

/// The first byte on every stream: what the stream is. Only TCP forwarding
/// exists today. It also makes the stream visible to the peer at once,
/// since QUIC announces a stream only when it carries data.
const KIND_TCP: u8 = 1;

const CONNECT_TIMEOUT: Duration = Duration::from_secs(20);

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
}

impl Gate {
    fn admits(&self, id: &EndpointId) -> bool {
        !self.deny.contains(id) && (self.any || self.allow.contains(id))
    }

    /// Whether `id` may reach the pairing socket.
    fn may_pair(&self, id: &EndpointId) -> bool {
        self.pairing.is_some() && !self.deny.contains(id)
    }
}

#[derive(Clone, Debug)]
pub enum Role {
    /// Phone side: carry TCP connections made to `listen` to `peer`.
    Dial { peer: EndpointId, listen: SocketAddr },
    /// Mac side: let in whom `gate` admits and pipe their streams to
    /// `target`.
    Serve { gate: Gate, target: SocketAddr },
}

#[derive(Default)]
struct Shared {
    gate: Mutex<Gate>,
    conn: Mutex<Option<Connection>>,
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
    pub async fn start(
        secret: SecretKey,
        role: Role,
        relay: Option<RelayUrl>,
        port: Option<u16>,
    ) -> Result<Tunnel, String> {
        let builder = || {
            let mut b = match &relay {
                None => Endpoint::builder(presets::N0),
                Some(u) => Endpoint::builder(presets::Minimal)
                    .relay_mode(RelayMode::Custom(RelayMap::from(u.clone()))),
            }
            .secret_key(secret.clone());
            if matches!(role, Role::Serve { .. }) {
                b = b.alpns(vec![ALPN.to_vec()]);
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
        let mut tasks = Vec::new();
        let mut local = None;
        match &role {
            Role::Dial { peer, listen } => {
                let l = TcpListener::bind(listen)
                    .await
                    .map_err(|e| format!("listen on {listen}: {e}"))?;
                local = l.local_addr().ok();
                let mut to = EndpointAddr::new(*peer);
                if let Some(u) = &relay {
                    to = to.with_relay_url(u.clone());
                }
                tasks.push(tokio::spawn(hold(endpoint.clone(), to, shared.clone())));
                tasks.push(tokio::spawn(dial_accept(l, shared.clone())));
            }
            Role::Serve { gate, target } => {
                *shared.gate.lock().unwrap() = gate.clone();
                tasks.push(tokio::spawn(serve(endpoint.clone(), *target, shared.clone())));
            }
        }
        Ok(Tunnel { endpoint, role, relay, local, port_error, shared, tasks })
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
    pub async fn network_change(&self) {
        self.shared.log.push("net.change", json!({}));
        self.endpoint.network_change().await;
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
            "pairing": self.shared.gate.lock().unwrap().pairing.is_some(),
            "role": match self.role { Role::Dial { .. } => "dial", Role::Serve { .. } => "serve" },
            "local": self.local.map(|a| a.to_string()),
            "relay": self.relay.as_ref().map(|u| u.to_string()),
            "home_relay": addr.relay_urls().next().map(|u| u.to_string()),
            "my_addrs": addr.ip_addrs().map(|a| a.to_string()).collect::<Vec<_>>(),
            "connected": conn.is_some(),
            "peer": conn.as_ref().map(|c| c.remote_id().to_string()),
            "connected_secs": s.connected_since.lock().unwrap().map(|t| t.elapsed().as_secs()),
            "path": path,
            "peer_addrs": s.peer_addrs.lock().unwrap().clone(),
            "connects": s.connects.load(Ordering::Relaxed),
            "streams_open": s.streams_open.load(Ordering::Relaxed),
            "streams_total": s.streams_total.load(Ordering::Relaxed),
            "bytes_up": s.bytes_up.load(Ordering::Relaxed),
            "bytes_down": s.bytes_down.load(Ordering::Relaxed),
            "last_error": s.last_error.lock().unwrap().clone(),
            "udp_ports": self.endpoint.bound_sockets().iter().map(|a| a.port()).collect::<Vec<_>>(),
            "port_error": self.port_error,
            "net": net_summary(&self.endpoint),
        })
    }

    pub async fn stop(self) {
        self.shared.log.stop();
        for t in &self.tasks {
            t.abort();
        }
        if let Some(c) = self.shared.conn.lock().unwrap().take() {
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

/// Dial side: keep one connection to the peer, reconnecting with backoff.
/// Holding it is what makes the phone reachable ("Live"); stopping the
/// tunnel is how the phone stops being reachable.
async fn hold(endpoint: Endpoint, peer: EndpointAddr, s: Arc<Shared>) {
    let mut backoff = Duration::from_secs(1);
    loop {
        match tokio::time::timeout(CONNECT_TIMEOUT, endpoint.connect(peer.clone(), ALPN)).await {
            Ok(Ok(conn)) => {
                let since = Instant::now();
                s.connects.fetch_add(1, Ordering::Relaxed);
                *s.connected_since.lock().unwrap() = Some(Instant::now());
                *s.conn.lock().unwrap() = Some(conn.clone());
                up(&s, &conn);
                {
                    let (ep, s2, id) = (endpoint.clone(), s.clone(), conn.remote_id());
                    tokio::spawn(async move {
                        tokio::time::sleep(Duration::from_secs(4)).await;
                        if let Some(info) = ep.remote_info(id).await {
                            let ips = info
                                .addrs()
                                .filter_map(|a| match a.addr() {
                                    iroh::TransportAddr::Ip(ip) => Some(ip.to_string()),
                                    _ => None,
                                })
                                .collect();
                            *s2.peer_addrs.lock().unwrap() = ips;
                        }
                    });
                }
                let why = conn.closed().await;
                *s.conn.lock().unwrap() = None;
                *s.connected_since.lock().unwrap() = None;
                s.error(format!("connection closed: {why}"));
                s.log.push("conn.down", json!({ "peer": conn.remote_id().to_string(), "why": why.to_string() }));
                // A connection that lasted resets the backoff; one closed at
                // once (refused: not paired) keeps backing off.
                if since.elapsed() > Duration::from_secs(30) {
                    backoff = Duration::from_secs(1);
                }
            }
            Ok(Err(e)) => s.error(format!("connect: {e}")),
            Err(_) => s.error("connect: timed out"),
        }
        tokio::time::sleep(backoff).await;
        backoff = (backoff * 2).min(Duration::from_secs(30));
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
                        pipe(tcp, send, recv, &s).await;
                    }
                }
                Err(e) => s.error(format!("open stream: {e}")),
            }
        });
    }
}

/// Serve side: let in paired keys (and, while pairing is open, others),
/// then route each stream by what the gate says *now*.
async fn serve(endpoint: Endpoint, target: SocketAddr, s: Arc<Shared>) {
    while let Some(incoming) = endpoint.accept().await {
        let s = s.clone();
        tokio::spawn(async move {
            let conn = match incoming.await {
                Ok(c) => c,
                Err(e) => return s.error(format!("handshake: {e}")),
            };
            let peer = conn.remote_id();
            let (admitted, pairing) = {
                let g = s.gate.lock().unwrap();
                (g.admits(&peer), g.may_pair(&peer))
            };
            if !admitted && !pairing {
                s.error(format!("refused unpaired key {}", peer.fmt_short()));
                conn.close(1u32.into(), b"not paired");
                return;
            }
            if admitted {
                current(&s, &conn);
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
                        if admitted {
                            current(&s, &conn);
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
                                    pipe(tcp, send, recv, &s).await
                                }
                                Err(e) => s.error(format!("connect {to}: {e}")),
                            }
                        });
                    }
                    Err(e) => {
                        if admitted || s.gate.lock().unwrap().admits(&peer) {
                            s.error(format!("connection closed: {e}"));
                        }
                        break;
                    }
                }
            }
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

/// Copy both ways until each side has finished, counting bytes.
/// "up" is TCP → QUIC, "down" is QUIC → TCP, on either side.
async fn pipe(tcp: TcpStream, mut send: SendStream, mut recv: RecvStream, s: &Arc<Shared>) {
    let _ = tcp.set_nodelay(true);
    s.streams_total.fetch_add(1, Ordering::Relaxed);
    s.streams_open.fetch_add(1, Ordering::Relaxed);
    let (mut tr, mut tw) = tcp.into_split();
    let up = async {
        let n = tokio::io::copy(&mut tr, &mut send).await.unwrap_or(0);
        let _ = send.finish();
        n
    };
    let down = async {
        let n = tokio::io::copy(&mut recv, &mut tw).await.unwrap_or(0);
        let _ = tw.shutdown().await;
        n
    };
    let (u, d) = tokio::join!(up, down);
    s.bytes_up.fetch_add(u, Ordering::Relaxed);
    s.bytes_down.fetch_add(d, Ordering::Relaxed);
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
        };
        assert!(!g.admits(&friend));
        assert!(!g.may_pair(&friend));
        assert!(g.admits(&other));
        assert!(g.may_pair(&other));
    }
}
