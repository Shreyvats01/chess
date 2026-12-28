//! Habits: the mistakes a player repeats, and whether they still do.
//!
//! [`derive`] replays the recorded games in the order they were played and
//! follows one [`Tracker`] per habit. Nothing is stored: adding an old game,
//! or changing a rule, gives the same answer as if it had always been so.
//!
//! What counts as one chance:
//!
//! - missing something: each position whose only good move was that idea;
//! - allowing something: each game with enough judged moves.
//!
//! The rules' numbers were set with `coach-tools simulate-habits`, so that
//! "fixed" is rarely said of a habit that is still there and rarely has to
//! be taken back.

use std::collections::{BTreeMap, HashMap, HashSet};

use serde::{Deserialize, Serialize};

use super::{MOTIFS, Motif, split_loss};
use crate::{
    store::{MomentGameRow, MomentRow},
    util::{DAY_MS, beta_cdf},
};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord, Serialize, Deserialize)]
pub enum HabitKind {
    /// The player does not see it.
    Missed,
    /// The player lets the opponent do it.
    Allowed,
}

impl HabitKind {
    pub fn as_str(self) -> &'static str {
        match self {
            HabitKind::Missed => "missed",
            HabitKind::Allowed => "allowed",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum HabitStatus {
    /// Just formed: not enough chances since to say more.
    New,
    Active,
    /// Happening less than when it formed.
    Improving,
    /// Clearly less often than when it formed, with little doubt.
    Fixed,
    /// It was fixed, and came back.
    Returned,
}

/// Why a mistake happened, as far as the record can tell.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord, Serialize, Deserialize)]
pub enum Cause {
    /// Played short of time.
    TimeTrouble,
    /// Played much faster than usual with time to spare.
    Rushed,
    /// Most players at the player's level find this one: they know it, and
    /// did not look.
    Overlooked,
    /// Neither: it was not seen.
    BlindSpot,
}

/// A chance that this share of players at the player's level take is one
/// they know how to take.
const KNOWN: f64 = 0.6;
/// One that fewer than this take is beyond them for now: neither missing it
/// nor finding it says anything about a habit.
const BEYOND: f64 = 0.15;

/// Whether the best move at `m` is one hardly anyone at the player's level
/// finds.
pub fn beyond_level(m: &MomentRow) -> bool {
    m.p_best.is_some_and(|p| p < BEYOND)
}

/// Why the mistake at `m` happened.
pub fn cause(m: &MomentRow, g: &MomentGameRow, kind: HabitKind) -> Cause {
    if super::low_clock(m.clock_ms, g.base_ms) == Some(true) {
        return Cause::TimeTrouble;
    }
    if let (Some(think), Some(usual), Some(clock), Some(base)) = (m.think_ms, g.think_ms, m.clock_ms, g.base_ms)
        && 3 * think < usual
        && 4 * clock > base
    {
        return Cause::Rushed;
    }
    // How many find the best move says nothing about what another allows.
    if kind == HabitKind::Missed && m.p_best.is_some_and(|p| p >= KNOWN) {
        return Cause::Overlooked;
    }
    Cause::BlindSpot
}

/// The numbers a tracker goes by.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Rules {
    /// A habit forms at this many misses in this many games, within
    /// [`FORM_DAYS`], when it happens at least `form_rate` of the time.
    pub form_misses: usize,
    pub form_games: usize,
    pub form_rate: f64,
    /// Evidence counts half after this many further chances.
    pub half_life: f64,
    /// Weight, in chances, of what was believed before.
    pub prior: f64,
    /// Fixed: happening at most this share as often as when it formed...
    pub fixed_share: f64,
    /// ... or this rarely ...
    pub fixed_rate: f64,
    /// ... with this probability, over at least so many chances and games.
    pub fixed_p: f64,
    pub fixed_chances: u32,
    pub fixed_games: u32,
    /// Came back: two misses since, and this improbable to be fixed still.
    pub returned_p: f64,
    /// Improving: this probable to happen less, over so many chances.
    pub improving_p: f64,
    pub improving_chances: u32,
}

/// The days within which the first mistakes of a habit must fall.
pub const FORM_DAYS: i64 = 120;
/// Chances since forming (or coming back) before a habit's course is told.
const SETTLE: u32 = 3;
/// Chances after which a fixed habit counts as gone for good. A few that
/// had not changed are called fixed by luck, and most show it by then.
const KEPT_CHANCES: u32 = 5;
/// "Improving": below this share of the rate it formed at, with
/// [`Rules::improving_p`].
const IMPROVING_SHARE: f64 = 0.8;

impl Rules {
    pub fn of(kind: HabitKind) -> Self {
        match kind {
            HabitKind::Missed => Self {
                form_misses: 3,
                form_games: 2,
                form_rate: 0.25,
                half_life: 25.0,
                prior: 4.0,
                fixed_share: 0.6,
                fixed_rate: 0.12,
                fixed_p: 0.8,
                fixed_chances: 8,
                fixed_games: 3,
                returned_p: 0.4,
                improving_p: 0.8,
                improving_chances: 6,
            },
            HabitKind::Allowed => Self {
                form_misses: 3,
                form_games: 3,
                form_rate: 0.1,
                half_life: 30.0,
                prior: 6.0,
                fixed_share: 0.65,
                fixed_rate: 0.04,
                fixed_p: 0.85,
                fixed_chances: 10,
                fixed_games: 10,
                returned_p: 0.5,
                improving_p: 0.9,
                improving_chances: 10,
            },
        }
    }
}

/// One habit's course, chance by chance.
#[derive(Debug, Clone)]
pub struct Tracker {
    rules: Rules,
    /// Discounted misses and holds: since it formed, once it has.
    missed: f64,
    held: f64,
    /// What was believed before them: the player's average rate, then the
    /// rate the habit formed at. A habit is taken to persist until its
    /// chances say otherwise.
    prior: f64,
    formed: Option<(i64, f64)>,
    pub status: HabitStatus,
    /// Every status it had, and since when.
    pub changes: Vec<(i64, HabitStatus)>,
    /// Chances since it formed.
    since: u32,
    /// Chances and games since it formed, or came back.
    chances: u32,
    games: u32,
    last_game: u32,
    misses_since_fixed: u32,
    /// Chances since it was fixed, and when it had first stayed so for
    /// [`KEPT_CHANCES`] of them.
    fixed_for: u32,
    kept: Option<i64>,
    /// The first misses, for forming.
    early: Vec<(i64, u32)>,
}

impl Tracker {
    pub fn new(rules: Rules) -> Self {
        Self {
            rules,
            missed: 0.0,
            held: 0.0,
            prior: 0.5,
            formed: None,
            status: HabitStatus::New,
            changes: Vec::new(),
            since: 0,
            chances: 0,
            games: 0,
            last_game: u32::MAX,
            misses_since_fixed: 0,
            fixed_for: 0,
            kept: None,
            early: Vec::new(),
        }
    }

