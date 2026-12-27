//! `coach-tools simulate-habits`: is what the coach says about a habit true?
//!
//! Planted habits with a known rate run through the real rules
//! ([`coach_core::mistakes::habit`]). This checks the statistics, not how
//! people learn: when a rate falls here, it falls because the simulation
//! says so.

use std::collections::HashMap;

use coach_core::{
    mistakes::{
        MOTIFS, Reading,
        habit::{self, HabitKind, HabitStatus, Rules, Tracker},
    },
    store::{MomentGameRow, MomentRow},
    util::{DAY_MS, Rng},
};

use crate::Args;

/// What happens to a planted habit once it has formed.
#[derive(Clone, Copy, PartialEq)]
enum Fate {
    /// It stays as it is.
    Stays,
    /// It falls to a quarter over the next chances.
    Fades,
    /// It fades, then is back at once when declared fixed.
    Relapses,
}

#[derive(Default)]
struct Tally {
    formed: u32,
    /// Called improving, or fixed, within the chances followed.
    improving: u32,
    fixed: u32,
    /// Fixed while the true rate was above the target.
    wrongly: u32,
    /// Came back within ten chances of being called fixed, and ever.
    back_soon: u32,
    back: u32,
    to_fixed: Vec<u32>,
    to_back: Vec<u32>,
}

fn median(v: &mut [u32]) -> u32 {
    v.sort_unstable();
    v.get(v.len() / 2).copied().unwrap_or(0)
}

/// The true rate of a habit: how often a player with it goes wrong.
fn planted(kind: HabitKind, rng: &mut Rng) -> f64 {
    match kind {
        HabitKind::Missed => 0.35 + 0.45 * rng.f64(),
        HabitKind::Allowed => 0.12 + 0.28 * rng.f64(),
    }
}

/// Chances followed after a habit forms, and over which a fading one fades.
fn horizon(kind: HabitKind) -> (u32, u32) {
    match kind {
        HabitKind::Missed => (60, 10),
        HabitKind::Allowed => (100, 20),
    }
}

fn run(kind: HabitKind, rules: Rules, fate: Fate, players: u32, rng: &mut Rng) -> Tally {
    let average = if kind == HabitKind::Missed { 0.4 } else { 0.05 };
    let (after, fade) = horizon(kind);
    let mut out = Tally::default();
    for _ in 0..players {
        let p = planted(kind, rng);
        let mut t = Tracker::new(rules);
        let (mut since, mut fixed_at) = (0u32, None::<u32>);
        let mut improving = false;
        for n in 0..1_000u32 {
            let truth = match (t.formed(), fate) {
                (None, _) | (_, Fate::Stays) => p,
                (_, Fate::Relapses) if fixed_at.is_some() => p,
                _ => p * (1.0 - 0.75 * f64::from(since.min(fade)) / f64::from(fade)),
            };
            t.expect(average);
            // Two chances a game for missed ideas, one game a day.
            let game = if kind == HabitKind::Missed { n / 2 } else { n };
            t.step(i64::from(game) * DAY_MS, game, rng.f64() < truth);
            if t.formed().is_none() {
                continue;
            }
            since += 1;
            improving |= t.status == HabitStatus::Improving;
            match (t.status, fixed_at) {
                (HabitStatus::Fixed, None) => {
                    out.to_fixed.push(since);
                    out.wrongly += u32::from(truth > t.target());
                    fixed_at = Some(since);
                }
                (HabitStatus::Returned, Some(at)) => {
                    out.back += 1;
                    out.back_soon += u32::from(since - at <= 10);
                    out.to_back.push(since - at);
                    break;
                }
                _ => {}
            }
            // A fixed habit is followed for another forty chances.
            if since >= fixed_at.map_or(after, |at| at + 40) {
                break;
            }
        }
        out.formed += u32::from(t.formed().is_some());
        out.improving += u32::from(improving);
        out.fixed += u32::from(fixed_at.is_some());
    }
    out
}

fn pct(a: u32, b: u32) -> f64 {
    100.0 * f64::from(a) / f64::from(b.max(1))
}

