//! H.264 encoding pipeline (Debian FFmpeg 7.x + ffmpeg-next 8.x compatible).
//!
//! Optional platform encoders use FFmpeg software input frames; VAAPI is not
//! attempted because it requires correctly configured hardware frames.
//!
//! Output: **Annex B** (start-code delimited NAL units) via `packet.data()`.

use std::collections::VecDeque;

use ffmpeg_next as ffmpeg;

#[derive(Debug, Clone, Copy)]
pub enum EncoderBackend {
    Nvenc,
    VideoToolbox,
    Software,
}

#[derive(Debug, Clone, Copy)]
pub enum RawPixelFormat {
    Bgra,
    Rgba,
}

impl RawPixelFormat {
    fn bytes_per_pixel(self) -> usize {
        4
    }
}

#[derive(Debug, Clone)]
pub struct RawFrame {
    pub data: Vec<u8>,
    pub width: u32,
    pub height: u32,
    pub stride: usize,
    pub format: RawPixelFormat,
}

impl RawFrame {
    pub fn new(data: Vec<u8>, width: u32, height: u32, format: RawPixelFormat) -> Self {
        let stride = width as usize * format.bytes_per_pixel();
        Self {
            data,
            width,
            height,
            stride,
            format,
        }
    }
}

#[derive(Debug, Clone, Copy)]
pub enum EncodedFormat {
    AnnexB,
}

#[derive(Debug, Clone)]
pub struct EncodedFrame {
    pub data: Vec<u8>,
    pub is_keyframe: bool,
    pub format: EncodedFormat,
}

#[derive(Debug)]
pub struct H264Config {
    pub prefer_vaapi: bool,
}

pub struct H264Encoder {
    backend: EncoderBackend,
    prefer_hardware: bool,
    state: Option<SoftwareEncoder>,
    pending: VecDeque<EncodedFrame>,
}

impl std::fmt::Debug for H264Encoder {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("H264Encoder")
            .field("backend", &self.backend)
            .field("state", &self.state)
            .field("pending_len", &self.pending.len())
            .finish()
    }
}

struct SoftwareEncoder {
    encoder: ffmpeg::codec::encoder::video::Encoder,
    scaler: ffmpeg::software::scaling::Context,
    yuv: ffmpeg::frame::Video,
    next_pts: i64,
}

impl std::fmt::Debug for SoftwareEncoder {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("SoftwareEncoder")
            .field("encoder", &"<ffmpeg encoder>")
            .field("scaler", &"<ffmpeg scaler>")
            .field("yuv", &"<ffmpeg frame>")
            .field("next_pts", &self.next_pts)
            .finish()
    }
}

pub fn init(config: H264Config) -> Result<H264Encoder, String> {
    ffmpeg::init().map_err(|e| format!("FFmpeg init failed: {e}"))?;

    Ok(H264Encoder {
        backend: EncoderBackend::Software,
        prefer_hardware: config.prefer_vaapi,
        state: None,
        pending: VecDeque::new(),
    })
}

pub fn encode_frame(encoder: &mut H264Encoder, raw: &RawFrame) -> Result<EncodedFrame, String> {
    if let Some(frame) = encoder.pending.pop_front() {
        return Ok(frame);
    }

    if encoder.state.is_none() {
        #[cfg(target_os = "linux")]
        let candidate = Some(("h264_nvenc", EncoderBackend::Nvenc));
        #[cfg(target_os = "macos")]
        let candidate = Some(("h264_videotoolbox", EncoderBackend::VideoToolbox));
        #[cfg(not(any(target_os = "linux", target_os = "macos")))]
        let candidate: Option<(&str, EncoderBackend)> = None;

        if encoder.prefer_hardware {
            if let Some((name, backend)) = candidate {
                match init_encoder(raw, name) {
                    Ok(mut state) => {
                        match encode_with_software(&mut state, raw, &mut encoder.pending) {
                            Ok(frame) if is_independent_annex_b(&frame.data) => {
                                encoder.backend = backend;
                                encoder.state = Some(state);
                                crate::core::logging::info(
                                    "encoder",
                                    format!("Using H.264 encoder {name}"),
                                );
                                return Ok(frame);
                            }
                            Ok(_) => {
                                encoder.pending.clear();
                                crate::core::logging::warn(
                                    "encoder",
                                    format!(
                                        "{name} did not produce an Annex B keyframe with SPS/PPS; falling back to libx264"
                                    ),
                                );
                            }
                            Err(error) => {
                                encoder.pending.clear();
                                crate::core::logging::warn(
                                    "encoder",
                                    format!(
                                        "{name} could not produce a low-latency frame ({error}); falling back to libx264"
                                    ),
                                );
                            }
                        }
                    }
                    Err(error) => crate::core::logging::warn(
                        "encoder",
                        format!("{name} unavailable ({error}); falling back to libx264"),
                    ),
                }
            }
        }
        encoder.state = Some(init_encoder(raw, "libx264")?);
        crate::core::logging::info("encoder", "Using H.264 encoder libx264");
    }
    encode_with_software(
        encoder.state.as_mut().ok_or("Encoder state missing")?,
        raw,
        &mut encoder.pending,
    )
}

