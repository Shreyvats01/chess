//! The player's own moves, kept as facts (`move_fact`), and the first thing
//! learned from them: where their mistakes cluster. A pattern is shown only
//! when the player's own record makes it clear: enough moves, and a
//! difference that a two-proportion test finds significant after
//! correcting for the number of situations compared.

use super::{finds::SCANNED_KEY, *};
use crate::store::FactRow;

/// Moves recorded before any pattern is claimed.
pub const MIN_FACTS: u32 = 300;
/// The newest moves kept (about a thousand games).
const KEEP_FACTS: usize = 40_000;
/// Moves needed on each side of a comparison.
const MIN_GROUP: u32 = 60;
/// Two-sided 5% for seven comparisons (Bonferroni): |z| ≥ 2.69.
const Z_MIN: f64 = 2.69;
/// And the difference must matter: at least a quarter more often.
const RATIO_MIN: f64 = 1.25;

/// A situation in which the player makes mistakes clearly more often.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SlipPattern {
    pub id: String,
    /// "When you are winning".
    pub label: String,
    pub advice: String,
    /// The skill that trains it, if one does.
    pub skill: Option<String>,
    /// Moves in the situation, and the share that were mistakes.
    pub moves: u32,
    pub rate: f64,
    /// The same share in the player's other moves.
    pub other_rate: f64,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct SlipReport {
    /// Moves on record, and how many are needed before patterns show.
    pub moves: u32,
    pub needed: u32,
    /// Share of all recorded moves that were mistakes.
    pub mistake_rate: f64,
    /// Clear patterns, the strongest first (at most three).
    pub patterns: Vec<SlipPattern>,
}

struct Situation {
    id: &'static str,
    label: &'static str,
    advice: &'static str,
    skill: Option<&'static str>,
    /// In the situation, out of it, or unknown (no clock recorded).
    test: fn(&FactRow) -> Option<bool>,
}

const SITUATIONS: [Situation; 7] = [
    Situation {
        id: "winning",
        label: "When you are winning",
        advice: "Ahead, check your opponent's checks, captures and threats before each move. Wins are kept by giving nothing back.",
        skill: Some("conversion"),
        test: |f| Some(f.ep_before >= 0.7),
    },
    Situation {
        id: "level",
        label: "When the game is level",
        advice: "In balanced positions, compare two candidate moves before you play one.",
        skill: Some("calculation"),
        test: |f| Some(f.ep_before > 0.3 && f.ep_before < 0.7),
    },
    Situation {
        id: "worse",
        label: "When you are worse",
        advice: "Behind, look for the most stubborn defence rather than a swindle that loses more.",
        skill: Some("defence"),
        test: |f| Some(f.ep_before <= 0.3),
    },
    Situation {
        id: "low_clock",
        label: "When your clock runs low",
        advice: "Keep a reserve: play the obvious moves faster and spend the time on the critical ones.",
        skill: Some("time"),
        test: |f| low_clock(f.clock_ms, f.base_ms),
    },
    Situation {
        id: "opening",
        label: "In the opening",
        advice: "Your openings show where: Train › Your openings.",
        skill: Some("opening"),
        test: |f| Some(f.phase == "opening"),
    },
    Situation {
        id: "middlegame",
        label: "In the middlegame",
        advice: "Before each move, ask what your opponent's last move threatens.",
        skill: Some("blunder_check"),
        test: |f| Some(f.phase == "middlegame"),
    },
    Situation {
        id: "endgame",
        label: "In the endgame",
        advice: "The endgame drills train the technique: Train › Endgames.",
        skill: None,
        test: |f| Some(f.phase == "endgame"),
    },
];

fn is_mistake(f: &FactRow) -> bool {
    matches!(f.class.as_str(), "mistake" | "miss" | "blunder")
}