/// One player's year of games with their own rate for each idea; a third of
/// the ideas change halfway. Fills in rows as the store would hold them.
fn player(seed: u64, games: i64) -> (Vec<MomentGameRow>, Vec<MomentRow>) {
    let mut rng = Rng::new(seed);
    let logit = |x: f64| 1.0 / (1.0 + (-x).exp());
    let level = -0.4 + 0.5 * rng.normal();
    let rates: Vec<[f64; 4]> = MOTIFS
        .iter()
        .map(|_| {
            let miss = level + 0.9 * rng.normal();
            let allow = -3.2 + 0.9 * rng.normal();
            let shift = if rng.f64() < 0.33 { -1.6 } else { 0.0 };
            [logit(miss), logit(miss + shift), logit(allow), logit(allow + shift)]
        })
        .collect();
    let mut rows = Vec::new();
    let list: Vec<MomentGameRow> = (0..games)
        .map(|n| MomentGameRow {
            game: format!("g{n:04}"),
            at_ms: n * DAY_MS,
            moves: [8, 20, 8],
            ..MomentGameRow::default()
        })
        .collect();
    for (n, g) in list.iter().enumerate() {
        let late = usize::from(n as i64 >= games / 2);
        let mut ply = 1;
        for (m, r) in MOTIFS.iter().zip(&rates) {
            // About one and a half chances a game, over every idea.
            if rng.f64() < 0.08 {
                let missed = rng.f64() < r[late];
                rows.push(MomentRow {
                    game: g.game.clone(),
                    ply,
                    kind: if missed { "mistake" } else { "found" }.into(),
                    ep_loss: if missed { 0.25 } else { 0.0 },
                    gap: 0.25,
                    reading: Reading { chance: Some(m.id.into()), ..Reading::default() },
                    ..MomentRow::default()
                });
                ply += 2;
            }
            if !m.allowed.is_empty() && rng.f64() < r[2 + late] {
                rows.push(MomentRow {
                    game: g.game.clone(),
                    ply,
                    kind: "mistake".into(),
                    ep_loss: 0.25,
                    reading: Reading { allowed: Some(m.id.into()), ..Reading::default() },
                    ..MomentRow::default()
                });
                ply += 2;
            }
        }
    }
    (list, rows)
}