// Require an independently decodable Annex B startup frame before selecting
// a hardware backend. Some platform encoders return length-prefixed data or
// keep parameter sets in codec extradata, which this wire protocol cannot use.
fn is_independent_annex_b(data: &[u8]) -> bool {
    let mut sps = false;
    let mut pps = false;
    let mut idr = false;
    for i in 0..data.len().saturating_sub(3) {
        if data[i..].starts_with(&[0, 0, 1]) {
            match data[i + 3] & 0x1f {
                7 => sps = true,
                8 => pps = true,
                5 => idr = true,
                _ => {}
            }
        }
    }
    sps && pps && idr
}

#[cfg(test)]
mod startup_tests {
    use super::is_independent_annex_b;

    #[test]
    fn hardware_startup_requires_annex_b_parameter_sets_and_idr() {
        assert!(is_independent_annex_b(&[
            0, 0, 0, 1, 0x67, 0, 0, 1, 0x68, 0, 0, 1, 0x65
        ]));
        assert!(!is_independent_annex_b(&[0, 0, 0, 1, 0x67, 0, 0, 1, 0x65]));
        assert!(!is_independent_annex_b(&[
            0, 0, 0, 4, 0x67, 0, 0, 0, 4, 0x68, 0, 0, 0, 4, 0x65
        ]));
    }
}

impl H264Encoder {
    pub fn encode_frame(&mut self, raw: &RawFrame) -> Result<EncodedFrame, String> {
        encode_frame(self, raw)
    }
}

fn init_encoder(raw: &RawFrame, name: &str) -> Result<SoftwareEncoder, String> {
    let codec = ffmpeg::codec::encoder::find_by_name(name)
        .ok_or_else(|| format!("FFmpeg does not expose {name}"))?;

    // Create a codec context bound to this codec, then turn it into a video encoder context.
    let ctx = ffmpeg::codec::context::Context::new_with_codec(codec);
    let mut v = ctx
        .encoder()
        .video()
        .map_err(|e| format!("encoder.video() failed: {e}"))?;

    // -----------------------------
    // REQUIRED FOR X264:
    // time_base MUST be set before opening the encoder.
    // -----------------------------
    // 60 fps MVP target
    let tb = ffmpeg::Rational::new(1, 60);
    v.set_time_base(tb);

    // If your ffmpeg-next exposes frame-rate setter, this is useful but not strictly required
    // for x264 to open once time_base is set. We keep it conservative: no frame_rate call
    // here because the signature varies across wrapper versions.

    v.set_width(raw.width);
    v.set_height(raw.height);
    v.set_format(ffmpeg::format::Pixel::YUV420P);

    // Basic GOP for low-latency streaming
    v.set_gop(60);
    v.set_max_b_frames(0);

    // Bitrate is in bits/sec.
    v.set_bit_rate(4_000_000);

    // Open encoder with x264 options. Force AnnexB and low latency-ish behavior.
    let mut opts = ffmpeg::Dictionary::new();
    if name == "libx264" {
        opts.set("preset", "veryfast");
        opts.set("tune", "zerolatency");
        opts.set("profile", "baseline");
        opts.set("x264-params", "annexb=1:repeat-headers=1");
    } else if name == "h264_nvenc" {
        opts.set("preset", "p1");
        opts.set("tune", "ll");
        opts.set("profile", "baseline");
        opts.set("zerolatency", "1");
        opts.set("delay", "0");
        opts.set("rc-lookahead", "0");
    } else if name == "h264_videotoolbox" {
        opts.set("realtime", "1");
        opts.set("allow_sw", "0");
        opts.set("profile", "baseline");
    }

    let opened = v
        .open_as_with(codec, opts)
        .map_err(|e| format!("open_as_with({name}) failed: {e}"))?;

    let input_format = match raw.format {
        RawPixelFormat::Bgra => ffmpeg::format::Pixel::BGRA,
        RawPixelFormat::Rgba => ffmpeg::format::Pixel::RGBA,
    };

    let scaler = ffmpeg::software::scaling::Context::get(
        input_format,
        raw.width,
        raw.height,
        ffmpeg::format::Pixel::YUV420P,
        raw.width,
        raw.height,
        ffmpeg::software::scaling::flag::Flags::BILINEAR,
    )
    .map_err(|e| format!("scaler init failed: {e}"))?;

    let yuv = ffmpeg::frame::Video::new(ffmpeg::format::Pixel::YUV420P, raw.width, raw.height);

    Ok(SoftwareEncoder {
        encoder: opened,
        scaler,
        yuv,
        next_pts: 0,
    })
}

