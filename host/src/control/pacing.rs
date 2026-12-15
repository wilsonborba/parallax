use std::time::{Duration, Instant};

/// A single synchronous capture/encode/send pipeline has at most one frame in
/// flight. Missed deadlines are discarded rather than replayed in a burst.
pub(crate) struct FramePacer {
    period: Duration,
    deadline: Instant,
}

impl FramePacer {
    pub(crate) fn new(fps: u32) -> Self {
        assert!(fps > 0);
        Self {
            period: Duration::from_secs_f64(1.0 / f64::from(fps)),
            deadline: Instant::now(),
        }
    }

    pub(crate) fn delay(&self, now: Instant) -> Duration {
        self.deadline.saturating_duration_since(now)
    }

    /// Advance once after a capture attempt; return the number of skipped slots.
    pub(crate) fn advance(&mut self, now: Instant) -> u64 {
        let next = self.deadline + self.period;
        if now >= next {
            let skipped = (now.duration_since(next).as_nanos() / self.period.as_nanos() + 1)
                .min(u64::MAX as u128) as u64;
            self.deadline = now + self.period;
            skipped
        } else {
            self.deadline = next;
            0
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn late_work_skips_deadlines_without_a_catch_up_burst() {
        let mut pacer = FramePacer::new(60);
        let start = pacer.deadline;
        assert_eq!(pacer.advance(start + Duration::from_millis(5)), 0);
        assert!(pacer.delay(start + Duration::from_millis(5)) > Duration::ZERO);
        let late = start + Duration::from_millis(100);
        assert!(pacer.advance(late) >= 4);
        assert_eq!(pacer.delay(late), pacer.period);
    }
}
