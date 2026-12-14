//! The Mind: Maia-3, loaded on request, and what it measures about the player.
//!
//! The model lives here, apart from the coach. The coach is locked only to
//! read the recorded moves and to store results, never during forward
//! passes, which take from milliseconds (one move) to minutes (a fingerprint).

use std::{
    path::Path,
    sync::{
        Arc, Mutex, MutexGuard,
        atomic::{AtomicBool, AtomicU32, Ordering},
    },
    time::Instant,
};

use anyhow::{Result, anyhow, bail};
use flutter_rust_bridge::frb;
use mind::{
    HumanModel, Maia, Query,
    fingerprint::{self, ANCHORS, Fingerprint, Group, Phase, Scored, Scores},
    tiers::{self, Tier},
};
use serde::{Deserialize, Serialize};
use shakmaty::{CastlingMode, Chess, Move, Position, fen::Fen, uci::UciMove};

use super::coach::{GENERATION, with};

static MIND: Mutex<Option<Arc<Maia>>> = Mutex::new(None);
/// One long job (a fingerprint) at a time.
static BUSY: AtomicBool = AtomicBool::new(false);
static PROGRESS: AtomicU32 = AtomicU32::new(0);
static CANCEL: AtomicBool = AtomicBool::new(false);

const FINGERPRINT_KEY: &str = "mind.fingerprint";
const HISTORY_KEY: &str = "mind.fingerprint.history";
/// Points kept in the fingerprint's history (about two years of weekly fits).
const HISTORY: usize = 104;

fn mind() -> MutexGuard<'static, Option<Arc<Maia>>> {
    MIND.lock().unwrap_or_else(|e| e.into_inner())
}

fn loaded() -> Result<Arc<Maia>> {
    mind().clone().ok_or_else(|| anyhow!("The coach brain is not loaded"))
}

/// A published model file the app accepts.
pub struct MindTier {
    pub id: String,
    pub name: String,
    pub file: String,
    pub bytes: u64,
    pub params: u32,
    pub sha256: String,
}

impl From<&Tier> for MindTier {
    fn from(t: &Tier) -> Self {
        MindTier {
            id: t.id.into(),
            name: t.name.into(),
            file: t.file.into(),
            bytes: t.bytes,
            params: t.params,
            sha256: t.sha256.into(),
        }
    }
}

pub fn mind_tiers() -> Vec<MindTier> {
    tiers::TIERS.iter().map(MindTier::from).collect()
}

/// Which model the file is, by size and SHA-256; an error for any other file.
pub fn mind_identify(path: String) -> Result<MindTier> {
    Ok(tiers::identify(Path::new(&path))?.into())
}

/// Checks and loads the model file, replacing any loaded one. `threads` is
/// how many threads a forward pass may use.
pub fn mind_load(path: String, threads: u32) -> Result<MindTier> {
    let path = Path::new(&path);
    let tier = tiers::identify(path)?;
    let maia = Maia::load(path, tier, threads.clamp(1, 4) as usize)?;
    *mind() = Some(Arc::new(maia));
    Ok(tier.into())
}

/// Frees the model's memory (it is reloaded on the next use).
pub fn mind_unload() {
    *mind() = None;
}

pub fn mind_loaded() -> Option<MindTier> {
    mind().as_ref().map(|m| m.tier().into())
}

pub struct MindMove {
    pub uci: String,
    pub prob: f32,
}

/// What a player of `elo_self` facing `elo_oppo` plays here: the `top` most
/// likely legal moves, and their win, draw and loss chances.
pub struct MindPrediction {
    pub moves: Vec<MindMove>,
    pub win: f32,
    pub draw: f32,
    pub loss: f32,
}

fn position(fen: &str) -> Result<Chess> {
    Ok(fen.parse::<Fen>()?.into_position(CastlingMode::Standard)?)
}

fn uci(m: Move) -> String {
    m.to_uci(CastlingMode::Standard).to_string()
}

pub fn mind_predict(fen: String, elo_self: u32, elo_oppo: u32, top: u32) -> Result<MindPrediction> {
    let maia = loaded()?;
    let pos = position(&fen)?;
    let q = Query { position: &pos, elo_self: elo_self as f32, elo_oppo: elo_oppo as f32 };
    let p = maia.predict(&[q])?.pop().ok_or_else(|| anyhow!("no prediction"))?;
    Ok(MindPrediction {
        moves: p.moves.iter().take(top as usize).map(|&(m, prob)| MindMove { uci: uci(m), prob }).collect(),
        win: p.value.win,
        draw: p.value.draw,
        loss: p.value.loss,
    })
}

