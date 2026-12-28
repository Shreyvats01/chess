//! The skill model: what the coach believes about the player.
//!
//! - Every skill has a Glicko-2 rating on the puzzle scale. A puzzle attempt
//!   is a game against the puzzle. A moment from the player's own game is a
//!   game against a "virtual puzzle" whose difficulty comes from the
//!   position (forcing or quiet, how deep), with a wide deviation so it
//!   counts for less than a real puzzle: a mistake is a loss, a critical
//!   move found is a win.
//! - Impact: expected points lost per game in the skill (a moving average
//!   over games), so the coach can say what a weakness costs.
//! - Priority to train = impact × rating gap. The planner samples it
//!   (Thompson sampling) so uncertain skills still get explored.

use serde::{Deserialize, Serialize};

use crate::{
    glicko::{Glicko, Outcome},
    skills::{self, SkillDef},
    store::SkillRow,
    util::{DAY_MS, Rng},
};

/// Glicko-2 system constant: how fast volatility may change.
pub const TAU: f64 = 0.5;
/// Typical deviation of a Lichess puzzle rating.
pub const PUZZLE_RD: f64 = 80.0;
/// Deviation of a virtual puzzle from a game: weaker evidence.
pub const MOMENT_RD: f64 = 200.0;
/// Days that count as one idle rating period.
const DAYS_PER_PERIOD: f64 = 7.0;
/// Smoothing of the impact average once there are enough games.
const IMPACT_ALPHA: f64 = 0.1;
/// Impact assumed for a skill with no evidence from games.
pub const PRIOR_IMPACT: f64 = 0.02;

/// A puzzle's score: hints turn a solve into a partial one.
pub fn puzzle_score(success: bool, hints: u32) -> f64 {
    match (success, hints) {
        (false, _) => 0.0,
        (true, 0) => 1.0,
        (true, 1) => 0.6,
        (true, _) => 0.3,
    }
}

/// Applies one result against an opponent rated `rating` ± `rd`.
pub fn apply(s: &mut SkillRow, rating: f64, rd: f64, score: f64, now_ms: i64) {
    let idle_days = ((now_ms - s.updated_ms).max(0) as f64) / DAY_MS as f64;
    let g = s.glicko.decayed(idle_days / DAYS_PER_PERIOD);
    s.glicko = g.update(&[Outcome { rating, rd, score }], TAU);
    s.n += 1;
    s.updated_ms = now_ms;
}

/// What makes a game moment easy or hard to get right.
#[derive(Debug, Clone, Copy, Default, PartialEq, Serialize, Deserialize)]
pub struct MomentFeatures {
    /// The best move checks or captures.
    pub forcing: bool,
    /// Solver moves in the best line until the gain is clear.
    pub depth: u32,
    /// Expected points between the best and second-best move: a big gap
    /// means only one move works.
    pub only_move_gap: f64,
}

/// Rating of the virtual puzzle for a moment, around the player's own
/// rating: forcing and short is easier, quiet and deep is harder.
pub fn moment_difficulty(player: f64, f: &MomentFeatures) -> f64 {
    let mut d = player;
    d += if f.forcing { -120.0 } else { 120.0 };
    d += 70.0 * f64::from(f.depth.saturating_sub(1).min(4));
    if f.only_move_gap < 0.1 {
        d += 60.0; // several moves were close: hard to judge
    }
    d.clamp(400.0, 3000.0)
}

/// Adds one game's loss in this skill (0 when the skill cost nothing).
pub fn update_impact(s: &mut SkillRow, loss: f64) {
    let alpha = (1.0 / (f64::from(s.impact_games) + 1.0)).max(IMPACT_ALPHA);
    s.impact += alpha * (loss - s.impact);
    s.impact_games += 1;
}

fn impact_of(s: &SkillRow) -> f64 {
    if s.impact_games == 0 { PRIOR_IMPACT } else { s.impact.max(0.002) }
}

fn gap_factor(skill_rating: f64, overall: f64) -> f64 {
    ((overall - skill_rating) / 400.0 + 0.5).clamp(0.1, 2.0)
}

/// Mean priority of training `s` given the overall rating.
pub fn priority(s: &SkillRow, overall: &Glicko) -> f64 {
    impact_of(s) * gap_factor(s.glicko.rating, overall.rating)
}

