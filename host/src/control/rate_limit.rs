use std::collections::HashMap;
use std::net::IpAddr;
use std::time::{Duration, Instant};

const WINDOW: Duration = Duration::from_secs(60);
const MAX_ATTEMPTS: u32 = 5;
const MAX_PEERS: usize = 1024;

#[derive(Default)]
pub(super) struct PairingLimiter {
    peers: HashMap<IpAddr, Attempts>,
}
struct Attempts {
    window_start: Instant,
    count: u32,
}

impl PairingLimiter {
    pub(super) fn allow(&mut self, peer: IpAddr, now: Instant) -> bool {
        self.peers
            .retain(|_, attempts| now.saturating_duration_since(attempts.window_start) < WINDOW);
        if !self.peers.contains_key(&peer) && self.peers.len() >= MAX_PEERS {
            // Reject new peers until an entry expires, rather than letting a rotating
            // source address evict an existing peer's limit.
            return false;
        }
        let attempts = self.peers.entry(peer).or_insert(Attempts {
            window_start: now,
            count: 0,
        });
        if attempts.count >= MAX_ATTEMPTS {
            return false;
        }
        attempts.count += 1;
        true
    }

    pub(super) fn success(&mut self, peer: IpAddr) {
        self.peers.remove(&peer);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::net::{IpAddr, Ipv4Addr};
    fn ip(n: u32) -> IpAddr {
        IpAddr::V4(Ipv4Addr::from(n))
    }

    #[test]
    fn limits_attempts_per_peer_then_expires_without_permanent_lockout() {
        let mut limiter = PairingLimiter::default();
        let now = Instant::now();
        for _ in 0..MAX_ATTEMPTS {
            assert!(limiter.allow(ip(1), now));
        }
        assert!(!limiter.allow(ip(1), now));
        assert!(limiter.allow(ip(2), now));
        assert!(!limiter.allow(ip(1), now + WINDOW - Duration::from_millis(1)));
        assert!(limiter.allow(ip(1), now + WINDOW));
        limiter.success(ip(1));
        for _ in 0..MAX_ATTEMPTS {
            assert!(limiter.allow(ip(1), now + WINDOW));
        }
    }

    #[test]
    fn memory_is_bounded_and_rotating_peers_cannot_evict_a_limit() {
        let mut limiter = PairingLimiter::default();
        let now = Instant::now();
        for _ in 0..MAX_ATTEMPTS {
            assert!(limiter.allow(ip(1), now));
        }
        for n in 2..=MAX_PEERS as u32 {
            assert!(limiter.allow(ip(n), now));
        }
        assert!(!limiter.allow(ip(MAX_PEERS as u32 + 1), now));
        assert!(!limiter.allow(ip(1), now));
        assert_eq!(limiter.peers.len(), MAX_PEERS);
        assert!(limiter.allow(ip(MAX_PEERS as u32 + 1), now + WINDOW));
    }
}