    /// How often it happens now, given a chance.
    pub fn rate(&self) -> f64 {
        (self.prior * self.rules.prior + self.missed) / (self.rules.prior + self.missed + self.held)
    }

    /// The probability that it happens at most `x` of the time.
    pub fn p_below(&self, x: f64) -> f64 {
        let k = self.rules.prior;
        beta_cdf(self.prior * k + self.missed, (1.0 - self.prior) * k + self.held, x)
    }

    /// When it formed, and how often it happened then.
    pub fn formed(&self) -> Option<(i64, f64)> {
        self.formed
    }

    /// How rarely it must happen to be fixed.
    pub fn target(&self) -> f64 {
        self.formed.map_or(0.0, |(_, r)| (r * self.rules.fixed_share).max(self.rules.fixed_rate))
    }

    /// The rate expected before any evidence of its own: call before
    /// [`Tracker::step`] while the habit has not formed.
    pub fn expect(&mut self, base: f64) {
        if self.formed.is_none() {
            self.prior = base;
        }
    }

    fn set(&mut self, at_ms: i64, status: HabitStatus) {
        if self.status != status || self.changes.is_empty() {
            self.status = status;
            self.changes.push((at_ms, status));
        }
    }

    /// One chance, in game number `game`: did it happen again?
    pub fn step(&mut self, at_ms: i64, game: u32, missed: bool) {
        let keep = 0.5f64.powf(1.0 / self.rules.half_life);
        self.missed = self.missed * keep + f64::from(u8::from(missed));
        self.held = self.held * keep + f64::from(u8::from(!missed));
        let Some((_, formed_rate)) = self.formed else {
            if missed {
                self.early.push((at_ms, game));
                self.early.retain(|(t, _)| at_ms - t <= FORM_DAYS * DAY_MS);
                let games = self.early.iter().map(|(_, g)| g).collect::<HashSet<_>>().len();
                let rate = self.rate();
                if self.early.len() >= self.rules.form_misses
                    && games >= self.rules.form_games
                    && rate >= self.rules.form_rate
                {
                    self.formed = Some((at_ms, rate));
                    self.prior = rate;
                    (self.missed, self.held) = (0.0, 0.0);
                    self.set(at_ms, HabitStatus::New);
                }
            }
            return;
        };
        self.since += 1;
        self.chances += 1;
        if game != self.last_game {
            self.games += 1;
            self.last_game = game;
        }
        let p_fixed = self.p_below(self.target());
        if self.status == HabitStatus::Fixed {
            self.misses_since_fixed += u32::from(missed);
            if self.misses_since_fixed >= 2 && p_fixed < self.rules.returned_p {
                (self.chances, self.games) = (0, 0);
                self.set(at_ms, HabitStatus::Returned);
                return;
            }
            self.fixed_for += 1;
            if self.fixed_for >= KEPT_CHANCES {
                self.kept.get_or_insert(at_ms);
            }
            return;
        }
        if self.chances >= self.rules.fixed_chances
            && self.games >= self.rules.fixed_games
            && p_fixed >= self.rules.fixed_p
        {
            (self.misses_since_fixed, self.fixed_for) = (0, 0);
            self.set(at_ms, HabitStatus::Fixed);
        } else if self.chances >= self.rules.improving_chances
            && self.p_below(formed_rate * IMPROVING_SHARE) >= self.rules.improving_p
        {
            self.set(at_ms, HabitStatus::Improving);
        } else if self.chances >= SETTLE && self.status != HabitStatus::Returned {
            self.set(at_ms, HabitStatus::Active);
        }
    }

    /// Chances in a row the player must take for it to be fixed (`None`
    /// when it is, or when that is too far off to say).
    pub fn needed(&self) -> Option<u32> {
        const FAR: u32 = 60;
        if self.formed.is_none() || self.status == HabitStatus::Fixed {
            return None;
        }
        let mut t = self.clone();
        (1..=FAR).find(|n| {
            // Each in a game of its own.
            t.step(0, u32::MAX - n, false);
            t.status == HabitStatus::Fixed
        })
    }
}

/// How well a rate that follows each habit foretells the next chance,
/// against the player's average rate: the check that habits are real.
#[derive(Debug, Clone, Copy, Default, PartialEq, Serialize, Deserialize)]
pub struct HabitCheck {
    pub chances: u32,
    /// Mean log-loss per chance.
    pub loss: f64,
    pub base_loss: f64,
}

/// A player's rate over everything, by discounted counts.
struct Average {
    missed: f64,
    total: f64,
    keep: f64,
}

impl Average {
    fn new(rate: f64, weight: f64, half_life: f64) -> Self {
        Self { missed: rate * weight, total: weight, keep: 0.5f64.powf(1.0 / half_life) }
    }

    fn rate(&self) -> f64 {
        (self.missed / self.total).clamp(0.01, 0.95)
    }

