#[cfg(target_os = "linux")]
pub mod x11;

#[cfg(target_os = "linux")]
pub fn open(display: &str) -> Result<x11::X11Capture, String> {
    x11::init(x11::X11CaptureConfig {
        display: display.into(),
    })
}

#[cfg(target_os = "macos")]
mod macos;
#[cfg(target_os = "macos")]
pub use macos::open;
