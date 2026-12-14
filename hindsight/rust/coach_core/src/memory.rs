//! Spaced repetition with FSRS (the `fsrs` crate, the scheduler Anki uses).
//!
//! Cards are positions to remember: the player's own mistakes and puzzles
//! they failed. Each review gives a grade; FSRS turns the card's memory state
//! and the grade into the next interval. Once enough reviews are logged, the
//! optimiser fits the parameters to this player's forgetting curve.
//!
//! FSRS-6 (the version Anki ships): its defaults give sensible intervals
//! for cards seen again after long gaps, which is the common case here.

use fsrs::{ComputeParametersInput, ComputeParametersVersion, FSRS, FSRS6_DEFAULT_PARAMETERS, FSRSItem, FSRSReview, MemoryState};
use serde::{Deserialize, Serialize};

use crate::{Error, Result, util::DAY_MS};

/// Reviews needed before fitting personal parameters.
pub const MIN_REVIEWS_TO_OPTIMISE: usize = 400;
/// Share of cards the scheduler aims to have remembered when they come due.
pub const DEFAULT_RETENTION: f32 = 0.9;
/// Shortest wait after a failed review: the card comes back later today.
const MIN_INTERVAL_MS: i64 = 10 * 60 * 1000;
const MAX_INTERVAL_DAYS: f32 = 365.0;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum Grade {
    Again = 1,
    Hard = 2,
    Good = 3,
    Easy = 4,
}

impl Grade {
    pub fn from_u32(v: u32) -> Option<Grade> {
        match v {
            1 => Some(Grade::Again),
            2 => Some(Grade::Hard),
            3 => Some(Grade::Good),
            4 => Some(Grade::Easy),
            _ => None,
        }
    }

    /// The grade for a solving attempt: failed is Again; with hints or slow
    /// is Hard; quick and clean is Easy; otherwise Good. `target_ms` is
    /// roughly how long a confident solve takes for this card.
    pub fn for_attempt(success: bool, hints: u32, ms: u64, target_ms: u64) -> Grade {
        if !success {
            Grade::Again
        } else if hints > 0 || ms > target_ms * 2 {
            Grade::Hard
        } else if ms * 2 < target_ms {
            Grade::Easy
        } else {
            Grade::Good
        }
    }
}

/// A card's memory state as stored.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct CardMemory {
    pub stability: f32,
    pub difficulty: f32,
    pub stability_fast: f32,
}

impl From<MemoryState> for CardMemory {
    fn from(m: MemoryState) -> Self {
        Self { stability: m.stability, difficulty: m.difficulty, stability_fast: m.stability_fast }
    }
}

impl From<CardMemory> for MemoryState {
    fn from(m: CardMemory) -> Self {
        Self { stability: m.stability, difficulty: m.difficulty, stability_fast: m.stability_fast }
    }
}

/// The result of scheduling one review.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Scheduled {
    pub memory: CardMemory,
    pub due_ms: i64,
    pub interval_days: f32,
}

pub struct Memory {
    fsrs: FSRS,
    retention: f32,
    personal: bool,
}

fn fsrs_err(e: fsrs::FSRSError) -> Error {
    Error::Fsrs(format!("{e:?}"))
}

impl Memory {
    /// A scheduler with `params` (empty for the FSRS-6 defaults).
    pub fn new(params: &[f32], retention: f32) -> Result<Self> {
        let fsrs = if params.is_empty() {
            FSRS::new(&FSRS6_DEFAULT_PARAMETERS)
        } else {
            FSRS::new(params)
        }
        .map_err(fsrs_err)?;
        Ok(Self { fsrs, retention: retention.clamp(0.7, 0.97), personal: !params.is_empty() })
    }

    pub fn is_personal(&self) -> bool {
        self.personal
    }

    /// Schedules a review graded `grade` at `now_ms`, given the card's state
    /// and when it was last reviewed (both None for a new card).
    pub fn review(&self, state: Option<(CardMemory, i64)>, grade: Grade, now_ms: i64) -> Result<Scheduled> {
        let (memory, elapsed) = match state {
            Some((m, last_ms)) => (Some(m.into()), ((now_ms - last_ms).max(0) as f32) / DAY_MS as f32),
            None => (None, 0.0),
        };
        let next = self
            .fsrs
            .next_states_with_elapsed_days(memory, self.retention, elapsed)
            .map_err(fsrs_err)?;
        let item = match grade {
            Grade::Again => next.again,
            Grade::Hard => next.hard,
            Grade::Good => next.good,
            Grade::Easy => next.easy,
        };
        let days = item.interval.clamp(0.0, MAX_INTERVAL_DAYS);
        let wait = ((days * DAY_MS as f32) as i64).max(MIN_INTERVAL_MS);
        Ok(Scheduled { memory: item.memory.into(), due_ms: now_ms + wait, interval_days: days })
    }

    /// Chance the card is remembered now.
    pub fn retrievability(&self, memory: CardMemory, last_ms: i64, now_ms: i64) -> f32 {
        let days = ((now_ms - last_ms).max(0) as f32) / DAY_MS as f32;
        self.fsrs.current_retrievability(memory.into(), days)
    }
}

