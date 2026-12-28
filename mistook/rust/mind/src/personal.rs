//! What is yours, on top of the frozen network: a style residual and a slip
//! model, both small, both learned on the phone from your recorded moves, and
//! both switched on only when they beat the plain network on your newest
//! games, which they never trained on.
//!
//! **Style.** Maia-3 at your fingerprint rating predicts what a typical
//! player of that rating plays; the residual learns how you differ from
//! them: Δlogit(move) = w · φ(move), with φ hand-made move features
//! (captures, checks, retreats, which piece, pawn storms, ...) and the same
//! features again for moves made short of time. The network has no clock
//! input, and time pressure changes how people play (Otter, 2026; temporal
//! conditioning, 2026), so the clock terms are tested separately (the plan's
//! experiment E1). Three history terms read the last two moves (taking the
//! piece that just moved, moving the same piece again, answering the threat
//! the opponent's last move made), also tested separately. Fitting is penalised maximum likelihood (a Gaussian prior
//! on w, its strength picked on held-out moves), so with few games the
//! residual stays near zero and the network speaks; this is the Maia4All
//! lesson: a frozen backbone, few personal parameters, shrinkage to the
//! population.
//!
//! **Slips.** Bayesian logistic regression on what the network sees in a
//! position (how spread its prediction is at your rating, how many moves
//! there are, the clock, the phase, the material) predicts whether you lose
//! at least 0.1 expected points there. It needs no engine, so it can run
//! during play. The posterior's spread moderates each prediction (MacKay's
//! probit approximation), and a factor is named only when its 95% interval
//! excludes "no effect".

use serde::{Deserialize, Serialize};
use shakmaty::{Board, Chess, Color, File, Move, Position, Role, Square, uci::UciMove};

use crate::Prediction;
use crate::fingerprint::Phase;

/// Base move features; the style residual has these twice (any time, and
/// short of time), then the history features once.
pub const MOVE_FEATURES: usize = 16;
pub const HISTORY_FEATURES: usize = 3;
pub const STYLE_WEIGHTS: usize = MOVE_FEATURES * 2 + HISTORY_FEATURES;
/// Where the history weights start.
const HISTORY: usize = MOVE_FEATURES * 2;
pub const HISTORY_FEATURE_NAMES: [&str; HISTORY_FEATURES] =
    ["takes the piece that just moved", "moves the same piece again", "answers the last move's threat"];
pub const MOVE_FEATURE_NAMES: [&str; MOVE_FEATURES] = [
    "capture",
    "captured value",
    "check",
    "castling",
    "promotion",
    "pawn move",
    "knight move",
    "bishop move",
    "rook move",
    "queen move",
    "king move",
    "forward",
    "retreat",
    "escapes an attack",
    "onto an attacked square",
    "flank pawn",
];

/// Fewer moves than this, and nothing personal is fitted.
pub const MIN_MOVES: usize = 200;
/// Newest share of the games kept out of fitting, to judge the fit.
const HELD_OUT: f64 = 0.1;
/// Held-out moves needed to judge anything.
const MIN_TEST: usize = 30;
/// Expected-points loss that counts as a slip.
pub const SLIP_LOSS: f32 = 0.1;
const LAMBDAS: [f64; 5] = [0.5, 2.0, 8.0, 32.0, 128.0];

fn value(r: Role) -> f32 {
    match r {
        Role::Pawn => 1.0,
        Role::Knight | Role::Bishop => 3.0,
        Role::Rook => 5.0,
        Role::Queen => 9.0,
        Role::King => 0.0,
    }
}

fn attacked_by(board: &Board, sq: shakmaty::Square, by: Color) -> bool {
    board.attacks_to(sq, by, board.occupied()).any()
}

/// The base features of `m`, played in `pos`, from the mover's side.
pub fn move_features(pos: &Chess, m: Move) -> [f32; MOVE_FEATURES] {
    let mut f = [0.0; MOVE_FEATURES];
    let us = pos.turn();
    let board = pos.board();
    if let Some(c) = m.capture() {
        f[0] = 1.0;
        f[1] = value(c) / 9.0;
    }
    let mut after = pos.clone();
    after.play_unchecked(m);
    f[2] = f32::from(u8::from(after.is_check()));
    f[3] = f32::from(u8::from(m.is_castle()));
    f[4] = f32::from(u8::from(m.is_promotion()));
    let role = m.role();
    f[5 + role as usize - 1] = 1.0;
    if let (Some(from), to) = (m.from(), m.to()) {
        let dr = to.rank() as i32 - from.rank() as i32;
        let dr = if us == Color::White { dr } else { -dr };
        if !m.is_castle() {
            f[11] = dr.max(0) as f32 / 7.0;
            f[12] = f32::from(u8::from(dr < 0));
            f[13] = f32::from(u8::from(attacked_by(board, from, !us)));
            let b = after.board();
            f[14] = f32::from(u8::from(role != Role::King && attacked_by(b, to, !us)));
        }
        f[15] = f32::from(u8::from(role == Role::Pawn && matches!(to.file() as u8, 0 | 1 | 6 | 7)));
    }
    f
}

/// The last two moves before a move, as far as the style residual reads
/// them: where the opponent's last move went and where the player's own
/// move before it went (a castling king's square for castling). Unknown
/// moves are `None`.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct Recent {
    pub theirs: Option<Square>,
    pub ours: Option<Square>,
}

/// Where `m`'s piece lands (the king's square for castling).
fn lands(m: Move) -> Square {
    match m {
        Move::Castle { king, rook } => {
            Square::from_coords(if rook.file() > king.file() { File::G } else { File::C }, king.rank())
        }
        _ => m.to(),
    }
}