fn encode_with_software(
    sw: &mut SoftwareEncoder,
    raw: &RawFrame,
    pending: &mut VecDeque<EncodedFrame>,
) -> Result<EncodedFrame, String> {
    let input_format = match raw.format {
        RawPixelFormat::Bgra => ffmpeg::format::Pixel::BGRA,
        RawPixelFormat::Rgba => ffmpeg::format::Pixel::RGBA,
    };

    let expected_stride = raw.width as usize * raw.format.bytes_per_pixel();
    if raw.stride != expected_stride {
        return Err("Encoder expects tightly packed BGRA/RGBA data".to_string());
    }

    // Build an input frame and copy raw bytes into plane 0.
    let mut input = ffmpeg::frame::Video::new(input_format, raw.width, raw.height);

    {
        let plane0 = input.data_mut(0);
        if plane0.is_empty() {
            return Err("Input frame plane 0 is empty".to_string());
        }
        if plane0.len() != raw.data.len() {
            return Err(format!(
                "Input plane length mismatch: plane0={} raw={}",
                plane0.len(),
                raw.data.len()
            ));
        }
        plane0.copy_from_slice(&raw.data);
    }

    // Convert RGBA/BGRA -> YUV420P.
    sw.scaler
        .run(&input, &mut sw.yuv)
        .map_err(|e| format!("scale (RGBA/BGRA -> YUV420P) failed: {e}"))?;

    // Provide monotonically increasing timestamps.
    sw.yuv.set_pts(Some(sw.next_pts));
    sw.next_pts += 1;

    // Send and drain.
    sw.encoder
        .send_frame(&sw.yuv)
        .map_err(|e| format!("send_frame failed: {e}"))?;

    drain_packets(&mut sw.encoder, pending)
}

fn drain_packets(
    enc: &mut ffmpeg::codec::encoder::video::Encoder,
    pending: &mut VecDeque<EncodedFrame>,
) -> Result<EncodedFrame, String> {
    let mut pkt = ffmpeg::Packet::empty();

    // We stop draining on the first error (EAGAIN / EOF / etc).
    // This avoids depending on ffmpeg-next error variant names.
    while enc.receive_packet(&mut pkt).is_ok() {
        let data = pkt.data().ok_or("Encoded packet missing data")?.to_vec();

        if data.is_empty() {
            return Err("Encoded packet was empty".to_string());
        }

        let is_keyframe = pkt.is_key();
        pending.push_back(EncodedFrame {
            data,
            is_keyframe,
            format: EncodedFormat::AnnexB,
        });
    }

    pending
        .pop_front()
        .ok_or_else(|| "No encoded packets produced".to_string())
}
