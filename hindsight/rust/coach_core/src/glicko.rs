//! Glicko-2 (Glickman, "Example of the Glicko-2 system", 2012). Lichess
//! rates puzzles with it, so treating a puzzle attempt as a game against
//! the puzzle puts the player's ratings on the same scale as the puzzles.

use std::f64::consts::PI;

use serde::{Deserialize, Serialize};

const SCALE: f64 = 173.7178;
const EPSILON: f64 = 0.000_001;

pub const DEFAULT_RATING: f64 = 1500.0;
pub const DEFAULT_RD: f64 = 350.0;
pub const DEFAULT_VOLATILITY: f64 = 0.06;
pub const MIN_RD: f64 = 45.0;
pub const MAX_RD: f64 = 350.0;

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct Glicko {
    pub rating: f64,
    pub rd: f64,
    pub volatility: f64,
}

impl Default for Glicko {
    fn default() -> Self {
        Self { rating: DEFAULT_RATING, rd: DEFAULT_RD, volatility: DEFAULT_VOLATILITY }
    }
}

/// One game in a rating period: the opponent's rating and deviation and the
/// score (1 win, 0.5 draw, 0 loss).
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Outcome {
    pub rating: f64,
    pub rd: f64,
    pub score: f64,
}

fn g(phi: f64) -> f64 {
    1.0 / (1.0 + 3.0 * phi * phi / (PI * PI)).sqrt()
}

fn e(mu: f64, mu_j: f64, phi_j: f64) -> f64 {
    1.0 / (1.0 + (-g(phi_j) * (mu - mu_j)).exp())
}

impl Glicko {
    pub fn new(rating: f64, rd: f64) -> Self {
        Self { rating, rd, volatility: DEFAULT_VOLATILITY }
    }

    /// Expected score against an opponent rated `rating` ± `rd`.
    pub fn expected(&self, rating: f64, rd: f64) -> f64 {
        e((self.rating - 1500.0) / SCALE, (rating - 1500.0) / SCALE, rd / SCALE)
    }

    /// The opponent rating against which this player is expected to score
    /// `p` (ignoring the opponent's deviation): used to pitch puzzles at a
    /// target success rate. `opponent_rd` is the puzzles' typical deviation.
    pub fn rating_for_expected(&self, p: f64, opponent_rd: f64) -> f64 {
        let p = p.clamp(0.01, 0.99);
        self.rating - SCALE * ((p / (1.0 - p)).ln() / g(opponent_rd / SCALE))
    }

    /// Rating after a period with `games`, with system constant `tau`.
    /// An empty period only widens the deviation.
    pub fn update(&self, games: &[Outcome], tau: f64) -> Glicko {
        let mu = (self.rating - 1500.0) / SCALE;
        let phi = self.rd / SCALE;
        let sigma = self.volatility;
        if games.is_empty() {
            let phi_star = (phi * phi + sigma * sigma).sqrt();
            return Glicko { rating: self.rating, rd: (phi_star * SCALE).min(MAX_RD), volatility: sigma };
        }

        let mut v_inv = 0.0;
        let mut delta_sum = 0.0;
        for o in games {
            let mu_j = (o.rating - 1500.0) / SCALE;
            let phi_j = o.rd / SCALE;
            let gj = g(phi_j);
            let ej = e(mu, mu_j, phi_j);
            v_inv += gj * gj * ej * (1.0 - ej);
            delta_sum += gj * (o.score - ej);
        }
        let v = 1.0 / v_inv;
        let delta = v * delta_sum;

        // New volatility (step 5, Illinois algorithm).
        let a = (sigma * sigma).ln();
        let f = |x: f64| {
            let ex = x.exp();
            let d = phi * phi + v + ex;
            ex * (delta * delta - phi * phi - v - ex) / (2.0 * d * d) - (x - a) / (tau * tau)
        };
        let mut big_a = a;
        let mut big_b = if delta * delta > phi * phi + v {
            (delta * delta - phi * phi - v).ln()
        } else {
            let mut k = 1.0;
            while f(a - k * tau) < 0.0 {
                k += 1.0;
            }
            a - k * tau
        };
        let mut f_a = f(big_a);
        let mut f_b = f(big_b);
        let mut guard = 0;
        while (big_b - big_a).abs() > EPSILON && guard < 100 {
            let c = big_a + (big_a - big_b) * f_a / (f_b - f_a);
            let f_c = f(c);
            if f_c * f_b <= 0.0 {
                big_a = big_b;
                f_a = f_b;
            } else {
                f_a /= 2.0;
            }
            big_b = c;
            f_b = f_c;
            guard += 1;
        }
        let new_sigma = (big_a / 2.0).exp();

        let phi_star = (phi * phi + new_sigma * new_sigma).sqrt();
        let new_phi = 1.0 / (1.0 / (phi_star * phi_star) + 1.0 / v).sqrt();
        let new_mu = mu + new_phi * new_phi * delta_sum;
        Glicko {
            rating: new_mu * SCALE + 1500.0,
            rd: (new_phi * SCALE).clamp(MIN_RD, MAX_RD),
            volatility: new_sigma,
        }
    }

    /// Uncertainty grows while a skill goes unpractised: one empty rating
    /// period per `periods`.
    pub fn decayed(&self, periods: f64) -> Glicko {
        if periods <= 0.0 {
            return *self;
        }
        let phi = self.rd / SCALE;
        let phi_star = (phi * phi + periods * self.volatility * self.volatility).sqrt();
        Glicko { rd: (phi_star * SCALE).min(MAX_RD), ..*self }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn matches_glickmans_worked_example() {
        let player = Glicko { rating: 1500.0, rd: 200.0, volatility: 0.06 };
        let games = [
            Outcome { rating: 1400.0, rd: 30.0, score: 1.0 },
            Outcome { rating: 1550.0, rd: 100.0, score: 0.0 },
            Outcome { rating: 1700.0, rd: 300.0, score: 0.0 },
        ];
        let after = player.update(&games, 0.5);
        assert!((after.rating - 1464.06).abs() < 0.05, "rating {}", after.rating);
        assert!((after.rd - 151.52).abs() < 0.05, "rd {}", after.rd);
        assert!((after.volatility - 0.05999).abs() < 0.00001, "vol {}", after.volatility);
    }

    #[test]
    fn expected_score_inverts() {
        let p = Glicko::new(1600.0, 80.0);
        let r = p.rating_for_expected(0.75, 80.0);
        assert!(r < 1600.0);
        assert!((p.expected(r, 80.0) - 0.75).abs() < 0.01);
    }

    #[test]
    fn idle_periods_widen_uncertainty() {
        let p = Glicko::new(1600.0, 60.0);
        assert!(p.decayed(30.0).rd > 60.0);
        assert!(p.decayed(1e9).rd <= MAX_RD);
        assert_eq!(p.update(&[], 0.5).rating, 1600.0);
    }
}