impl Recent {
    /// From the last moves of a game in standard UCI (castling as the king's
    /// two-square move), oldest first: the last is the opponent's, the one
    /// before it the player's own.
    pub fn from_uci(last: &[String]) -> Self {
        let to = |u: Option<&String>| match u.and_then(|u| u.parse::<UciMove>().ok()) {
            Some(UciMove::Normal { to, .. }) => Some(to),
            _ => None,
        };
        let n = last.len();
        Recent {
            theirs: to(n.checked_sub(1).and_then(|i| last.get(i))),
            ours: to(n.checked_sub(2).and_then(|i| last.get(i))),
        }
    }

    /// From the player's previous recorded move (its position and move) and
    /// the position now, when exactly one opponent move links them.
    pub fn between(before: &Chess, ours: Move, now: &Chess) -> Self {
        if !before.is_legal(ours) {
            return Recent::default();
        }
        let mut after = before.clone();
        after.play_unchecked(ours);
        if after.turn() == now.turn() {
            return Recent::default();
        }
        for t in after.legal_moves() {
            let mut next = after.clone();
            next.play_unchecked(t);
            if next.board() == now.board() && next.turn() == now.turn() {
                return Recent { theirs: Some(lands(t)), ours: Some(lands(ours)) };
            }
        }
        Recent::default()
    }

    /// For each of `records` (game, position, move played), the history
    /// read from the same game's record just before it, which may sit on
    /// either side in the list.
    pub fn link(records: &[(&str, &Chess, Move)]) -> Vec<Recent> {
        (0..records.len())
            .map(|i| {
                let (game, now, _) = records[i];
                [i.checked_sub(1), Some(i + 1)]
                    .into_iter()
                    .flatten()
                    .filter_map(|j| records.get(j))
                    .filter(|(g, _, _)| *g == game)
                    .map(|&(_, before, ours)| Recent::between(before, ours, now))
                    .find(|r| r.theirs.is_some())
                    .unwrap_or_default()
            })
            .collect()
    }

    fn known(&self) -> bool {
        self.theirs.is_some() || self.ours.is_some()
    }
}

/// The history features of `m` in `pos`: it takes the piece that just
/// moved; it moves the piece the player moved last; it moves a piece the
/// opponent's last move attacks.
pub fn history_features(pos: &Chess, m: Move, recent: &Recent) -> [f32; HISTORY_FEATURES] {
    let mut f = [0.0; HISTORY_FEATURES];
    let Some(from) = m.from() else { return f };
    if let Some(theirs) = recent.theirs {
        f[0] = f32::from(u8::from(m.capture().is_some() && m.to() == theirs));
        let board = pos.board();
        let mover = board.color_at(theirs) == Some(!pos.turn());
        f[2] = f32::from(u8::from(mover && board.attacks_from(theirs).contains(from)));
    }
    f[1] = f32::from(u8::from(recent.ours == Some(from)));
    f
}

fn style_features(pos: &Chess, m: Move, low_clock: bool, recent: &Recent) -> [f32; STYLE_WEIGHTS] {
    let base = move_features(pos, m);
    let mut f = [0.0; STYLE_WEIGHTS];
    f[..MOVE_FEATURES].copy_from_slice(&base);
    if low_clock {
        f[MOVE_FEATURES..HISTORY].copy_from_slice(&base);
    }
    f[HISTORY..].copy_from_slice(&history_features(pos, m, recent));
    f
}

/// One recorded move, with the network's prediction at the rating the
/// player plays such positions at.
#[derive(Debug, Clone)]
pub struct Case {
    pub game: String,
    pub position: Chess,
    pub played: Move,
    pub phase: Phase,
    pub low_clock: bool,
    /// The moves just before, when known.
    pub recent: Recent,
    pub prediction: Prediction,
    /// Expected points the move lost.
    pub loss: f32,
}

/// Δlogit = w · φ: how you differ from the players of your rating.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Style {
    pub weights: Vec<f32>,
}

impl Style {
    /// Reweights the network's `moves` (all legal moves with probabilities)
    /// in `pos` towards how you play, most likely first. A style fitted
    /// with another feature set is ignored.
    pub fn apply(&self, pos: &Chess, low_clock: bool, recent: &Recent, moves: &mut [(Move, f32)]) {
        if self.weights.len() != STYLE_WEIGHTS || moves.is_empty() {
            return;
        }
        let w: Vec<f64> = self.weights.iter().map(|&x| f64::from(x)).collect();
        let logits: Vec<f64> = moves
            .iter()
            .map(|&(m, p)| f64::from(p.max(1e-9)).ln() + dot(&w, &style_features(pos, m, low_clock, recent)))
            .collect();
        let probs = softmax(&logits);
        for ((_, p), q) in moves.iter_mut().zip(probs) {
            *p = q as f32;
        }
        moves.sort_by(|a, b| b.1.total_cmp(&a.1));
    }
}

/// How the style residual did on the held-out games.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct StyleReport {
    pub train: u32,
    pub test: u32,
    /// Mean log-likelihood of your held-out moves (nats), and the share that
    /// were the first choice, for the network alone and with your residual.
    pub base_ll: f32,
    pub ll: f32,
    pub base_top1: f32,
    pub top1: f32,
    pub lambda: f32,
    /// Experiment E1: held-out moves made short of time, without and with the
    /// clock terms. `None` with fewer than ten such moves.
    pub clock: Option<TermTest>,
    /// The same for the history terms, on held-out moves whose previous
    /// moves are known.
    pub history: Option<TermTest>,
    /// Beat the network on held-out games: used for your Shadow.
    pub active: bool,
    /// Your clearest differences from players of your rating, strongest
    /// first: (feature, change in log-odds).
    pub traits: Vec<(String, f32)>,
}