pub fn simulate_habits(args: &Args) -> Result<(), String> {
    let players: u32 = args.num("habits", 20_000)?;
    let seed: u64 = args.num("seed", 11)?;
    let mut failed = Vec::new();
    println!("Planted habits, {players} of each; every number is a share of them.\n");
    println!(
        "{:<9} {:<9} {:>7} {:>10} {:>6} {:>10} {:>10} {:>12} {:>10} {:>8}",
        "habit", "then", "formed", "improving", "fixed", "wrongly", "to fixed", "back in 10", "back ever", "to back"
    );
    for kind in [HabitKind::Missed, HabitKind::Allowed] {
        let mut rules = Rules::of(kind);
        rules.half_life = args.num("half-life", rules.half_life)?;
        rules.prior = args.num("prior", rules.prior)?;
        rules.fixed_p = args.num("fixed-p", rules.fixed_p)?;
        rules.returned_p = args.num("returned-p", rules.returned_p)?;
        rules.fixed_share = args.num("fixed-share", rules.fixed_share)?;
        rules.improving_p = args.num("improving-p", rules.improving_p)?;
        let mut said = (0, 0);
        for (fate, name) in [(Fate::Stays, "stays"), (Fate::Fades, "fades"), (Fate::Relapses, "relapses")] {
            let mut t = run(kind, rules, fate, players, &mut Rng::new(seed));
            println!(
                "{:<9} {name:<9} {:>6.1}% {:>9.1}% {:>5.1}% {:>9.1}% {:>10} {:>11.1}% {:>9.1}% {:>8}",
                kind.as_str(),
                pct(t.formed, players),
                pct(t.improving, t.formed),
                pct(t.fixed, t.formed),
                pct(t.wrongly, t.fixed),
                median(&mut t.to_fixed),
                pct(t.back_soon, t.fixed),
                pct(t.back, t.fixed),
                median(&mut t.to_back),
            );
            // As many habits stay as fade.
            if fate != Fate::Relapses {
                said = (said.0 + t.fixed, said.1 + t.back_soon);
            }
            let mut gate = |what: &str, value: f64, ok: bool| {
                if !ok {
                    failed.push(format!("{} that {name}: {what} is {value:.1}%", kind.as_str()));
                }
            };
            match fate {
                Fate::Stays => gate("called fixed", pct(t.fixed, t.formed), pct(t.fixed, t.formed) <= 10.0),
                Fate::Fades => {
                    // A game says little about something allowed in one of
                    // five: a hundred games settle fewer of those.
                    let need = if kind == HabitKind::Missed { 80.0 } else { 70.0 };
                    gate("called fixed", pct(t.fixed, t.formed), pct(t.fixed, t.formed) >= need);
                    gate("said to be back", pct(t.back_soon, t.fixed), pct(t.back_soon, t.fixed) < 10.0);
                }
                Fate::Relapses => gate("noticed", pct(t.back, t.fixed), pct(t.back, t.fixed) >= 90.0),
            }
        }
        let share = pct(said.1, said.0);
        println!("{:<9} fixed, then back within ten chances: {share:.1}% (gate: under 20%)\n", kind.as_str());
        if share >= 20.0 {
            failed.push(format!("{}: {share:.1}% of fixed habits came back at once", kind.as_str()));
        }
    }

    // Does following each habit foretell the next chance better than the
    // player's average?
    let n: u64 = args.num("players", 60)?;
    let games: i64 = args.num("games", 300)?;
    let mut sums = [[0.0f64; 3]; 2];
    let mut habits = 0;
    let mut better = [0; 2];
    for p in 0..n {
        let (g, m) = player(seed * 7_919 + p, games);
        let h = habit::derive(&g, &m, &HashMap::new());
        habits += h.habits.len();
        for (k, c) in [h.check_missed, h.check_allowed].into_iter().enumerate() {
            let chances = f64::from(c.chances);
            sums[k][0] += chances;
            sums[k][1] += c.loss * chances;
            sums[k][2] += c.base_loss * chances;
            better[k] += u32::from(c.loss < c.base_loss);
        }
    }
    println!("{n} players, {games} games each, {:.1} habits a player.", habits as f64 / n as f64);
    for (k, name) in ["missed", "allowed"].into_iter().enumerate() {
        let [c, loss, base] = sums[k];
        println!(
            "{name:<9} foretelling the next chance: log-loss {:.4} by habit, {:.4} by the player's average ({:+.4}); better for {} of {n} players",
            loss / c,
            base / c,
            (loss - base) / c,
            better[k]
        );
        // Allowing an idea is rare, so its log-loss differs little.
        let need = if k == 0 { 0.005 } else { 0.0005 };
        if (base - loss) / c < need {
            failed.push(format!("{name}: following habits foretells no better ({:+.4})", (loss - base) / c));
        }
    }
    if failed.is_empty() {
        println!("\nEvery gate passed.");
        Ok(())
    } else {
        Err(format!("gates failed:\n  {}", failed.join("\n  ")))
    }
}

// ------------------------------------------------------------ training --

/// What practice does to a simulated learner. These are assumptions, not
/// findings: they are there to compare two ways of choosing what to
/// practise, under the same rules of learning.
#[derive(Clone, Copy)]
pub struct Learning {
    /// Log-odds gained by one new position with an idea, in its first few
    /// that day; later ones that day count for much less.
    pub gain: f64,
    /// Days for half of what was gained to fade without practice.
    pub half_life: f64,
    /// Share of a position's gain carried over from another idea's.
    pub spill: f64,
}

const FRESH_PER_DAY: u32 = 4;
const MASSED: f64 = 0.25;

pub struct Learner {
    pub base: Vec<f64>,
    pub gained: Vec<f64>,
    pub today: Vec<u32>,
    pub how: Learning,
}

impl Learner {
    pub fn p_miss(&self, m: usize) -> f64 {
        1.0 / (1.0 + (-(self.base[m] - self.gained[m])).exp())
    }

    pub fn practise(&mut self, m: usize, weight: f64) {
        let fresh = if self.today[m] < FRESH_PER_DAY { 1.0 } else { MASSED };
        self.today[m] += 1;
        for i in 0..self.gained.len() {
            let share = if i == m { 1.0 } else { self.how.spill };
            self.gained[i] += share * weight * fresh * self.how.gain;
        }
    }

    pub fn sleep(&mut self) {
        let keep = 0.5f64.powf(1.0 / self.how.half_life);
        for g in &mut self.gained {
            *g *= keep;
        }
        self.today.fill(0);
    }
}