/// One Thompson sample of the priority: rating and impact drawn from their
/// uncertainty.
pub fn sample_priority(s: &SkillRow, overall: &Glicko, rng: &mut Rng) -> f64 {
    let rating = s.glicko.rating + s.glicko.rd * rng.normal();
    let impact = impact_of(s);
    let sd = impact.max(PRIOR_IMPACT) / (f64::from(s.impact_games) + 1.0).sqrt();
    let impact = (impact + sd * rng.normal()).max(0.001);
    impact * gap_factor(rating, overall.rating)
}

/// A skill row, starting from the overall rating when the skill is new.
pub fn skill_or_new(
    rows: &std::collections::HashMap<String, SkillRow>,
    id: &str,
    overall: &Glicko,
    now_ms: i64,
) -> SkillRow {
    rows.get(id).cloned().unwrap_or_else(|| {
        let start = Glicko { rating: overall.rating, rd: (overall.rd + 100.0).min(350.0), ..Glicko::default() };
        SkillRow::new(id, start, now_ms)
    })
}

/// Skills ranked by mean priority (highest first), drillable ones only.
pub fn ranked<'a>(
    rows: &std::collections::HashMap<String, SkillRow>,
    overall: &Glicko,
    now_ms: i64,
) -> Vec<(&'a SkillDef, SkillRow, f64)>
where
    'static: 'a,
{
    let mut out: Vec<_> = skills::SKILLS
        .iter()
        .filter(|s| s.has_drills())
        .map(|s| {
            let row = skill_or_new(rows, s.id, overall, now_ms);
            let p = priority(&row, overall);
            (s, row, p)
        })
        .collect();
    out.sort_by(|a, b| b.2.total_cmp(&a.2));
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn puzzles_move_ratings_toward_results() {
        let mut s = SkillRow::new("forks", Glicko::new(1500.0, 200.0), 0);
        apply(&mut s, 1500.0, PUZZLE_RD, 1.0, 0);
        assert!(s.glicko.rating > 1500.0 && s.glicko.rd < 200.0);
        let up = s.glicko.rating;
        apply(&mut s, 1500.0, PUZZLE_RD, 0.0, 0);
        assert!(s.glicko.rating < up);
        // Idle months widen the deviation before the next update.
        let before = s.glicko.rd;
        let mut idle = s.clone();
        idle.glicko = idle.glicko.decayed(12.0);
        assert!(idle.glicko.rd > before);
    }

    #[test]
    fn moment_difficulty_reflects_the_position() {
        let easy = moment_difficulty(1500.0, &MomentFeatures { forcing: true, depth: 1, only_move_gap: 0.4 });
        let hard = moment_difficulty(1500.0, &MomentFeatures { forcing: false, depth: 3, only_move_gap: 0.05 });
        assert!(easy < 1500.0 && hard > 1700.0);
    }

    #[test]
    fn impact_averages_losses_per_game() {
        let mut s = SkillRow::new("forks", Glicko::default(), 0);
        for loss in [0.3, 0.0, 0.3, 0.0] {
            update_impact(&mut s, loss);
        }
        assert!((s.impact - 0.15).abs() < 1e-9);
        for _ in 0..40 {
            update_impact(&mut s, 0.0);
        }
        assert!(s.impact < 0.01);
    }

    #[test]
    fn costly_weak_skills_rank_first() {
        let overall = Glicko::new(1500.0, 60.0);
        let mut rows = std::collections::HashMap::new();
        let mut forks = SkillRow::new("forks", Glicko::new(1300.0, 60.0), 0);
        forks.impact = 0.25;
        forks.impact_games = 20;
        let mut mates = SkillRow::new("mates", Glicko::new(1600.0, 60.0), 0);
        mates.impact = 0.05;
        mates.impact_games = 20;
        rows.insert("forks".to_string(), forks);
        rows.insert("mates".to_string(), mates);
        let r = ranked(&rows, &overall, 0);
        assert_eq!(r[0].0.id, "forks");
        let mut rng = Rng::new(3);
        let wins = (0..200)
            .filter(|_| {
                sample_priority(&rows["forks"], &overall, &mut rng)
                    > sample_priority(&rows["mates"], &overall, &mut rng)
            })
            .count();
        assert!(wins > 170, "{wins}");
    }
}
