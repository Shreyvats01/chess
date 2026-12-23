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
    maia::{CODE_NODE, MAX_BATCH},
    personal::{self, Recent, SlipReport, StyleReport},
    tiers::{self, Tier},
};
use serde::{Deserialize, Serialize};
use coach_core::{
    coach::Lookalike,
    recall::Code,
    store::{MindReading, MindSample},
};
use shakmaty::{CastlingMode, Chess, Move, Position, fen::Fen, uci::UciMove};

use super::coach::{Clock, GENERATION, with};
use crate::release;
use crate::personal::{PERSONAL_KEY, Personal, RIVAL_KEY, RIVAL_STYLE_KEY, Recorded, learn_personal, parse_sample, recorded, saved_personal};

static MIND: Mutex<Option<Arc<Maia>>> = Mutex::new(None);
/// One long job (a fingerprint) at a time.
static BUSY: AtomicBool = AtomicBool::new(false);
pub(crate) static PROGRESS: AtomicU32 = AtomicU32::new(0);
pub(crate) static CANCEL: AtomicBool = AtomicBool::new(false);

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
    let maia = Maia::load_with_code(path, tier, threads.clamp(1, 4) as usize, CODE_NODE)?;
    *mind() = Some(Arc::new(maia));
    release::unused_memory();
    Ok(tier.into())
}