/// Held-out moves judged without and with a group of terms (refitted
/// without them).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct TermTest {
    pub moves: u32,
    pub without_ll: f32,
    pub with_ll: f32,
    pub without_top1: f32,
    pub with_top1: f32,
}

/// A move's features and the network's log-probabilities, prepared once.
struct Prepared {
    logp: Vec<f64>,
    phi: Vec<[f32; STYLE_WEIGHTS]>,
    played: usize,
    low_clock: bool,
    history: bool,
}

fn prepare(c: &Case) -> Option<Prepared> {
    let played = c.prediction.moves.iter().position(|(m, _)| *m == c.played)?;
    Some(Prepared {
        logp: c.prediction.moves.iter().map(|&(_, p)| f64::from(p.max(1e-9)).ln()).collect(),
        phi: c.prediction.moves.iter().map(|&(m, _)| style_features(&c.position, m, c.low_clock, &c.recent)).collect(),
        played,
        low_clock: c.low_clock,
        history: c.recent.known(),
    })
}

fn dot(w: &[f64], x: &[f32]) -> f64 {
    w.iter().zip(x).map(|(a, &b)| a * f64::from(b)).sum()
}

fn softmax(logits: &[f64]) -> Vec<f64> {
    let max = logits.iter().copied().fold(f64::NEG_INFINITY, f64::max);
    let e: Vec<f64> = logits.iter().map(|l| (l - max).exp()).collect();
    let s: f64 = e.iter().sum();
    e.into_iter().map(|x| x / s).collect()
}

/// Solves `a x = b` for a symmetric positive-definite `a` (n × n, row-major)
/// by Cholesky; `None` if `a` is not positive definite.
fn solve_spd(a: &[f64], b: &[f64]) -> Option<Vec<f64>> {
    let n = b.len();
    let mut l = vec![0.0; n * n];
    for i in 0..n {
        for j in 0..=i {
            let s: f64 = (0..j).map(|k| l[i * n + k] * l[j * n + k]).sum();
            if i == j {
                let d = a[i * n + i] - s;
                if d <= 0.0 {
                    return None;
                }
                l[i * n + i] = d.sqrt();
            } else {
                l[i * n + j] = (a[i * n + j] - s) / l[j * n + j];
            }
        }
    }
    let mut y = vec![0.0; n];
    for i in 0..n {
        y[i] = (b[i] - (0..i).map(|k| l[i * n + k] * y[k]).sum::<f64>()) / l[i * n + i];
    }
    let mut x = vec![0.0; n];
    for i in (0..n).rev() {
        x[i] = (y[i] - (i + 1..n).map(|k| l[k * n + i] * x[k]).sum::<f64>()) / l[i * n + i];
    }
    Some(x)
}

/// The inverse of a symmetric positive-definite matrix.
fn inverse_spd(a: &[f64], n: usize) -> Option<Vec<f64>> {
    let mut inv = vec![0.0; n * n];
    for j in 0..n {
        let mut e = vec![0.0; n];
        e[j] = 1.0;
        let col = solve_spd(a, &e)?;
        for i in 0..n {
            inv[i * n + j] = col[i];
        }
    }
    Some(inv)
}

/// Mean log-likelihood and first-choice share of `cases` under `w` (only
/// the weights in `mask` used).
fn style_eval(cases: &[&Prepared], w: &[f64]) -> (f64, f64) {
    if cases.is_empty() {
        return (0.0, 0.0);
    }
    let (mut ll, mut hits) = (0.0, 0usize);
    for c in cases {
        let logits: Vec<f64> = c.logp.iter().zip(&c.phi).map(|(l, x)| l + dot(w, x)).collect();
        let p = softmax(&logits);
        ll += p[c.played].max(1e-12).ln();
        let best = (0..p.len()).max_by(|&a, &b| p[a].total_cmp(&p[b])).unwrap_or(0);
        hits += usize::from(best == c.played);
    }
    (ll / cases.len() as f64, hits as f64 / cases.len() as f64)
}

/// Which weights a fit may use.
#[derive(Clone, Copy, PartialEq)]
enum Terms {
    All,
    NoClock,
    NoHistory,
}

impl Terms {
    fn uses(self, k: usize) -> bool {
        match self {
            Terms::All => true,
            Terms::NoClock => !(MOVE_FEATURES..HISTORY).contains(&k),
            Terms::NoHistory => k < HISTORY,
        }
    }
}

/// Penalised maximum likelihood by Newton's method, over the weights
/// `terms` allows (the others stay zero).
fn style_fit(cases: &[&Prepared], lambda: f64, terms: Terms) -> Vec<f64> {
    let d = STYLE_WEIGHTS;
    let used = |k: usize| terms.uses(k);
    let mut w = vec![0.0; d];
    for _ in 0..25 {
        let mut g: Vec<f64> = w.iter().map(|x| -lambda * x).collect();
        let mut h = vec![0.0; d * d];
        for k in 0..d {
            h[k * d + k] = lambda;
        }
        for c in cases {
            let logits: Vec<f64> = c.logp.iter().zip(&c.phi).map(|(l, x)| l + dot(&w, x)).collect();
            let p = softmax(&logits);
            let mut mean = [0.0f64; STYLE_WEIGHTS];
            for (pi, x) in p.iter().zip(&c.phi) {
                for k in 0..d {
                    mean[k] += pi * f64::from(x[k]);
                }
            }
            for k in 0..d {
                g[k] += f64::from(c.phi[c.played][k]) - mean[k];
            }
            for (pi, x) in p.iter().zip(&c.phi) {
                if *pi < 1e-7 {
                    continue;
                }
                for a in 0..d {
                    let da = f64::from(x[a]) - mean[a];
                    if da == 0.0 {
                        continue;
                    }
                    for b in 0..d {
                        h[a * d + b] += pi * da * (f64::from(x[b]) - mean[b]);
                    }
                }
            }
        }
        for k in 0..d {
            if !used(k) {
                g[k] = 0.0;
                for j in 0..d {
                    h[k * d + j] = 0.0;
                    h[j * d + k] = 0.0;
                }
                h[k * d + k] = 1.0;
            }
        }
        let Some(step) = solve_spd(&h, &g) else { break };
        for k in 0..d {
            w[k] += step[k];
        }
        if step.iter().map(|s| s * s).sum::<f64>() < 1e-12 {
            break;
        }
    }
    w
}

