//! The nearest relay, when iroh misses it (5.3 fixes N1). Serve side, on a
//! desktop, with n0's public relays.
//!
//! iroh times relays over UDP and stops as soon as two have answered. A
//! network that lets UDP through to some relays only (a residence in France:
//! the US ones, not Frankfurt) never gets the nearest one timed, and homes
//! an ocean away. Relayed traffic is TCP, so this times that itself. When a
//! relay iroh never measured is at least twice as fast, it becomes the only
//! one iroh may pick.
//!
//! That relay can't tell this computer its public address (the UDP it needs
//! is what fails), so the one found before is pinned meanwhile, for direct
//! links. Where the router changes the port it can't be: then nothing is
//! done, since a direct link is worth more than a near relay.
//!
//! All relays come back when the local addresses change, or when the near
//! one stops answering.

use std::{
    collections::BTreeSet,
    net::SocketAddr,
    sync::{Arc, Mutex},
    time::{Duration, Instant},
};

use iroh::{Endpoint, RelayUrl, Watcher as _, endpoint::default_relay_mode};
use serde_json::{Value, json};
use tokio::{net::TcpStream, sync::Notify, task::JoinHandle, time};

use crate::paths::Log;

/// How long iroh has to settle on a relay of its own first.
const SETTLE: Duration = Duration::from_secs(4);
/// A relay picked here that doesn't answer for this long is given up.
const DOWN: Duration = Duration::from_secs(20);
/// How often the relays are timed again while iroh's choice stands.
const AGAIN: Duration = Duration::from_secs(30 * 60);
const CONNECT: Duration = Duration::from_secs(3);

#[derive(Default)]
struct State {
    /// iroh's network facts from before the switch: with one relay left it
    /// can't find them again. Set while a relay is picked here.
    facts: Option<Value>,
    /// The public address pinned meanwhile.
    pinned: Option<SocketAddr>,
}

pub struct Nearest {
    state: Arc<Mutex<State>>,
    again: Arc<Notify>,
}

impl Nearest {
    pub fn start(endpoint: Endpoint, log: Arc<Log>) -> (Nearest, JoinHandle<()>) {
        let me = Nearest { state: Default::default(), again: Default::default() };
        let task = tokio::spawn(run(endpoint, log, me.state.clone(), me.again.clone()));
        (me, task)
    }

    pub fn network_change(&self) {
        self.again.notify_one();
    }

    /// The network facts to show while a relay is picked here.
    pub fn facts(&self) -> Option<Value> {
        self.state.lock().unwrap().facts.clone()
    }
}

async fn run(ep: Endpoint, log: Arc<Log>, state: Arc<Mutex<State>>, again: Arc<Notify>) {
    // The relays the N0 preset starts with (the endpoint keeps its own list).
    let all = default_relay_mode().relay_map().relays::<Vec<_>>();
    let urls: Vec<RelayUrl> = all.iter().map(|r| r.url.clone()).collect();
    loop {
        time::sleep(SETTLE).await;
        let mut wait = AGAIN;
        if let Some((url, facts, public)) = better(&ep, &urls).await {
            log.push("relay.nearest", json!({ "relay": url.to_string(), "relay_ms": facts["relay_ms"] }));
            let own = local_addrs(&ep, None);
            {
                let mut s = state.lock().unwrap();
                s.facts = Some(facts);
                s.pinned = Some(public);
            }
            ep.add_external_addr(public).await;
            for r in all.iter().filter(|r| r.url != url) {
                ep.remove_relay(&r.url).await;
            }
            let down = hold(&ep, &again, &own, public).await;
            log.push("relay.all", json!({ "why": if down { "down" } else { "network" } }));
            for r in &all {
                ep.insert_relay(r.url.clone(), r.clone()).await;
            }
            ep.remove_external_addr(&public).await;
            *state.lock().unwrap() = State::default();
            if !down {
                continue;
            }
        } else if ep.net_report().get().is_none_or(|r| r.global_v4.is_none()) {
            // Offline, or iroh hasn't looked round (again) yet.
            wait = Duration::from_secs(10);
        }
        tokio::select! {
            _ = time::sleep(wait) => {}
            _ = again.notified() => {}
        }
    }
}

/// Waits while the picked relay serves: true when it stopped answering,
/// false when the network changed.
async fn hold(ep: &Endpoint, again: &Notify, own: &BTreeSet<SocketAddr>, pinned: SocketAddr) -> bool {
    let mut lost = Instant::now();
    loop {
        tokio::select! {
            _ = time::sleep(Duration::from_secs(3)) => {}
            _ = again.notified() => return false,
        }
        if ep.home_relay_status().get().iter().any(|r| r.is_connected()) {
            lost = Instant::now();
        } else if lost.elapsed() > DOWN {
            return true;
        }
        if local_addrs(ep, Some(pinned)) != *own {
            return false;
        }
    }
}

