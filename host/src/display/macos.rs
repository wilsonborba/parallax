//! Physical screens exposed by the same CoreGraphics list used by FFmpeg 7.
use super::{DisplayInfo, macos_ids};

const MAX_DISPLAYS: usize = 64;

#[repr(C)]
#[derive(Clone, Copy)]
struct CGPoint {
    x: f64,
    y: f64,
}
#[repr(C)]
#[derive(Clone, Copy)]
struct CGSize {
    width: f64,
    height: f64,
}
#[repr(C)]
#[derive(Clone, Copy)]
struct CGRect {
    origin: CGPoint,
    size: CGSize,
}

#[link(name = "CoreGraphics", kind = "framework")]
unsafe extern "C" {
    fn CGGetActiveDisplayList(max: u32, displays: *mut u32, count: *mut u32) -> i32;
    fn CGMainDisplayID() -> u32;
    fn CGDisplayBounds(display: u32) -> CGRect;
}

fn active_display_ids() -> Result<Vec<u32>, String> {
    let mut ids = [0u32; MAX_DISPLAYS];
    let mut count = 0;
    // The output buffer has room for MAX_DISPLAYS IDs and count is writable.
    let error =
        unsafe { CGGetActiveDisplayList(MAX_DISPLAYS as u32, ids.as_mut_ptr(), &mut count) };
    if error != 0 {
        return Err(format!(
            "Cannot enumerate active macOS displays (CoreGraphics error {error})"
        ));
    }
    if count == 0 {
        return Err("No active macOS displays found".to_string());
    }
    if count as usize >= MAX_DISPLAYS {
        return Err("Too many active macOS displays".to_string());
    }
    Ok(ids[..count as usize].to_vec())
}

pub(super) fn list_displays() -> Result<Vec<DisplayInfo>, String> {
    let ids = active_display_ids()?;
    let primary = unsafe { CGMainDisplayID() };
    ids.into_iter()
        .enumerate()
        .map(|(index, id)| {
            let bounds = unsafe { CGDisplayBounds(id) };
            let valid_size = |v: f64| v.is_finite() && v > 0.0 && v <= u32::MAX as f64;
            let valid_pos = |v: f64| v.is_finite() && v >= i32::MIN as f64 && v <= i32::MAX as f64;
            if !valid_size(bounds.size.width)
                || !valid_size(bounds.size.height)
                || !valid_pos(bounds.origin.x)
                || !valid_pos(bounds.origin.y)
            {
                return Err(format!(
                    "Invalid geometry for display {}",
                    macos_ids::display_id(id)
                ));
            }
            Ok(DisplayInfo {
                id: macos_ids::display_id(id),
                name: format!("Display {}", index + 1),
                primary: id == primary,
                connected: true,
                width: Some(bounds.size.width as u32),
                height: Some(bounds.size.height as u32),
                pos_x: Some(bounds.origin.x as i32),
                pos_y: Some(bounds.origin.y as i32),
            })
        })
        .collect()
}

pub(super) fn capture_selector(selector: &str) -> Result<String, String> {
    if !selector.starts_with("macos-display-") {
        return Ok(selector.to_string());
    }
    macos_ids::capture_selector(selector, &active_display_ids()?)
}