struct Month {
    /// Expected points lost per game over the last twenty days.
    lost: f64,
    /// Miss rate of the planted habits at the end.
    planted: Vec<f64>,
    fixed: u32,
}

/// Positions of each idea, as the coach reads them.
pub type Library = Vec<(&'static str, Vec<coach_core::pack::Puzzle>)>;

/// Positions for a pack without real ones (the synthetic pack's themes are
/// drawn at random): the opponent's move, then the solution.
const TEMPLATES: &[(&str, &str)] = &[
    ("r2k4/8/8/3N4/8/8/8/4K3 b - - 0 1", "d8e8 d5c7 e8d7 c7a8"),
    ("3qk3/p7/8/8/8/8/P7/3RK3 b - - 0 1", "d8d5 d1d5"),
    ("6k1/r4ppp/8/8/8/8/5PPP/4R1K1 b - - 0 1", "a7a2 e1e8"),
    ("7k/8/5K2/8/8/8/8/6Q1 b - - 0 1", "h8h7 g1g7"),
    ("4q3/8/8/3k4/8/8/6P1/R5K1 b - - 0 1", "d5e5 a1e1 e5d5 e1e8"),
    ("8/P5k1/8/8/8/8/6K1/8 b - - 0 1", "g7g6 a7a8q"),
    ("3q2k1/5pp1/7p/8/8/3B4/5PPP/3R2K1 b - - 0 1", "h6h5 d3h7 g8h7 d1d8"),
];

/// The same position seen from the other wing, or with colours swapped.
fn mirrored(fen: &str, moves: &str, files: bool, colours: bool) -> (String, Vec<String>) {
    let file = |c: char| if files && c.is_ascii_lowercase() { (b'a' + b'h' - c as u8) as char } else { c };
    let rank = |c: char| if colours { (b'1' + b'8' - c as u8) as char } else { c };
    let mut rows: Vec<String> = fen.split(' ').next().unwrap_or("").split('/').map(String::from).collect();
    if files {
        rows = rows.iter().map(|r| r.chars().rev().collect()).collect();
    }
    let mut side = 'b';
    if colours {
        rows.reverse();
        let swap = |c: char| if c.is_ascii_uppercase() { c.to_ascii_lowercase() } else { c.to_ascii_uppercase() };
        rows = rows.iter().map(|r| r.chars().map(swap).collect()).collect();
        side = 'w';
    }
    let moves = moves
        .split(' ')
        .map(|m| {
            let c: Vec<char> = m.chars().collect();
            let mut out: String = [file(c[0]), rank(c[1]), file(c[2]), rank(c[3])].iter().collect();
            out.extend(&c[4..]);
            out
        })
        .collect();
    (format!("{} {side} - - 0 1", rows.join("/")), moves)
}

/// How the coach reads the position after a puzzle's first move.
pub fn idea_of(fen: &str, moves: &[String]) -> Option<&'static coach_core::mistakes::Motif> {
    use coach_core::{chess, mistakes};
    let start = chess::parse_fen(fen).ok()?;
    let (positions, _) = chess::play_line(&start, moves.get(..1)?).ok()?;
    let line = moves.get(1..).filter(|l| !l.is_empty())?;
    let read = mistakes::read(&mistakes::Facts {
        fen: &chess::fen_of(positions.last()?),
        prev: Some((fen, &moves[0])),
        played: &line[0],
        best: &line[0],
        best_line: line,
        punish_line: &[],
        ep_before: 0.7,
        ep_loss: 0.0,
        gap: 0.3,
        found: true,
    });
    mistakes::motif(&read.ok()?.chance?)
}

/// Lichess tags about a puzzle's length, phase or source, not its idea.
const SAYS_NOTHING: &[&str] = &[
    "short",
    "long",
    "veryLong",
    "oneMove",
    "crushing",
    "advantage",
    "equality",
    "opening",
    "middlegame",
    "endgame",
    "master",
    "masterVsMaster",
    "superGM",
];