    fn add(&mut self, missed: bool) {
        // Never less certain than at the start.
        self.missed = self.missed * self.keep + f64::from(u8::from(missed));
        self.total = self.total * self.keep + 1.0;
    }
}

/// A mistake that belongs to a habit.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct HabitMoment {
    pub game: String,
    pub ply: u32,
    pub at_ms: i64,
    /// Before the player's move.
    pub fen: String,
    pub played: String,
    pub best: String,
    /// The blunder check stopped it.
    pub caught: bool,
    pub cause: Cause,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct CauseCount {
    pub cause: Cause,
    pub count: u32,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Habit {
    /// "missed:fork".
    pub key: String,
    pub kind: HabitKind,
    pub motif: String,
    /// "You miss forks".
    pub label: String,
    /// "Mostly with a knight, in the endgame." or empty.
    pub detail: String,
    /// "You missed 4 of your last 6 chances."
    pub summary: String,
    /// What to do about it in a game, or for something missed, what gave
    /// it away.
    pub advice: String,
    /// "forks".
    pub noun: String,
    pub skill: String,
    pub status: HabitStatus,
    /// No chance in a long time: nothing new can be said.
    pub dormant: bool,
    /// How often it happens now, given a chance, and when it formed.
    pub rate: f64,
    pub formed_rate: f64,
    /// Rate at which it counts as fixed.
    pub target: f64,
    /// The last few chances, and how many went wrong.
    pub recent_chances: u32,
    pub recent_misses: u32,
    pub chances: u32,
    pub misses: u32,
    /// The share of players at the player's level who miss chances like
    /// the last few, from the coach brain. `None` until it has read enough.
    pub peer_rate: Option<f64>,
    /// Expected points it costs per game now.
    pub cost: f64,
    /// Probability that it is not fixed yet.
    pub active_p: f64,
    /// Chances in a row to take for it to be fixed.
    pub needed: Option<u32>,
    pub causes: Vec<CauseCount>,
    pub formed_ms: i64,
    /// Since when it has its status.
    pub status_ms: i64,
    /// When it had first been fixed for a while. It stays, even if the
    /// habit comes back.
    #[serde(default)]
    pub kept_ms: Option<i64>,
    pub last_ms: i64,
    /// The share of the last few chances that went wrong, at each chance
    /// since it formed (the latest). Plain counts, so that it agrees with
    /// what the player remembers; `rate` is the more careful estimate the
    /// status goes by.
    pub curve: Vec<f64>,
    /// Its mistakes, the latest first.
    pub moments: Vec<HabitMoment>,
    /// For something missed: the chances taken since it formed, the latest
    /// first.
    pub taken: Vec<HabitTaken>,
}

/// A chance the player took, of a kind they tend to miss.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct HabitTaken {
    pub game: String,
    pub ply: u32,
    /// How many in a row that made.
    pub streak: u32,
}

impl Habit {
    /// Points a game that fixing it is expected to save.
    pub fn priority(&self) -> f64 {
        let boost = if self.status == HabitStatus::Returned { 1.5 } else { 1.0 };
        if self.dormant { 0.0 } else { self.cost * self.active_p * boost }
    }
}

/// What one game did to a habit.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct GameHabit {
    pub key: String,
    pub kind: HabitKind,
    /// "You miss forks", and "forks".
    pub label: String,
    pub noun: String,
    /// Its chances in the game, and how many went wrong.
    pub chances: u32,
    pub misses: u32,
    /// The status it took in this game, if that changed: `New` when the
    /// game is the one that made it a habit.
    pub became: Option<HabitStatus>,
}

/// Habits and what they rest on.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct Habits {
    /// The most costly first; fixed and dormant ones last.
    pub habits: Vec<Habit>,
    pub games: u32,
    /// Expected points lost to mistakes of every kind per game, over the
    /// last [`Habits::window`] games and the same number before them. All
    /// mistakes, not the habits' own: a habit is noticed *because* it was
    /// frequent, so its cost falls afterwards even if nothing changed.
    pub lost_now: Option<f64>,
    pub lost_before: Option<f64>,
    pub window: u32,
    /// For chances to take, and for games in which to allow something.
    pub check_missed: HabitCheck,
    pub check_allowed: HabitCheck,
}

/// Recent chances told in numbers ("2 of your last 10"). A game says less
/// than a chance to take, so more of them are told.
fn recent(kind: HabitKind) -> usize {
    match kind {
        HabitKind::Missed => 10,
        HabitKind::Allowed => 20,
    }
}
/// Days without a chance after which a habit is dormant.
const DORMANT_DAYS: i64 = 180;
/// Judged moves for a game to count as one where something could be allowed.
const GAME_MOVES: u32 = 10;
const ENDGAME_MOVES: u32 = 5;
/// Days after which a game counts half towards what a habit costs.
const COST_HALF_LIFE_DAYS: f64 = 60.0;
/// Points kept of a habit's curve, and mistakes listed.
const CURVE: usize = 30;
/// The latest chances to compare with players at the same level, and the
/// fewest that say anything.
const PEERS: usize = 30;
const MIN_PEERS: usize = 5;
const LISTED: usize = 40;

struct Course {
    tracker: Tracker,
    /// Chances: when, and whether it happened.
    chances: Vec<(i64, bool)>,
    /// The share of players at the player's level who take each, for those
    /// the coach brain has read.
    peers: Vec<f64>,
    moments: Vec<HabitMoment>,
    taken: Vec<HabitTaken>,
    /// Chances in a row, up to now, that did not go wrong.
    streak: u32,
    cost: f64,
    pieces: Vec<Option<String>>,
    phases: Vec<String>,
}

fn is_endgame(m: &Motif) -> bool {
    m.id.ends_with("_endgame")
}

