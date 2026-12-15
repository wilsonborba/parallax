//! Experimental macOS capture using FFmpeg's AVFoundation input.
use std::io::Read;
use std::os::fd::AsRawFd;
use std::process::{Child, ChildStdout, Command, Stdio};

const WIDTH: u32 = 1280;
const HEIGHT: u32 = 720;

#[derive(Debug)]
pub struct MacCapture {
    child: Child,
    output: ChildStdout,
}

pub fn open(display: &str) -> Result<MacCapture, String> {
    let selector = crate::display::macos_capture_selector(display)?;
    let filter = format!(
        "scale={WIDTH}:{HEIGHT}:force_original_aspect_ratio=decrease,pad={WIDTH}:{HEIGHT}:(ow-iw)/2:(oh-ih)/2"
    );
    let executable = std::env::var_os("PARALLAX_FFMPEG").unwrap_or_else(|| "ffmpeg".into());
    let mut child = Command::new(executable)
        .args([
            "-nostdin",
            "-loglevel",
            "error",
            "-f",
            "avfoundation",
            "-framerate",
            "30",
            "-capture_cursor",
            "1",
            "-i",
            &format!("{selector}:none"),
            "-vf",
            &filter,
            "-pix_fmt",
            "bgra",
            "-f",
            "rawvideo",
            "pipe:1",
        ])
        .stdout(Stdio::piped())
        .spawn()
        .map_err(|e| format!("Cannot start FFmpeg AVFoundation capture: {e}"))?;
    let output = child.stdout.take().expect("piped stdout");
    Ok(MacCapture { child, output })
}

impl MacCapture {
    pub fn next_frame(&mut self) -> Result<(Vec<u8>, u32, u32), String> {
        let mut pixels = vec![0; (WIDTH * HEIGHT * 4) as usize];
        let mut remaining = pixels.as_mut_slice();
        while !remaining.is_empty() {
            let mut fd = libc::pollfd {
                fd: self.output.as_raw_fd(),
                events: libc::POLLIN,
                revents: 0,
            };
            // Bound shutdown time if the selected display or recording permission disappears.
            if unsafe { libc::poll(&mut fd, 1, 3000) } <= 0 {
                return Err(
                    "AVFoundation timed out. Check the display and Screen Recording permission."
                        .into(),
                );
            }
            let n = self.output.read(remaining).map_err(|e| e.to_string())?;
            if n == 0 {
                return Err("FFmpeg ended screen capture".into());
            }
            remaining = &mut remaining[n..];
        }
        Ok((pixels, WIDTH, HEIGHT))
    }
}

impl Drop for MacCapture {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}