/// Frees the model's memory (it is reloaded on the next use).
pub fn mind_unload() {
    if mind().take().is_some() {
        release::unused_memory();
    }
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

pub(crate) fn position(fen: &str) -> Result<Chess> {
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
    /// How your style residual and slip model did on your newest games;
    /// `None` with too few moves.
    #[serde(default)]
    pub style: Option<MindStyle>,
    #[serde(default)]
    pub slips: Option<MindSlips>,
}

/// A named factor and its size: a change in log-odds (style) or an odds
/// ratio (slips).
#[derive(Clone, Serialize, Deserialize)]
pub struct MindFactor {
    pub name: String,
    pub size: f32,
}

/// Your style residual on held-out games: mean log-likelihood of your moves
/// and the share picked first, by the network alone and with your residual.
#[derive(Clone, Serialize, Deserialize)]
pub struct MindStyle {
    pub train: u32,
    pub test: u32,
    pub base_ll: f32,
    pub ll: f32,
    pub base_top1: f32,
    pub top1: f32,
    /// In use for your Shadow.
    pub active: bool,
    pub traits: Vec<MindFactor>,
    /// Experiment E1, on held-out moves made short of time (0 when too few).
    pub clock_moves: u32,
    pub clock_without_ll: f32,
    pub clock_with_ll: f32,
    /// The same for the history terms, on held-out moves whose previous
    /// moves are known.
    #[serde(default)]
    pub history_moves: u32,
    #[serde(default)]
    pub history_without_ll: f32,
    #[serde(default)]
    pub history_with_ll: f32,
}

impl From<&StyleReport> for MindStyle {
    fn from(r: &StyleReport) -> Self {
        MindStyle {
            train: r.train,
            test: r.test,
            base_ll: r.base_ll,
            ll: r.ll,
            base_top1: r.base_top1,
            top1: r.top1,
            active: r.active,
            traits: r.traits.iter().map(|(n, w)| MindFactor { name: n.clone(), size: *w }).collect(),
            clock_moves: r.clock.as_ref().map_or(0, |c| c.moves),
            clock_without_ll: r.clock.as_ref().map_or(0.0, |c| c.without_ll),
            clock_with_ll: r.clock.as_ref().map_or(0.0, |c| c.with_ll),
            history_moves: r.history.as_ref().map_or(0, |c| c.moves),
            history_without_ll: r.history.as_ref().map_or(0.0, |c| c.without_ll),
            history_with_ll: r.history.as_ref().map_or(0.0, |c| c.with_ll),
        }
    }
}

/// Your slip model on held-out games.
#[derive(Clone, Serialize, Deserialize)]
pub struct MindSlips {
    pub train: u32,
    pub test: u32,
    pub test_slips: u32,
    pub auc: f32,
    pub ece: f32,
    pub log_loss: f32,
    pub base_log_loss: f32,
    /// In use for warnings and the Nemesis.
    pub active: bool,
    /// Clear factors, all else equal: odds ratio for one standard deviation.
    pub factors: Vec<MindFactor>,
}

impl From<&SlipReport> for MindSlips {
    fn from(r: &SlipReport) -> Self {
        MindSlips {
            train: r.train,
            test: r.test,
            test_slips: r.test_slips,
            auc: r.auc,
            ece: r.ece,
            log_loss: r.log_loss,
            base_log_loss: r.base_log_loss,
            active: r.active,
            factors: r.factors.iter().map(|(n, w)| MindFactor { name: n.clone(), size: *w }).collect(),
        }
    }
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

pub(crate) fn phase(s: &str) -> Phase {
    match s {
        "opening" => Phase::Opening,
        "endgame" => Phase::Endgame,
        _ => Phase::Middlegame,
    }
}

fn estimates(f: &Fingerprint) -> Vec<MindEstimate> {
    f.groups
        .iter()
        .map(|e| MindEstimate {
            group: group_name(e.group).into(),
            moves: e.moves,
            rating: e.rating,
            low: e.low,
            high: e.high,
            top1: e.top1,
        })
        .collect()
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
                if let Some((p, m)) = parse_sample(s) {
                    todo.push((i, p, m));
                }
            }
        }
    }
    let moves: Vec<(&Chess, Move)> = todo.iter().map(|(_, p, m)| (p, *m)).collect();
    // Progress: nine passes per new move to score, then one per move to
    // learn the personal models.
    let learn = if samples.len() >= personal::MIN_MOVES { samples.len() } else { 0 };
    let first = (todo.len() * ANCHORS.len()) as f32 / (todo.len() * ANCHORS.len() + learn).max(1) as f32;
    let scores = fingerprint::score(maia.as_ref(), &moves, &mut |f| {
        PROGRESS.store((f * first * 1000.0) as u32, Ordering::SeqCst);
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
    let groups = estimates(&f);
    let overall = f.get(Group::All).and_then(|e| e.rating);
    let scored_now = keep.len() as u32;
    let (style, slips) =
        if learn > 0 { learn_personal(maia.as_ref(), &f, &recorded(&samples), first)? } else { (None, None) };
    if GENERATION.load(Ordering::SeqCst) != generation {
        bail!("The coach was reopened while measuring");
    }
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
            style: style.as_ref().map(|(_, r)| r.into()),
            slips: slips.as_ref().map(|(_, r)| r.into()),
        };
        let kept = Personal {
            model: model.into(),
            style: style.filter(|(_, r)| r.active).map(|(m, _)| m),
            slips: slips.filter(|(_, r)| r.active).map(|(m, _)| m),
        };
        c.set_profile(PERSONAL_KEY, &serde_json::to_string(&kept).unwrap_or_default())?;
        c.set_profile(FINGERPRINT_KEY, &serde_json::to_string(&fp).unwrap_or_default())?;
        Ok(fp)
    })?;
    PROGRESS.store(1000, Ordering::SeqCst);
    Ok(result)
}

/// Like [`mind_predict`], reweighted towards how the player plays (their
/// style residual) when one is in use for the loaded network. `low_clock`:
/// the player is short of time. `last_moves`: the game's moves so far in
/// standard UCI (only the last two are read).
pub fn mind_predict_as_you(
    fen: String,
    elo_self: u32,
    elo_oppo: u32,
    low_clock: bool,
    last_moves: Vec<String>,
    top: u32,
) -> Result<MindPrediction> {
    let maia = loaded()?;
    let pos = position(&fen)?;
    let q = Query { position: &pos, elo_self: elo_self as f32, elo_oppo: elo_oppo as f32 };
    let mut p = maia.predict(&[q])?.pop().ok_or_else(|| anyhow!("no prediction"))?;
    if let Some(style) = saved_personal(maia.tier().id)?.style {
        style.apply(&pos, low_clock, &Recent::from_uci(&last_moves), &mut p.moves);
    }
    let top = if top == 0 { p.moves.len() } else { top as usize };
    Ok(MindPrediction {
        moves: p.moves.iter().take(top).map(|&(m, prob)| MindMove { uci: uci(m), prob }).collect(),
        win: p.value.win,
        draw: p.value.draw,
        loss: p.value.loss,
    })
}