/// How it has gone lately, in one sentence.
fn summary(kind: HabitKind, misses: u32, chances: u32) -> String {
    match (kind, misses) {
        (HabitKind::Missed, 0) => format!("You took your last {chances} chances."),
        (HabitKind::Missed, _) => format!("You missed {misses} of your last {chances} chances."),
        (HabitKind::Allowed, 0) => format!("Not in your last {chances} games."),
        (HabitKind::Allowed, _) => format!("It happened in {misses} of your last {chances} games."),
    }
}

/// The key of a habit.
pub fn key(kind: HabitKind, motif: &str) -> String {
    format!("{}:{motif}", kind.as_str())
}

/// The habit a key names.
pub fn parse_key(key: &str) -> Option<(HabitKind, &'static Motif)> {
    let (kind, id) = key.split_once(':')?;
    let kind = match kind {
        "missed" => HabitKind::Missed,
        "allowed" => HabitKind::Allowed,
        _ => return None,
    };
    let m = super::motif(id)?;
    (kind == HabitKind::Missed || !m.allowed.is_empty()).then_some((kind, m))
}

/// The value most of `items` share, when there are enough to say so.
fn mostly<'a, T: Ord>(items: impl Iterator<Item = &'a T>, share: f64) -> Option<&'a T> {
    let mut counts: BTreeMap<&T, u32> = BTreeMap::new();
    let mut n = 0u32;
    for i in items {
        *counts.entry(i).or_default() += 1;
        n += 1;
    }
    let (best, k) = counts.into_iter().max_by_key(|(_, k)| *k)?;
    (n >= 4 && f64::from(k) >= share * f64::from(n)).then_some(best)
}

fn detail(kind: HabitKind, m: &Motif, c: &Course) -> String {
    let mut parts = Vec::new();
    let telling = matches!(m.id, "fork" | "pin" | "skewer" | "discovered" | "loose" | "trapped" | "mate_in_one");
    if telling && let Some(Some(piece)) = mostly(c.pieces.iter(), 0.7) {
        parts.push(match (m.id, kind) {
            ("loose", HabitKind::Missed) => format!("their {piece}s"),
            ("loose", HabitKind::Allowed) => format!("your {piece}s"),
            _ => format!("with a {piece}"),
        });
    }
    if !is_endgame(m)
        && let Some(phase) = mostly(c.phases.iter(), 0.7)
    {
        parts.push(format!("in the {phase}"));
    }
    match mostly(c.moments.iter().map(|m| &m.cause), 0.6) {
        Some(Cause::TimeTrouble) => parts.push("when you are short of time".into()),
        Some(Cause::Rushed) => parts.push("when you move fast".into()),
        Some(Cause::Overlooked) => parts.push("in positions most players at your level get right".into()),
        _ => {}
    }
    if parts.is_empty() { String::new() } else { format!("Mostly {}.", parts.join(", ")) }
}

/// The most games in [`Habits::window`], and the fewest worth comparing.
const WINDOW: usize = 20;
const MIN_WINDOW: usize = 5;

/// Expected points lost per game lately, before that, and over how many
/// games each.
fn points_lost(games: &[MomentGameRow], by_game: &HashMap<&str, Vec<&MomentRow>>) -> (Option<f64>, Option<f64>, u32) {
    let lost = |games: &[MomentGameRow]| -> f64 {
        let sum: f64 = games
            .iter()
            .filter_map(|g| by_game.get(g.game.as_str()))
            .flatten()
            .filter(|m| m.kind == "mistake")
            .map(|m| m.ep_loss.max(0.0))
            .sum();
        sum / games.len() as f64
    };
    let window = (games.len() / 2).min(WINDOW);
    if window < MIN_WINDOW {
        return (None, None, 0);
    }
    let (before, now) = games[games.len() - 2 * window..].split_at(window);
    (Some(lost(now)), Some(lost(before)), window as u32)
}

/// Every habit in `moments` (in the order they happened), as of the latest
/// game. Mistakes before a key's time in `since` are left out: the player
/// asked to forget them.
pub fn derive(games: &[MomentGameRow], moments: &[MomentRow], since: &HashMap<String, i64>) -> Habits {
    let (courses, mut out, _) = replay(games, moments, since, None);
    conclude(courses, games, &mut out);
    out
}

/// Every chance there was, by the habit's key, whether it is a habit or
/// not: when, and whether it went wrong.
pub fn chances(
    games: &[MomentGameRow],
    moments: &[MomentRow],
    since: &HashMap<String, i64>,
) -> HashMap<String, Vec<(i64, bool)>> {
    let (courses, _, _) = replay(games, moments, since, None);
    courses.into_iter().map(|((kind, id), c)| (key(kind, id), c.chances)).collect()
}

/// What the game `id` did to the player's habits: those that had a chance
/// to happen in it, the ones it made or changed first.
pub fn derive_game(
    games: &[MomentGameRow],
    moments: &[MomentRow],
    since: &HashMap<String, i64>,
    id: &str,
) -> Vec<GameHabit> {
    let (_, _, mut watched) = replay(games, moments, since, Some(id));
    watched.sort_by_key(|w| (w.became.is_none(), w.misses == 0));
    watched
}

