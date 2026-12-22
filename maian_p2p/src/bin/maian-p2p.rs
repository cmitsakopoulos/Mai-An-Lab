//! A command-line tunnel for trying the link before the apps use it.
//!
//!   maian-p2p keygen
//!   maian-p2p serve <secret> <127.0.0.1:port> <allowed-id|*> ...
//!   maian-p2p dial  <secret> <peer-id> [127.0.0.1:port]
//!   maian-p2p fetch <host:port> <path>   (HTTP/1.0 GET, prints bytes and MB/s;
//!                                         for tool/link_bench*.sh, phones lack curl)
//!
//! `--relay <url>` anywhere uses a self-hosted iroh-relay instead of n0's
//! (give both sides the same one).
//!
//! Both print path events as they happen (`event {...}`) and the status
//! as JSON every 5 seconds. Same library, same
//! code path as the apps.

use std::time::Duration;

use maian_p2p::{parse_config, tunnel::Tunnel};
use serde_json::json;

#[tokio::main]
async fn main() {
    let mut a: Vec<String> = std::env::args().skip(1).collect();
    let relay = a.iter().position(|x| x == "--relay").map(|i| {
        let v = a.get(i + 1).cloned().unwrap_or_default();
        a.drain(i..(i + 2).min(a.len()));
        v
    });
    let mut cfg = match a.first().map(String::as_str) {
        Some("fetch") if a.len() == 3 => {
            match fetch(&a[1], &a[2]).await {
                Ok((n, secs)) => println!("{n} bytes in {secs:.2} s = {:.1} MB/s", n as f64 / secs / 1e6),
                Err(e) => {
                    eprintln!("fetch: {e}");
                    std::process::exit(1)
                }
            }
            return;
        }
        Some("keygen") => {
            let k = iroh::SecretKey::generate();
            println!("secret {}\nid     {}", maian_p2p::hex(&k.to_bytes()), k.public());
            return;
        }
        Some("serve") if a.len() >= 4 => {
            json!({"secret": a[1], "serve": a[2], "allow": a[3..]})
        }
        Some("dial") if a.len() >= 3 => json!({
            "secret": a[1],
            "dial": a[2],
            "listen": a.get(3).map(String::as_str).unwrap_or("127.0.0.1:0"),
        }),
        _ => {
            eprintln!(
                "usage: maian-p2p keygen | serve <secret> <127.0.0.1:port> <allowed-id|*> ... \
                 | dial <secret> <peer-id> [127.0.0.1:port] | fetch <host:port> <path>  [--relay <url>]"
            );
            std::process::exit(2);
        }
    };
    if let Some(r) = relay {
        cfg["relay"] = json!(r);
    }
    let (secret, role, relay) = parse_config(&cfg).unwrap_or_else(|e| {
        eprintln!("{e}");
        std::process::exit(2)
    });
    let t = Tunnel::start(secret, role, relay, None, Vec::new()).await.unwrap_or_else(|e| {
        eprintln!("{e}");
        std::process::exit(1)
    });
    println!("id {}", t.id());
    if let Some(l) = t.local {
        println!("listening on {l}");
    }
    // Path events as they come, one line each ("event {...}").
    let log = t.log();
    std::thread::spawn(move || {
        let mut since = 0u64;
        loop {
            let r = log.read(since, Duration::from_secs(30));
            for e in r["events"].as_array().into_iter().flatten() {
                println!("event {e}");
            }
            since = r["next"].as_u64().unwrap_or(since);
            if r.get("stopped").is_some() {
                break;
            }
        }
    });
    loop {
        tokio::select! {
            _ = tokio::signal::ctrl_c() => break,
            _ = tokio::time::sleep(Duration::from_secs(5)) => println!("{}", t.status()),
        }
    }
    t.stop().await;
}

/// Reads a whole HTTP/1.0 response (headers included) and times it.
async fn fetch(addr: &str, path: &str) -> std::io::Result<(u64, f64)> {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    let t = std::time::Instant::now();
    let mut s = tokio::net::TcpStream::connect(addr).await?;
    s.write_all(format!("GET {path} HTTP/1.0\r\nHost: {addr}\r\n\r\n").as_bytes()).await?;
    let mut buf = vec![0u8; 256 * 1024];
    let mut n = 0u64;
    loop {
        match s.read(&mut buf).await? {
            0 => break,
            k => n += k as u64,
        }
    }
    Ok((n, t.elapsed().as_secs_f64()))
}
