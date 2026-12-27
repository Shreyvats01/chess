//! Badges: true things about the player's chess, with what proves them.
//!
//! Every badge is a list of *evidence* in the order it came about: the
//! clean games, the habits broken, the puzzles solved. The ladder
//! (`data/badges.json`) says how much evidence each step takes. So a step
//! knows when it was earned and which games or positions earned it, and the
//! player's whole history counts from the first launch.
//!
//! Each badge climbs six pieces of three steps each. After the King, those
//! that do not end go on with crowns. The first steps are quick, the rest
//! evenly spaced (`coach-tools simulate-badges` checks how long a player
//! waits, and that nothing is gained by cheating).
//!
//! Fair play is in the evidence, not in the ladder: what is easy, repeated
//! or helped is never on the list. A step once earned stays (`badge_step`),
//! whatever happens to the evidence or the rules.

use std::{
    collections::{HashMap, HashSet},
    sync::OnceLock,
};

use serde::{Deserialize, Serialize};

use crate::{
    Result,
    memory::Grade,
    store::{CardKind, GameExtra, Store},
    util::DAY_MS,
};

/// Moves of the player's own for a game to count.
pub const GAME_MOVES: u32 = 20;
/// How far below the player's strength a bot may be.
pub const BOT_BELOW: f64 = 200.0;
/// Puzzle ratings run above playing ratings, by about this much.
pub const PUZZLES_ABOVE: f64 = 300.0;
/// How far below the rating it was chosen by a puzzle may be. The coach
/// serves most about 190 below, where they are solved three times out of
/// four; warm-ups are easier.
pub const PUZZLE_BELOW: f64 = 250.0;
/// Expected points at which a game is being won, or lost.
pub const WINNING: f64 = 0.8;
pub const LOSING: f64 = 0.2;
/// Days of training for a week of the plan to count, however small the plan.
const WEEK_DAYS: u32 = 2;
/// A mistake solved again within a day of the game proves little.
const NEXT_DAY_MS: i64 = 20 * 3_600_000;
const MONTH_MS: i64 = 30 * DAY_MS;

const PIECES: u32 = 6;
const THIRDS: u32 = 3;
/// Steps up to the last of the King.
pub const KING_STEPS: u32 = PIECES * THIRDS;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Proof {
    Game,
    Puzzle,
    Card,
    Habit,
    Endgame,
    Lesson,
    Day,
    Week,
}

#[derive(Debug, Clone, Deserialize)]
pub struct BadgeDef {
    pub id: String,
    pub name: String,
    /// What it counts, as a heading.
    pub what: String,
    pub rule: String,
    /// What it says of the player at 1, and at `{n}`.
    one: String,
    many: String,
    pub proof: Proof,
    /// The quick first steps, then one `every` so many up to the King, and
    /// crowns twice as far apart.
    first: Vec<u32>,
    every: u32,
    /// Nothing comes after the King.
    #[serde(default)]
    ends: bool,
}

pub fn badges() -> &'static [BadgeDef] {
    static ALL: OnceLock<Vec<BadgeDef>> = OnceLock::new();
    ALL.get_or_init(|| serde_json::from_str(include_str!("../data/badges.json")).expect("badges.json"))
}

pub fn badge(id: &str) -> Option<&'static BadgeDef> {
    badges().iter().find(|b| b.id == id)
}

impl BadgeDef {
    /// What step `step` takes (the first is 1). None past the end.
    pub fn threshold(&self, step: u32) -> Option<u32> {
        if step == 0 || (self.ends && step > KING_STEPS) {
            return None;
        }
        if let Some(n) = self.first.get(step as usize - 1) {
            return Some(*n);
        }
        let quick = self.first.len() as u32;
        let steps = step - quick + step.saturating_sub(KING_STEPS);
        Some(self.first.last()? + self.every * steps)
    }

    /// The step reached at `value`, 0 for none yet.
    pub fn step_at(&self, value: u32) -> u32 {
        (1..).take_while(|s| self.threshold(*s).is_some_and(|t| t <= value)).last().unwrap_or(0)
    }