type Courses = BTreeMap<(HabitKind, &'static str), Course>;

fn replay(
    games: &[MomentGameRow],
    moments: &[MomentRow],
    since: &HashMap<String, i64>,
    watch: Option<&str>,
) -> (Courses, Habits, Vec<GameHabit>) {
    let mut watched: Vec<GameHabit> = Vec::new();
    let mut out = Habits { games: games.len() as u32, ..Habits::default() };
    let mut courses = Courses::new();
    let Some(now) = games.iter().map(|g| g.at_ms).max() else { return (courses, out, watched) };
    let mut by_game: HashMap<&str, Vec<&MomentRow>> = HashMap::new();
    for m in moments {
        by_game.entry(m.game.as_str()).or_default().push(m);
    }
    (out.lost_now, out.lost_before, out.window) = points_lost(games, &by_game);
    // Players miss about four in ten; they allow a given idea in one game
    // in twenty or so. Their own games soon say better.
    let mut average = [Average::new(0.4, 8.0, 100.0), Average::new(0.05, 40.0, 600.0)];
    let mut checks = [HabitCheck::default(); 2];

    for (n, g) in games.iter().enumerate() {
        let n = n as u32;
        let w = cost_weight(now, g);
        let rows = by_game.get(g.game.as_str()).map(Vec::as_slice).unwrap_or_default();
        let forgotten = |kind, id| since.get(&key(kind, id)).is_some_and(|&t| g.at_ms <= t);
        // `at` is the ply of a chance to take.
        let mut chance =
            |kind: HabitKind, m: &'static Motif, bad: &[&MomentRow], peers: Option<f64>, at: Option<u32>| {
                let c = courses.entry((kind, m.id)).or_insert_with(|| Course {
                    tracker: Tracker::new(Rules::of(kind)),
                    chances: Vec::new(),
                    peers: Vec::new(),
                    moments: Vec::new(),
                    taken: Vec::new(),
                    streak: 0,
                    cost: 0.0,
                    pieces: Vec::new(),
                    phases: Vec::new(),
                });
                let k = kind as usize;
                let missed = !bad.is_empty();
                let base = average[k].rate();
                c.tracker.expect(base);
                let loss = |p: f64| if missed { -p.ln() } else { -(1.0 - p).ln() };
                checks[k].chances += 1;
                checks[k].loss += loss(c.tracker.rate().clamp(0.005, 0.995));
                checks[k].base_loss += loss(base);
                average[k].add(missed);
                let before = c.tracker.changes.len();
                c.tracker.step(g.at_ms, n, missed);
                if watch == Some(g.game.as_str()) && c.tracker.formed().is_some() {
                    let became = (c.tracker.changes.len() > before).then_some(c.tracker.status);
                    let id = key(kind, m.id);
                    if let Some(w) = watched.iter_mut().find(|w| w.key == id) {
                        w.chances += 1;
                        w.misses += u32::from(missed);
                        w.became = became.or(w.became);
                    } else {
                        watched.push(GameHabit {
                            key: id,
                            kind,
                            label: m.label(kind).to_string(),
                            noun: m.noun.to_string(),
                            chances: 1,
                            misses: u32::from(missed),
                            became,
                        });
                    }
                }
                c.chances.push((g.at_ms, missed));
                c.streak = if missed { 0 } else { c.streak + 1 };
                if let Some(ply) = at.filter(|_| !missed && c.tracker.formed().is_some()) {
                    c.taken.push(HabitTaken { game: g.game.clone(), ply, streak: c.streak });
                }
                c.peers.extend(peers);
                for b in bad {
                    let caught = b.kind == "caught";
                    let (chance_loss, allowed_loss) = split_loss(b.ep_loss, b.gap);
                    let (loss, piece) = match kind {
                        HabitKind::Missed => (chance_loss, &b.reading.chance_piece),
                        HabitKind::Allowed => (allowed_loss, &b.reading.allowed_piece),
                    };
                    if !caught {
                        c.cost += w * loss;
                    }
                    c.pieces.push(piece.clone());
                    c.phases.push(b.phase.clone());
                    c.moments.push(HabitMoment {
                        game: b.game.clone(),
                        ply: b.ply,
                        at_ms: g.at_ms,
                        fen: b.fen.clone(),
                        played: b.played.clone(),
                        best: b.best.clone(),
                        caught,
                        cause: cause(b, g, kind),
                    });
                }
            };

        // Chances to take: one per position. A move taken back leaves two
        // rows there; any that went wrong counts.
        let mut i = 0;
        while i < rows.len() {
            let ply = rows[i].ply;
            let here: Vec<&MomentRow> = rows[i..].iter().take_while(|m| m.ply == ply).copied().collect();
            i += here.len();
            let Some(m) = here.iter().find_map(|m| super::motif(m.reading.chance.as_deref()?)) else { continue };
            if forgotten(HabitKind::Missed, m.id) || here.iter().any(|m| beyond_level(m)) {
                continue;
            }
            let bad: Vec<&MomentRow> = here
                .iter()
                .filter(|m| m.kind != "found")
                .max_by_key(|m| m.kind == "mistake")
                .copied()
                .into_iter()
                .collect();
            chance(HabitKind::Missed, m, &bad, here[0].p_best, Some(ply));
        }
        // Games in which something could be allowed.
        for m in MOTIFS.iter().filter(|m| !m.allowed.is_empty()) {
            let enough =
                if is_endgame(m) { g.moves[2] >= ENDGAME_MOVES } else { g.moves.iter().sum::<u32>() >= GAME_MOVES };
            let bad: Vec<&MomentRow> =
                rows.iter().filter(|r| r.reading.allowed.as_deref() == Some(m.id)).copied().collect();
            if (enough || !bad.is_empty()) && !forgotten(HabitKind::Allowed, m.id) {
                chance(HabitKind::Allowed, m, &bad, None, None);
            }
        }
    }

    for c in &mut checks {
        if c.chances > 0 {
            c.loss /= f64::from(c.chances);
            c.base_loss /= f64::from(c.chances);
        }
    }
    [out.check_missed, out.check_allowed] = checks;
    (courses, out, watched)
}

/// What a game counts towards what a habit costs now.
fn cost_weight(now: i64, g: &MomentGameRow) -> f64 {
    0.5f64.powf((now - g.at_ms) as f64 / (COST_HALF_LIFE_DAYS * DAY_MS as f64))
}