/// What a position holds for the player to move in it: their chance of a
/// slip (from their slip model) and their expected score with best play
/// (the network at its strongest).
pub struct MindTrap {
    pub slip: f32,
    pub sound: f32,
}

/// [`MindTrap`] for each position (FEN, phase: opening, middlegame or
/// endgame), the player rated `elo` and short of time or not. `None` when
/// the loaded network has no slip model in use.
pub fn mind_traps(fens: Vec<String>, phases: Vec<String>, elo: u32, low_clock: bool) -> Result<Option<Vec<MindTrap>>> {
    let maia = loaded()?;
    let Some(slips) = saved_personal(maia.tier().id)?.slips else { return Ok(None) };
    if fens.len() != phases.len() || fens.len() > MAX_BATCH {
        bail!("mind_traps takes up to {MAX_BATCH} positions, each with its phase");
    }
    let positions: Vec<Chess> = fens.iter().map(|f| position(f)).collect::<Result<_>>()?;
    let at = |elo: f32| -> Vec<Query<'_>> {
        positions.iter().map(|p| Query { position: p, elo_self: elo, elo_oppo: elo }).collect()
    };
    let yours = maia.predict(&at(elo as f32))?;
    let best = maia.predict(&at(ANCHORS[ANCHORS.len() - 1] as f32))?;
    Ok(Some(
        positions
            .iter()
            .zip(phases.iter())
            .zip(yours.iter().zip(&best))
            .map(|((pos, ph), (y, b))| MindTrap {
                slip: slips.chance(&personal::slip_features(pos, y, phase(ph), low_clock)),
                sound: b.value.win + b.value.draw / 2.0,
            })
            .collect(),
    ))
}

/// One move of a player's game: the position (FEN), the move (UCI) and the
/// phase (opening, middlegame or endgame).
pub struct MindGameMove {
    pub game: String,
    pub fen: String,
    pub played: String,
    pub phase: String,
}

/// How often a player chose a move in a position (EPD) of their openings.
#[derive(Clone, Serialize, Deserialize)]
pub struct MindHabit {
    pub epd: String,
    pub uci: String,
    pub games: u32,
}

/// A named opponent, studied from their public games: the rating they play
/// like per phase, their style residual's held-out test (experiment E8) and
/// their openings.
#[derive(Clone, Serialize, Deserialize)]
pub struct MindRival {
    pub name: String,
    pub site: String,
    pub model: String,
    pub at_ms: i64,
    pub games: u32,
    pub moves: u32,
    pub groups: Vec<MindEstimate>,
    pub style: Option<MindStyle>,
    pub openings: Vec<MindHabit>,
}