/// How often the one idea a puzzle is read as is also among Lichess's own
/// tags for it. A habit's name is only as good as this.
pub fn eval_motifs(args: &Args) -> Result<(), String> {
    use coach_core::pack::{Pack, PuzzleFilter};
    let pack = Pack::open(&args.path(1, "pack")?).map_err(|e| e.to_string())?;
    let n: usize = args.num("positions", 20_000)?;
    // How many of the puzzles it does not agree with to print, by idea.
    let show: usize = args.num("examples", 0)?;
    let mut rng = Rng::new(args.num("seed", 1)?);
    let puzzles = pack
        .sample(&PuzzleFilter::rating(400, 3000), n, &std::collections::HashSet::new(), &mut rng)
        .map_err(|e| e.to_string())?;
    let shows = |p: &coach_core::pack::Puzzle, m: &coach_core::mistakes::Motif| {
        m.themes.iter().any(|t| p.themes.iter().any(|x| x == t))
    };
    // By idea: how often it was read, how often Lichess agrees, and how many
    // puzzles Lichess gives it.
    let mut rows: Vec<(&str, u32, u32, u32)> = MOTIFS.iter().map(|m| (m.id, 0, 0, 0)).collect();
    let mut examples: std::collections::BTreeMap<&str, Vec<String>> = Default::default();
    // What Lichess calls the ones it does not agree with.
    let mut instead: std::collections::HashMap<&str, std::collections::BTreeMap<String, u32>> = Default::default();
    for p in &puzzles {
        for (m, r) in MOTIFS.iter().zip(&mut rows) {
            r.3 += u32::from(shows(p, m));
        }
        if let Some(m) = idea_of(&p.fen, &p.moves)
            && let Some(r) = rows.iter_mut().find(|r| r.0 == m.id)
        {
            r.1 += 1;
            if shows(p, m) {
                r.2 += 1;
            } else {
                let shown = examples.entry(m.id).or_default();
                if shown.len() < show {
                    shown.push(format!("{} {} [{}]", p.fen, p.moves.join(" "), p.themes.join(" ")));
                }
                let tags = instead.entry(m.id).or_default();
                for t in p.themes.iter().filter(|t| !SAYS_NOTHING.contains(&t.as_str())) {
                    *tags.entry(t.clone()).or_default() += 1;
                }
            }
        }
    }
    let total = puzzles.len().max(1) as f64;
    let read: u32 = rows.iter().map(|r| r.1).sum();
    let agreed: u32 = rows.iter().map(|r| r.2).sum();
    println!(
        "{} puzzles; {:.0}% are read as an idea, and Lichess's tags agree with {:.0}% of those.",
        puzzles.len(),
        100.0 * f64::from(read) / total,
        100.0 * f64::from(agreed) / f64::from(read.max(1))
    );
    println!("{:<16} {:>6} {:>7} {:>15}  where it differs, Lichess has", "idea", "read", "agrees", "tagged at all");
    rows.sort_by_key(|r| std::cmp::Reverse(r.1));
    for (id, k, ok, tagged) in rows {
        let agrees = if k == 0 { "-".into() } else { format!("{:.0}%", 100.0 * f64::from(ok) / f64::from(k)) };
        let mut tags: Vec<_> = instead.remove(id).unwrap_or_default().into_iter().collect();
        tags.sort_by_key(|(_, n)| std::cmp::Reverse(*n));
        let tags: Vec<String> = tags
            .iter()
            .take(4)
            .map(|(t, n)| format!("{t} {:.0}%", 100.0 * f64::from(*n) / f64::from((k - ok).max(1))))
            .collect();
        println!("{id:<16} {k:>6} {agrees:>7} {:>14.1}%  {}", 100.0 * f64::from(tagged) / total, tags.join(", "));
    }
    for (id, list) in examples {
        println!("{id}:");
        for x in list {
            println!("  {x}");
        }
    }
    Ok(())
}

fn template_library() -> Library {
    let mut out: Library = Vec::new();
    for (fen, moves) in TEMPLATES {
        for (files, colours) in [(false, false), (true, false), (false, true), (true, true)] {
            let (fen, moves) = mirrored(fen, moves, files, colours);
            let z = coach_core::pack::Puzzle {
                id: format!("t{}{}", out.len(), moves.join("")),
                fen,
                moves,
                rating: 1500,
                ..Default::default()
            };
            let Some(m) = idea_of(&z.fen, &z.moves) else { continue };
            match out.iter_mut().find(|(id, _)| *id == m.id) {
                Some((_, list)) => list.push(z),
                None => out.push((m.id, vec![z])),
            }
        }
    }
    out
}