/// The habits among the courses, as they stand after the last game.
fn conclude(courses: Courses, games: &[MomentGameRow], out: &mut Habits) {
    let Some(now) = games.iter().map(|g| g.at_ms).max() else { return };
    let weight: f64 = games.iter().map(|g| cost_weight(now, g)).sum();
    for ((kind, id), mut c) in courses {
        let (Some((formed_ms, formed_rate)), Some(m)) = (c.tracker.formed(), super::motif(id)) else { continue };
        let detail = detail(kind, m, &c);
        let window = |end: usize| &c.chances[end.saturating_sub(recent(kind))..end];
        let share = |w: &[(i64, bool)]| w.iter().filter(|(_, bad)| *bad).count() as f64 / w.len().max(1) as f64;
        let recent = window(c.chances.len());
        // Its first chances since it formed: at least the one that made it.
        let formed_at = c.chances.len() - c.tracker.since as usize;
        let curve = (formed_at.max((c.chances.len() + 1).saturating_sub(CURVE))..=c.chances.len())
            .map(|n| share(window(n)))
            .collect();
        let peers = &c.peers[c.peers.len().saturating_sub(PEERS)..];
        let recent_misses = recent.iter().filter(|(_, bad)| *bad).count() as u32;
        let last_ms = c.chances.last().map_or(formed_ms, |(t, _)| *t);
        let mut causes: BTreeMap<Cause, u32> = BTreeMap::new();
        for m in &c.moments {
            *causes.entry(m.cause).or_default() += 1;
        }
        let t = &c.tracker;
        let misses = c.moments.len() as u32;
        c.moments.reverse();
        c.moments.truncate(LISTED);
        c.taken.reverse();
        c.taken.truncate(LISTED);
        out.habits.push(Habit {
            key: key(kind, id),
            kind,
            motif: id.to_string(),
            label: m.label(kind).to_string(),
            detail,
            noun: m.noun.to_string(),
            skill: m.skill.to_string(),
            status: t.status,
            dormant: now - last_ms > DORMANT_DAYS * DAY_MS,
            rate: t.rate(),
            formed_rate,
            target: t.target(),
            recent_chances: recent.len() as u32,
            recent_misses,
            summary: summary(kind, recent_misses, recent.len() as u32),
            advice: if kind == HabitKind::Allowed { m.guard } else { m.cue }.to_string(),
            chances: c.chances.len() as u32,
            misses,
            peer_rate: (peers.len() >= MIN_PEERS).then(|| 1.0 - peers.iter().sum::<f64>() / peers.len() as f64),
            cost: c.cost / weight,
            active_p: 1.0 - t.p_below(t.target()),
            needed: t.needed(),
            causes: causes.into_iter().map(|(cause, count)| CauseCount { cause, count }).collect(),
            formed_ms,
            status_ms: t.changes.last().map_or(formed_ms, |(at, _)| *at),
            kept_ms: t.kept,
            last_ms,
            curve,
            moments: c.moments,
            taken: c.taken,
        });
    }
    let rank = |h: &Habit| (h.dormant, h.status == HabitStatus::Fixed);
    out.habits.sort_by(|a, b| rank(a).cmp(&rank(b)).then(b.priority().total_cmp(&a.priority())));
}

#[cfg(test)]
mod tests {
    use super::super::Reading;
    use super::*;

    const DAY: i64 = DAY_MS;

    fn game(n: i64) -> MomentGameRow {
        MomentGameRow {
            game: format!("g{n}"),
            at_ms: n * DAY,
            base_ms: Some(600_000),
            think_ms: Some(9_000),
            moves: [5, 20, 10],
        }
    }

    fn fork(n: i64, ply: u32, kind: &str) -> MomentRow {
        MomentRow {
            game: format!("g{n}"),
            ply,
            kind: kind.into(),
            ep_loss: if kind == "found" { 0.0 } else { 0.4 },
            gap: 0.3,
            phase: "middlegame".into(),
            clock_ms: Some(400_000),
            think_ms: Some(8_000),
            reading: Reading { chance: Some("fork".into()), chance_piece: Some("knight".into()), ..Reading::default() },
            ..MomentRow::default()
        }
    }

    fn of(games: i64, moments: &[MomentRow]) -> Habits {
        derive(&(0..games).map(game).collect::<Vec<_>>(), moments, &HashMap::new())
    }

    #[test]
    fn a_habit_needs_three_mistakes_in_two_games() {
        let one_game: Vec<_> = [11, 21, 31, 41].map(|p| fork(0, p, "mistake")).to_vec();
        assert!(of(5, &one_game).habits.is_empty());
        let h = of(5, &[fork(0, 11, "mistake"), fork(0, 21, "mistake"), fork(1, 11, "mistake"), fork(1, 21, "found")]);
        let h = &h.habits[0];
        assert_eq!((h.key.as_str(), h.label.as_str(), h.status), ("missed:fork", "You miss forks", HabitStatus::New));
        assert_eq!((h.chances, h.misses, h.recent_chances, h.recent_misses), (4, 3, 4, 3));
        assert_eq!(h.skill, "forks");
        // Three mistakes among very many chances are not a habit.
        let rare: Vec<_> = (0..60).map(|n| fork(n, 11, if n % 20 == 0 { "mistake" } else { "found" })).collect();
        assert!(of(60, &rare).habits.is_empty());
        // Nor are three over more than FORM_DAYS.
        let slow: Vec<_> = [0, 90, 180].map(|n| fork(n, 11, "mistake")).to_vec();
        assert!(of(200, &slow).habits.is_empty());
    }

    #[test]
    fn it_is_fixed_by_chances_taken_and_returns_when_it_happens_again() {
        let mut rows: Vec<_> = (0..4).map(|n| fork(n, 11, "mistake")).collect();
        let formed = of(4, &rows).habits.remove(0);
        assert_eq!(formed.status, HabitStatus::New);
        let needed = formed.needed.expect("a way to fix it");
        assert!((8..=20).contains(&needed), "{needed}");
        // Time without a chance fixes nothing.
        assert_ne!(of(120, &rows).habits[0].status, HabitStatus::Fixed);
        for n in 0..i64::from(needed) {
            rows.push(fork(4 + n, 11, "found"));
        }
        let almost = of(200, &rows[..rows.len() - 1]).habits.remove(0);
        assert_eq!((almost.status, almost.needed), (HabitStatus::Improving, Some(1)));
        let h = of(4 + i64::from(needed), &rows).habits.remove(0);
        assert_eq!((h.status, h.needed), (HabitStatus::Fixed, None));
        assert!(h.rate <= h.target && h.rate < h.formed_rate / 2.0);
        assert!(h.cost < formed.cost);
        // One slip does not undo it; more do.
        let next = 4 + i64::from(needed);
        rows.push(fork(next, 11, "mistake"));
        assert_eq!(of(next + 1, &rows).habits[0].status, HabitStatus::Fixed);
        for i in 1..4 {
            rows.push(fork(next + i, 11, "mistake"));
        }
        let h = of(next + 4, &rows).habits.remove(0);
        assert_eq!(h.status, HabitStatus::Returned);
        assert!(h.needed.is_some());
    }

