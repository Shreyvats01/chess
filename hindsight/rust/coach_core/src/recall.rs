//! Recall: which of the player's past positions a position looks like.
//!
//! The coach brain describes a position as one vector per square. Folded into
//! a [`Code`] of [`WIDTH`] bytes, two positions are compared by the angle
//! between their codes. `coach-tools probe-codes` measures what a similarity
//! is worth: how often two real puzzles that close share a tactical idea.

/// Bytes of a [`Code`].
pub const WIDTH: usize = 2048;

/// A position's description by the coach brain, folded small. Codes from
/// different models do not compare.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Code(Vec<i8>);

impl Code {
    /// Folds a description of any length: each value is added to one place
    /// of the code or taken from it, both picked by a fixed scramble of its
    /// index (a count sketch, Charikar et al. 2002). Angles between long
    /// vectors survive that, to about a hundredth.
    pub fn fold(values: &[f32]) -> Self {
        let mean = values.iter().sum::<f32>() / values.len().max(1) as f32;
        let mut folded = vec![0.0f32; WIDTH];
        for (i, v) in values.iter().enumerate() {
            let h = scramble(i as u64);
            let sign = if h >> 63 == 0 { 1.0 } else { -1.0 };
            folded[(h % WIDTH as u64) as usize] += sign * (v - mean);
        }
        // One scale for the whole code. The largest value is far from the
        // rest, so a few are cut off rather than all of them made coarse.
        let rms = (folded.iter().map(|v| v * v).sum::<f32>() / WIDTH as f32).sqrt().max(1e-9);
        Code(folded.iter().map(|v| (v / rms * 32.0).round().clamp(-127.0, 127.0) as i8).collect())
    }

    /// `None` when the bytes are not a code (from an older version).
    pub fn from_bytes(bytes: &[u8]) -> Option<Self> {
        (bytes.len() == WIDTH).then(|| Code(bytes.iter().map(|b| *b as i8).collect()))
    }

    pub fn to_bytes(&self) -> Vec<u8> {
        self.0.iter().map(|v| *v as u8).collect()
    }

    /// The cosine of the angle between two codes: 1 for the same position.
    pub fn similarity(&self, other: &Code) -> f32 {
        let dot = |a: &[i8], b: &[i8]| a.iter().zip(b).map(|(x, y)| i32::from(*x) * i32::from(*y)).sum::<i32>() as f32;
        dot(&self.0, &other.0) / (dot(&self.0, &self.0) * dot(&other.0, &other.0)).sqrt().max(1e-9)
    }
}

/// The similarity from which two positions with the same idea look alike.
/// It depends on the model: Full's codes lie closer together. Of 4,000 real
/// puzzles, the fifth with the closest neighbour had it at least this close,
/// and 65% of those share an idea, against 19% of any two
/// (`coach-tools probe-codes`).
pub fn alike(model: &str) -> f64 {
    if model == "maia3-5m" { 0.84 } else { 0.91 }
}

/// SplitMix64's finaliser: the same everywhere, as stored codes depend on it.
fn scramble(i: u64) -> u64 {
    let mut z = i.wrapping_add(1).wrapping_mul(0x9E37_79B9_7F4A_7C15);
    z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
    z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
    z ^ (z >> 31)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::util::Rng;

    #[test]
    fn folding_keeps_the_angle() {
        let mut rng = Rng::new(3);
        for mix in [0.0f64, 0.5, 0.8, 0.95] {
            let a: Vec<f64> = (0..16384).map(|_| rng.normal()).collect();
            let b: Vec<f64> = a.iter().map(|x| mix * x + (1.0 - mix * mix).sqrt() * rng.normal()).collect();
            let to32 = |v: &[f64]| v.iter().map(|x| *x as f32 + 0.3).collect::<Vec<f32>>();
            let (ca, cb) = (Code::fold(&to32(&a)), Code::fold(&to32(&b)));
            assert!((f64::from(ca.similarity(&cb)) - mix).abs() < 0.06, "{mix}: {}", ca.similarity(&cb));
            assert!((ca.similarity(&ca) - 1.0).abs() < 1e-6);
            assert_eq!(Code::from_bytes(&ca.to_bytes()), Some(ca));
        }
        assert_eq!(Code::from_bytes(&[1, 2, 3]), None);
    }

    /// Codes are kept in the player's database: how they are made must not
    /// change by accident.
    #[test]
    fn folding_is_fixed() {
        let v: Vec<f32> = (0..4096).map(|i| ((i * 7919) % 101) as f32).collect();
        let c = Code::fold(&v);
        let sum = c
            .to_bytes()
            .iter()
            .enumerate()
            .fold(0u64, |s, (i, b)| s.wrapping_mul(31).wrapping_add(u64::from(*b) + i as u64));
        assert_eq!(sum, 6_704_809_862_474_503_686);
    }
}