    /// What it says of a player who has `n`.
    pub fn said(&self, n: u32) -> String {
        if n == 1 { &self.one } else { &self.many }.replace("{n}", &n.to_string())
    }
}

/// The six pieces, and how far into one a step is.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum Piece {
    Pawn,
    Knight,
    Bishop,
    Rook,
    Queen,
    King,
}

impl Piece {
    const ALL: [Piece; PIECES as usize] =
        [Piece::Pawn, Piece::Knight, Piece::Bishop, Piece::Rook, Piece::Queen, Piece::King];

    pub fn name(self) -> &'static str {
        ["Pawn", "Knight", "Bishop", "Rook", "Queen", "King"][self as usize]
    }
}

/// Where a step stands: its piece, how many of the piece's three steps are
/// done, and the crowns after the King.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct Rank {
    pub piece: Piece,
    pub thirds: u32,
    pub crowns: u32,
}

/// The rank of `step`; None before the first.
pub fn rank(step: u32) -> Option<Rank> {
    let last = step.min(KING_STEPS).checked_sub(1)?;
    Some(Rank {
        piece: Piece::ALL[(last / THIRDS) as usize],
        thirds: last % THIRDS + 1,
        crowns: step.saturating_sub(KING_STEPS),
    })
}

/// Whether `step` begins a new piece.
pub fn new_piece(step: u32) -> bool {
    step <= KING_STEPS && step % THIRDS == 1
}

/// One thing a badge counts: when it came about, what the badge stands at
/// with it, and which game, puzzle or card it was.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Evidence {
    pub at_ms: i64,
    pub value: u32,
    pub item: String,
}

/// An earned step.
#[derive(Debug, Clone, PartialEq)]
pub struct StepRow {
    pub badge: String,
    pub step: u32,
    pub at_ms: i64,
    pub value: u32,
    /// What earned it, since the step before.
    pub proof: Vec<String>,
    pub seen: bool,
}

/// Every step `evidence` earns.
pub fn steps(def: &BadgeDef, evidence: &[Evidence]) -> Vec<StepRow> {
    let mut out = Vec::new();
    let mut from = 0;
    for step in 1.. {
        let Some(need) = def.threshold(step) else { break };
        let Some(at) = evidence.iter().position(|e| e.value >= need) else { break };
        let proof = &evidence[from.min(at)..=at];
        out.push(StepRow {
            badge: def.id.clone(),
            step,
            at_ms: evidence[at].at_ms,
            value: need,
            proof: proof.iter().map(|e| e.item.clone()).collect(),
            seen: false,
        });
        from = at + 1;
    }
    out
}

/// Whether a game against a bot of `rating` says something: played without
/// help, and not against one far below the player. `strength` is the player's
/// against the bots; until that is known, the strongest bot beaten so far
/// (`best`) and the `puzzles` rating stand in for it.
pub fn fair_bot(
    rating: Option<i32>,
    unaided: Option<bool>,
    strength: Option<f64>,
    best: Option<i32>,
    puzzles: f64,
) -> bool {
    let level = strength.unwrap_or_else(|| best.map_or(f64::MIN, f64::from).max(puzzles - PUZZLES_ABOVE));
    unaided == Some(true) && rating.is_some_and(|r| f64::from(r) >= level - BOT_BELOW)
}

fn count(items: impl IntoIterator<Item = (i64, String)>) -> Vec<Evidence> {
    items.into_iter().enumerate().map(|(i, (at_ms, item))| Evidence { at_ms, value: i as u32 + 1, item }).collect()
}