/// One logged review, as the optimiser needs it.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct LoggedReview {
    pub card: i64,
    pub at_ms: i64,
    pub grade: Grade,
}

/// Training items from a review log: for each card, every prefix of its
/// history that ends in a review made at least a day after the first.
fn training_items(log: &[LoggedReview]) -> (Vec<FSRSItem>, Vec<i64>) {
    let mut by_card: std::collections::BTreeMap<i64, Vec<LoggedReview>> = Default::default();
    for r in log {
        by_card.entry(r.card).or_default().push(*r);
    }
    let mut items = Vec::new();
    let mut ids = Vec::new();
    for (card, mut reviews) in by_card {
        reviews.sort_by_key(|r| r.at_ms);
        let mut seq: Vec<FSRSReview> = Vec::with_capacity(reviews.len());
        let mut prev: Option<i64> = None;
        for r in reviews {
            let delta_t = prev.map_or(0.0, |p| ((r.at_ms - p).max(0) as f32) / DAY_MS as f32);
            seq.push(FSRSReview { rating: r.grade as u32, delta_t });
            prev = Some(r.at_ms);
            if seq.len() >= 2 {
                items.push(FSRSItem { reviews: seq.clone() });
                ids.push(card);
            }
        }
    }
    (items, ids)
}

/// Fits FSRS parameters to the log. Errors with too little data.
pub fn optimise(log: &[LoggedReview]) -> Result<Vec<f32>> {
    if log.len() < MIN_REVIEWS_TO_OPTIMISE {
        return Err(Error::Fsrs("not enough reviews yet".into()));
    }
    let (train_set, _card_ids) = training_items(log);
    fsrs::compute_parameters(ComputeParametersInput {
        train_set,
        model_version: ComputeParametersVersion::Fsrs6,
        ..ComputeParametersInput::default()
    })
    .map_err(fsrs_err)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::util::Rng;

    #[test]
    fn grades_follow_attempts() {
        assert_eq!(Grade::for_attempt(false, 0, 1000, 30_000), Grade::Again);
        assert_eq!(Grade::for_attempt(true, 1, 1000, 30_000), Grade::Hard);
        assert_eq!(Grade::for_attempt(true, 0, 90_000, 30_000), Grade::Hard);
        assert_eq!(Grade::for_attempt(true, 0, 10_000, 30_000), Grade::Easy);
        assert_eq!(Grade::for_attempt(true, 0, 20_000, 30_000), Grade::Good);
    }

    #[test]
    fn intervals_grow_with_success_and_reset_on_failure() {
        let m = Memory::new(&[], DEFAULT_RETENTION).unwrap();
        let now = 1_700_000_000_000;
        let first = m.review(None, Grade::Good, now).unwrap();
        let again = m.review(None, Grade::Again, now).unwrap();
        let easy = m.review(None, Grade::Easy, now).unwrap();
        assert!(again.due_ms < first.due_ms && first.due_ms < easy.due_ms);
        assert!(again.due_ms - now >= MIN_INTERVAL_MS);

        let mut state = (first.memory, now);
        let mut t = first.due_ms;
        let mut last_interval = first.interval_days;
        for _ in 0..4 {
            let s = m.review(Some(state), Grade::Good, t).unwrap();
            assert!(s.interval_days > last_interval, "{} <= {last_interval}", s.interval_days);
            last_interval = s.interval_days;
            state = (s.memory, t);
            t = s.due_ms;
        }
        let lapse = m.review(Some(state), Grade::Again, t).unwrap();
        assert!(lapse.interval_days < last_interval / 4.0);
        let r = m.retrievability(state.0, state.1, state.1 + (last_interval * DAY_MS as f32) as i64);
        assert!((0.8..0.97).contains(&r), "{r}");
    }

    #[test]
    fn optimiser_fits_a_simulated_learner() {
        // A learner who forgets fast: recall halves about every two days.
        let mut rng = Rng::new(11);
        let mut log = Vec::new();
        for card in 0..120 {
            let mut t = 1_700_000_000_000i64 + card * 3_600_000;
            let mut stability = 2.0f64;
            log.push(LoggedReview { card, at_ms: t, grade: Grade::Good });
            for _ in 0..5 {
                let gap = rng.range_i64(1, 8);
                t += gap * DAY_MS;
                let recall = 0.5f64.powf(gap as f64 / stability);
                let grade = if rng.f64() < recall { Grade::Good } else { Grade::Again };
                stability = if grade == Grade::Good { stability * 1.6 } else { 1.5 };
                log.push(LoggedReview { card, at_ms: t, grade });
            }
        }
        assert!(optimise(&log[..100]).is_err());
        let params = optimise(&log).unwrap();
        assert!(!params.is_empty());
        let m = Memory::new(&params, DEFAULT_RETENTION).unwrap();
        assert!(m.is_personal());
        m.review(None, Grade::Good, 0).unwrap();
    }
}
