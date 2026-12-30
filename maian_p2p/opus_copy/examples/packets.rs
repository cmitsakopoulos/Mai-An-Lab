//! `cargo run --release --example packets song.flac > song.packets`: the
//! packets alone, and on stderr how long they took.
use std::io::Write;

fn main() {
    let path = std::env::args().nth(1).expect("a lossless file");
    let start = std::time::Instant::now();
    let mut copy = maian_opus_copy::OpusCopy::open(path.as_ref()).unwrap();
    let (mut buf, mut out, mut first) = (vec![0; 50 * maian_opus_copy::PACKET_BYTES], std::io::stdout().lock(), None);
    loop {
        let n = copy.next(&mut buf).unwrap();
        if n == 0 {
            break;
        }
        first.get_or_insert_with(|| start.elapsed());
        out.write_all(&buf[..n]).unwrap();
    }
    eprintln!("{} samples, the first second after {:?}, all after {:?}", copy.samples(), first.unwrap(), start.elapsed());
}
