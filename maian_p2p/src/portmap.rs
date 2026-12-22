//! Router port mapping made visible (5.3 direct first, point 2).
//!
//! iroh maps a router port by itself, but never says whether it worked. On
//! the serving side of a desktop (the Mac, the Linux server) iroh's own
//! mapper is turned off and this one runs instead: it asks the router
//! (UPnP, PCP or NAT-PMP) to forward the endpoint's UDP port, hands the
//! mapped address to iroh as an external address (so the paired phone
//! learns it over the link, like any other address), and remembers what
//! happened for the status: which protocols the router offers, whether a
//! port is mapped, and which one.
//!
//! The mapped address is never published: it joins the addresses the phone
//! hears over the encrypted link, nothing else.

use std::{
    net::{SocketAddr, SocketAddrV4},
    num::NonZeroU16,
    sync::{Arc, Mutex},
    time::{Duration, Instant},
};

use iroh::Endpoint;
use serde_json::{Value, json};
use tokio::sync::Notify;

use crate::paths::Log;

/// How long one probe of the router may take.
const PROBE_TIMEOUT: Duration = Duration::from_secs(10);

/// What the router said, for [Portmap::status].
#[derive(Default)]
struct State {
    /// A probe finished (even if nothing was found).
    probed: bool,
    upnp: bool,
    pcp: bool,
    nat_pmp: bool,
    /// The mapped public address, while the router holds one.
    external: Option<SocketAddrV4>,
    /// The local UDP port asked for.
    local_port: Option<u16>,
    /// When the mapping was last obtained.
    mapped_at: Option<Instant>,
}

/// The mapper of one tunnel: dropped with it, which ends the service.
pub struct Portmap {
    client: portmapper::Client,
    state: Arc<Mutex<State>>,
    kick: Arc<Notify>,
}

impl Portmap {
    /// Starts mapping the endpoint's IPv4 UDP port. The returned task runs
    /// until the tunnel stops.
    pub fn start(endpoint: Endpoint, log: Arc<Log>) -> (Portmap, tokio::task::JoinHandle<()>) {
        let client = portmapper::Client::default();
        let state = Arc::new(Mutex::new(State::default()));
        let kick = Arc::new(Notify::new());
        let task = tokio::spawn(run(endpoint, client.clone(), state.clone(), kick.clone(), log));
        (Portmap { client, state, kick }, task)
    }

    /// The network changed: ask the router again.
    pub fn network_change(&self) {
        self.client.procure_mapping();
        self.kick.notify_one();
    }

    /// `{probed, upnp, pcp, nat_pmp, mapped, external, protocol, local_port,
    /// mapped_secs}`.
    pub fn status(&self) -> Value {
        let st = self.state.lock().unwrap();
        json!({
            "probed": st.probed,
            "upnp": st.upnp,
            "pcp": st.pcp,
            "nat_pmp": st.nat_pmp,
            "mapped": st.external.is_some(),
            "external": st.external.map(|a| a.to_string()),
            "protocol": st.external.map(|_| protocol(&st)),
            "local_port": st.local_port,
            "mapped_secs": st.external.and(st.mapped_at).map(|t| t.elapsed().as_secs()),
        })
    }
}

/// The protocol a mapping most likely came through: portmapper prefers
/// PCP, then NAT-PMP, then UPnP (which it also tries when no probe answered).
fn protocol(st: &State) -> &'static str {
    if st.pcp {
        "pcp"
    } else if st.nat_pmp {
        "nat-pmp"
    } else {
        "upnp"
    }
}

fn v4_port(endpoint: &Endpoint) -> Option<NonZeroU16> {
    endpoint
        .bound_sockets()
        .iter()
        .filter(|a| a.is_ipv4())
        .find_map(|a| NonZeroU16::new(a.port()))
}

async fn run(
    endpoint: Endpoint,
    client: portmapper::Client,
    state: Arc<Mutex<State>>,
    kick: Arc<Notify>,
    log: Arc<Log>,
) {
    let Some(port) = v4_port(&endpoint) else {
        log.push("portmap", json!({ "mapped": false, "why": "no IPv4 UDP port" }));
        return;
    };
    state.lock().unwrap().local_port = Some(port.get());
    client.update_local_port(port);
    let mut watch = client.watch_external_address();
    let mut current: Option<SocketAddrV4> = None;
    loop {
        // Which protocols the router answers to: asked at start and after
        // every network change.
        if let Ok(Ok(Ok(p))) = tokio::time::timeout(PROBE_TIMEOUT, client.probe()).await {
            let mut st = state.lock().unwrap();
            st.probed = true;
            st.upnp = p.upnp;
            st.pcp = p.pcp;
            st.nat_pmp = p.nat_pmp;
            log.push("portmap.probe", json!({ "upnp": p.upnp, "pcp": p.pcp, "nat_pmp": p.nat_pmp }));
        } else {
            state.lock().unwrap().probed = true;
        }
        loop {
            tokio::select! {
                changed = watch.changed() => {
                    if changed.is_err() {
                        return;
                    }
                    let next = *watch.borrow_and_update();
                    if next == current {
                        continue;
                    }
                    if let Some(old) = current.take() {
                        endpoint.remove_external_addr(&SocketAddr::V4(old)).await;
                    }
                    if let Some(a) = next {
                        endpoint.add_external_addr(SocketAddr::V4(a)).await;
                    }
                    current = next;
                    let proto = {
                        let mut st = state.lock().unwrap();
                        st.external = next;
                        st.mapped_at = next.map(|_| Instant::now());
                        protocol(&st)
                    };
                    log.push("portmap", json!({
                        "mapped": next.is_some(),
                        "external": next.map(|a| a.to_string()),
                        "protocol": next.map(|_| proto),
                    }));
                }
                _ = kick.notified() => break,
            }
        }
    }
}