/// Pooled two-proportion z statistic for k1/n1 against k2/n2.
fn z_score(k1: u32, n1: u32, k2: u32, n2: u32) -> f64 {
    let (k1, n1, k2, n2) = (f64::from(k1), f64::from(n1), f64::from(k2), f64::from(n2));
    let p = (k1 + k2) / (n1 + n2);
    let se = (p * (1.0 - p) * (1.0 / n1 + 1.0 / n2)).sqrt();
    if se == 0.0 { 0.0 } else { (k1 / n1 - k2 / n2) / se }
}

/// Where mistakes cluster in `facts`.
pub fn slip_report(facts: &[FactRow]) -> SlipReport {
    let total = facts.len() as u32;
    let mistakes = facts.iter().filter(|f| is_mistake(f)).count() as u32;
    let mut report = SlipReport {
        moves: total,
        needed: MIN_FACTS,
        mistake_rate: if total == 0 { 0.0 } else { f64::from(mistakes) / f64::from(total) },
        patterns: Vec::new(),
    };
    if total < MIN_FACTS {
        return report;
    }
    for s in &SITUATIONS {
        let (mut n_in, mut k_in, mut n_out, mut k_out) = (0u32, 0u32, 0u32, 0u32);
        for f in facts {
            match (s.test)(f) {
                Some(true) => {
                    n_in += 1;
                    k_in += u32::from(is_mistake(f));
                }
                Some(false) => {
                    n_out += 1;
                    k_out += u32::from(is_mistake(f));
                }
                None => {}
            }
        }
        if n_in < MIN_GROUP || n_out < MIN_GROUP {
            continue;
        }
        let (rate, other) = (f64::from(k_in) / f64::from(n_in), f64::from(k_out) / f64::from(n_out));
        if z_score(k_in, n_in, k_out, n_out) >= Z_MIN && rate >= RATIO_MIN * other {
            report.patterns.push(SlipPattern {
                id: s.id.into(),
                label: s.label.into(),
                advice: s.advice.into(),
                skill: s.skill.map(Into::into),
                moves: n_in,
                rate,
                other_rate: other,
            });
        }
    }
    // The strongest first; "level" and the phases overlap with the others,
    // so at most three are shown.
    report.patterns.sort_by(|a, b| (b.rate / b.other_rate.max(1e-9)).total_cmp(&(a.rate / a.other_rate.max(1e-9))));
    report.patterns.truncate(3);
    report
}

impl Coach {
    /// Records a game's moves once. Returns whether they were new.
    pub fn record_facts(&mut self, g: &GameDigest, clock: Clock) -> Result<bool> {
        let at = g.played_ms.unwrap_or(clock.now_ms);
        self.store.tx(|s| s.add_facts(&g.id, g.base_ms, &g.moves, at, KEEP_FACTS))
    }

    /// The newest `limit` recorded moves with `model`'s scores where known.
    pub fn mind_samples(&self, model: &str, limit: usize) -> Result<Vec<crate::store::MindSample>> {
        self.store.mind_samples(model, limit)
    }

    /// Keeps `model`'s scores of recorded moves: (game, ply, log-probabilities, first-choice bits).
    pub fn add_mind_scores(&mut self, model: &str, rows: &[(String, u32, Vec<f32>, u32)]) -> Result<()> {
        self.store.tx(|s| s.add_mind_scores(model, rows))
    }

    /// Where the player's mistakes cluster.
    pub fn slips(&self) -> Result<SlipReport> {
        Ok(slip_report(&self.store.facts()?))
    }

