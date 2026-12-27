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

/// Year, month (1 to 12) and day of the month of a day since 1970-01-01.
pub fn civil(day: i64) -> (i32, u32, u32) {
    // Howard Hinnant's algorithm, in years that start in March.
    let z = day + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z.rem_euclid(146_097);
    let yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = (doy - (153 * mp + 2) / 5 + 1) as u32;
    let m = (if mp < 10 { mp + 3 } else { mp - 9 }) as u32;
    ((yoe + era * 400 + i64::from(m <= 2)) as i32, m, d)
}

/// The day since 1970-01-01 of a date (the reverse of [`civil`]).
pub fn day_of(y: i32, m: u32, d: u32) -> i64 {
    let y = i64::from(y) - i64::from(m <= 2);
    let era = y.div_euclid(400);
    let yoe = y.rem_euclid(400);
    let mp = (i64::from(m) + 9) % 12;
    let doy = (153 * mp + 2) / 5 + i64::from(d) - 1;
    era * 146_097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719_468
}

pub fn days_in_month(y: i32, m: u32) -> u32 {
    let next = if m == 12 { day_of(y + 1, 1, 1) } else { day_of(y, m + 1, 1) };
    (next - day_of(y, m, 1)) as u32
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

/// P(X <= z) for a standard normal X, to about 1e-7 (Abramowitz and Stegun
/// 26.2.17).
pub fn normal_cdf(z: f64) -> f64 {
    let t = 1.0 / (1.0 + 0.231_641_9 * z.abs());
    let poly =
        t * (0.319_381_530 + t * (-0.356_563_782 + t * (1.781_477_937 + t * (-1.821_255_978 + t * 1.330_274_429))));
    let tail = (-0.5 * z * z).exp() / std::f64::consts::TAU.sqrt() * poly;
    if z >= 0.0 { 1.0 - tail } else { tail }
}

/// ln Γ(x) for x > 0 (Lanczos, g = 7).
fn ln_gamma(x: f64) -> f64 {
    const C: [f64; 9] = [
        0.999_999_999_999_809_9,
        676.520_368_121_885_1,
        -1_259.139_216_722_402_8,
        771.323_428_777_653_1,
        -176.615_029_162_140_6,
        12.507_343_278_686_905,
        -0.138_571_095_265_720_12,
        9.984_369_578_019_572e-6,
        1.505_632_735_149_311_6e-7,
    ];
    if x < 0.5 {
        return (std::f64::consts::PI / (std::f64::consts::PI * x).sin()).ln() - ln_gamma(1.0 - x);
    }
    let x = x - 1.0;
    let t = x + 7.5;
    let sum = C[1..].iter().enumerate().fold(C[0], |s, (i, c)| s + c / (x + i as f64 + 1.0));
    0.5 * std::f64::consts::TAU.ln() + (x + 0.5) * t.ln() - t + sum.ln()
}

/// P(X <= x) for X ~ Beta(a, b): the regularised incomplete beta function,
/// by its continued fraction (Lentz's method).
pub fn beta_cdf(a: f64, b: f64, x: f64) -> f64 {
    if x <= 0.0 || a <= 0.0 && b <= 0.0 {
        return 0.0;
    }
    if x >= 1.0 || a <= 0.0 {
        return 1.0;
    }
    if b <= 0.0 {
        return 0.0;
    }
    // The fraction converges fast on this side of the mean. On the line
    // between them either will do, and rounding must not send it to and fro.
    if x > (a + 1.0) / (a + b + 2.0) { 1.0 - beta_fraction(b, a, 1.0 - x) } else { beta_fraction(a, b, x) }
}

fn beta_fraction(a: f64, b: f64, x: f64) -> f64 {
    const TINY: f64 = 1e-300;
    let front = (ln_gamma(a + b) - ln_gamma(a) - ln_gamma(b) + a * x.ln() + b * (1.0 - x).ln()).exp() / a;
    let guard = |v: f64| if v.abs() < TINY { TINY } else { v };
    let mut c = 1.0;
    let mut d = 1.0 / guard(1.0 - (a + b) * x / (a + 1.0));
    let mut f = d;
    for m in 1..300 {
        let m = f64::from(m);
        for num in [
            m * (b - m) * x / ((a + 2.0 * m - 1.0) * (a + 2.0 * m)),
            -(a + m) * (a + b + m) * x / ((a + 2.0 * m) * (a + 2.0 * m + 1.0)),
        ] {
            d = 1.0 / guard(1.0 + num * d);
            c = guard(1.0 + num / c);
            f *= c * d;
        }
        if (c * d - 1.0).abs() < 1e-12 {
            break;
        }
    }
    (front * f).clamp(0.0, 1.0)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn beta_ends_on_the_line_between_its_sides() {
        // x is where the two sides meet, up to rounding, for each of these.
        for i in 1..400 {
            for j in 1..60 {
                let (a, b) = (f64::from(i) * 0.137, f64::from(j) * 0.291);
                for ulps in -2i64..=2 {
                    let x = (a + 1.0) / (a + b + 2.0);
                    let x = f64::from_bits((x.to_bits() as i64 + ulps) as u64);
                    let p = beta_cdf(a, b, x);
                    assert!(
                        (0.0..=1.0).contains(&p) && (p + beta_cdf(b, a, 1.0 - x) - 1.0).abs() < 1e-6,
                        "{a} {b} {x}: {p}"
                    );
                }
            }
        }
    }

    #[test]
    fn normal_probabilities() {
        for (z, p) in [(0.0, 0.5), (1.0, 0.841_345), (-1.96, 0.024_998), (3.0, 0.998_650)] {
            assert!((normal_cdf(z) - p).abs() < 1e-5, "{z}");
        }
    }

    #[test]
    fn dates_go_there_and_back() {
        assert_eq!((civil(0), civil(20_454), civil(-1)), ((1970, 1, 1), (2026, 1, 1), (1969, 12, 31)));
        for day in (-800_000..800_000).step_by(37) {
            let (y, m, d) = civil(day);
            assert_eq!(day_of(y, m, d), day);
            assert!((1..=days_in_month(y, m)).contains(&d));
        }
        assert_eq!([(2024, 2), (2026, 2), (2100, 2), (2026, 12)].map(|(y, m)| days_in_month(y, m)), [29, 28, 28, 31]);
    }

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

    #[test]
    fn the_beta_distribution_is_right() {
        let near = |a: f64, b: f64, x: f64, want: f64| {
            let got = beta_cdf(a, b, x);
            assert!((got - want).abs() < 1e-9, "Beta({a}, {b}) at {x}: {got}, not {want}");
        };
        // Closed forms: uniform, x^a, 1 - (1 - x)^b, and the arcsine law.
        near(1.0, 1.0, 0.3, 0.3);
        near(3.0, 1.0, 0.5, 0.125);
        near(1.0, 8.0, 0.2, 1.0 - 0.8f64.powi(8));
        near(0.5, 0.5, 0.25, 2.0 / std::f64::consts::PI * 0.25f64.sqrt().asin());
        // Beta(2, 3): 6x² - 8x³ + 3x⁴.
        near(2.0, 3.0, 0.4, 6.0 * 0.16 - 8.0 * 0.064 + 3.0 * 0.0256);
        near(2.0, 3.0, 0.9, 6.0 * 0.81 - 8.0 * 0.729 + 3.0 * 0.6561);
        assert_eq!((beta_cdf(2.0, 3.0, 0.0), beta_cdf(2.0, 3.0, 1.0)), (0.0, 1.0));
        for i in 1..50 {
            let x = f64::from(i) / 50.0;
            assert!(beta_cdf(4.4, 20.0, x) >= beta_cdf(4.4, 20.0, x - 0.02));
            near(4.4, 20.0, x, 1.0 - beta_cdf(20.0, 4.4, 1.0 - x));
        }
    }
}
