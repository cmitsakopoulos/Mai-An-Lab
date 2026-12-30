//! The phone's Opus copies (`opus_copy/`) for its app: opened by path, then
//! asked for packets until there are none.

use std::collections::HashMap;
use std::ffi::c_char;
use std::sync::atomic::Ordering;
use std::sync::{Arc, Mutex, OnceLock};

use maian_opus_copy::OpusCopy;
use serde_json::json;

use crate::{NEXT, arg, err, guard, guard_i32, out};

type Copies = Mutex<HashMap<i64, Arc<Mutex<OpusCopy>>>>;

fn copies() -> &'static Copies {
    static C: OnceLock<Copies> = OnceLock::new();
    C.get_or_init(Default::default)
}

fn held<T>(m: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

/// `{"handle", "samples"}` for the lossless file at `path`, its length at
/// 48 kHz; or `{"error"}`: it can't be made packet by packet.
///
/// # Safety
/// `path` is a NUL-terminated string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn maian_opus_open(path: *const c_char) -> *mut c_char {
    guard(|| match unsafe { arg(path) }.and_then(|p| OpusCopy::open(p.as_ref())) {
        Ok(copy) => {
            let (handle, samples) = (NEXT.fetch_add(1, Ordering::Relaxed), copy.samples());
            held(copies()).insert(handle, Arc::new(Mutex::new(copy)));
            out(json!({ "handle": handle, "samples": samples }))
        }
        Err(e) => err(e),
    })
}

/// Fills `to` with the next whole packets: how many bytes, 0 after the
/// last, below 0 when the song can't be read any further.
///
/// # Safety
/// `to` has room for `len` bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn maian_opus_next(handle: i64, to: *mut u8, len: i32) -> i32 {
    guard_i32(-2, || {
        let copy = held(copies()).get(&handle).cloned();
        let (Some(copy), false, true) = (copy, to.is_null(), len > 0) else {
            return -1;
        };
        let to = unsafe { std::slice::from_raw_parts_mut(to, len as usize) };
        held(&copy).next(to).map(|n| n as i32).unwrap_or_else(|e| {
            crate::log(5, &format!("Opus copy stopped: {e}"));
            -3
        })
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn maian_opus_close(handle: i64) {
    guard_i32(0, || {
        held(copies()).remove(&handle);
        0
    });
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::ffi::{CStr, CString};

    /// One and a half seconds of silence, 16-bit mono at 44.1 kHz.
    fn wav() -> Vec<u8> {
        let data = 44100 * 3;
        let mut b = Vec::new();
        b.extend(b"RIFF");
        b.extend((36 + data as u32).to_le_bytes());
        b.extend(b"WAVEfmt ");
        b.extend(16u32.to_le_bytes());
        for x in [1u16, 1] {
            b.extend(x.to_le_bytes());
        }
        b.extend(44100u32.to_le_bytes());
        b.extend(88200u32.to_le_bytes());
        for x in [2u16, 16] {
            b.extend(x.to_le_bytes());
        }
        b.extend(b"data");
        b.extend((data as u32).to_le_bytes());
        b.resize(44 + data, 0);
        b
    }

    fn open(path: &str) -> serde_json::Value {
        let p = CString::new(path).unwrap();
        let r = unsafe { maian_opus_open(p.as_ptr()) };
        let v = serde_json::from_slice(unsafe { CStr::from_ptr(r) }.to_bytes()).unwrap();
        unsafe { crate::maian_p2p_free(r) };
        v
    }

    #[test]
    fn a_song_comes_in_whole_packets() {
        let at = std::env::temp_dir().join(format!("maian-opus-{}.wav", std::process::id()));
        std::fs::write(&at, wav()).unwrap();
        let v = open(at.to_str().unwrap());
        assert_eq!(v["samples"], 72000);
        let h = v["handle"].as_i64().unwrap();
        let (mut buf, mut all) = (vec![0u8; 50 * 480 + 100], 0);
        loop {
            let n = unsafe { maian_opus_next(h, buf.as_mut_ptr(), buf.len() as i32) };
            assert!(n >= 0 && n % 480 == 0);
            if n == 0 {
                break;
            }
            all += n;
        }
        assert_eq!(all, (72000 + 312 + 959) / 960 * 480);
        maian_opus_close(h);
        assert_eq!(unsafe { maian_opus_next(h, buf.as_mut_ptr(), 480) }, -1);
        std::fs::remove_file(at).unwrap();
    }

    #[test]
    fn what_is_no_lossless_song_is_refused() {
        let at = std::env::temp_dir().join(format!("maian-opus-{}.flac", std::process::id()));
        std::fs::write(&at, b"not music").unwrap();
        assert!(open(at.to_str().unwrap())["error"].is_string());
        std::fs::remove_file(at).unwrap();
        assert!(open("/nowhere.flac")["error"].is_string());
    }
}