pub fn library(pack: &std::path::Path, rng: &mut Rng) -> Result<Library, String> {
    use coach_core::pack::{Pack, PuzzleFilter};
    let p = Pack::open(pack).map_err(|e| e.to_string())?;
    let mut out: Library = Vec::new();
    for m in MOTIFS {
        let mut f = PuzzleFilter::rating(400, 3000);
        f.any = m.themes.iter().map(|t| t.to_string()).collect();
        let found = p.sample(&f, 150, &std::collections::HashSet::new(), rng).map_err(|e| e.to_string())?;
        let kept: Vec<_> = found.into_iter().filter(|z| idea_of(&z.fen, &z.moves) == Some(m)).collect();
        if kept.len() >= 20 {
            out.push((m.id, kept));
        }
    }
    Ok(if out.len() >= 5 { out } else { template_library() })
}

/// A moment of a game made from the position `z`: missed (with some other
/// move) or found. None when there is no other move.
pub fn moment(
    z: &coach_core::pack::Puzzle,
    missed: bool,
    ply: u32,
    class: &str,
    loss: f64,
) -> Result<Option<coach_core::coach::Moment>, String> {
    use coach_core::chess;
    let err = |e: coach_core::Error| e.to_string();
    let start = chess::parse_fen(&z.fen).map_err(err)?;
    let (positions, _) = chess::play_line(&start, &z.moves[..1]).map_err(err)?;
    let at = &positions[positions.len() - 1];
    // Any other legal move is the one played instead.
    let other = chess::legal_ucis(at).into_iter().find(|u| z.moves.get(1).is_some_and(|m| m != u));
    Ok(other.map(|other| coach_core::coach::Moment {
        ply,
        fen: chess::fen_of(at),
        prev_fen: Some(z.fen.clone()),
        prev_move: Some(z.moves[0].clone()),
        played: if missed { other } else { z.moves[1].clone() },
        best: z.moves[1].clone(),
        best_line: z.moves[1..].to_vec(),
        ep_before: 0.7,
        ep_loss: if missed { loss } else { 0.0 },
        only_move_gap: loss,
        class: class.into(),
        phase: "middlegame".into(),
        kind: if missed { "mistake" } else { "found" }.into(),
        ..Default::default()
    }))
}

/// About `n` different positions of each idea, for a player of many games:
/// the library's own with a few idle pawns put on.
pub fn many(lib: &Library, n: usize, rng: &mut Rng) -> Library {
    let mut out = lib.clone();
    for (id, list) in &mut out {
        let own = list.clone();
        for _ in 0..20 * n {
            if list.len() >= n {
                break;
            }
            let z = &own[rng.range_i64(0, own.len() as i64 - 1) as usize];
            let (board, rest) = z.fen.split_once(' ').unwrap_or_default();
            let mut rows: Vec<Vec<char>> = board
                .split('/')
                .map(|r| r.chars().flat_map(|c| c.to_digit(10).map_or(vec![c], |k| vec!['1'; k as usize])).collect())
                .collect();
            for _ in 0..rng.range_i64(2, 4) {
                let (row, file) = (rng.range_i64(1, 6) as usize, rng.range_i64(0, 7) as usize);
                if rows[row][file] == '1' {
                    rows[row][file] = if rng.f64() < 0.5 { 'p' } else { 'P' };
                }
            }
            let board: Vec<String> = rows.iter().map(|r| r.iter().collect()).collect();
            let fen = format!("{} {rest}", board.join("/"));
            if !list.iter().any(|p| p.fen == fen) && idea_of(&fen, &z.moves).is_some_and(|m| m.id == *id) {
                list.push(coach_core::pack::Puzzle { id: format!("v{}{id}", list.len()), fen, ..z.clone() });
            }
        }
    }
    out
}