/// Splits case indices into older games (to fit) and the newest games (to
/// judge), by the order games first appear in `games` (newest first).
fn split(games: &[&str]) -> (Vec<usize>, Vec<usize>) {
    let mut order: Vec<&str> = Vec::new();
    for g in games {
        if !order.contains(g) {
            order.push(g);
        }
    }
    let want = (games.len() as f64 * HELD_OUT).ceil() as usize;
    let mut newest: Vec<&str> = Vec::new();
    let mut count = 0;
    for g in &order {
        if count >= want || newest.len() + 1 >= order.len() {
            break;
        }
        newest.push(g);
        count += games.iter().filter(|x| *x == g).count();
    }
    let (mut train, mut test) = (Vec::new(), Vec::new());
    for (i, g) in games.iter().enumerate() {
        if newest.contains(g) { test.push(i) } else { train.push(i) }
    }
    (train, test)
}

/// The prior strength with the best mean held-out log-likelihood over five
/// folds, each fold a fifth of the games.
fn pick_lambda(cases: &[&Prepared], games: &[&str]) -> f64 {
    let mut order: Vec<&str> = Vec::new();
    for g in games {
        if !order.contains(g) {
            order.push(g);
        }
    }
    let fold = |i: usize| order.iter().position(|g| *g == games[i]).unwrap_or(0) % 5;
    let score = |lambda: f64| -> f64 {
        let mut total = 0.0;
        for k in 0..5 {
            let (fit, val): (Vec<usize>, Vec<usize>) = (0..cases.len()).partition(|&i| fold(i) != k);
            if fit.is_empty() || val.is_empty() {
                continue;
            }
            let fit: Vec<&Prepared> = fit.iter().map(|&i| cases[i]).collect();
            let val: Vec<&Prepared> = val.iter().map(|&i| cases[i]).collect();
            total += style_eval(&val, &style_fit(&fit, lambda, Terms::All)).0 * val.len() as f64;
        }
        total
    };
    LAMBDAS.iter().copied().map(|l| (l, score(l))).max_by(|a, b| a.1.total_cmp(&b.1)).map_or(8.0, |(l, _)| l)
}

/// Fits your style residual on `cases` (newest first) and judges it on the
/// newest tenth of the games. `None` with fewer than [`MIN_MOVES`] moves.
pub fn fit_style(cases: &[Case]) -> Option<(Style, StyleReport)> {
    let prepared: Vec<(usize, Prepared)> =
        cases.iter().enumerate().filter_map(|(i, c)| Some((i, prepare(c)?))).collect();
    if prepared.len() < MIN_MOVES {
        return None;
    }
    let games: Vec<&str> = prepared.iter().map(|(i, _)| cases[*i].game.as_str()).collect();
    let (train, test) = split(&games);
    if test.len() < MIN_TEST {
        return None;
    }
    let train_ix = train;
    let train: Vec<&Prepared> = train_ix.iter().map(|&i| &prepared[i].1).collect();
    let test: Vec<&Prepared> = test.iter().map(|&i| &prepared[i].1).collect();
    // The prior's strength, by five-fold cross-validation over whole games.
    let train_games: Vec<&str> = train_ix.iter().map(|&i| games[i]).collect();
    let lambda = pick_lambda(&train, &train_games);
    let w = style_fit(&train, lambda, Terms::All);
    let zero = vec![0.0; STYLE_WEIGHTS];
    let (base_ll, base_top1) = style_eval(&test, &zero);
    let (ll, top1) = style_eval(&test, &w);
    let term_test = |judged: Vec<&Prepared>, terms: Terms| {
        (judged.len() >= 10).then(|| {
            let without = style_fit(&train, lambda, terms);
            let (without_ll, without_top1) = style_eval(&judged, &without);
            let (with_ll, with_top1) = style_eval(&judged, &w);
            TermTest {
                moves: judged.len() as u32,
                without_ll: without_ll as f32,
                with_ll: with_ll as f32,
                without_top1: without_top1 as f32,
                with_top1: with_top1 as f32,
            }
        })
    };
    let clock = term_test(test.iter().copied().filter(|c| c.low_clock).collect(), Terms::NoClock);
    let history = term_test(test.iter().copied().filter(|c| c.history).collect(), Terms::NoHistory);
    // Worth using only if it explains your newest games better and picks
    // your move first at least as often.
    let active = ll > base_ll + 0.005 && top1 >= base_top1;
    let mut traits: Vec<(String, f32)> = MOVE_FEATURE_NAMES
        .iter()
        .zip(&w)
        .chain(HISTORY_FEATURE_NAMES.iter().zip(&w[HISTORY..]))
        .filter(|(_, x)| x.abs() >= 0.15)
        .map(|(n, &x)| ((*n).to_string(), x as f32))
        .collect();
    traits.sort_by(|a, b| b.1.abs().total_cmp(&a.1.abs()));
    traits.truncate(4);
    let report = StyleReport {
        train: train.len() as u32,
        test: test.len() as u32,
        base_ll: base_ll as f32,
        ll: ll as f32,
        base_top1: base_top1 as f32,
        top1: top1 as f32,
        lambda: lambda as f32,
        clock,
        history,
        active,
        traits,
    };
    Some((Style { weights: w.iter().map(|&x| x as f32).collect() }, report))
}

