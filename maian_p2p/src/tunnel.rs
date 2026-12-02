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
//!
//! iroh supplies everything else: dialing by public key, hole punching,
//! relays, and QUIC's TLS 1.3 with both keys authenticated. There is no
//! crypto of our own here.

use std::{
    net::SocketAddr,
    sync::{
        Arc, Mutex,
        atomic::{AtomicU64, Ordering},
    },
    time::{Duration, Instant},
};

use iroh::{
    Endpoint, EndpointId, SecretKey,
    endpoint::{Connection, RecvStream, SendStream, presets},
};
use serde_json::{Value, json};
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

#[derive(Clone, Debug)]
pub enum Role {
    /// Phone side: carry TCP connections made to `listen` to `peer`.
    Dial { peer: EndpointId, listen: SocketAddr },
    /// Mac side: accept the keys in `allow` (none when empty; any key with
    /// `any`, for tests only) and pipe their streams to `target`.
    Serve { allow: Vec<EndpointId>, any: bool, target: SocketAddr },
}

#[derive(Default)]
struct Shared {
    conn: Mutex<Option<Connection>>,
    connected_since: Mutex<Option<Instant>>,
    last_error: Mutex<Option<String>>,
    streams_total: AtomicU64,
    streams_open: AtomicU64,
    bytes_up: AtomicU64,
    bytes_down: AtomicU64,
    connects: AtomicU64,
}

impl Shared {
    fn error(&self, e: impl std::fmt::Display) {
        *self.last_error.lock().unwrap() = Some(e.to_string());
    }
}

pub struct Tunnel {
    endpoint: Endpoint,
    role: Role,
    /// Where the dial side actually listens (the port may have been 0).
    pub local: Option<SocketAddr>,
    shared: Arc<Shared>,
    tasks: Vec<JoinHandle<()>>,
}

impl Tunnel {
    pub async fn start(secret: SecretKey, role: Role) -> Result<Tunnel, String> {
        let mut b = Endpoint::builder(presets::N0).secret_key(secret);
        if matches!(role, Role::Serve { .. }) {
            b = b.alpns(vec![ALPN.to_vec()]);
        }
        let endpoint = b.bind().await.map_err(|e| format!("bind: {e}"))?;
        let shared = Arc::new(Shared::default());
        let mut tasks = Vec::new();
        let mut local = None;
        match &role {
            Role::Dial { peer, listen } => {
                let l = TcpListener::bind(listen)
                    .await
                    .map_err(|e| format!("listen on {listen}: {e}"))?;
                local = l.local_addr().ok();
                tasks.push(tokio::spawn(hold(endpoint.clone(), *peer, shared.clone())));
                tasks.push(tokio::spawn(dial_accept(l, shared.clone())));
            }
            Role::Serve { allow, any, target } => {
                tasks.push(tokio::spawn(serve(
                    endpoint.clone(),
                    allow.clone(),
                    *any,
                    *target,
                    shared.clone(),
                )));
            }
        }
        Ok(Tunnel { endpoint, role, local, shared, tasks })
    }

    pub fn id(&self) -> EndpointId {
        self.endpoint.id()
    }

    /// A JSON snapshot: identity, the path in use, and traffic counters.
    pub fn status(&self) -> Value {
        let s = &self.shared;
        let addr = self.endpoint.addr();
        let conn = s.conn.lock().unwrap().clone();
        let path = conn.as_ref().map(path_summary).unwrap_or(json!(null));
        json!({
            "id": self.endpoint.id().to_string(),
            "role": match self.role { Role::Dial { .. } => "dial", Role::Serve { .. } => "serve" },
            "local": self.local.map(|a| a.to_string()),
            "home_relay": addr.relay_urls().next().map(|u| u.to_string()),
            "my_addrs": addr.ip_addrs().map(|a| a.to_string()).collect::<Vec<_>>(),
            "connected": conn.is_some(),
            "peer": conn.as_ref().map(|c| c.remote_id().to_string()),
            "connected_secs": s.connected_since.lock().unwrap().map(|t| t.elapsed().as_secs()),
            "path": path,
            "connects": s.connects.load(Ordering::Relaxed),
            "streams_open": s.streams_open.load(Ordering::Relaxed),
            "streams_total": s.streams_total.load(Ordering::Relaxed),
            "bytes_up": s.bytes_up.load(Ordering::Relaxed),
            "bytes_down": s.bytes_down.load(Ordering::Relaxed),
            "last_error": s.last_error.lock().unwrap().clone(),
        })
    }

    pub async fn stop(self) {
        for t in &self.tasks {
            t.abort();
        }
        if let Some(c) = self.shared.conn.lock().unwrap().take() {
            c.close(0u32.into(), b"stopped");
        }
        self.endpoint.close().await;
    }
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
async fn hold(endpoint: Endpoint, peer: EndpointId, s: Arc<Shared>) {
    let mut backoff = Duration::from_secs(1);
    loop {
        match tokio::time::timeout(CONNECT_TIMEOUT, endpoint.connect(peer, ALPN)).await {
            Ok(Ok(conn)) => {
                let since = Instant::now();
                s.connects.fetch_add(1, Ordering::Relaxed);
                *s.connected_since.lock().unwrap() = Some(Instant::now());
                *s.conn.lock().unwrap() = Some(conn.clone());
                let why = conn.closed().await;
                *s.conn.lock().unwrap() = None;
                *s.connected_since.lock().unwrap() = None;
                s.error(format!("connection closed: {why}"));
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

/// Serve side: accept the paired key only, then pipe every stream.
async fn serve(
    endpoint: Endpoint,
    allow: Vec<EndpointId>,
    any: bool,
    target: SocketAddr,
    s: Arc<Shared>,
) {
    while let Some(incoming) = endpoint.accept().await {
        let allow = allow.clone();
        let s = s.clone();
        tokio::spawn(async move {
            let conn = match incoming.await {
                Ok(c) => c,
                Err(e) => return s.error(format!("handshake: {e}")),
            };
            if !any && !allow.contains(&conn.remote_id()) {
                s.error(format!("refused unpaired key {}", conn.remote_id().fmt_short()));
                conn.close(1u32.into(), b"not paired");
                return;
            }
            s.connects.fetch_add(1, Ordering::Relaxed);
            *s.connected_since.lock().unwrap() = Some(Instant::now());
            *s.conn.lock().unwrap() = Some(conn.clone());
            loop {
                match conn.accept_bi().await {
                    Ok((send, mut recv)) => {
                        let s = s.clone();
                        tokio::spawn(async move {
                            let mut kind = [0u8];
                            if recv.read_exact(&mut kind).await.is_err() || kind[0] != KIND_TCP {
                                return;
                            }
                            match TcpStream::connect(target).await {
                                Ok(tcp) => pipe(tcp, send, recv, &s).await,
                                Err(e) => s.error(format!("connect {target}: {e}")),
                            }
                        });
                    }
                    Err(e) => {
                        s.error(format!("connection closed: {e}"));
                        break;
                    }
                }
            }
            let mut cur = s.conn.lock().unwrap();
            if cur.as_ref().map(|c| c.stable_id()) == Some(conn.stable_id()) {
                *cur = None;
                *s.connected_since.lock().unwrap() = None;
            }
        });
    }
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
