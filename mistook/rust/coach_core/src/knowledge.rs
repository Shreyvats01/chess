//! The knowledge memory: what the skill ratings do not see about how a
//! puzzle will go.
//!
//! Glicko gives the chance of solving a puzzle from the skill's rating and
//! the puzzle's. People also forget a skill they have not practised, tire
//! (or warm up) over a day's puzzles, and run hot or cold. This model
//! corrects Glicko's chance in log-odds:
//!
//! logit p = w₀ + w₁·logit p_glicko + w₂·ln(1 + idle days) + w₃·(today / 10) + w₄·last
//!
//! It starts at exactly Glicko's chance (w = [0, 1, 0, 0, 0]). Each rated
//! puzzle updates w by one step of Bayesian online logistic regression
//! (a Gaussian posterior, updated as an extended Kalman filter, with a
//! little drift so it keeps adapting).
//!
//! **Shadow mode.** Before each update both models predict the result, and
//! their log-losses are kept. This is prequential evaluation (Dawid, 1984):
//! every prediction is judged on a result it has not seen. The correction
//! is used only after [`MIN_PREDICTIONS`] predictions, and only while its
//! mean log-loss beats Glicko's by [`MARGIN`] with the per-prediction gains
//! at least [`MIN_Z`] standard errors above zero. Otherwise the coach
//! behaves exactly as without it.
//!
//! The plan's knowledge memory was a DKVMN-style network. With the few
//! hundred results a player gives in a month, simple knowledge-tracing
//! models match deep ones (simpleKT, Liu et al., ICLR 2023), so this keeps
//! five weights and the same shadow gate.

use serde::{Deserialize, Serialize};

pub const FEATURES: usize = 5;
pub const FEATURE_NAMES: [&str; FEATURES] =
    ["bias", "skill rating", "days since practised", "puzzles today", "last result"];
/// Predictions judged before the correction may be used.
pub const MIN_PREDICTIONS: u32 = 200;
/// Mean log-loss (nats) by which it must beat the skill ratings.
pub const MARGIN: f64 = 0.003;
/// And by how many standard errors of the mean gain.
pub const MIN_Z: f64 = 2.0;
/// Prior variance of each weight around the starting point.
const PRIOR_VAR: f64 = 0.25;
/// Variance added to each weight per update: lets it follow a player who
/// changes.
const DRIFT: f64 = 1e-5;

/// What is known when a puzzle is served.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Context {
    /// The skill ratings' chance of solving it.
    pub base: f64,
    /// Days since the skill was last practised.
    pub idle_days: f64,
    /// Rated puzzles already done today.
    pub today: u32,
    /// The previous rated puzzle today: solved or not.
    pub last: Option<bool>,
}

fn logit(p: f64) -> f64 {
    let p = p.clamp(1e-4, 1.0 - 1e-4);
    (p / (1.0 - p)).ln()
}

fn sigmoid(x: f64) -> f64 {
    1.0 / (1.0 + (-x).exp())
}

impl Context {
    fn features(&self) -> [f64; FEATURES] {
        [
            1.0,
            logit(self.base),
            (1.0 + self.idle_days.max(0.0)).ln(),
            f64::from(self.today.min(30)) / 10.0,
            match self.last {
                Some(true) => 1.0,
                Some(false) => -1.0,
                None => 0.0,
            },
        ]
    }
}

/// The model, its shadow record and whether it is in use.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Knowledge {
    pub mean: Vec<f64>,
    /// Posterior covariance, row-major.
    pub cov: Vec<f64>,
    /// Predictions judged, and the summed log-loss of the skill ratings and
    /// of this model on them.
    pub n: u32,
    pub base_loss: f64,
    pub loss: f64,
    /// Sum of the squared per-prediction gains (base loss − loss).
    #[serde(default)]
    pub gain_sq: f64,
}