/// What the slip model reads in a position, from the network's prediction
/// at the player's rating.
pub const SLIP_FEATURES: usize = 9;
pub const SLIP_FEATURE_NAMES: [&str; SLIP_FEATURES] = [
    "many plausible moves",
    "one obvious move",
    "many legal moves",
    "short of time",
    "in the opening",
    "in the endgame",
    "in check",
    "when ahead",
    "lots of material on the board",
];

/// The slip features of `pos`, where the network predicted `p` at your
/// rating.
pub fn slip_features(pos: &Chess, p: &Prediction, phase: Phase, low_clock: bool) -> [f32; SLIP_FEATURES] {
    let entropy: f32 = p.moves.iter().map(|&(_, q)| if q > 0.0 { -q * q.ln() } else { 0.0 }).sum();
    let top = p.moves.first().map_or(0.0, |m| m.1);
    let material: f32 = pos.board().occupied().into_iter().filter_map(|sq| pos.board().role_at(sq)).map(value).sum();
    [
        entropy,
        top,
        (p.moves.len().max(1) as f32).ln(),
        f32::from(u8::from(low_clock)),
        f32::from(u8::from(phase == Phase::Opening)),
        f32::from(u8::from(phase == Phase::Endgame)),
        f32::from(u8::from(pos.is_check())),
        p.value.win + p.value.draw / 2.0,
        material / 78.0,
    ]
}

/// Bayesian logistic regression on standardised features: the posterior
/// mean and covariance (Laplace approximation), bias first.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Slips {
    pub mean: Vec<f32>,
    pub scale: Vec<f32>,
    pub w: Vec<f32>,
    pub cov: Vec<f32>,
}

impl Slips {
    fn z(&self, x: &[f32; SLIP_FEATURES]) -> Vec<f64> {
        let mut z = vec![1.0];
        z.extend(x.iter().zip(&self.mean).zip(&self.scale).map(|((v, m), s)| f64::from((v - m) / s)));
        z
    }