/// What the badge `id` rests on, oldest first. `kept` are the habits broken
/// for good, and when.
pub fn evidence(store: &Store, id: &str, kept: &[(String, i64)]) -> Result<Vec<Evidence>> {
    let games = |good: &dyn Fn(&GameExtra) -> bool| -> Result<Vec<Evidence>> {
        Ok(count(store.game_extras()?.into_iter().filter(|g| g.counts && good(g)).map(|g| (g.at_ms, g.game))))
    };
    Ok(match id {
        "clean_game" => games(&|g| g.blunders == 0)?,
        "closer" => games(&|g| g.best_ep.is_some_and(|e| e >= WINNING) && g.result == Some(1.0))?,
        "escape_artist" => games(&|g| g.worst_ep.is_some_and(|e| e <= LOSING) && g.result.is_some_and(|r| r >= 0.5))?,
        "ladder" => {
            // Any win will do, however short: the rating says enough.
            let mut best = 0;
            let mut out = Vec::new();
            for g in store.game_extras()? {
                let rating = g.bot_level().unwrap_or(0).max(0) as u32;
                if g.beat_bot() && rating > best {
                    best = rating;
                    out.push(Evidence { at_ms: g.at_ms, value: best, item: g.game });
                }
            }
            out
        }
        "reviewer" => {
            let mut done: Vec<_> = store
                .game_extras()?
                .into_iter()
                .filter(|g| g.own_moves >= GAME_MOVES)
                .filter_map(|g| Some((g.reviewed_ms?, g.game)))
                .collect();
            done.sort();
            count(done)
        }
        "habit_breaker" => {
            let mut kept: Vec<_> = kept.iter().map(|(key, at)| (*at, key.clone())).collect();
            kept.sort();
            count(kept)
        }
        "sharp_eye" => {
            let mut tried = HashSet::new();
            count(store.attempt_marks()?.into_iter().filter_map(|a| {
                // The first try at a puzzle is the one that counts, Rush or not.
                let first = tried.insert(a.pid.clone());
                (first && a.solved && a.mode != "rush" && f64::from(a.rating) >= a.level - PUZZLE_BELOW)
                    .then_some((a.at_ms, a.pid))
            }))
        }
        "second_look" | "long_memory" => {
            let mut last: HashMap<i64, i64> = HashMap::new();
            let mut counted = HashSet::new();
            let mut out = Vec::new();
            for r in store.reviews()? {
                let before = last.insert(r.card, r.at_ms);
                let gap = before.map(|b| r.at_ms - b);
                let good = r.grade > Grade::Again as u32
                    && if id == "second_look" {
                        // Before reviews said whether they were due, a day's rest has to do.
                        let due = r.due.unwrap_or(gap.is_none_or(|g| g >= NEXT_DAY_MS));
                        r.kind == CardKind::Mistake && due && r.at_ms - r.created_ms >= NEXT_DAY_MS
                    } else {
                        // A habit's card shows a new position every time.
                        r.kind != CardKind::Habit && gap.is_some_and(|g| g >= MONTH_MS)
                    };
                if good && counted.insert(r.card) {
                    out.push((r.at_ms, r.card.to_string()));
                }
            }
            count(out)
        }
        "endgame_technique" => {
            let mut stars = 0;
            store
                .endgame_stars()?
                .into_iter()
                .map(|(at_ms, id, n)| {
                    stars += n;
                    Evidence { at_ms, value: stars, item: id }
                })
                .collect()
        }
        "scholar" => {
            let mut done: Vec<_> = store
                .lessons()?
                .into_iter()
                .filter(|(_, l)| crate::lessons::is_complete(l.step))
                .map(|(id, l)| (l.updated_ms, id))
                .collect();
            done.sort();
            count(done)
        }
        "regular" => count(
            store
                .daily_range(0, i64::MAX)?
                .into_iter()
                .filter(|d| d.goal_met)
                .map(|d| (noon(d.day), d.day.to_string())),
        ),
        "plan_keeper" => {
            // One a week, however many plans are begun and stopped.
            let mut next = i64::MIN;
            count(store.kept_weeks()?.into_iter().filter_map(|w| {
                let counts = w.trained >= WEEK_DAYS && w.first_day >= next;
                next = if counts { w.first_day + 7 } else { next };
                counts.then(|| {
                    (w.closed_ms.unwrap_or_else(|| noon(w.first_day + 6)), format!("{}:{}", w.program, w.week))
                })
            }))
        }
        _ => Vec::new(),
    })
}