    /// Adds what a game learned before these records existed contributes:
    /// its opening, its moves, its moments and the player's rating, each once. Returns the
    /// opening cards made.
    pub fn backfill_game(&mut self, g: &GameDigest, clock: Clock) -> Result<u32> {
        let cards = self.record_opening(g, clock)?;
        self.record_facts(g, clock)?;
        self.backfill_moments(g, clock)?;
        if let Some(rating) = g.own_rating {
            self.store.set_own_rating(&g.id, rating)?;
        }
        // Its moves may hold a find: look through all games again.
        self.store.set_json(SCANNED_KEY, &0)?;
        Ok(cards)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn an_old_games_rating_is_filled_in_once() {
        let mut c = Coach::in_memory(1).unwrap();
        let clock = Clock::new(1_700_000_000_000, 0);
        let g = GameDigest {
            id: "a".into(),
            site: "lichess".into(),
            side: "white".into(),
            time_control: Some("300".into()),
            plies: 60,
            ..GameDigest::default()
        };
        c.ingest_game(&g, clock).unwrap();
        assert!(c.strengths(clock).unwrap().is_empty());
        for rating in [1412, 1500] {
            c.backfill_game(&GameDigest { own_rating: Some(rating), ..g.clone() }, clock).unwrap();
        }
        let s = c.progress(clock).unwrap().strength;
        assert_eq!((s.len(), s[0].name.as_str(), s[0].rating), (1, "Lichess blitz", 1412.0));
    }

    fn fact(ep_before: f64, mistake: bool, phase: &str, clock: Option<i64>) -> FactRow {
        FactRow {
            ep_before,
            ep_loss: if mistake { 0.2 } else { 0.0 },
            class: if mistake { "mistake" } else { "good" }.into(),
            phase: phase.into(),
            clock_ms: clock,
            base_ms: clock.map(|_| 300_000),
        }
    }

    /// `n` moves at `ep_before`, one in `every` a mistake.
    fn moves(n: usize, ep_before: f64, every: usize, phase: &str) -> Vec<FactRow> {
        (0..n).map(|i| fact(ep_before, i % every == 0, phase, Some(120_000))).collect()
    }

    #[test]
    fn nothing_is_claimed_before_enough_moves() {
        let r = slip_report(&moves(299, 0.8, 2, "middlegame"));
        assert_eq!((r.moves, r.needed), (299, MIN_FACTS));
        assert!((r.mistake_rate - 0.5).abs() < 0.01);
        assert!(r.patterns.is_empty());
    }

    #[test]
    fn a_clear_difference_is_found_and_a_small_one_is_not() {
        // Winning: a mistake every 5 moves; otherwise every 20.
        let mut f = moves(200, 0.8, 5, "middlegame");
        f.extend(moves(400, 0.5, 20, "middlegame"));
        let r = slip_report(&f);
        let w = r.patterns.iter().find(|p| p.id == "winning").expect("winning");
        assert_eq!(w.moves, 200);
        assert!((w.rate - 0.2).abs() < 1e-9 && (w.other_rate - 0.05).abs() < 1e-9);
        assert_eq!(w.skill.as_deref(), Some("conversion"));
        assert!(r.patterns.iter().all(|p| p.id != "worse"), "no moves there");

        // Every 9 against every 10: not significant.
        let mut f = moves(200, 0.8, 9, "middlegame");
        f.extend(moves(400, 0.5, 10, "middlegame"));
        assert!(slip_report(&f).patterns.is_empty());
    }

    #[test]
    fn the_clock_counts_only_where_it_was_recorded() {
        // Low clock (20 s of 5 min): every 3rd move a mistake; 300 moves
        // with plenty of time, every 15th; 300 with no clock, all mistakes.
        let mut f: Vec<FactRow> = (0..90).map(|i| fact(0.5, i % 3 == 0, "middlegame", Some(20_000))).collect();
        f.extend((0..300).map(|i| fact(0.5, i % 15 == 0, "middlegame", Some(200_000))));
        f.extend((0..300).map(|_| fact(0.5, true, "middlegame", None)));
        let r = slip_report(&f);
        let low = r.patterns.iter().find(|p| p.id == "low_clock").expect("low clock");
        assert_eq!(low.moves, 90);
        assert!((low.other_rate - 20.0 / 300.0).abs() < 1e-9, "only moves with a clock are compared");
    }

    #[test]
    fn the_z_score_is_symmetric_and_zero_without_variance() {
        assert!((z_score(20, 100, 10, 100) + z_score(10, 100, 20, 100)).abs() < 1e-12);
        assert_eq!(z_score(0, 100, 0, 100), 0.0);
        // 30/100 against 10/100: z ≈ 3.54.
        assert!((z_score(30, 100, 10, 100) - 3.5355).abs() < 1e-3);
    }

    fn digest(id: &str, n: u32) -> GameDigest {
        GameDigest {
            id: id.into(),
            site: "test".into(),
            side: "white".into(),
            plies: n * 2,
            base_ms: Some(300_000),
            played_ms: Some(1_000 + i64::from(n)),
            moves: (0..n)
                .map(|i| MoveFact {
                    ply: 2 * i + 1,
                    fen: "8/8/8/8/8/8/8/K6k w - - 0 1".into(),
                    played: "a1a2".into(),
                    class: if i % 4 == 0 { "blunder" } else { "good" }.into(),
                    phase: "middlegame".into(),
                    ep_before: 0.5,
                    ep_loss: if i % 4 == 0 { 0.3 } else { 0.0 },
                    clock_ms: Some(100_000),
                    ..MoveFact::default()
                })
                .collect(),
            ..GameDigest::default()
        }
    }

    #[test]
    fn games_are_recorded_once_and_the_oldest_go_first() {
        let mut c = Coach::in_memory(7).unwrap();
        let clock = Clock { now_ms: 5_000, utc_offset_min: 0 };
        assert!(c.record_facts(&digest("a", 10), clock).unwrap());
        assert!(!c.record_facts(&digest("a", 10), clock).unwrap());
        assert_eq!(c.slips().unwrap().moves, 10);
        assert!((c.slips().unwrap().mistake_rate - 0.3).abs() < 1e-9);
        // At most 15 kept, by whole games: the newer one stays.
        assert!(c.store.add_facts("b", None, &digest("b", 12).moves, 9_000, 15).unwrap());
        assert_eq!(c.slips().unwrap().moves, 12);
    }

    #[test]
    fn mind_scores_are_kept_per_model_and_dropped_with_their_moves() {
        let mut c = Coach::in_memory(7).unwrap();
        let clock = Clock { now_ms: 5_000, utc_offset_min: 0 };
        c.record_facts(&digest("a", 3), clock).unwrap();
        let s = c.mind_samples("m1", 10).unwrap();
        assert_eq!(s.len(), 3);
        assert!(s.iter().all(|x| x.scores.is_none()));
        // 100 s left of 300 s is not short of time.
        assert!(!s[0].low_clock);
        c.add_mind_scores("m1", &[("a".into(), 1, vec![-0.5, -1.25], 2)]).unwrap();
        let s = c.mind_samples("m1", 10).unwrap();
        let scored: Vec<_> = s.iter().filter_map(|x| x.scores.clone()).collect();
        assert_eq!(scored, vec![(vec![-0.5, -1.25], 2)]);
        assert!(c.mind_samples("m2", 10).unwrap().iter().all(|x| x.scores.is_none()));
        // A newer game pushes game a out, and its scores with it.
        assert!(c.store.add_facts("b", None, &digest("b", 4).moves, 9_000, 4).unwrap());
        // Recorded again, game a comes back unscored.
        assert!(c.store.add_facts("a", None, &digest("a", 3).moves, 10_000, 100).unwrap());
        assert!(c.mind_samples("m1", 10).unwrap().iter().all(|x| x.scores.is_none()));
    }

    #[test]
    fn short_of_time_needs_a_known_clock() {
        assert_eq!(low_clock(None, Some(60_000)), None);
        assert_eq!(low_clock(Some(20_000), Some(60_000)), Some(true));
        assert_eq!(low_clock(Some(40_000), Some(600_000)), Some(true));
        assert_eq!(low_clock(Some(70_000), Some(600_000)), Some(false));
    }
}
