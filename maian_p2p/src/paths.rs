//! Path events (plan 5.1 N1): what the link is doing, as it happens.
//!
//! Each tunnel keeps a short log of events: the connection coming up or
//! going, and every path iroh opens, closes or selects (direct on the LAN,
//! direct over the internet, or a relay), with its round-trip time. The app
//! reads it with `maian_p2p_events(handle, since, wait_ms)`, which can block
//! until something new happens: no callback crosses into Dart (an engine
//! restarted on Android would leave one pointing at a dead isolate), and
//! nothing polls the network.

use std::{
    collections::VecDeque,
    future::poll_fn,
    pin::Pin,
    sync::{Condvar, Mutex},
    time::{Duration, SystemTime, UNIX_EPOCH},
};

use futures_core::Stream;
use iroh::{
    TransportAddr,
    endpoint::{Connection, PathEvent},
};
use serde_json::{Value, json};

/// How many events a tunnel keeps; a reader further behind is told how
/// many it missed and reads the status for the present.
const KEEP: usize = 256;

#[derive(Default)]
struct Inner {
    list: VecDeque<Value>,
    next: u64,
    stopped: bool,
}

#[derive(Default)]
pub struct Log {
    inner: Mutex<Inner>,
    cv: Condvar,
}

fn now_ms() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_millis() as u64).unwrap_or(0)
}

impl Log {
    /// Adds `{seq, at, kind, ...data}` and wakes the readers.
    pub fn push(&self, kind: &str, data: Value) {
        let mut g = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        let mut e = json!({ "seq": g.next, "at": now_ms(), "kind": kind });
        if let (Some(o), Value::Object(d)) = (e.as_object_mut(), data) {
            o.extend(d);
        }
        g.next += 1;
        g.list.push_back(e);
        while g.list.len() > KEEP {
            g.list.pop_front();
        }
        drop(g);
        self.cv.notify_all();
    }

    /// The tunnel stopped: readers return at once from now on.
    pub fn stop(&self) {
        self.inner.lock().unwrap_or_else(|e| e.into_inner()).stopped = true;
        self.cv.notify_all();
    }

    /// Events with `seq >= since`, waiting up to `wait` for the first one.
    /// `{"events": [...], "next": n}`, plus `"missed"` when some were
    /// dropped before they were read and `"stopped": true` once stopped.
    pub fn read(&self, since: u64, wait: Duration) -> Value {
        let mut g = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        if g.next <= since && !g.stopped && !wait.is_zero() {
            g = self
                .cv
                .wait_timeout_while(g, wait, |i| i.next <= since && !i.stopped)
                .map(|(g, _)| g)
                .unwrap_or_else(|e| e.into_inner().0);
        }
        let first = g.list.front().and_then(|e| e["seq"].as_u64()).unwrap_or(g.next);
        let events: Vec<Value> =
            g.list.iter().filter(|e| e["seq"].as_u64().is_some_and(|s| s >= since)).cloned().collect();
        let mut out = json!({ "events": events, "next": g.next });
        if since < first && since < g.next {
            out["missed"] = json!(first - since);
        }
        if g.stopped {
            out["stopped"] = json!(true);
        }
        out
    }
}

/// "direct" or "relay", and the address in words: `192.168.1.4:51820` or
/// the relay's URL.
pub fn addr(a: &TransportAddr) -> (&'static str, String) {
    match a {
        TransportAddr::Ip(s) => ("direct", s.to_string()),
        TransportAddr::Relay(u) => ("relay", u.to_string()),
        other => ("other", format!("{other:?}")),
    }
}

/// The round-trip time of the selected path, in ms to one decimal.
pub fn rtt_ms(d: Duration) -> f64 {
    (d.as_secs_f64() * 10000.0).round() / 10.0
}

/// Logs [conn]'s path events until it closes. Spawned once per connection.
pub async fn watch(conn: Connection, log: std::sync::Arc<Log>) {
    let peer = conn.remote_id().to_string();
    let mut events = conn.path_events();
    loop {
        let next = poll_fn(|cx| Pin::new(&mut events).poll_next(cx)).await;
        let Some(ev) = next else { break };
        match ev {
            PathEvent::Opened { remote_addr, .. } => {
                let (kind, a) = addr(&remote_addr);
                log.push("path.open", json!({ "peer": peer, "path": kind, "addr": a }));
            }
            PathEvent::Closed { remote_addr, last_stats, .. } => {
                let (kind, a) = addr(&remote_addr);
                log.push(
                    "path.closed",
                    json!({ "peer": peer, "path": kind, "addr": a, "rtt_ms": rtt_ms(last_stats.rtt) }),
                );
            }
            PathEvent::Selected { remote_addr, .. } => {
                let (kind, a) = addr(&remote_addr);
                // The RTT as the path list has it now, if it is still open.
                let rtt = conn
                    .paths()
                    .iter()
                    .find(|p| p.remote_addr() == &remote_addr)
                    .map(|p| rtt_ms(p.rtt()));
                log.push(
                    "path.selected",
                    json!({ "peer": peer, "path": kind, "addr": a, "rtt_ms": rtt }),
                );
            }
            PathEvent::Lagged { missed, .. } => {
                log.push("path.lagged", json!({ "peer": peer, "missed": missed }));
            }
            _ => {}
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{sync::Arc, thread, time::Instant};

    #[test]
    fn reads_from_since_and_counts_what_was_missed() {
        let log = Log::default();
        for i in 0..(KEEP + 10) {
            log.push("x", json!({ "i": i }));
        }
        let r = log.read(0, Duration::ZERO);
        assert_eq!(r["events"].as_array().unwrap().len(), KEEP);
        assert_eq!(r["missed"], json!(10));
        assert_eq!(r["next"], json!(KEEP + 10));
        let r = log.read((KEEP + 8) as u64, Duration::ZERO);
        assert_eq!(r["events"].as_array().unwrap().len(), 2);
        assert_eq!(r["events"][0]["i"], json!(KEEP + 8));
        assert!(r.get("missed").is_none());
    }

    #[test]
    fn a_reader_waits_for_the_next_event_or_the_stop() {
        let log = Arc::new(Log::default());
        let l2 = log.clone();
        let t = thread::spawn(move || {
            thread::sleep(Duration::from_millis(50));
            l2.push("conn.up", json!({}));
        });
        let t0 = Instant::now();
        let r = log.read(0, Duration::from_secs(5));
        assert!(t0.elapsed() < Duration::from_secs(2));
        assert_eq!(r["events"][0]["kind"], json!("conn.up"));
        t.join().unwrap();

        let r = log.read(1, Duration::from_millis(30));
        assert!(r["events"].as_array().unwrap().is_empty());
        log.stop();
        let t0 = Instant::now();
        let r = log.read(1, Duration::from_secs(5));
        assert!(t0.elapsed() < Duration::from_secs(1));
        assert_eq!(r["stopped"], json!(true));
    }
}