impl Default for Knowledge {
    fn default() -> Self {
        let mut cov = vec![0.0; FEATURES * FEATURES];
        for k in 0..FEATURES {
            cov[k * FEATURES + k] = PRIOR_VAR;
        }
        Knowledge { mean: vec![0.0, 1.0, 0.0, 0.0, 0.0], cov, n: 0, base_loss: 0.0, loss: 0.0, gain_sq: 0.0 }
    }
}

fn log_loss(p: f64, solved: bool) -> f64 {
    let p = p.clamp(1e-6, 1.0 - 1e-6);
    -(if solved { p } else { 1.0 - p }).ln()
}

/// What the shadow record shows, for Progress.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct KnowledgeReport {
    pub predictions: u32,
    pub needed: u32,
    /// Mean log-loss per prediction: the skill ratings and this model.
    pub base_loss: f64,
    pub loss: f64,
    pub active: bool,
    /// Change in the chance of solving a puzzle you would solve 75% of the
    /// time when fresh: after a week away, and on your 20th puzzle of a day.
    pub week_away: f64,
    pub twentieth_today: f64,
}

impl Knowledge {
    fn valid(&self) -> bool {
        self.mean.len() == FEATURES && self.cov.len() == FEATURES * FEATURES && self.mean.iter().all(|x| x.is_finite())
    }

    /// The chance of solving, moderated by the weights' uncertainty
    /// (MacKay's probit approximation).
    pub fn predict(&self, c: &Context) -> f64 {
        if !self.valid() {
            return c.base;
        }
        let x = c.features();
        let m: f64 = self.mean.iter().zip(&x).map(|(w, x)| w * x).sum();
        let mut v = 0.0;
        for a in 0..FEATURES {
            for b in 0..FEATURES {
                v += x[a] * self.cov[a * FEATURES + b] * x[b];
            }
        }
        sigmoid(m / (1.0 + std::f64::consts::PI * v.max(0.0) / 8.0).sqrt())
    }

    /// Judges both models on the result, then learns from it.
    pub fn observe(&mut self, c: &Context, solved: bool) {
        if !self.valid() {
            *self = Knowledge::default();
        }
        let (base, own) = (log_loss(c.base, solved), log_loss(self.predict(c), solved));
        self.base_loss += base;
        self.loss += own;
        self.gain_sq += (base - own) * (base - own);
        self.n += 1;
        let x = c.features();
        for k in 0..FEATURES {
            self.cov[k * FEATURES + k] += DRIFT;
        }
        let m: f64 = self.mean.iter().zip(&x).map(|(w, x)| w * x).sum();
        let p = sigmoid(m);
        let r = (p * (1.0 - p)).max(1e-6);
        // Σx and xᵀΣx.
        let sx: Vec<f64> =
            (0..FEATURES).map(|a| (0..FEATURES).map(|b| self.cov[a * FEATURES + b] * x[b]).sum()).collect();
        let xsx: f64 = x.iter().zip(&sx).map(|(a, b)| a * b).sum();
        let denom = 1.0 + r * xsx;
        for a in 0..FEATURES {
            for b in 0..FEATURES {
                self.cov[a * FEATURES + b] -= r * sx[a] * sx[b] / denom;
            }
        }
        let y = if solved { 1.0 } else { 0.0 };
        // m' = m + Σ' x (y − p), with Σ' x = Σx / (1 + r xᵀΣx).
        for a in 0..FEATURES {
            self.mean[a] += sx[a] / denom * (y - p);
        }
    }

    /// The mean per-prediction gain over the ratings, in standard errors.
    fn z(&self) -> f64 {
        let n = f64::from(self.n.max(2));
        let mean = (self.base_loss - self.loss) / n;
        let var = ((self.gain_sq / n - mean * mean) * n / (n - 1.0)).max(1e-12);
        mean / (var / n).sqrt()
    }

