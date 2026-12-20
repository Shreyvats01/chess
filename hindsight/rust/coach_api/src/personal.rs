//! The personal models in use, kept in the coach's profile. Outside `api`,
//! so the bridge does not expose them: Dart sees only their reports.

use std::sync::atomic::Ordering;

use anyhow::Result;
use coach_core::store::MindSample;
use mind::{
    HumanModel, Query,
    fingerprint::{Fingerprint, Group, Phase},
    maia::MAX_BATCH,
    personal::{self, Case, Recent, SlipReport, Slips, Style, StyleReport},
};
use serde::{Deserialize, Serialize};
use shakmaty::{Chess, Move, uci::UciMove};

use crate::api::coach::with;
use crate::api::mind::{CANCEL, PROGRESS, phase, position};

/// Profile key of the personal models in use (only those that passed their
/// held-out test).
pub(crate) const PERSONAL_KEY: &str = "mind.personal";
/// The rival last studied (shown to Dart), and their style model in use.
pub(crate) const RIVAL_KEY: &str = "mind.rival";
pub(crate) const RIVAL_STYLE_KEY: &str = "mind.rival.style";

/// The personal models in use, for one network.
#[derive(Default, Serialize, Deserialize)]
pub(crate) struct Personal {
    pub model: String,
    pub style: Option<Style>,
    pub slips: Option<Slips>,
}

/// The personal models in use for `model`; none for another network's.
pub(crate) fn saved_personal(model: &str) -> Result<Personal> {
    let p: Option<Personal> = with(|c| c.profile(PERSONAL_KEY))?.and_then(|j| serde_json::from_str(&j).ok());
    Ok(p.filter(|p| p.model == model).unwrap_or_default())
}

/// The rating a sample is played at: short of time, its phase's, overall.
fn rating_for(f: &Fingerprint, phase: Phase, low_clock: bool) -> Option<u32> {
    let get = |g| f.get(g).and_then(|e| e.rating);
    let by_phase = match phase {
        Phase::Opening => Group::Opening,
        Phase::Middlegame => Group::Middlegame,
        Phase::Endgame => Group::Endgame,
    };
    low_clock.then(|| get(Group::LowClock)).flatten().or_else(|| get(by_phase)).or_else(|| get(Group::All))
}

/// A recorded move's position and move; `None` for a corrupt record.
pub(crate) fn parse_sample(s: &MindSample) -> Option<(Chess, Move)> {
    let p = position(&s.fen).ok()?;
    let m = s.played.parse::<UciMove>().ok()?.to_move(&p).ok()?;
    Some((p, m))
}

pub(crate) type Learned = (Option<(Style, StyleReport)>, Option<(Slips, SlipReport)>);

/// A recorded move, parsed.
pub(crate) struct Recorded {
    pub game: String,
    pub position: Chess,
    pub played: Move,
    pub phase: Phase,
    pub low_clock: bool,
    pub loss: f32,
    /// The two moves before it, read from the same game's previous record.
    pub recent: Recent,
}

/// The samples that parse, with the moves before each where the record
/// before it in the same game shows them.
pub(crate) fn recorded(samples: &[MindSample]) -> Vec<Recorded> {
    let mut out: Vec<Recorded> = samples
        .iter()
        .filter_map(|s| {
            let (position, played) = parse_sample(s)?;
            Some(Recorded {
                game: s.game.clone(),
                position,
                played,
                phase: phase(&s.phase),
                low_clock: s.low_clock,
                loss: s.loss,
                recent: Recent::default(),
            })
        })
        .collect();
    let links: Vec<(&str, &Chess, Move)> = out.iter().map(|r| (r.game.as_str(), &r.position, r.played)).collect();
    let recent = Recent::link(&links);
    for (r, h) in out.iter_mut().zip(recent) {
        r.recent = h;
    }
    out
}

/// The network's prediction for each recorded move at the rating the player
/// plays such moves at, then the style residual and slip model fitted on
/// them. Progress runs from `from` to 1.
pub(crate) fn learn_personal(maia: &dyn HumanModel, f: &Fingerprint, samples: &[Recorded], from: f32) -> Result<Learned> {
    let parsed: Vec<(usize, u32)> = samples
        .iter()
        .enumerate()
        .filter_map(|(i, s)| Some((i, rating_for(f, s.phase, s.low_clock)?)))
        .collect();
    let mut cases = Vec::with_capacity(parsed.len());
    for chunk in parsed.chunks(MAX_BATCH) {
        if CANCEL.load(Ordering::SeqCst) {
            return Err(mind::MindError::Cancelled.into());
        }
        let qs: Vec<Query<'_>> = chunk
            .iter()
            .map(|&(i, r)| Query { position: &samples[i].position, elo_self: r as f32, elo_oppo: r as f32 })
            .collect();
        for (&(i, _), prediction) in chunk.iter().zip(maia.predict(&qs)?) {
            let s = &samples[i];
            cases.push(Case {
                game: s.game.clone(),
                position: s.position.clone(),
                played: s.played,
                phase: s.phase,
                low_clock: s.low_clock,
                recent: s.recent,
                prediction,
                loss: s.loss,
            });
        }
        let done = cases.len() as f32 / parsed.len().max(1) as f32;
        PROGRESS.store(((from + (1.0 - from) * done) * 1000.0) as u32, Ordering::SeqCst);
    }
    Ok((personal::fit_style(&cases), personal::fit_slips(&cases)))
}

