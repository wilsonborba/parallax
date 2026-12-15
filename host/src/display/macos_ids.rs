//! Map protocol display IDs to FFmpeg's current CoreGraphics screen index.

const PREFIX: &str = "macos-display-";

pub(super) fn display_id(id: u32) -> String {
    format!("{PREFIX}{id}")
}

pub(super) fn capture_selector(selector: &str, active: &[u32]) -> Result<String, String> {
    let Some(raw_id) = selector.strip_prefix(PREFIX) else {
        // Keep explicit AVFoundation names and numeric CLI selectors compatible.
        return Ok(selector.to_string());
    };
    let id = raw_id
        .parse::<u32>()
        .map_err(|_| "Invalid macOS display ID".to_string())?;
    if display_id(id) != selector {
        return Err("Invalid macOS display ID".to_string());
    }
    let index = active
        .iter()
        .position(|candidate| *candidate == id)
        .ok_or_else(|| "Display is no longer active; refresh the display list".to_string())?;
    // FFmpeg 7.1.6's AVFoundation device uses CGGetActiveDisplayList in this order:
    // https://github.com/FFmpeg/FFmpeg/blob/n7.1.6/libavdevice/avfoundation.m
    Ok(format!("Capture screen {index}"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn resolves_current_active_order_not_stale_position() {
        let id = display_id(101);
        assert!(!id.chars().any(char::is_whitespace));
        assert_eq!(
            capture_selector(&id, &[101, 202]).unwrap(),
            "Capture screen 0"
        );
        assert_eq!(
            capture_selector(&id, &[202, 101]).unwrap(),
            "Capture screen 1"
        );
        assert!(capture_selector(&id, &[202]).is_err());
    }

    #[test]
    fn rejects_invalid_ids_and_preserves_explicit_cli_selectors() {
        assert!(capture_selector("macos-display-abc", &[]).is_err());
        assert!(capture_selector("macos-display-001", &[1]).is_err());
        assert_eq!(
            capture_selector("Capture screen 0", &[]).unwrap(),
            "Capture screen 0"
        );
        assert_eq!(capture_selector("0", &[]).unwrap(), "0");
    }
}