/// Studies a rival from their moves (newest game first): fingerprint, style
/// residual, and the openings given. Replaces any earlier rival. Progress
/// and cancel as for [`mind_fingerprint`].
pub fn mind_rival(
    name: String,
    site: String,
    moves: Vec<MindGameMove>,
    openings: Vec<MindHabit>,
    now_ms: i64,
) -> Result<MindRival> {
    if BUSY.swap(true, Ordering::SeqCst) {
        bail!("The coach brain is already measuring");
    }
    let _busy = Busy;
    CANCEL.store(false, Ordering::SeqCst);
    PROGRESS.store(0, Ordering::SeqCst);
    let maia = loaded()?;
    let model = maia.tier().id;
    let samples: Vec<MindSample> = moves
        .iter()
        .map(|m| MindSample {
            game: m.game.clone(),
            ply: 0,
            fen: m.fen.clone(),
            played: m.played.clone(),
            phase: m.phase.clone(),
            low_clock: false,
            loss: 0.0,
            scores: None,
        })
        .collect();
    let recorded: Vec<Recorded> = recorded(&samples);
    let samples: Vec<fingerprint::Sample> = recorded
        .iter()
        .map(|r| fingerprint::Sample { position: r.position.clone(), played: r.played, phase: r.phase, low_clock: false })
        .collect();
    let learn = if recorded.len() >= personal::MIN_MOVES { recorded.len() } else { 0 };
    let first = (recorded.len() * ANCHORS.len()) as f32 / (recorded.len() * ANCHORS.len() + learn).max(1) as f32;
    let f = fingerprint::fit(maia.as_ref(), model, &samples, &mut |x| {
        PROGRESS.store((x * first * 1000.0) as u32, Ordering::SeqCst);
        !CANCEL.load(Ordering::SeqCst)
    })?;
    let style = if learn > 0 { learn_personal(maia.as_ref(), &f, &recorded, first)?.0 } else { None };
    let mut games: Vec<&str> = recorded.iter().map(|r| r.game.as_str()).collect();
    games.dedup();
    let rival = MindRival {
        name,
        site,
        model: model.into(),
        at_ms: now_ms,
        games: games.len() as u32,
        moves: f.moves,
        groups: estimates(&f),
        style: style.as_ref().map(|(_, r)| r.into()),
        openings,
    };
    let kept = Personal { model: model.into(), style: style.filter(|(_, r)| r.active).map(|(m, _)| m), slips: None };
    with(|c| {
        c.set_profile(RIVAL_KEY, &serde_json::to_string(&rival).unwrap_or_default())?;
        c.set_profile(RIVAL_STYLE_KEY, &serde_json::to_string(&kept).unwrap_or_default())
    })?;
    PROGRESS.store(1000, Ordering::SeqCst);
    Ok(rival)
}

/// The rival last studied, if any.
pub fn mind_saved_rival() -> Result<Option<MindRival>> {
    let json = with(|c| c.profile(RIVAL_KEY))?;
    Ok(json.and_then(|j| serde_json::from_str(&j).ok()))
}

/// Like [`mind_predict`], reweighted towards the rival's style when their
/// style residual passed its test for the loaded network. `last_moves` as
/// for [`mind_predict_as_you`].
pub fn mind_predict_as_rival(
    fen: String,
    elo_self: u32,
    elo_oppo: u32,
    last_moves: Vec<String>,
    top: u32,
) -> Result<MindPrediction> {
    let maia = loaded()?;
    let pos = position(&fen)?;
    let q = Query { position: &pos, elo_self: elo_self as f32, elo_oppo: elo_oppo as f32 };
    let mut p = maia.predict(&[q])?.pop().ok_or_else(|| anyhow!("no prediction"))?;
    let style = with(|c| c.profile(RIVAL_STYLE_KEY))?
        .and_then(|j| serde_json::from_str::<Personal>(&j).ok())
        .filter(|r| r.model == maia.tier().id)
        .and_then(|r| r.style);
    if let Some(style) = style {
        style.apply(&pos, false, &Recent::from_uci(&last_moves), &mut p.moves);
    }
    let top = if top == 0 { p.moves.len() } else { top as usize };
    Ok(MindPrediction {
        moves: p.moves.iter().take(top).map(|&(m, prob)| MindMove { uci: uci(m), prob }).collect(),
        win: p.value.win,
        draw: p.value.draw,
        loss: p.value.loss,
    })
}

/// The rating to read the player's moments at: their fingerprint's, or
/// until there is one, the coach's own estimate.
fn reading_elo() -> Result<u32> {
    let measured = mind_saved_fingerprint()?.and_then(|f| f.groups.iter().find(|g| g.group == "all").and_then(|g| g.rating));
    let elo = match measured {
        Some(r) => r,
        None => with(|c| c.rating())?.round() as u32,
    };
    Ok(elo.clamp(ANCHORS[0], ANCHORS[ANCHORS.len() - 1]))
}

