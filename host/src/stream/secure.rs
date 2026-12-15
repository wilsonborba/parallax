use openssl::symm::{Cipher, encrypt_aead};
use std::sync::atomic::{AtomicU64, Ordering};

/// Shared across all workers for one control session, including worker restarts.
pub struct VideoSecurity {
    key: [u8; 32],
    sequence: AtomicU64,
}

impl std::fmt::Debug for VideoSecurity {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("VideoSecurity([redacted])")
    }
}

impl VideoSecurity {
    pub fn new(key: [u8; 32]) -> Self {
        Self {
            key,
            sequence: AtomicU64::new(0),
        }
    }

    pub fn seal(&self, packet: &[u8]) -> Result<Vec<u8>, String> {
        if packet.len() < 24 {
            return Err("invalid video packet".into());
        }
        // fetch_update fails permanently on exhaustion, avoiding nonce reuse.
        let sequence = self
            .sequence
            .fetch_update(Ordering::Relaxed, Ordering::Relaxed, |n| n.checked_add(1).filter(|_| n < i64::MAX as u64))
            .map_err(|_| "video sequence exhausted".to_string())?;
        let sequence = sequence.to_be_bytes();
        let mut nonce = [0u8; 12];
        nonce[..4].copy_from_slice(&packet[8..12]);
        nonce[4..].copy_from_slice(&sequence);
        let mut aad = Vec::with_capacity(32);
        aad.extend_from_slice(&packet[..24]);
        aad.extend_from_slice(&sequence);
        let mut tag = [0u8; 16];
        let encrypted = encrypt_aead(
            Cipher::aes_256_gcm(),
            &self.key,
            Some(&nonce),
            &aad,
            &packet[24..],
            &mut tag,
        )
        .map_err(|_| "video encryption failed".to_string())?;
        aad.extend_from_slice(&encrypted);
        aad.extend_from_slice(&tag);
        Ok(aad)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn bytes(hex: &str) -> Vec<u8> {
        hex.as_bytes().chunks_exact(2).map(|c| u8::from_str_radix(std::str::from_utf8(c).unwrap(), 16).unwrap()).collect()
    }

    #[test]
    fn matches_shared_aes_gcm_fixture_and_advances_sequence() {
        let fixture = include_str!("../../../proto/secure_video_fixture.txt");
        let get = |key: &str| bytes(fixture.lines().find_map(|l| l.strip_prefix(key)).unwrap());
        let key: [u8; 32] = get("key=").try_into().unwrap();
        let packet = get("packet=");
        let security = VideoSecurity::new(key);
        assert_eq!(security.seal(&packet).unwrap(), get("sealed="));
        assert_ne!(security.seal(&packet).unwrap(), get("sealed="));
    }
}