#[allow(clippy::too_many_arguments)]
fn month(
    pack: &std::path::Path,
    lib: &Library,
    seed: u64,
    days: i64,
    minutes: u32,
    how: Learning,
    on: bool,
) -> Result<Month, String> {
    use coach_core::{
        coach::{Coach, DrillKind, DrillResult, GameDigest, Level, MoveFact},
        mistakes,
        util::Clock,
    };
    let err = |e: coach_core::Error| e.to_string();
    let mut rng = Rng::new(seed);
    let n = lib.len();
    let mut l = Learner {
        base: (0..n).map(|_| -0.6 + 0.3 * rng.normal()).collect(),
        gained: vec![0.0; n],
        today: vec![0; n],
        how,
    };
    // Two habits: ideas missed three times in four.
    let first = rng.range_i64(0, n as i64 - 1) as usize;
    let second = (first + 1 + rng.range_i64(0, n as i64 - 2) as usize) % n;
    let planted = [first, second];
    for m in planted {
        l.base[m] = 1.2;
    }
    let index = |themes: &[String]| mistakes::motif_of(themes).and_then(|m| lib.iter().position(|(id, _)| *id == m.id));
    let mut coach = Coach::in_memory(seed).map_err(err)?;
    coach.set_packs(Some(pack), None).map_err(err)?;
    coach.set_level(Level::Casual, Clock::new(0, 0)).map_err(err)?;
    coach.set_habits_enabled(on).map_err(err)?;
    // The games are the same whichever way the learner trains.
    let mut play = Rng::new(seed ^ 0xABCD);
    let (mut lost, mut counted) = (0.0, 0);
    const LOSS: f64 = 0.25;
    const CHANCES: i64 = 3;
    for day in 0..days {
        let clock = Clock::new(1_765_000_000_000 + day * DAY_MS, 0);
        let mut moments = Vec::new();
        for i in 0..CHANCES {
            // Three chances a game; the planted ideas come up a little more.
            let m = if play.f64() < 0.3 {
                planted[(play.next_u64() % 2) as usize]
            } else {
                play.range_i64(0, n as i64 - 1) as usize
            };
            let z = &lib[m].1[play.range_i64(0, lib[m].1.len() as i64 - 1) as usize];
            let missed = play.f64() < l.p_miss(m);
            moments.extend(moment(z, missed, (20 + 2 * i) as u32, if missed { "mistake" } else { "best" }, LOSS)?);
        }
        let digest = GameDigest {
            id: format!("sim{day}"),
            side: "white".into(),
            played_ms: Some(clock.now_ms),
            plies: 60,
            moments,
            moves: (0..25)
                .map(|i| MoveFact { ply: 2 * i + 1, phase: "middlegame".into(), ..MoveFact::default() })
                .collect(),
            ..GameDigest::default()
        };
        coach.ingest_game(&digest, clock).map_err(err)?;
        if day >= days - 20 {
            let mean = (0..n).map(|m| l.p_miss(m)).sum::<f64>() / n as f64;
            let own = planted.iter().map(|m| l.p_miss(*m)).sum::<f64>() / 2.0;
            lost += CHANCES as f64 * LOSS * (0.7 * mean + 0.3 * own);
            counted += 1;
        }
        let s = coach.start_session(Some(minutes), clock).map_err(err)?;
        while let Some(d) = coach.session_next(s.id, clock).map_err(err)? {
            let idea = d.puzzle.as_ref().and_then(|p| index(&p.themes));
            let success = match (d.kind, idea) {
                (DrillKind::Question, _) => rng.f64() < 0.7,
                (_, Some(m)) => rng.f64() < 0.9 - 0.45 * l.p_miss(m),
                _ => rng.f64() < 0.7,
            };
            match (d.kind, idea) {
                // Naming what gave a position away helps, a little.
                (DrillKind::Question, Some(m)) => l.practise(m, 0.5),
                (DrillKind::Puzzle | DrillKind::Card | DrillKind::Example | DrillKind::Moment, Some(m)) => {
                    l.practise(m, 1.0)
                }
                _ => {}
            }
            coach.record(&d.id, DrillResult { success, ms: 25_000, hints: 0 }, clock).map_err(err)?;
        }
        l.sleep();
    }
    let fixed = coach.habits().map_err(err)?.habits.iter().filter(|h| h.status == HabitStatus::Fixed).count() as u32;
    Ok(Month { lost: lost / f64::from(counted.max(1)), planted: planted.iter().map(|m| l.p_miss(*m)).collect(), fixed })
}