    #[test]
    fn a_habit_is_kept_off_after_five_more_chances() {
        let mut rows = vec![fork(0, 11, "mistake"), fork(1, 11, "mistake"), fork(2, 11, "mistake")];
        let needed = i64::from(of(3, &rows).habits[0].needed.unwrap());
        rows.extend((0..needed + 5).map(|n| fork(3 + n, 11, "found")));
        let fixed = 3 + needed;
        assert_eq!(of(fixed, &rows[..fixed as usize]).habits[0].status, HabitStatus::Fixed);
        assert_eq!(of(fixed + 4, &rows[..rows.len() - 1]).habits[0].kept_ms, None);
        assert_eq!(of(fixed + 5, &rows).habits[0].kept_ms, Some((fixed + 4) * DAY));
        // Coming back does not undo it.
        rows.extend((0..12).map(|n| fork(fixed + 5 + n, 11, "mistake")));
        let h = of(fixed + 17, &rows).habits.remove(0);
        assert_eq!((h.status, h.kept_ms), (HabitStatus::Returned, Some((fixed + 4) * DAY)));
    }

    #[test]
    fn the_order_games_were_added_in_does_not_matter() {
        // The store returns moments in played order, however they came; a
        // habit depends on that order only.
        let rows: Vec<_> = (0..30).map(|n| fork(n, 11, if n < 5 { "mistake" } else { "found" })).collect();
        let a = of(30, &rows);
        assert_eq!(a.habits[0].status, HabitStatus::Fixed);
        let reversed: Vec<_> = (0..30).map(|n| fork(n, 11, if n < 25 { "found" } else { "mistake" })).collect();
        assert!(of(30, &reversed).habits.iter().all(|h| h.status != HabitStatus::Fixed));
    }

    #[test]
    fn a_move_taken_back_is_one_chance_that_needed_help() {
        let mut rows = Vec::new();
        for n in 0..3 {
            rows.push(fork(n, 11, "caught"));
        }
        let h = of(3, &rows).habits.remove(0);
        assert_eq!((h.chances, h.misses), (3, 3));
        assert!(h.moments.iter().all(|m| m.caught));
        assert_eq!(h.cost, 0.0, "nothing was lost");
        // Caught, then another mistake there: still one chance.
        rows.push(fork(2, 11, "mistake"));
        rows.sort_by(|a, b| (&a.game, a.ply, &a.kind).cmp(&(&b.game, b.ply, &b.kind)));
        let h = of(3, &rows).habits.remove(0);
        assert_eq!((h.chances, h.misses), (3, 3));
        assert!(h.cost > 0.0);
    }

    #[test]
    fn allowing_something_counts_by_game() {
        let hang = |n: i64, ply| MomentRow {
            reading: Reading {
                allowed: Some("loose".into()),
                allowed_piece: Some("bishop".into()),
                ..Reading::default()
            },
            gap: 0.0,
            think_ms: Some(1_000),
            ..fork(n, ply, "mistake")
        };
        let rows: Vec<_> = (0..12).filter(|n| n % 2 == 0).flat_map(|n| [hang(n, 21), hang(n, 31)]).collect();
        let h = of(12, &rows).habits.remove(0);
        assert_eq!((h.key.as_str(), h.kind), ("allowed:loose", HabitKind::Allowed));
        assert_eq!((h.chances, h.misses), (12, 12), "a game is one chance, however often it happens in it");
        assert_eq!((h.recent_chances, h.recent_misses), (12, 6));
        assert_eq!(h.summary, "It happened in 6 of your last 12 games.");
        // The curve ends where the summary says, and starts at the third miss.
        assert_eq!(h.curve.last(), Some(&0.5));
        let third = h.curve.len();
        assert_eq!(h.curve[0], 3.0 / (12 - third + 1) as f64);
        assert_eq!(h.detail, "Mostly your bishops, in the middlegame, when you move fast.");
        assert_eq!(h.causes, vec![CauseCount { cause: Cause::Rushed, count: 12 }]);
        assert!((h.cost - 0.4).abs() < 0.1, "two at 0.4 every other game: {}", h.cost);
        assert_eq!(h.moments[0].game, "g10");
        assert_eq!(h.moments[0].ply, 31);
    }

    #[test]
    fn forgetting_starts_the_habit_over() {
        let rows: Vec<_> = (0..10).map(|n| fork(n, 11, "mistake")).collect();
        let games: Vec<_> = (0..10).map(game).collect();
        let since = |n: i64| HashMap::from([("missed:fork".to_string(), n * DAY)]);
        assert_eq!(derive(&games, &rows, &since(4)).habits[0].chances, 5);
        assert!(derive(&games, &rows, &since(8)).habits.is_empty());
    }

    #[test]
    fn chances_taken_are_counted_in_a_row() {
        let mut rows = vec![fork(0, 11, "found")];
        rows.extend((1..5).map(|n| fork(n, 11, "mistake")));
        rows.extend([fork(5, 11, "found"), fork(5, 21, "found"), fork(6, 11, "mistake"), fork(7, 11, "found")]);
        let taken: Vec<_> =
            of(8, &rows).habits.remove(0).taken.into_iter().map(|t| (t.game, t.ply, t.streak)).collect();
        // The latest first; the one from before it was a habit is not listed.
        assert_eq!(taken, [("g7".to_string(), 11, 1), ("g5".to_string(), 21, 2), ("g5".to_string(), 11, 1)]);
    }