/// A local day as a moment that falls on it nearly everywhere.
pub fn noon(day: i64) -> i64 {
    day * DAY_MS + DAY_MS / 2
}

/// Adds every step earned since the last time. Returns how many.
pub fn award(store: &Store, kept: &[(String, i64)]) -> Result<u32> {
    let mut new = 0;
    for def in badges() {
        for s in steps(def, &evidence(store, &def.id, kept)?) {
            new += u32::from(store.add_step(&s)?);
        }
    }
    Ok(new)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::store::{AttemptRow, CardRow, ProgramWeekRow};

    #[test]
    fn every_ladder_climbs_eighteen_steps() {
        for b in badges() {
            let all: Vec<u32> =
                (1..=KING_STEPS).map(|s| b.threshold(s).unwrap_or_else(|| panic!("{} ends at {s}", b.id))).collect();
            assert!(all.windows(2).all(|w| w[0] < w[1]), "{}: {all:?}", b.id);
            let crown = (!b.ends).then(|| all[17] + 2 * b.every);
            assert_eq!(b.threshold(KING_STEPS + 1), crown, "{}", b.id);
            for (i, n) in all.iter().enumerate() {
                assert_eq!((b.step_at(*n), b.step_at(n - 1)), (i as u32 + 1, i as u32), "{} at {n}", b.id);
            }
            assert!(
                !b.what.is_empty() && !b.rule.is_empty() && !b.said(1).contains("{n}") && !b.said(7).contains("{n}")
            );
            let text = [&b.name, &b.what, &b.rule, &b.one, &b.many];
            assert!(text.iter().all(|t| !t.contains('!')), "{} shouts", b.id);
        }
        let king = |id| badge(id).unwrap().threshold(KING_STEPS).unwrap();
        assert_eq!(
            ["clean_game", "closer", "escape_artist", "habit_breaker", "ladder", "sharp_eye"].map(king),
            [44, 70, 43, 18, 2200, 220]
        );
        assert_eq!(king("plan_keeper"), 56);
        assert_eq!(
            ["second_look", "long_memory", "reviewer", "endgame_technique", "scholar", "regular"].map(king),
            [210, 260, 82, 36, 21, 200]
        );
        // The two that end do so with the last star and the last lesson.
        assert_eq!(king("endgame_technique"), 3 * crate::endgames::catalogue().len() as u32);
        assert_eq!(king("scholar"), crate::lessons::units().len() as u32);
    }

    #[test]
    fn steps_have_a_piece() {
        assert_eq!(rank(0), None);
        let r = |step| rank(step).map(|r| (r.piece, r.thirds, r.crowns)).unwrap();
        assert_eq!([r(1), r(3), r(4)], [(Piece::Pawn, 1, 0), (Piece::Pawn, 3, 0), (Piece::Knight, 1, 0)]);
        assert_eq!([r(18), r(19), r(25)], [(Piece::King, 3, 0), (Piece::King, 3, 1), (Piece::King, 3, 7)]);
        assert_eq!((1..=20).filter(|s| new_piece(*s)).collect::<Vec<_>>(), [1, 4, 7, 10, 13, 16]);
    }

    #[test]
    fn a_step_is_proved_by_what_came_since_the_last() {
        let list = count((1..=6).map(|n| (n * 10, format!("g{n}"))));
        let closer = steps(badge("closer").unwrap(), &list);
        assert_eq!(
            closer.iter().map(|s| (s.step, s.at_ms, s.value)).collect::<Vec<_>>(),
            [(1, 10, 1), (2, 20, 2), (3, 30, 3), (4, 50, 5)]
        );
        assert_eq!(closer[3].proof, ["g4", "g5"]);
        // One win can be worth many rungs.
        let win = |at_ms, value, item: &str| Evidence { at_ms, value, item: item.into() };
        let ladder = steps(badge("ladder").unwrap(), &[win(1, 450, "a"), win(2, 720, "b"), win(3, 800, "c")]);
        assert_eq!(
            ladder.iter().map(|s| (s.value, s.proof.last().unwrap().as_str())).collect::<Vec<_>>(),
            [(500, "b"), (600, "b"), (700, "b"), (800, "c")]
        );
    }

    #[test]
    fn puzzles_count_once_near_the_level_and_at_the_first_try() {
        let s = Store::open_in_memory().unwrap();
        let mut n = 0;
        let mut add = |pid: &str, rating, success, hints, mode: &str| {
            n += 1;
            let (pid, mode) = (pid.into(), mode.into());
            let a = AttemptRow {
                pid,
                at_ms: n,
                day: 0,
                rating,
                themes: Vec::new(),
                success,
                ms: 9_000,
                hints,
                mode,
                before: 1500.0,
                after: 1500.0,
                level: None,
            };
            s.add_attempt(&a).unwrap();
        };
        add("good", 1300, true, 0, "session");
        add("good", 1300, true, 0, "session");
        add("easy", 1249, true, 0, "adaptive");
        add("hint", 1400, true, 1, "adaptive");
        add("rush", 1500, true, 0, "rush");
        add("second", 1500, false, 0, "session");
        add("second", 1500, true, 0, "session");
        add("rush", 1500, true, 0, "session");
        add("low", 1250, true, 0, "session");
        let items: Vec<String> = evidence(&s, "sharp_eye", &[]).unwrap().into_iter().map(|e| e.item).collect();
        assert_eq!(items, ["good", "low"]);
    }

    #[test]
    fn a_plan_is_kept_a_week_at_a_time() {
        let s = Store::open_in_memory().unwrap();
        let week = |week, first_day, trained, kept| {
            let w = ProgramWeekRow {
                program: 1,
                week,
                first_day,
                trained,
                kept,
                closed_ms: Some(noon(first_day + 6)),
                ..ProgramWeekRow::default()
            };
            s.save_program_week(&w).unwrap();
        };
        week(1, 100, 4, true);
        week(2, 107, 2, false);
        week(3, 114, 1, true); // one day is not a week's work
        week(4, 121, 3, true);
        week(5, 123, 3, true); // begun again within the week
        week(6, 128, 3, true);
        let items: Vec<String> = evidence(&s, "plan_keeper", &[]).unwrap().into_iter().map(|e| e.item).collect();
        assert_eq!(items, ["1:1", "1:4", "1:6"]);
    }

    #[test]
    fn a_position_counts_when_it_was_due_and_remembered() {
        let s = Store::open_in_memory().unwrap();
        let card = |kind, reference: &str| {
            s.add_card(&CardRow { kind, reference: reference.into(), ..CardRow::default() }).unwrap().0
        };
        let (own, early, puzzle, habit) = (
            card(CardKind::Mistake, "a"),
            card(CardKind::Mistake, "b"),
            card(CardKind::Puzzle, "c"),
            card(CardKind::Habit, "d"),
        );
        let hours = |h: i64| h * 3_600_000;
        let log = |card, at, grade: Grade, due| s.log_review(card, at, grade as u32, 5_000, due).unwrap();
        log(own, hours(1), Grade::Good, true); // the day of the game
        log(own, hours(30), Grade::Again, true);
        log(own, hours(60), Grade::Hard, true);
        log(own, hours(90), Grade::Good, true); // counted already
        log(early, hours(48), Grade::Good, false);
        for c in [puzzle, habit] {
            log(c, hours(24), Grade::Good, true);
            log(c, hours(24 * 32), Grade::Good, true);
        }
        let of = |id| evidence(&s, id, &[]).unwrap().into_iter().map(|e| (e.at_ms, e.item)).collect::<Vec<_>>();
        assert_eq!(of("second_look"), [(hours(60), own.to_string())]);
        assert_eq!(of("long_memory"), [(hours(24 * 32), puzzle.to_string())]);
    }
}
