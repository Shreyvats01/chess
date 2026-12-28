//! Your rating fingerprint: the rating at which the network best explains the
//! moves you actually played, overall, by phase of the game and with little
//! time left. "You play openings like 1650 and endgames like 1300."
//!
//! Forward passes only: for each of your recent moves, the network is asked
//! how likely that move is at each of nine anchor ratings, and the rating
//! with the highest total log-likelihood wins (interpolated between anchors).
//! The interval is where the log-likelihood stays within 1.92 × 2 of the
//! best: the 95% profile-likelihood bound, doubled because moves from the
//! same game are not independent. Maia-3 conditions on rating as an input,
//! so one network serves every anchor (Monroe et al., 2026); its concept
//! knowledge is flat across ratings, so a lower fit means the same knowledge
//! used differently, not missing knowledge (Jiao et al., 2026).

use serde::{Deserialize, Serialize};
use shakmaty::{Chess, Move};

use crate::{HumanModel, MindError, Query, Result};

pub const ANCHORS: [u32; 9] = [600, 850, 1100, 1350, 1600, 1850, 2100, 2350, 2600];
/// Fewer moves than this in a group, and the group makes no claim.
pub const MIN_MOVES: usize = 40;
/// Probability floor, so one move the network finds absurd cannot outweigh
/// dozens it explains.
const FLOOR: f64 = 1e-4;
/// Log-likelihood drop that bounds the 95% interval, doubled for the
/// correlation between moves of one game.
const DROP: f64 = 1.92 * 2.0;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum Phase {
    Opening,
    Middlegame,
    Endgame,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Group {
    All,
    Opening,
    Middlegame,
    Endgame,
    LowClock,
}

pub const GROUPS: [Group; 5] = [Group::All, Group::Opening, Group::Middlegame, Group::Endgame, Group::LowClock];

#[derive(Debug, Clone)]
pub struct Sample {
    pub position: Chess,
    pub played: Move,
    pub phase: Phase,
    /// Under the time-pressure threshold of the coach's move record
    /// (`coach_core::coach::facts`); false when the clock is unknown.
    pub low_clock: bool,
}

impl Scored {
    fn is_in(&self, g: Group) -> bool {
        match g {
            Group::All => true,
            Group::Opening => self.phase == Phase::Opening,
            Group::Middlegame => self.phase == Phase::Middlegame,
            Group::Endgame => self.phase == Phase::Endgame,
            Group::LowClock => self.low_clock,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Estimate {
    pub group: Group,
    pub moves: u32,
    /// Best-fitting rating, to the nearest 25; `None` below [`MIN_MOVES`].
    pub rating: Option<u32>,
    /// 95% interval; an end at the first or last anchor means "or beyond".
    pub low: Option<u32>,
    pub high: Option<u32>,
    /// Share of the moves that were the network's first choice at `rating`'s
    /// nearest anchor.
    pub top1: f32,
    /// Mean log-likelihood per move at each anchor.
    pub loglik: Vec<f32>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Fingerprint {
    /// The model tier it was measured with; a different tier means measuring again.
    pub model: String,
    pub moves: u32,
    pub groups: Vec<Estimate>,
}

impl Fingerprint {
    pub fn get(&self, g: Group) -> Option<&Estimate> {
        self.groups.iter().find(|e| e.group == g)
    }
}

/// How likely one move was at each anchor: the slow part of a fit, worth
/// keeping, since a move's scores never change for a given model.
#[derive(Debug, Clone, PartialEq)]
pub struct Scores {
    /// Log-probability of the move at each anchor (floored at 1e-4).
    pub ll: [f32; ANCHORS.len()],
    /// Bit k set when the move was the network's first choice at anchor k.
    pub hits: u16,
}

/// A scored move and the groups it belongs to.
#[derive(Debug, Clone)]
pub struct Scored {
    pub scores: Scores,
    pub phase: Phase,
    pub low_clock: bool,
}

/// Scores each `(position, played move)` at every anchor. `progress` gets the
/// fraction done after each batch and returns false to cancel.
pub fn score(
    model: &dyn HumanModel,
    moves: &[(&Chess, Move)],
    progress: &mut dyn FnMut(f32) -> bool,
) -> Result<Vec<Scores>> {
    let a = ANCHORS.len();
    let mut out = vec![Scores { ll: [0.0; ANCHORS.len()], hits: 0 }; moves.len()];
    let jobs: Vec<(usize, usize)> = (0..moves.len()).flat_map(|s| (0..a).map(move |k| (s, k))).collect();
    let chunk = crate::maia::MAX_BATCH * 2;
    for (done, part) in jobs.chunks(chunk).enumerate() {
        let queries: Vec<Query<'_>> = part
            .iter()
            .map(|&(s, k)| Query { position: moves[s].0, elo_self: ANCHORS[k] as f32, elo_oppo: ANCHORS[k] as f32 })
            .collect();
        let preds = model.predict(&queries)?;
        for (&(s, k), p) in part.iter().zip(&preds) {
            let played = moves[s].1;
            out[s].ll[k] = f64::from(p.prob(played)).max(FLOOR).ln() as f32;
            if p.moves.first().is_some_and(|(m, _)| *m == played) {
                out[s].hits |= 1 << k;
            }
        }
        if !progress(((done + 1) * chunk).min(jobs.len()) as f32 / jobs.len().max(1) as f32) {
            return Err(MindError::Cancelled);
        }
    }
    Ok(out)
}

/// The fingerprint of scored moves, per group.
pub fn summarise(model_id: &str, rows: &[Scored]) -> Fingerprint {
    let groups = GROUPS
        .iter()
        .map(|&g| {
            let members: Vec<&Scores> = rows.iter().filter(|r| r.is_in(g)).map(|r| &r.scores).collect();
            estimate(g, &members)
        })
        .collect();
    Fingerprint { model: model_id.to_string(), moves: rows.len() as u32, groups }
}

/// Scores and summarises in one go (the offline tool and tests).
pub fn fit(
    model: &dyn HumanModel,
    model_id: &str,
    samples: &[Sample],
    progress: &mut dyn FnMut(f32) -> bool,
) -> Result<Fingerprint> {
    let moves: Vec<(&Chess, Move)> = samples.iter().map(|s| (&s.position, s.played)).collect();
    let scores = score(model, &moves, progress)?;
    let rows: Vec<Scored> = scores
        .into_iter()
        .zip(samples)
        .map(|(scores, s)| Scored { scores, phase: s.phase, low_clock: s.low_clock })
        .collect();
    Ok(summarise(model_id, &rows))
}

fn estimate(group: Group, members: &[&Scores]) -> Estimate {
    let a = ANCHORS.len();
    let n = members.len();
    let total: Vec<f64> = (0..a).map(|k| members.iter().map(|s| f64::from(s.ll[k])).sum()).collect();
    let loglik = total.iter().map(|t| if n == 0 { 0.0 } else { (t / n as f64) as f32 }).collect();
    if n < MIN_MOVES {
        return Estimate { group, moves: n as u32, rating: None, low: None, high: None, top1: 0.0, loglik };
    }
    let best = (0..a).max_by(|&i, &j| total[i].total_cmp(&total[j])).unwrap_or(0);
    let step = f64::from(ANCHORS[1] - ANCHORS[0]);
    let mut rating = f64::from(ANCHORS[best]);
    if best > 0 && best + 1 < a {
        // Vertex of the parabola through the best anchor and its neighbours.
        let (l, c, r) = (total[best - 1], total[best], total[best + 1]);
        let curve = l - 2.0 * c + r;
        if curve < 0.0 {
            rating += (step * (l - r) / (2.0 * curve)).clamp(-step / 2.0, step / 2.0);
        }
    }
    let threshold = total[best] - DROP;
    let edge = |range: &mut dyn Iterator<Item = usize>| -> u32 {
        let mut prev = best;
        for k in range {
            if total[k] < threshold {
                // Linear interpolation between the last anchor inside and the first outside.
                let t = (total[prev] - threshold) / (total[prev] - total[k]);
                let x = f64::from(ANCHORS[prev]) + t * (f64::from(ANCHORS[k]) - f64::from(ANCHORS[prev]));
                return round25(x);
            }
            prev = k;
        }
        ANCHORS[prev]
    };
    let low = edge(&mut (0..best).rev());
    let high = edge(&mut (best + 1..a));
    let top1 = members.iter().filter(|s| s.hits & (1 << best) != 0).count() as f32 / n as f32;
    let rating = round25(rating);
    Estimate {
        group,
        moves: n as u32,
        rating: Some(rating),
        low: Some(low.min(rating)),
        high: Some(high.max(rating)),
        top1,
        loglik,
    }
}

fn round25(x: f64) -> u32 {
    ((x / 25.0).round() * 25.0).max(0.0) as u32
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{Prediction, Wdl};
    use shakmaty::{CastlingMode, Position, fen::Fen};

    #[test]
    fn scores_round_trip_through_summarise() {
        let s = samples(60, 0.5, Phase::Endgame);
        let moves: Vec<(&Chess, Move)> = s.iter().map(|x| (&x.position, x.played)).collect();
        let scores = score(&Fake, &moves, &mut |_| true).unwrap();
        assert_eq!(scores.len(), 60);
        // The good move is the fake network's first choice at every anchor.
        assert_eq!(scores[0].hits, (1 << ANCHORS.len()) - 1);
        assert_eq!(scores[59].hits, 0);
        let rows: Vec<Scored> =
            scores.into_iter().map(|scores| Scored { scores, phase: Phase::Endgame, low_clock: true }).collect();
        let f = summarise("fake", &rows);
        assert_eq!(f.get(Group::LowClock).unwrap().rating, f.get(Group::Endgame).unwrap().rating);
        assert_eq!(f.get(Group::Endgame).unwrap().top1, 0.5);
    }

    /// A player model where the first legal move is "the good one" and is
    /// found with probability 0.2 + 0.6 × (rating − 600) / 2000.
    struct Fake;
    fn p_good(elo: f32) -> f32 {
        0.2 + 0.6 * ((elo - 600.0) / 2000.0).clamp(0.0, 1.0)
    }
    impl HumanModel for Fake {
        fn predict(&self, batch: &[Query<'_>]) -> Result<Vec<Prediction>> {
            Ok(batch
                .iter()
                .map(|q| {
                    let legal = q.position.legal_moves();
                    let g = p_good(q.elo_self);
                    let rest = (1.0 - g) / (legal.len() - 1) as f32;
                    let moves = legal.iter().enumerate().map(|(i, m)| (*m, if i == 0 { g } else { rest })).collect();
                    Prediction { moves, value: Wdl { win: 0.4, draw: 0.2, loss: 0.4 }, code: Vec::new() }
                })
                .collect())
        }
    }

    fn samples(n: usize, good_share: f32, phase: Phase) -> Vec<Sample> {
        let pos: Chess = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"
            .parse::<Fen>()
            .unwrap()
            .into_position(CastlingMode::Standard)
            .unwrap();
        let legal = pos.legal_moves();
        (0..n)
            .map(|i| {
                let good = (i as f32) < good_share * n as f32;
                Sample {
                    position: pos.clone(),
                    played: legal[if good { 0 } else { 1 + i % 5 }],
                    phase,
                    low_clock: false,
                }
            })
            .collect()
    }

    #[test]
    fn recovers_the_rating_a_player_plays_at() {
        // A player who finds the good move half the time plays like 1600.
        let mut s = samples(200, p_good(1600.0), Phase::Middlegame);
        // and endgames like 1100.
        s.extend(samples(120, p_good(1100.0), Phase::Endgame));
        let mut calls = 0;
        let f = fit(&Fake, "fake", &s, &mut |_| {
            calls += 1;
            true
        })
        .unwrap();
        assert!(calls > 0);
        let mid = f.get(Group::Middlegame).unwrap();
        let end = f.get(Group::Endgame).unwrap();
        assert!(mid.rating.unwrap().abs_diff(1600) <= 75, "{mid:?}");
        assert!(end.rating.unwrap().abs_diff(1100) <= 75, "{end:?}");
        assert!(mid.low.unwrap() < 1600 && mid.high.unwrap() > 1600, "{mid:?}");
        let all = f.get(Group::All).unwrap();
        assert!(all.rating.unwrap() > 1100 && all.rating.unwrap() < 1600);
        // Too few moves: no claim.
        let open = f.get(Group::Opening).unwrap();
        assert_eq!((open.moves, open.rating), (0, None));
        assert_eq!(f.get(Group::LowClock).unwrap().rating, None);
    }

    #[test]
    fn more_moves_narrow_the_interval() {
        let width = |n| {
            let f = fit(&Fake, "fake", &samples(n, p_good(1600.0), Phase::Opening), &mut |_| true).unwrap();
            let e = f.get(Group::Opening).unwrap().clone();
            e.high.unwrap() - e.low.unwrap()
        };
        assert!(width(400) < width(60));
    }

    #[test]
    fn can_be_cancelled() {
        let r = fit(&Fake, "fake", &samples(100, 0.5, Phase::Opening), &mut |_| false);
        assert!(matches!(r, Err(MindError::Cancelled)));
    }
}
