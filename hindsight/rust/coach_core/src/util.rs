//! Small shared helpers: a deterministic random number generator and the
//! clock the app passes in (so every time-dependent rule is testable).

pub const MINUTE_MS: i64 = 60_000;
pub const DAY_MS: i64 = 86_400_000;

/// The current time and the device's offset from UTC. Days (for streaks,
/// daily plans and history) are local calendar days.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Clock {
    pub now_ms: i64,
    pub utc_offset_min: i32,
}

impl Clock {
    pub const fn new(now_ms: i64, utc_offset_min: i32) -> Self {
        Self { now_ms, utc_offset_min }
    }

    /// Days since 1970-01-01 in local time.
    pub fn local_day(&self) -> i64 {
        (self.now_ms + i64::from(self.utc_offset_min) * MINUTE_MS).div_euclid(DAY_MS)
    }

    pub fn plus_ms(&self, ms: i64) -> Self {
        Self { now_ms: self.now_ms + ms, ..*self }
    }

    pub fn plus_days(&self, days: i64) -> Self {
        self.plus_ms(days * DAY_MS)
    }
}

/// SplitMix64: tiny, fast and deterministic, which keeps the planner's
/// choices reproducible in tests and simulations.
#[derive(Debug, Clone)]
pub struct Rng(u64);

impl Rng {
    pub fn new(seed: u64) -> Self {
        Self(seed ^ 0x9E37_79B9_7F4A_7C15)
    }

    pub fn next_u64(&mut self) -> u64 {
        self.0 = self.0.wrapping_add(0x9E37_79B9_7F4A_7C15);
        let mut z = self.0;
        z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
        z ^ (z >> 31)
    }

    /// Uniform in [0, 1).
    pub fn f64(&mut self) -> f64 {
        (self.next_u64() >> 11) as f64 / (1u64 << 53) as f64
    }

    /// Uniform integer in [lo, hi] (inclusive). Returns `lo` when hi < lo.
    pub fn range_i64(&mut self, lo: i64, hi: i64) -> i64 {
        if hi <= lo {
            return lo;
        }
        let span = (hi - lo) as u64 + 1;
        lo + (self.next_u64() % span) as i64
    }

    /// Standard normal (Box–Muller).
    pub fn normal(&mut self) -> f64 {
        let u1 = self.f64().max(f64::MIN_POSITIVE);
        let u2 = self.f64();
        (-2.0 * u1.ln()).sqrt() * (std::f64::consts::TAU * u2).cos()
    }

    pub fn shuffle<T>(&mut self, items: &mut [T]) {
        for i in (1..items.len()).rev() {
            let j = (self.next_u64() % (i as u64 + 1)) as usize;
            items.swap(i, j);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn local_day_follows_the_offset() {
        // 2026-12-14 23:30 UTC is already the 15th in UTC+1.
        let t = 1_797_291_000_000;
        let utc = Clock::new(t, 0).local_day();
        assert_eq!(Clock::new(t, 60).local_day(), utc + 1);
        assert_eq!(Clock::new(t, -300).local_day(), utc);
    }

    #[test]
    fn rng_is_deterministic_and_roughly_uniform() {
        let mut a = Rng::new(7);
        let mut b = Rng::new(7);
        assert_eq!(a.next_u64(), b.next_u64());
        let mut r = Rng::new(1);
        let mean = (0..10_000).map(|_| r.f64()).sum::<f64>() / 10_000.0;
        assert!((mean - 0.5).abs() < 0.02, "mean {mean}");
        let n = (0..10_000).map(|_| r.normal()).sum::<f64>() / 10_000.0;
        assert!(n.abs() < 0.05, "normal mean {n}");
        for _ in 0..1000 {
            let x = r.range_i64(3, 5);
            assert!((3..=5).contains(&x));
        }
    }
}
