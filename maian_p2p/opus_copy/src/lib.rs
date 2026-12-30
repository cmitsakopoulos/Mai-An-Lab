//! A lossless song as Opus 192, packet by packet, as fast as it is asked
//! for: the phone sends a song it holds to the computer while it is still
//! being converted (5.3).
//!
//! Every packet is 20 ms in [PACKET_BYTES] bytes, so a song's length says
//! how many there are before the first is made. `OpusMp4` (mai_an_core)
//! lays out the file they go into.

mod resample;

use std::ffi::c_int;
use std::fs::File;
use std::path::Path;

use opusic_sys as opus;
use symphonia::core::codecs::audio::{AudioDecoder, AudioDecoderOptions};
use symphonia::core::errors::Error;
use symphonia::core::formats::{FormatReader, TrackType, probe::Hint};
use symphonia::core::io::MediaSourceStream;

use resample::Resampler;

pub const RATE: u64 = 48000;
pub const PACKET_SAMPLES: usize = 960;
pub const PACKET_BYTES: usize = 480;
/// What libopus puts in front of the song.
pub const LEAD: u64 = 312;

struct Encoder(*mut opus::OpusEncoder);

// Only ever used by the one who holds it.
unsafe impl Send for Encoder {}

impl Encoder {
    fn new() -> Result<Self, String> {
        let mut e: c_int = 0;
        let st = unsafe { opus::opus_encoder_create(RATE as i32, 2, opus::OPUS_APPLICATION_AUDIO, &mut e) };
        if st.is_null() || e != 0 {
            return Err(format!("libopus didn't start ({e})"));
        }
        let me = Self(st);
        for (what, to) in [
            (opus::OPUS_SET_BITRATE_REQUEST, (PACKET_BYTES * 8 * 50) as c_int),
            (opus::OPUS_SET_VBR_REQUEST, 0),
            (opus::OPUS_SET_COMPLEXITY_REQUEST, 10),
        ] {
            let r = unsafe { opus::opus_encoder_ctl(st, what, to) };
            if r != 0 {
                return Err(format!("libopus refused a setting ({what}: {r})"));
            }
        }
        let mut lead: c_int = 0;
        unsafe { opus::opus_encoder_ctl(st, opus::OPUS_GET_LOOKAHEAD_REQUEST, &mut lead as *mut c_int) };
        if lead as u64 != LEAD {
            return Err(format!("libopus puts {lead} samples in front, not {LEAD}"));
        }
        Ok(me)
    }

    /// One packet of `pcm`, stereo, into `to`.
    fn packet(&mut self, pcm: &[f32], to: &mut [u8]) -> Result<(), String> {
        assert!(pcm.len() == PACKET_SAMPLES * 2 && to.len() == PACKET_BYTES);
        let n = unsafe {
            opus::opus_encode_float(self.0, pcm.as_ptr(), PACKET_SAMPLES as c_int, to.as_mut_ptr(), PACKET_BYTES as i32)
        };
        if n != PACKET_BYTES as i32 {
            return Err(format!("libopus made a packet of {n} bytes"));
        }
        Ok(())
    }
}

impl Drop for Encoder {
    fn drop(&mut self) {
        unsafe { opus::opus_encoder_destroy(self.0) }
    }
}

/// One song on its way to Opus.
pub struct OpusCopy {
    format: Box<dyn FormatReader>,
    decoder: Box<dyn AudioDecoder>,
    track: u32,
    channels: usize,
    resampler: Resampler,
    encoder: Encoder,
    decoded: Vec<Vec<f32>>,
    /// The file has no more to decode; silence follows.
    dry: bool,
    left: u64,
    samples: u64,
}