/// Median time of one position, and per position in batches of eight, on
/// this device. Used to suggest the Light model on slow phones.
pub struct MindBench {
    pub single_ms: f64,
    pub batch_ms: f64,
}

pub fn mind_bench(runs: u32) -> Result<MindBench> {
    let maia = loaded()?;
    let mut pos = Chess::default();
    let mut positions = vec![pos.clone()];
    for m in ["e2e4", "e7e5", "g1f3", "b8c6", "f1b5", "a7a6", "b5a4", "g8f6"] {
        let m = m.parse::<UciMove>()?.to_move(&pos)?;
        pos.play_unchecked(m);
        positions.push(pos.clone());
    }
    let q = |i: usize| Query { position: &positions[i % positions.len()], elo_self: 1500.0, elo_oppo: 1500.0 };
    maia.predict(&[q(0)])?;
    let (mut single, mut batch) = (Vec::new(), Vec::new());
    for i in 0..runs.max(3) as usize {
        let t = Instant::now();
        maia.predict(&[q(i)])?;
        single.push(t.elapsed().as_secs_f64() * 1e3);
        let qs: Vec<Query<'_>> = (0..8).map(|k| q(i + k)).collect();
        let t = Instant::now();
        maia.predict(&qs)?;
        batch.push(t.elapsed().as_secs_f64() * 1e3 / 8.0);
    }
    let median = |v: &mut Vec<f64>| {
        v.sort_by(f64::total_cmp);
        v[v.len() / 2]
    };
    Ok(MindBench { single_ms: median(&mut single), batch_ms: median(&mut batch) })
}

/// The rating that best explains the player's moves in one group.
#[derive(Clone, Serialize, Deserialize)]
pub struct MindEstimate {
    /// all, opening, middlegame, endgame or low_clock.
    pub group: String,
    pub moves: u32,
    pub rating: Option<u32>,
    /// 95% interval. An end at 600 or 2600 means "or beyond".
    pub low: Option<u32>,
    pub high: Option<u32>,
    /// Share of the moves that were the network's first choice at that rating.
    pub top1: f32,
}

#[derive(Clone, Serialize, Deserialize)]
pub struct MindPoint {
    pub at_ms: i64,
    pub model: String,
    pub rating: u32,
}

#[derive(Clone, Serialize, Deserialize)]
pub struct MindFingerprint {
    pub model: String,
    pub at_ms: i64,
    pub moves: u32,
    /// Moves the network scored in this fit; the rest were scored before.
    pub scored_now: u32,
    /// Fewer moves than this in a group, and it makes no claim.
    pub min_moves: u32,
    pub lowest: u32,
    pub highest: u32,
    pub groups: Vec<MindEstimate>,
    /// Overall rating at each earlier fit, oldest first, this one last.
    pub history: Vec<MindPoint>,
}

fn group_name(g: Group) -> &'static str {
    match g {
        Group::All => "all",
        Group::Opening => "opening",
        Group::Middlegame => "middlegame",
        Group::Endgame => "endgame",
        Group::LowClock => "low_clock",
    }
}

fn phase(s: &str) -> Phase {
    match s {
        "opening" => Phase::Opening,
        "endgame" => Phase::Endgame,
        _ => Phase::Middlegame,
    }
}

/// Clears the busy flag when a fit ends, however it ends.
#[frb(ignore)]
struct Busy;
impl Drop for Busy {
    fn drop(&mut self) {
        BUSY.store(false, Ordering::SeqCst);
    }
}