    /// Chance of a slip (losing at least [`SLIP_LOSS`]) in this position,
    /// moderated by the posterior's uncertainty.
    pub fn chance(&self, x: &[f32; SLIP_FEATURES]) -> f32 {
        let z = self.z(x);
        let w: Vec<f64> = self.w.iter().map(|&v| f64::from(v)).collect();
        let mu: f64 = w.iter().zip(&z).map(|(a, b)| a * b).sum();
        let n = z.len();
        let mut var = 0.0;
        for i in 0..n {
            for j in 0..n {
                var += z[i] * f64::from(self.cov[i * n + j]) * z[j];
            }
        }
        let k = 1.0 / (1.0 + std::f64::consts::PI * var.max(0.0) / 8.0).sqrt();
        (1.0 / (1.0 + (-k * mu).exp())) as f32
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SlipReport {
    pub train: u32,
    pub test: u32,
    /// Slips among the held-out moves.
    pub test_slips: u32,
    /// How well the chances rank held-out slips above good moves (0.5 is a
    /// coin flip), their calibration error, and their log-loss against
    /// always predicting your slip rate.
    pub auc: f32,
    pub ece: f32,
    pub log_loss: f32,
    pub base_log_loss: f32,
    /// Beat the slip rate on held-out games: used to warn and to set traps.
    pub active: bool,
    /// Factors whose 95% interval excludes no effect: (factor, odds ratio
    /// for one standard deviation more), strongest first.
    pub factors: Vec<(String, f32)>,
}

fn logistic(x: f64) -> f64 {
    1.0 / (1.0 + (-x).exp())
}

fn slips_fit(xs: &[[f32; SLIP_FEATURES]], ys: &[bool]) -> Option<Slips> {
    let n = xs.len() as f64;
    let mut mean = [0.0f32; SLIP_FEATURES];
    let mut scale = [0.0f32; SLIP_FEATURES];
    for k in 0..SLIP_FEATURES {
        let m = xs.iter().map(|x| f64::from(x[k])).sum::<f64>() / n;
        let v = xs.iter().map(|x| (f64::from(x[k]) - m).powi(2)).sum::<f64>() / n;
        mean[k] = m as f32;
        scale[k] = (v.sqrt() as f32).max(1e-3);
    }
    let mut model =
        Slips { mean: mean.to_vec(), scale: scale.to_vec(), w: vec![0.0; SLIP_FEATURES + 1], cov: Vec::new() };
    let d = SLIP_FEATURES + 1;
    // Prior: N(0, 1) per standardised coefficient, a vague one on the bias.
    let prior = |k: usize| if k == 0 { 0.01 } else { 1.0 };
    let zs: Vec<Vec<f64>> = xs.iter().map(|x| model.z(x)).collect();
    let mut w = vec![0.0f64; d];
    let mut h = vec![0.0; d * d];
    for _ in 0..30 {
        let mut g: Vec<f64> = (0..d).map(|k| -prior(k) * w[k]).collect();
        h = vec![0.0; d * d];
        for k in 0..d {
            h[k * d + k] = prior(k);
        }
        for (z, &y) in zs.iter().zip(ys) {
            let p = logistic(w.iter().zip(z).map(|(a, b)| a * b).sum());
            let r = f64::from(u8::from(y)) - p;
            for a in 0..d {
                g[a] += r * z[a];
                for b in 0..d {
                    h[a * d + b] += p * (1.0 - p) * z[a] * z[b];
                }
            }
        }
        let step = solve_spd(&h, &g)?;
        for k in 0..d {
            w[k] += step[k];
        }
        if step.iter().map(|s| s * s).sum::<f64>() < 1e-12 {
            break;
        }
    }
    model.w = w.iter().map(|&x| x as f32).collect();
    model.cov = inverse_spd(&h, d)?.into_iter().map(|x| x as f32).collect();
    Some(model)
}

/// Area under the ROC curve: the chance a random slip gets a higher chance
/// than a random good move (ties count half).
pub fn auc(scores: &[f32], ys: &[bool]) -> f32 {
    let mut idx: Vec<usize> = (0..scores.len()).collect();
    idx.sort_by(|&a, &b| scores[a].total_cmp(&scores[b]));
    let (mut rank_sum, mut pos) = (0.0f64, 0usize);
    let mut i = 0;
    while i < idx.len() {
        let mut j = i;
        while j + 1 < idx.len() && scores[idx[j + 1]] == scores[idx[i]] {
            j += 1;
        }
        let avg = (i + j) as f64 / 2.0 + 1.0;
        for &k in &idx[i..=j] {
            if ys[k] {
                rank_sum += avg;
                pos += 1;
            }
        }
        i = j + 1;
    }
    let neg = ys.len() - pos;
    if pos == 0 || neg == 0 {
        return 0.5;
    }
    ((rank_sum - (pos * (pos + 1)) as f64 / 2.0) / (pos * neg) as f64) as f32
}

/// Expected calibration error over ten equal-width bins.
pub fn ece(scores: &[f32], ys: &[bool]) -> f32 {
    let mut bins = [(0.0f64, 0.0f64, 0usize); 10];
    for (&s, &y) in scores.iter().zip(ys) {
        let b = ((s * 10.0) as usize).min(9);
        bins[b].0 += f64::from(s);
        bins[b].1 += f64::from(u8::from(y));
        bins[b].2 += 1;
    }
    let n = scores.len().max(1) as f64;
    bins.iter().filter(|b| b.2 > 0).map(|b| (b.0 - b.1).abs() / n).sum::<f64>() as f32
}

fn log_loss(scores: &[f32], ys: &[bool]) -> f32 {
    let n = scores.len().max(1) as f64;
    let s: f64 = scores
        .iter()
        .zip(ys)
        .map(|(&p, &y)| {
            let p = f64::from(p).clamp(1e-6, 1.0 - 1e-6);
            if y { -p.ln() } else { -(1.0 - p).ln() }
        })
        .sum();
    (s / n) as f32
}

/// Fits the slip model on `cases` (newest first) and judges it on the
/// newest tenth of the games. `None` with too few moves or no slips.
pub fn fit_slips(cases: &[Case]) -> Option<(Slips, SlipReport)> {
    if cases.len() < MIN_MOVES {
        return None;
    }
    let xs: Vec<[f32; SLIP_FEATURES]> =
        cases.iter().map(|c| slip_features(&c.position, &c.prediction, c.phase, c.low_clock)).collect();
    let ys: Vec<bool> = cases.iter().map(|c| c.loss >= SLIP_LOSS).collect();
    let games: Vec<&str> = cases.iter().map(|c| c.game.as_str()).collect();
    let (train, test) = split(&games);
    if test.len() < MIN_TEST {
        return None;
    }
    let pick = |ix: &[usize]| -> (Vec<[f32; SLIP_FEATURES]>, Vec<bool>) {
        (ix.iter().map(|&i| xs[i]).collect(), ix.iter().map(|&i| ys[i]).collect())
    };
    let (tx, ty) = pick(&train);
    let (vx, vy) = pick(&test);
    let slips_train = ty.iter().filter(|&&y| y).count();
    if slips_train < 10 || slips_train == ty.len() {
        return None;
    }
    let model = slips_fit(&tx, &ty)?;
    let scores: Vec<f32> = vx.iter().map(|x| model.chance(x)).collect();
    let rate = slips_train as f32 / ty.len() as f32;
    let base: Vec<f32> = vec![rate; vy.len()];
    let test_slips = vy.iter().filter(|&&y| y).count() as u32;
    let a = auc(&scores, &vy);
    let ll = log_loss(&scores, &vy);
    let base_ll = log_loss(&base, &vy);
    let d = SLIP_FEATURES + 1;
    let mut factors: Vec<(String, f32)> = (1..d)
        .filter_map(|k| {
            let w = f64::from(model.w[k]);
            let sd = f64::from(model.cov[k * d + k]).max(0.0).sqrt();
            (w - 1.96 * sd > 0.0 || w + 1.96 * sd < 0.0)
                .then(|| (SLIP_FEATURE_NAMES[k - 1].to_string(), w.exp() as f32))
        })
        .collect();
    factors.sort_by(|a, b| b.1.ln().abs().total_cmp(&a.1.ln().abs()));
    let report = SlipReport {
        train: ty.len() as u32,
        test: vy.len() as u32,
        test_slips,
        auc: a,
        ece: ece(&scores, &vy),
        log_loss: ll,
        base_log_loss: base_ll,
        active: test_slips >= 3 && a >= 0.6 && ll < base_ll,
        factors,
    };
    Some((model, report))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::Wdl;
    use shakmaty::{CastlingMode, fen::Fen, uci::UciMove};

    fn pos(fen: &str) -> Chess {
        fen.parse::<Fen>().unwrap().into_position(CastlingMode::Standard).unwrap()
    }

    fn mv(p: &Chess, uci: &str) -> Move {
        uci.parse::<UciMove>().unwrap().to_move(p).unwrap()
    }

    /// The network's prediction: uniform over legal moves.
    fn uniform(p: &Chess) -> Prediction {
        let legal = p.legal_moves();
        let q = 1.0 / legal.len() as f32;
        Prediction {
            moves: legal.iter().map(|&m| (m, q)).collect(),
            value: Wdl { win: 0.4, draw: 0.2, loss: 0.4 },
            code: Vec::new(),
        }
    }

    const FENS: [&str; 4] = [
        "r1bqkbnr/pppp1ppp/2n5/4p3/4P3/5N2/PPPP1PPP/RNBQKB1R w KQkq - 2 3",
        "r1bqkb1r/pppp1ppp/2n2n2/4p3/2B1P3/5N2/PPPP1PPP/RNBQK2R w KQkq - 4 4",
        "rnbqkb1r/ppp2ppp/4pn2/3p4/2PP4/2N5/PP2PPPP/R1BQKBNR w KQkq - 0 4",
        "r2qkb1r/ppp2ppp/2np1n2/4p3/2B1P1b1/2NP1N2/PPP2PPP/R1BQK2R w KQkq - 1 6",
    ];

    #[test]
    fn features_read_the_move() {
        let p = pos("r1bqkb1r/pppp1ppp/2n2n2/4p3/2B1P3/5N2/PPPP1PPP/RNBQK2R w KQkq - 4 4");
        let f = move_features(&p, mv(&p, "c4f7"));
        assert_eq!((f[0], f[2], f[7]), (1.0, 1.0, 1.0), "Bxf7+ captures, checks, moves a bishop");
        let f = move_features(&p, mv(&p, "e1g1"));
        assert_eq!((f[3], f[10], f[11]), (1.0, 1.0, 0.0), "castling is a king move, not a forward one");
        let f = move_features(&p, mv(&p, "h2h4"));
        assert_eq!((f[5], f[15]), (1.0, 1.0), "h4 is a flank pawn move");
    }

    #[test]
    fn style_learns_a_planted_habit_and_is_judged_on_new_games() {
        // A player who pushes flank pawns far more than the network expects.
        let mut cases = Vec::new();
        for g in 0..40 {
            for (k, fen) in FENS.iter().enumerate() {
                for r in 0..2 {
                    let p = pos(fen);
                    let pred = uniform(&p);
                    let flank: Vec<Move> =
                        pred.moves.iter().map(|m| m.0).filter(|&m| move_features(&p, m)[15] == 1.0).collect();
                    let other: Vec<Move> =
                        pred.moves.iter().map(|m| m.0).filter(|&m| move_features(&p, m)[15] == 0.0).collect();
                    let i = g * 8 + k * 2 + r;
                    let played = if i % 3 != 0 { flank[i % flank.len()] } else { other[i % other.len()] };
                    cases.push(Case {
                        game: format!("g{g}"),
                        position: p,
                        played,
                        phase: Phase::Opening,
                        low_clock: false,
                        recent: Recent::default(),
                        prediction: pred,
                        loss: 0.0,
                    });
                }
            }
        }
        let (style, report) = fit_style(&cases).unwrap();
        assert!(report.active, "{report:?}");
        assert!(report.ll > report.base_ll + 0.3, "{report:?}");
        assert_eq!(report.traits[0].0, "flank pawn");
        assert!(report.test >= 30 && report.train + report.test == 320, "{report:?}");
        let p = pos(FENS[0]);
        let mut moves = uniform(&p).moves;
        style.apply(&p, false, &Recent::default(), &mut moves);
        assert!(move_features(&p, moves[0].0)[15] == 1.0);
        assert!((moves.iter().map(|m| m.1).sum::<f32>() - 1.0).abs() < 1e-4);
    }

    fn play(fen: &str, ucis: &[&str]) -> Chess {
        let mut p = pos(fen);
        for u in ucis {
            let m = mv(&p, u);
            p.play_unchecked(m);
        }
        p
    }

    const START: &str = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1";

    #[test]
    fn history_reads_the_last_two_moves() {
        let line = ["e2e4", "e7e5", "g1f3", "b8c6", "f1b5", "a7a6"];
        let before = play(START, &line[..4]);
        let now = play(START, &line);
        let r = Recent::between(&before, mv(&before, "f1b5"), &now);
        let sq = |s: &str| s.parse::<Square>().unwrap();
        assert_eq!(r, Recent { theirs: Some(sq("a6")), ours: Some(sq("b5")) });
        let ucis: Vec<String> = line.iter().map(|u| (*u).to_string()).collect();
        assert_eq!(Recent::from_uci(&ucis), r);
        assert_eq!(Recent::from_uci(&ucis[..1]), Recent { theirs: Some(sq("e4")), ours: None });
        assert_eq!(
            history_features(&now, mv(&now, "b5a6"), &r),
            [1.0, 1.0, 1.0],
            "Bxa6 takes the pawn that attacked it"
        );
        assert_eq!(history_features(&now, mv(&now, "b5a4"), &r), [0.0, 1.0, 1.0], "Ba4 answers the threat");
        assert_eq!(history_features(&now, mv(&now, "d2d3"), &r), [0.0, 0.0, 0.0]);
        // Not one opponent move apart: nothing known.
        assert_eq!(
            Recent::between(&play(START, &line[..2]), mv(&play(START, &line[..2]), "g1f3"), &now),
            Recent::default()
        );
        // Castling lands on the king's square.
        let castled = ["e2e4", "e7e5", "g1f3", "b8c6", "f1c4", "g8f6", "e1g1", "f8c5"];
        let before = play(START, &castled[..6]);
        let r = Recent::between(&before, mv(&before, "e1g1"), &play(START, &castled));
        assert_eq!(r.ours, Some(sq("g1")));
        // Records of a game in either order, other games mixed in.
        let (a, b, c) = (play(START, &line[..4]), play(START, &line), play(START, &["d2d4", "d7d5"]));
        let recs = [("g1", &b, mv(&b, "b5c6")), ("g2", &c, mv(&c, "c2c4")), ("g1", &a, mv(&a, "f1b5"))];
        let linked = Recent::link(&[recs[0], recs[2], recs[1]]);
        assert_eq!(linked[0].theirs, Some(sq("a6")));
        assert_eq!(linked[1], Recent::default());
        assert_eq!(linked[2], Recent::default());
    }

    #[test]
    fn style_learns_a_history_habit() {
        // A player who keeps moving the piece they moved last.
        let mut cases = Vec::new();
        let mut seed = 5u64;
        for g in 0..40 {
            for (k, fen) in FENS.iter().enumerate() {
                for r in 0..2 {
                    let p = pos(fen);
                    let pred = uniform(&p);
                    let i = g * 8 + k * 2 + r;
                    let froms: Vec<Square> = pred.moves.iter().filter_map(|m| m.0.from()).collect();
                    let last = froms[i % froms.len()];
                    let recent = Recent { theirs: None, ours: Some(last) };
                    let again: Vec<Move> = pred.moves.iter().map(|m| m.0).filter(|m| m.from() == Some(last)).collect();
                    let other: Vec<Move> = pred.moves.iter().map(|m| m.0).filter(|m| m.from() != Some(last)).collect();
                    seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
                    let played = if !(seed >> 33).is_multiple_of(3) {
                        again[i % again.len()]
                    } else {
                        other[(seed >> 40) as usize % other.len()]
                    };
                    cases.push(Case {
                        game: format!("g{g}"),
                        position: p,
                        played,
                        phase: Phase::Middlegame,
                        low_clock: false,
                        recent,
                        prediction: pred,
                        loss: 0.0,
                    });
                }
            }
        }
        let (_, report) = fit_style(&cases).unwrap();
        assert!(report.active, "{report:?}");
        assert_eq!(report.traits[0].0, "moves the same piece again", "{report:?}");
        let h = report.history.unwrap();
        assert!(h.with_ll > h.without_ll + 0.3 && h.with_top1 > h.without_top1, "{h:?}");
    }

    #[test]
    fn style_without_a_habit_stays_off() {
        // Moves drawn from the network itself: nothing personal to learn.
        let mut cases = Vec::new();
        let mut seed = 7u64;
        for g in 0..100 {
            for fen in FENS {
                let p = pos(fen);
                let pred = uniform(&p);
                seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
                let played = pred.moves[(seed >> 33) as usize % pred.moves.len()].0;
                cases.push(Case {
                    game: format!("g{g}"),
                    position: p,
                    played,
                    phase: Phase::Opening,
                    low_clock: false,
                    recent: Recent::default(),
                    prediction: pred,
                    loss: 0.0,
                });
            }
        }
        let (_, report) = fit_style(&cases).unwrap();
        assert!(!report.active, "{report:?}");
        assert!(fit_style(&cases[..150]).is_none(), "too few moves");
    }

    #[test]
    fn slips_find_time_trouble_and_are_calibrated() {
        let mut cases = Vec::new();
        let mut seed = 11u64;
        for g in 0..50 {
            for (k, fen) in FENS.iter().enumerate() {
                for r in 0..2 {
                    let p = pos(fen);
                    let pred = uniform(&p);
                    let low = (k + r) % 2 == 0;
                    seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
                    let u = (seed >> 11) as f64 / (1u64 << 53) as f64;
                    let slip = u < if low { 0.5 } else { 0.08 };
                    cases.push(Case {
                        game: format!("g{g}"),
                        played: pred.moves[0].0,
                        position: p,
                        phase: Phase::Middlegame,
                        low_clock: low,
                        recent: Recent::default(),
                        prediction: pred,
                        loss: if slip { 0.3 } else { 0.0 },
                    });
                }
            }
        }
        let (model, report) = fit_slips(&cases).unwrap();
        assert!(report.active && report.auc > 0.65, "{report:?}");
        assert_eq!(report.factors[0].0, "short of time");
        let p = pos(FENS[0]);
        let pred = uniform(&p);
        let calm = model.chance(&slip_features(&p, &pred, Phase::Middlegame, false));
        let rushed = model.chance(&slip_features(&p, &pred, Phase::Middlegame, true));
        assert!((0.03..0.15).contains(&calm) && (0.35..0.65).contains(&rushed), "{calm} {rushed}");
    }

    #[test]
    fn auc_and_ece_on_known_cases() {
        assert_eq!(auc(&[0.1, 0.2, 0.8, 0.9], &[false, false, true, true]), 1.0);
        assert_eq!(auc(&[0.5, 0.5], &[false, true]), 0.5);
        assert!(ece(&[0.25, 0.25, 0.25, 0.25], &[true, false, false, false]) < 1e-6);
    }

    #[test]
    fn cholesky_solves() {
        let x = solve_spd(&[4.0, 2.0, 2.0, 3.0], &[2.0, 1.0]).unwrap();
        assert!((x[0] - 0.5).abs() < 1e-12 && x[1].abs() < 1e-12);
        assert!(solve_spd(&[1.0, 2.0, 2.0, 1.0], &[1.0, 1.0]).is_none());
    }
}