    #[test]
    fn a_game_tells_what_it_did_to_each_habit() {
        let mut rows: Vec<_> = (0..3).map(|n| fork(n, 11, "mistake")).collect();
        rows.push(fork(3, 11, "mistake"));
        rows.push(fork(3, 21, "found"));
        let games: Vec<_> = (0..5).map(game).collect();
        let of = |id: &str| derive_game(&games, &rows, &HashMap::new(), id);
        // The third mistake makes it a habit; before that there is none.
        assert!(of("g1").is_empty());
        assert_eq!(of("g2")[0].became, Some(HabitStatus::New));
        let g = &of("g3")[0];
        assert_eq!(
            (g.key.as_str(), g.noun.as_str(), g.chances, g.misses, g.became),
            ("missed:fork", "forks", 2, 1, None)
        );
        assert!(of("g4").is_empty(), "no chance in it");
        assert!(of("nothing").is_empty());
    }

    #[test]
    fn points_lost_compare_equal_stretches_of_games() {
        let rows: Vec<_> = (0..30).filter(|n| *n < 10 || n % 2 == 0).map(|n| fork(n, 11, "mistake")).collect();
        let h = of(20, &rows);
        let near = |v: Option<f64>, want: f64| (v.unwrap() - want).abs() < 1e-9;
        assert!(near(h.lost_before, 0.4) && near(h.lost_now, 0.2) && h.window == 10, "{h:?}");
        assert_eq!(of(9, &rows).lost_now, None, "too few games to compare");
        // A stopped mistake cost nothing.
        let caught: Vec<_> = (0..20).map(|n| fork(n, 11, "caught")).collect();
        assert_eq!(of(20, &caught).lost_now, Some(0.0));
    }

    #[test]
    fn causes_need_their_evidence() {
        let g = game(0);
        let m = fork(0, 11, "mistake");
        assert_eq!(cause(&m, &g, HabitKind::Missed), Cause::BlindSpot);
        assert_eq!(
            cause(&MomentRow { clock_ms: Some(20_000), ..m.clone() }, &g, HabitKind::Missed),
            Cause::TimeTrouble
        );
        assert_eq!(cause(&MomentRow { think_ms: Some(1_000), ..m.clone() }, &g, HabitKind::Missed), Cause::Rushed);
        // Fast because the clock is running down is not rushing.
        assert_eq!(
            cause(&MomentRow { think_ms: Some(1_000), clock_ms: Some(100_000), ..m.clone() }, &g, HabitKind::Missed),
            Cause::BlindSpot
        );
        // Most at this level find it. That says nothing of what a move allows.
        let known = MomentRow { p_best: Some(0.7), ..m.clone() };
        assert_eq!(cause(&known, &g, HabitKind::Missed), Cause::Overlooked);
        assert_eq!(cause(&known, &g, HabitKind::Allowed), Cause::BlindSpot);
        assert_eq!(cause(&MomentRow { think_ms: Some(1_000), ..known }, &g, HabitKind::Missed), Cause::Rushed);
        let no_clock = MomentGameRow { base_ms: None, think_ms: None, ..g };
        assert_eq!(
            cause(&MomentRow { clock_ms: None, think_ms: None, ..m }, &no_clock, HabitKind::Missed),
            Cause::BlindSpot
        );
    }

    #[test]
    fn chances_beyond_the_players_level_do_not_count() {
        let at = |p: f64| (0..6).map(|n| MomentRow { p_best: Some(p), ..fork(n, 11, "mistake") }).collect::<Vec<_>>();
        assert!(of(6, &at(0.05)).habits.is_empty(), "hardly anyone finds these");
        let h = of(6, &at(0.3)).habits.remove(0);
        assert!((h.peer_rate.unwrap() - 0.7).abs() < 1e-9, "{:?}", h.peer_rate);
        // Finding one that hardly anyone finds does not mend a habit either.
        let mut rows = at(0.3);
        rows.push(MomentRow { p_best: Some(0.05), ..fork(6, 11, "found") });
        assert_eq!(of(7, &rows).habits[0].chances, 6);
        // Without the coach brain, every chance counts and nothing is said
        // of others.
        let unread: Vec<_> = (0..6).map(|n| fork(n, 11, "mistake")).collect();
        assert_eq!(of(6, &unread).habits[0].peer_rate, None);
    }

    #[test]
    fn keys_name_their_habits() {
        for m in MOTIFS {
            assert_eq!(parse_key(&key(HabitKind::Missed, m.id)).map(|(_, m)| m.id), Some(m.id));
            assert_eq!(parse_key(&key(HabitKind::Allowed, m.id)).is_some(), !m.allowed.is_empty());
        }
        for bad in ["", "fork", "missed:", "missed:nothing", "seen:fork"] {
            assert!(parse_key(bad).is_none(), "{bad}");
        }
    }

    #[test]
    fn every_chance_is_kept_with_its_time() {
        let rows = [fork(0, 11, "mistake"), fork(2, 11, "found"), fork(2, 21, "mistake")];
        let games: Vec<_> = (0..20).map(game).collect();
        let all = chances(&games, &rows, &HashMap::new());
        assert_eq!(all["missed:fork"], [(0, true), (2 * DAY, false), (2 * DAY, true)]);
        // Something to allow is one chance a game.
        assert_eq!(all["allowed:fork"].len(), 20);
        assert!(chances(&[], &[], &HashMap::new()).is_empty());
    }

    #[test]
    fn nothing_from_nothing() {
        assert_eq!(derive(&[], &[], &HashMap::new()), Habits::default());
        assert!(of(3, &[]).habits.is_empty());
    }
}