/// Measures the fingerprint of the newest `limit` recorded moves. Moves the
/// loaded model has scored before are not scored again, so a weekly refit
/// only pays for new games. Progress: [`mind_progress`]; cancel: [`mind_cancel`].
pub fn mind_fingerprint(limit: u32, now_ms: i64) -> Result<MindFingerprint> {
    if BUSY.swap(true, Ordering::SeqCst) {
        bail!("The coach brain is already measuring");
    }
    let _busy = Busy;
    CANCEL.store(false, Ordering::SeqCst);
    PROGRESS.store(0, Ordering::SeqCst);
    let maia = loaded()?;
    let model = maia.tier().id;
    let generation = GENERATION.load(Ordering::SeqCst);
    let samples = with(|c| c.mind_samples(model, limit as usize))?;
    let mut rows: Vec<Option<Scored>> = Vec::with_capacity(samples.len());
    let mut todo: Vec<(usize, Chess, Move)> = Vec::new();
    for (i, s) in samples.iter().enumerate() {
        match &s.scores {
            Some((ll, hits)) if ll.len() == ANCHORS.len() => {
                let mut scores = Scores { ll: [0.0; ANCHORS.len()], hits: *hits as u16 };
                scores.ll.copy_from_slice(ll);
                rows.push(Some(Scored { scores, phase: phase(&s.phase), low_clock: s.low_clock }));
            }
            _ => {
                rows.push(None);
                // A move that does not parse (a corrupt record) is left out.
                let parsed = position(&s.fen).ok().and_then(|p| {
                    let m = s.played.parse::<UciMove>().ok()?.to_move(&p).ok()?;
                    Some((p, m))
                });
                if let Some((p, m)) = parsed {
                    todo.push((i, p, m));
                }
            }
        }
    }
    let moves: Vec<(&Chess, Move)> = todo.iter().map(|(_, p, m)| (p, *m)).collect();
    let scores = fingerprint::score(maia.as_ref(), &moves, &mut |f| {
        PROGRESS.store((f * 1000.0) as u32, Ordering::SeqCst);
        !CANCEL.load(Ordering::SeqCst)
    })?;
    if GENERATION.load(Ordering::SeqCst) != generation {
        bail!("The coach was reopened while measuring");
    }
    let mut keep = Vec::with_capacity(scores.len());
    for ((i, _, _), sc) in todo.iter().zip(scores) {
        let s = &samples[*i];
        keep.push((s.game.clone(), s.ply, sc.ll.to_vec(), u32::from(sc.hits)));
        rows[*i] = Some(Scored { scores: sc, phase: phase(&s.phase), low_clock: s.low_clock });
    }
    let rows: Vec<Scored> = rows.into_iter().flatten().collect();
    let f: Fingerprint = fingerprint::summarise(model, &rows);
    let groups: Vec<MindEstimate> = f
        .groups
        .iter()
        .map(|e| MindEstimate {
            group: group_name(e.group).into(),
            moves: e.moves,
            rating: e.rating,
            low: e.low,
            high: e.high,
            top1: e.top1,
        })
        .collect();
    let overall = f.get(Group::All).and_then(|e| e.rating);
    let scored_now = keep.len() as u32;
    let result = with(|c| {
        c.add_mind_scores(model, &keep)?;
        let mut history: Vec<MindPoint> = c
            .profile(HISTORY_KEY)?
            .and_then(|j| serde_json::from_str(&j).ok())
            .unwrap_or_default();
        if let Some(rating) = overall {
            // Several fits in one day count once: the latest.
            if history.last().is_some_and(|p| now_ms - p.at_ms < 86_400_000 && p.model == model) {
                history.pop();
            }
            history.push(MindPoint { at_ms: now_ms, model: model.into(), rating });
            let excess = history.len().saturating_sub(HISTORY);
            history.drain(..excess);
            c.set_profile(HISTORY_KEY, &serde_json::to_string(&history).unwrap_or_default())?;
        }
        let fp = MindFingerprint {
            model: model.into(),
            at_ms: now_ms,
            moves: f.moves,
            scored_now,
            min_moves: fingerprint::MIN_MOVES as u32,
            lowest: ANCHORS[0],
            highest: ANCHORS[ANCHORS.len() - 1],
            groups,
            history,
        };
        c.set_profile(FINGERPRINT_KEY, &serde_json::to_string(&fp).unwrap_or_default())?;
        Ok(fp)
    })?;
    PROGRESS.store(1000, Ordering::SeqCst);
    Ok(result)
}

/// The last fingerprint measured, if any.
pub fn mind_saved_fingerprint() -> Result<Option<MindFingerprint>> {
    let json = with(|c| c.profile(FINGERPRINT_KEY))?;
    Ok(json.and_then(|j| serde_json::from_str(&j).ok()))
}

/// Progress of the running fingerprint, 0 to 1.
pub fn mind_progress() -> f32 {
    PROGRESS.load(Ordering::SeqCst) as f32 / 1000.0
}

/// Asks the running fingerprint to stop; it ends with "cancelled".
pub fn mind_cancel() {
    CANCEL.store(true, Ordering::SeqCst);
}