impl OpusCopy {
    /// Opens a FLAC, ALAC, WAV or AIFF. Any other, and one that doesn't say
    /// how long it is, is an error: its packets couldn't be counted.
    pub fn open(path: &Path) -> Result<Self, String> {
        let file = File::open(path).map_err(|e| format!("The file couldn't be read: {e}"))?;
        let mut hint = Hint::new();
        if let Some(x) = path.extension().and_then(|x| x.to_str()) {
            hint.with_extension(x);
        }
        let from = MediaSourceStream::new(Box::new(file), Default::default());
        let format = symphonia::default::get_probe()
            .probe(&hint, from, Default::default(), Default::default())
            .map_err(|e| format!("Not a lossless file: {e}"))?;
        let track = format.default_track(TrackType::Audio).ok_or("No sound in it")?;
        let params = track.codec_params.as_ref().and_then(|p| p.audio()).ok_or("No sound in it")?;
        let decoder = symphonia::default::get_codecs()
            .make_audio_decoder(params, &AudioDecoderOptions::default())
            .map_err(|e| format!("Not a lossless file: {e}"))?;
        let rate = params.sample_rate.ok_or("It doesn't say its sample rate")? as u64;
        if !(8000..=768000).contains(&rate) {
            return Err(format!("{rate} Hz isn't converted"));
        }
        let channels = params.channels.as_ref().map(|c| c.count()).ok_or("It doesn't say its channels")?;
        if !(1..=2).contains(&channels) {
            return Err(format!("{channels} channels aren't converted"));
        }
        let frames = track.num_frames.filter(|n| *n > 0).ok_or("It doesn't say its length")?;
        let samples = (frames * RATE + rate / 2) / rate;
        Ok(Self {
            track: track.id,
            channels,
            resampler: Resampler::new(rate as usize),
            encoder: Encoder::new()?,
            decoded: Vec::new(),
            dry: false,
            left: (samples + LEAD).div_ceil(PACKET_SAMPLES as u64),
            samples,
            format,
            decoder,
        })
    }

    /// How long the song is, in samples at 48 kHz.
    pub fn samples(&self) -> u64 {
        self.samples
    }

    /// The next packets, as many whole ones as fit in `to`: how many bytes
    /// they take, 0 after the last. A damaged part of the file is silence.
    pub fn next(&mut self, to: &mut [u8]) -> Result<usize, String> {
        let mut pcm = [0f32; PACKET_SAMPLES * 2];
        let mut made = 0;
        for packet in to.chunks_exact_mut(PACKET_BYTES) {
            if self.left == 0 {
                break;
            }
            for at in pcm.chunks_exact_mut(2) {
                let s = loop {
                    if let Some(s) = self.resampler.next() {
                        break s;
                    }
                    self.read()?;
                };
                at.copy_from_slice(&s);
            }
            self.encoder.packet(&pcm, packet)?;
            self.left -= 1;
            made += PACKET_BYTES;
        }
        Ok(made)
    }

    fn silence(&mut self, n: usize) {
        self.resampler.push(|sides| {
            for side in sides {
                side.resize(side.len() + n, 0.0);
            }
        });
    }

    /// The next piece of the file goes to the resampler.
    fn read(&mut self) -> Result<(), String> {
        if self.dry {
            self.silence(4096);
            return Ok(());
        }
        let packet = loop {
            match self.format.next_packet() {
                Ok(Some(p)) if p.track_id == self.track => break p,
                Ok(Some(_)) => {}
                Ok(None) => {
                    self.dry = true;
                    return Ok(());
                }
                Err(e) => return Err(format!("The file couldn't be read: {e}")),
            }
        };
        match self.decoder.decode(&packet) {
            Ok(audio) => {
                audio.copy_to_vecs_planar(&mut self.decoded);
                let (left, right) = (&self.decoded[0], &self.decoded[self.channels - 1]);
                self.resampler.push(|sides| {
                    sides[0].extend_from_slice(left);
                    sides[1].extend_from_slice(right);
                });
            }
            Err(Error::DecodeError(_)) => self.silence(packet.dur.get() as usize),
            Err(e) => return Err(format!("The file couldn't be decoded: {e}")),
        }
        Ok(())
    }
}