    /// In use: enough predictions, and clearly better than the ratings.
    pub fn active(&self) -> bool {
        self.valid()
            && self.n >= MIN_PREDICTIONS
            && (self.base_loss - self.loss) / f64::from(self.n) >= MARGIN
            && self.z() >= MIN_Z
    }

    /// The skill ratings' chance to aim for so that the corrected chance
    /// is `target`, in this context (`c.base` is ignored). `None` when not
    /// in use or when the correction no longer follows the ratings.
    pub fn base_for(&self, c: &Context, target: f64) -> Option<f64> {
        if !self.active() || self.mean[1] < 0.3 {
            return None;
        }
        let x = c.features();
        let rest: f64 = (0..FEATURES).filter(|&k| k != 1).map(|k| self.mean[k] * x[k]).sum();
        Some(sigmoid((logit(target) - rest) / self.mean[1]).clamp(0.05, 0.98))
    }

    pub fn report(&self) -> KnowledgeReport {
        let n = f64::from(self.n.max(1));
        let fresh = Context { base: 0.75, idle_days: 0.0, today: 0, last: None };
        let p0 = self.predict(&fresh);
        KnowledgeReport {
            predictions: self.n,
            needed: MIN_PREDICTIONS,
            base_loss: self.base_loss / n,
            loss: self.loss / n,
            active: self.active(),
            week_away: self.predict(&Context { idle_days: 7.0, ..fresh }) - p0,
            twentieth_today: self.predict(&Context { today: 19, ..fresh }) - p0,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::util::Rng;

    /// A player whose true chance falls with days away and puzzles done.
    fn simulate(forget: f64, tire: f64, n: usize, seed: u64) -> Knowledge {
        let mut k = Knowledge::default();
        let mut rng = Rng::new(seed);
        for i in 0..n {
            let c = Context {
                base: 0.5 + 0.4 * rng.f64(),
                idle_days: if i % 7 == 0 { 10.0 * rng.f64() } else { 0.0 },
                today: (i % 25) as u32,
                last: if i % 25 == 0 { None } else { Some(rng.f64() < 0.7) },
            };
            let x = c.features();
            let truth = sigmoid(x[1] - forget * x[2] - tire * x[3]);
            k.observe(&c, rng.f64() < truth);
        }
        k
    }

    #[test]
    fn starts_as_the_skill_ratings() {
        let k = Knowledge::default();
        let c = Context { base: 0.7, idle_days: 3.0, today: 5, last: Some(false) };
        // Only the prior's spread pulls it towards a half.
        assert!((k.predict(&c) - 0.7).abs() < 0.07, "{}", k.predict(&c));
        assert!(!k.active() && k.base_for(&c, 0.75).is_none());
    }

    #[test]
    fn learns_forgetting_and_fatigue_and_switches_on() {
        let k = simulate(0.6, 0.8, 600, 3);
        let r = k.report();
        assert!(r.active, "{r:?}");
        assert!(r.loss < r.base_loss - MARGIN, "{r:?}");
        assert!(r.week_away < -0.05 && r.twentieth_today < -0.05, "{r:?}");
        // Tired and away: aim easier for the same chance.
        let tired = Context { base: 0.0, idle_days: 7.0, today: 20, last: None };
        assert!(k.base_for(&tired, 0.75).unwrap() > 0.8);
    }

    #[test]
    fn stays_off_when_the_ratings_are_right() {
        for seed in 1..6 {
            let k = simulate(0.0, 0.0, 600, seed);
            assert!(!k.active(), "seed {seed}: {:?}", k.report());
        }
        assert!(!simulate(0.6, 0.8, 150, 3).active(), "too few predictions");
    }

    #[test]
    fn a_damaged_record_starts_over() {
        let mut k = Knowledge { mean: vec![f64::NAN; 5], ..Knowledge::default() };
        let c = Context { base: 0.6, idle_days: 0.0, today: 0, last: None };
        assert_eq!(k.predict(&c), 0.6);
        k.observe(&c, true);
        assert!(k.valid() && k.n == 1);
    }
}