/// The pack named by `--pack`, or a synthetic one in a folder to delete.
pub fn pack_or_synthetic(args: &Args, seed: u64) -> Result<(std::path::PathBuf, Option<std::path::PathBuf>), String> {
    use coach_core::{
        builder::{self, CoreOptions, Quality, SourceInfo},
        synth::{self, SynthOptions},
    };
    if let Some(p) = args.flags.get("pack") {
        return Ok((p.into(), None));
    }
    let dir = std::env::temp_dir().join(format!("coach-train-{}", std::process::id()));
    std::fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
    let csv = dir.join("synth.csv");
    std::fs::write(&csv, synth::rows(&SynthOptions { rows: 40_000, seed, invalid_share: 0.0 }))
        .map_err(|e| e.to_string())?;
    let pack = dir.join("core.sqlite");
    let opts =
        CoreOptions { quality: Quality { min_popularity: 0, min_plays: 0, max_rd: 200 }, ..CoreOptions::default() };
    builder::build_core(&csv, &pack, &opts, &SourceInfo::default()).map_err(|e| e.to_string())?;
    Ok((pack, Some(dir)))
}

/// The daily session with habits against the same without, on learners with
/// two planted habits.
pub fn simulate_training(args: &Args) -> Result<(), String> {
    let learners: u64 = args.num("learners", 24)?;
    let days: i64 = args.num("days", 60)?;
    let minutes: u32 = args.num("minutes", 15)?;
    let seed: u64 = args.num("seed", 5)?;
    let how = Learning {
        gain: args.num("gain", 0.12)?,
        half_life: args.num("half-life", 30.0)?,
        spill: args.num("spill", 0.05)?,
    };
    let (pack, dir) = pack_or_synthetic(args, seed)?;
    let lib = library(&pack, &mut Rng::new(seed))?;
    println!(
        "{} ideas with positions: {}",
        lib.len(),
        lib.iter().map(|(id, z)| format!("{id} {}", z.len())).collect::<Vec<_>>().join(", ")
    );
    if lib.len() < 3 {
        return Err("too few ideas in this puzzle pack to plant habits".into());
    }
    let threads = std::thread::available_parallelism().map_or(2, |n| n.get()) as u64;
    let runs: Vec<Result<(Month, Month), String>> = std::thread::scope(|s| {
        let handles: Vec<_> = (0..threads)
            .map(|t| {
                let (pack, lib) = (&pack, &lib);
                s.spawn(move || {
                    (0..learners)
                        .filter(|l| l % threads == t)
                        .map(|l| {
                            Ok((
                                month(pack, lib, seed * 1000 + l, days, minutes, how, true)?,
                                month(pack, lib, seed * 1000 + l, days, minutes, how, false)?,
                            ))
                        })
                        .collect::<Vec<_>>()
                })
            })
            .collect();
        handles.into_iter().flat_map(|h| h.join().unwrap_or_else(|_| vec![Err("a learner crashed".into())])).collect()
    });
    if let Some(dir) = dir {
        let _ = std::fs::remove_dir_all(&dir);
    }
    let runs: Vec<(Month, Month)> = runs.into_iter().collect::<Result<_, _>>()?;
    let k = runs.len() as f64;
    let mean = |f: &dyn Fn(&(Month, Month)) -> f64| runs.iter().map(f).sum::<f64>() / k;
    let (with, without) = (mean(&|r| r.0.lost), mean(&|r| r.1.lost));
    let diffs: Vec<f64> = runs.iter().map(|r| r.1.lost - r.0.lost).collect();
    let d = diffs.iter().sum::<f64>() / k;
    let se = (diffs.iter().map(|x| (x - d).powi(2)).sum::<f64>() / (k - 1.0) / k).sqrt();
    let rate = |m: &Month| m.planted.iter().sum::<f64>() / m.planted.len() as f64;
    println!(
        "{learners} learners, {days} days of one game and {minutes} minutes, two habits each (missed 77% of the time at first)."
    );
    println!(
        "points lost per game, last 20 days: {with:.3} with habits, {without:.3} without: {:.1}% less (z = {:.1})",
        100.0 * (1.0 - with / without),
        d / se
    );
    println!(
        "planted habits missed at the end: {:.0}% with, {:.0}% without; fixed {:.1} habits a learner",
        100.0 * mean(&|r| rate(&r.0)),
        100.0 * mean(&|r| rate(&r.1)),
        mean(&|r| f64::from(r.0.fixed))
    );
    println!("learners better off with habits: {} of {learners}", diffs.iter().filter(|d| **d > 0.0).count());
    let less = 1.0 - with / without;
    if less >= 0.10 && d / se >= 2.0 {
        println!("\nGate passed: at least 10% fewer points lost.");
        Ok(())
    } else {
        Err(format!("gate failed: {:.1}% fewer points lost, not 10%", 100.0 * less))
    }
}