/// Reads up to `limit` of the player's latest moments that the loaded
/// network has not read: how many players at their level find the move,
/// and for a mistake, what the position looks like to it. Returns how many
/// it read: 0 when nothing is left.
pub fn mind_read_moments(limit: u32) -> Result<u32> {
    let maia = loaded()?;
    let model = maia.tier().id;
    let elo = reading_elo()?;
    let generation = GENERATION.load(Ordering::SeqCst);
    let todo = with(|c| c.unread_moments(model, elo, limit as usize))?;
    let mut read = Vec::with_capacity(todo.len());
    let mut positions = Vec::with_capacity(todo.len());
    for u in &todo {
        match position(&u.fen) {
            Ok(p) => positions.push((u, p)),
            // Marked as read, so that it is not tried again and again.
            Err(_) => read.push(MindReading { game: u.game.clone(), ply: u.ply, p_best: None, code: None }),
        }
    }
    for chunk in positions.chunks(MAX_BATCH) {
        let qs: Vec<Query<'_>> =
            chunk.iter().map(|(_, p)| Query { position: p, elo_self: elo as f32, elo_oppo: elo as f32 }).collect();
        for ((u, p), prediction) in chunk.iter().zip(maia.predict_with_code(&qs)?) {
            let best = u.best.parse::<UciMove>().ok().and_then(|m| m.to_move(p).ok());
            read.push(MindReading {
                game: u.game.clone(),
                ply: u.ply,
                p_best: best.map(|m| f64::from(prediction.prob(m))),
                code: u.mistake.then(|| Code::fold(&prediction.code)),
            });
        }
    }
    if GENERATION.load(Ordering::SeqCst) != generation {
        bail!("The coach was reopened while reading");
    }
    with(|c| c.add_mind_readings(model, elo, &read))?;
    Ok(todo.len() as u32)
}

/// The player's past mistake with the idea `key` (from
/// [`super::coach::known_chance`]) that this position looks like, if any.
pub fn mind_deja_vu(fen: String, key: String) -> Result<Option<Lookalike>> {
    let maia = loaded()?;
    let pos = position(&fen)?;
    // What the network sees shifts a little with the rating it plays at, so
    // this uses the one the player's mistakes were read at.
    let elo = reading_elo()? as f32;
    let q = Query { position: &pos, elo_self: elo, elo_oppo: elo };
    let p = maia.predict_with_code(&[q])?.pop().ok_or_else(|| anyhow!("no prediction"))?;
    with(|c| c.deja_vu(&key, maia.tier().id, &Code::fold(&p.code)))
}

/// Puts the puzzles for the habit practised in a session in order: those
/// that look most like the player's own mistakes first. Without this, or
/// before it is done, they are simply taken at the player's level. Returns
/// how many were compared.
pub fn mind_rank_practice(session: i64, clock: Clock) -> Result<u32> {
    let maia = loaded()?;
    let generation = GENERATION.load(Ordering::SeqCst);
    let Some(task) = with(|c| c.near_task(session, clock))? else { return Ok(0) };
    let elo = reading_elo()? as f32;
    let fens: Vec<&String> = task.own.iter().chain(task.puzzles.iter().map(|(_, f)| f)).collect();
    let mut codes = Vec::with_capacity(fens.len());
    for chunk in fens.chunks(MAX_BATCH) {
        let positions = chunk.iter().map(|f| position(f)).collect::<Result<Vec<_>>>()?;
        let qs: Vec<Query<'_>> = positions.iter().map(|p| Query { position: p, elo_self: elo, elo_oppo: elo }).collect();
        codes.extend(maia.predict_with_code(&qs)?.iter().map(|p| Code::fold(&p.code)));
    }
    if GENERATION.load(Ordering::SeqCst) != generation {
        bail!("The coach was reopened while comparing");
    }
    let of_puzzles = codes.split_off(task.own.len());
    let n = of_puzzles.len() as u32;
    let ranked = task.puzzles.into_iter().map(|(id, _)| id).zip(of_puzzles).collect();
    with(|c| {
        c.rank_near(task.key, &codes, ranked);
        Ok(())
    })?;
    Ok(n)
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