/// This computer's own addresses, without the public one.
fn local_addrs(ep: &Endpoint, pinned: Option<SocketAddr>) -> BTreeSet<SocketAddr> {
    let public = ep.net_report().get().and_then(|r| r.global_v4).map(SocketAddr::V4);
    ep.addr()
        .ip_addrs()
        .copied()
        .filter(|a| Some(*a) != pinned && Some(*a) != public && is_local(a))
        .collect()
}

fn is_local(a: &SocketAddr) -> bool {
    match a {
        SocketAddr::V4(a) => a.ip().is_private() || a.ip().is_link_local(),
        // A computer's own IPv6 address is public too, and changes often.
        SocketAddr::V6(_) => false,
    }
}

/// The relay to use instead of iroh's, with the facts to keep and the
/// public address to pin; None when iroh's choice stands.
async fn better(ep: &Endpoint, urls: &[RelayUrl]) -> Option<(RelayUrl, Value, SocketAddr)> {
    let report = ep.net_report().get()?;
    let home = report.preferred_relay.clone()?;
    let public = SocketAddr::V4(report.global_v4?);
    if report.mapping_varies_by_dest() == Some(true)
        || !ep.bound_sockets().iter().any(|s| s.port() == public.port())
    {
        return None;
    }
    let measured: BTreeSet<RelayUrl> =
        report.relay_latency.iter().map(|(_, u, _)| u.clone()).collect();
    let timed: Vec<_> = urls.iter().cloned().map(|u| tokio::spawn(async move { (tcp_ms(&u).await, u) })).collect();
    let mut ms = Vec::new();
    for t in timed {
        if let Ok((Some(v), u)) = t.await {
            ms.push((u, v));
        }
    }
    let url = pick(&ms, &measured, &home)?;
    let mut facts = crate::tunnel::net_summary(ep);
    let own = ms.iter().find(|(u, _)| *u == url).map(|(_, v)| (v * 10.0).round() / 10.0);
    facts["preferred_relay"] = json!(url.to_string());
    facts["relay_ms"][url.to_string()] = json!(own);
    Some((url, facts, public))
}

/// The fastest relay, if iroh never measured it and it is at least twice
/// as fast as [home].
fn pick(ms: &[(RelayUrl, f64)], measured: &BTreeSet<RelayUrl>, home: &RelayUrl) -> Option<RelayUrl> {
    let (best, fast) = ms.iter().min_by(|a, b| a.1.total_cmp(&b.1))?;
    let slow = ms.iter().find(|(u, _)| u == home)?.1;
    (!measured.contains(best) && fast * 2.0 <= slow && slow - fast >= 30.0).then(|| best.clone())
}

/// The time to open a TCP connection to [url], the best of three.
async fn tcp_ms(url: &RelayUrl) -> Option<f64> {
    let host = url.host_str()?.trim_end_matches('.').to_string();
    let port = url.port_or_known_default()?;
    let addr = time::timeout(CONNECT, tokio::net::lookup_host((host, port))).await.ok()?.ok()?.find(|a| a.is_ipv4())?;
    let mut best: Option<f64> = None;
    for _ in 0..3 {
        let from = Instant::now();
        if let Ok(Ok(_)) = time::timeout(CONNECT, TcpStream::connect(addr)).await {
            let v = from.elapsed().as_secs_f64() * 1000.0;
            best = Some(best.map_or(v, |b| b.min(v)));
        }
    }
    best
}

#[cfg(test)]
mod tests {
    use super::*;

    fn u(s: &str) -> RelayUrl {
        format!("https://{s}.relay.example.").parse().unwrap()
    }

    #[test]
    fn picks_only_a_much_nearer_relay_iroh_never_measured() {
        let home = u("us");
        let ms = |eu: f64| vec![(u("us"), 91.0), (u("eu"), eu), (u("ap"), 206.0)];
        let seen: BTreeSet<_> = [u("us")].into();
        assert_eq!(pick(&ms(17.0), &seen, &home), Some(u("eu")));
        assert_eq!(pick(&ms(60.0), &seen, &home), None, "not twice as fast");
        assert_eq!(pick(&ms(17.0), &[u("us"), u("eu")].into(), &home), None, "iroh compared them");
        assert_eq!(pick(&[(u("us"), 20.0), (u("eu"), 5.0)], &seen, &home), None, "both near");
        assert_eq!(pick(&[(u("eu"), 5.0)], &seen, &home), None, "home not reached: nothing to compare");
        assert_eq!(pick(&[], &seen, &home), None);
    }
}
