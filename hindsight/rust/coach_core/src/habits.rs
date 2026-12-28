//! Habits: XP, the daily goal and the streak (with freezes), in the spirit
//! of Duolingo but without leagues (no server).

use serde::{Deserialize, Serialize};

use crate::{memory::Grade, store::DailyRow};

pub const DEFAULT_GOAL_XP: i64 = 50;
pub const GOAL_CHOICES: [i64; 4] = [20, 50, 100, 150];
/// A freeze is earned every this many days of training in a streak.
pub const FREEZE_EVERY: u32 = 7;
pub const MAX_FREEZES: u32 = 2;
/// A streak can be brought back while no more than this many days were
/// missed, once in [`REPAIR_EVERY`] days, by a day of twice the goal.
pub const REPAIR_WITHIN: usize = 2;
pub const REPAIR_EVERY: i64 = 30;

pub const XP_LESSON_STEP: i64 = 10;
/// A game played here, once the coach has learned from it. A game brought
/// in from elsewhere earns when it is reviewed, not for being there.
pub const XP_GAME_PLAYED: i64 = 15;
/// The least of the player's moves that make it a game.
pub const XP_GAME_MOVES: u32 = 10;
/// Going through a game's review to the end, once a game.
pub const XP_GAME_REVIEWED: i64 = 15;
pub const XP_SESSION_DONE: i64 = 20;
pub const XP_QUESTION: i64 = 3;
/// A puzzle of Puzzle Rush, however hard. They are solved in seconds, so
/// anything that follows their difficulty would pay several times what
/// training does.
pub const XP_RUSH: i64 = 2;
/// Trying and failing. Nobody has thought about a position in less than
/// [`TRY_MS`], and a guess earns nothing.
pub const XP_TRY: i64 = 2;
pub const TRY_MS: u32 = 4_000;

/// XP for a puzzle the player was `expected` (0 to 1) to solve. The planner
/// aims at three in four, which is worth ten; one that anybody solves is
/// worth little, and a hard one up to half as much again.
pub fn xp_for_puzzle(success: bool, hints: u32, expected: f64, ms: u32) -> i64 {
    if !success {
        return if ms >= TRY_MS { XP_TRY } else { 0 };
    }
    let full = (40.0 * (1.0 - expected)).clamp(3.0, 15.0);
    let share = (1.0 - 0.3 * f64::from(hints)).max(0.3);
    ((full * share).round() as i64).max(XP_TRY)
}

/// XP for a review. One that was not `due` yet did little for the memory.
pub fn xp_for_review(grade: Grade, due: bool, ms: u32) -> i64 {
    match grade {
        Grade::Again if ms < TRY_MS => 0,
        Grade::Again => XP_TRY,
        _ if !due => XP_TRY,
        Grade::Hard => 5,
        Grade::Good | Grade::Easy => 8,
    }
}

/// XP for an endgame or a position played out, which takes the time of two
/// or three puzzles.
pub fn xp_for_playing(grade: Grade, due: bool, ms: u32) -> i64 {
    let xp = xp_for_review(grade, due, ms);
    if xp > XP_TRY { 2 * xp } else { xp }
}

/// The next length of a streak worth marking: near ones at first, then every
/// fifty days, and each full year.
pub fn next_milestone(days: u32) -> u32 {
    const FIRST: [u32; 6] = [3, 7, 14, 30, 50, 100];
    if let Some(n) = FIRST.into_iter().find(|n| *n > days) {
        return n;
    }
    ((days / 50 + 1) * 50).min((days / 365 + 1) * 365)
}

pub fn is_milestone(days: u32) -> bool {
    days > 0 && next_milestone(days - 1) == days
}

/// What became of a day, for the strip of the week.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum DayMark {
    /// Trained: the session was finished, or the goal met.
    Kept,
    /// Missed, and a freeze kept the streak.
    Frozen,
    /// A day off in the plan.
    Off,
    Missed,
    /// Today, while it is not kept yet.
    Open,
    /// Still to come, or before the player's first day.
    Blank,
}

/// The seven days from `monday`. `first` is the day the player began.
pub fn week_marks(days: &[DailyRow], monday: i64, today: i64, first: i64) -> Vec<DayMark> {
    let by_day = by_day(days);
    (monday..monday + 7)
        .map(|day| match by_day.get(&day) {
            Some(d) if d.trained() => DayMark::Kept,
            Some(d) if d.freeze_used => DayMark::Frozen,
            Some(d) if d.rest => DayMark::Off,
            _ if day == today => DayMark::Open,
            _ if day > today || day < first => DayMark::Blank,
            _ => DayMark::Missed,
        })
        .collect()
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Streak {
    /// Days in a row that were trained (or frozen), with today if it was.
    pub current: u32,
    pub best: u32,
    /// Today counts: its session is finished, or its goal met.
    pub today_met: bool,
}

fn kept(d: &DailyRow) -> bool {
    d.trained() || d.freeze_used
}

/// A day off that was taken: the streak neither grows nor ends.
fn rested(d: &DailyRow) -> bool {
    d.rest && !kept(d)
}

type ByDay<'a> = std::collections::HashMap<i64, &'a DailyRow>;

fn by_day(days: &[DailyRow]) -> ByDay<'_> {
    days.iter().map(|d| (d.day, d)).collect()
}

/// Kept days in a row that end with `day`, over days off.
fn run_to(by_day: &ByDay<'_>, mut day: i64) -> u32 {
    let mut n = 0;
    while let Some(d) = by_day.get(&day).filter(|d| kept(d) || d.rest) {
        n += u32::from(kept(d));
        day -= 1;
    }
    n
}

/// The streak as of `today`, from daily rows in ascending day order.
pub fn streak(days: &[DailyRow], today: i64) -> Streak {
    let by_day = by_day(days);
    let today_met = by_day.get(&today).is_some_and(|d| d.trained());
    let current = run_to(&by_day, if today_met { today } else { today - 1 });
    let mut best = 0;
    let mut run = 0;
    let mut prev: Option<i64> = None;
    for d in days {
        let on = prev == Some(d.day - 1);
        if kept(d) {
            run = if on { run + 1 } else { 1 };
            prev = Some(d.day);
            best = best.max(run);
        } else if d.rest && on {
            prev = Some(d.day);
        }
    }
    Streak { current, best: best.max(current), today_met }
}

/// The days missed just before `day` and the length of the streak they
/// ended, when it can still be brought back.
pub fn broken(days: &[DailyRow], day: i64) -> Option<(Vec<i64>, u32)> {
    let by_day = by_day(days);
    let mut missed = Vec::new();
    let mut at = day - 1;
    while !by_day.get(&at).is_some_and(|d| kept(d)) {
        if !by_day.get(&at).is_some_and(|d| rested(d)) {
            missed.push(at);
        }
        if missed.len() > REPAIR_WITHIN || day - at > 14 {
            return None;
        }
        at -= 1;
    }
    let run = run_to(&by_day, at);
    // One day is no streak yet.
    (!missed.is_empty() && run >= 2).then_some((missed, run))
}

/// What to do about the days between the last settled day and today:
/// each missed day uses a freeze if the streak is alive and one is left.
/// Returns the days to mark frozen and the freezes left.
pub fn settle(days: &[DailyRow], last_settled: i64, today: i64, freezes: u32) -> (Vec<i64>, u32) {
    let by_day = by_day(days);
    let mut frozen = Vec::new();
    let mut left = freezes;
    let mut alive = run_to(&by_day, last_settled) > 0;
    for day in (last_settled + 1)..today {
        let row = by_day.get(&day);
        if row.is_some_and(|d| rested(d)) {
            continue;
        }
        if row.is_some_and(|d| kept(d)) {
            alive = true;
        } else if alive && left > 0 {
            left -= 1;
            frozen.push(day);
        } else {
            alive = false;
        }
    }
    (frozen, left)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn met(day: i64) -> DailyRow {
        DailyRow { day, goal_met: true, xp: 60, ..DailyRow::default() }
    }

    #[test]
    fn counts_streaks_and_keeps_them_through_today() {
        let days = vec![met(1), met(2), met(4), met(5), met(6)];
        assert_eq!(streak(&days, 6), Streak { current: 3, best: 3, today_met: true });
        // Today not done yet: yesterday's streak still stands.
        assert_eq!(streak(&days, 7).current, 3);
        assert_eq!(streak(&days, 8).current, 0);
    }

    #[test]
    fn freezes_cover_missed_days_while_the_streak_is_alive() {
        let days = vec![met(1), met(2)];
        let (frozen, left) = settle(&days, 2, 5, 2);
        assert_eq!(frozen, vec![3, 4]);
        assert_eq!(left, 0);
        let (frozen, left) = settle(&days, 2, 6, 2);
        assert_eq!(frozen, vec![3, 4]); // day 5 breaks it
        assert_eq!(left, 0);
        let mut with_freezes = days.clone();
        with_freezes.extend([3, 4].map(|d| DailyRow { day: d, freeze_used: true, ..DailyRow::default() }));
        assert_eq!(streak(&with_freezes, 5).current, 4);
    }

    fn rest(day: i64) -> DailyRow {
        DailyRow { day, rest: true, ..DailyRow::default() }
    }

    #[test]
    fn a_day_off_neither_adds_nor_breaks() {
        let days = vec![met(1), met(2), rest(3), rest(4), met(5)];
        assert_eq!(streak(&days, 5), Streak { current: 3, best: 3, today_met: true });
        assert_eq!(streak(&days, 6).current, 3);
        // Training on a day off counts like any day.
        let worked = DailyRow { goal_met: true, ..rest(3) };
        assert_eq!(streak(&[met(1), met(2), worked, rest(4), met(5)], 5).current, 4);
        // A day off costs no freeze; the day missed after it does.
        assert_eq!(settle(&[met(1), met(2), rest(3)], 2, 5, 1), (vec![4], 0));
        assert_eq!(settle(&[met(1), rest(2)], 2, 4, 1), (vec![3], 0));
        assert_eq!(settle(&[met(1), rest(3)], 1, 4, 0), (vec![], 0));
    }

    #[test]
    fn a_streak_can_be_brought_back_for_two_days() {
        let days = vec![met(1), met(2), met(3)];
        assert_eq!(broken(&days, 4), None, "not broken");
        assert_eq!(broken(&days, 5), Some((vec![4], 3)));
        assert_eq!(broken(&days, 6), Some((vec![5, 4], 3)));
        assert_eq!(broken(&days, 7), None, "too late");
        assert_eq!(broken(&[met(1), met(2), rest(3), rest(5)], 6), Some((vec![4], 2)), "days off are not missed");
        assert_eq!(broken(&[met(1)], 3), None, "one day is no streak");
        assert_eq!(broken(&[], 3), None);
    }

    #[test]
    fn a_finished_session_keeps_the_day_without_the_goal() {
        let short = DailyRow { day: 3, xp: 30, session_done: true, ..DailyRow::default() };
        assert_eq!(streak(&[met(1), met(2), short], 3), Streak { current: 3, best: 3, today_met: true });
        let some = DailyRow { day: 3, xp: 30, ..DailyRow::default() };
        assert_eq!(streak(&[met(1), met(2), some], 3), Streak { current: 2, best: 2, today_met: false });
    }

    #[test]
    fn a_week_shows_what_became_of_each_day() {
        use DayMark::*;
        let frozen = DailyRow { day: 12, freeze_used: true, ..DailyRow::default() };
        let days = vec![met(11), frozen, rest(13)];
        assert_eq!(week_marks(&days, 10, 15, 11), [Blank, Kept, Frozen, Off, Missed, Open, Blank]);
        assert_eq!(week_marks(&[met(15)], 10, 15, 15), [Blank, Blank, Blank, Blank, Blank, Kept, Blank]);
    }

    #[test]
    fn milestones_are_near_at_first() {
        let mut at = 0;
        let mut all = Vec::new();
        while at < 800 {
            at = next_milestone(at);
            all.push(at);
        }
        assert_eq!(
            all,
            [3, 7, 14, 30, 50, 100, 150, 200, 250, 300, 350, 365, 400, 450, 500, 550, 600, 650, 700, 730, 750, 800]
        );
        assert!(is_milestone(7) && is_milestone(365) && !is_milestone(8) && !is_milestone(0));
    }

    #[test]
    fn xp_follows_how_hard_it_was() {
        assert_eq!(xp_for_puzzle(true, 0, 0.75, 9_000), 10, "what the planner aims at");
        assert_eq!(xp_for_puzzle(true, 0, 0.5, 9_000), 15);
        assert_eq!(xp_for_puzzle(true, 0, 0.97, 9_000), 3, "too easy to count for much");
        assert_eq!((1..=3).map(|h| xp_for_puzzle(true, h, 0.75, 9_000)).collect::<Vec<_>>(), [7, 4, 3]);
        assert_eq!(xp_for_puzzle(false, 0, 0.75, 9_000), XP_TRY);
        assert_eq!(xp_for_puzzle(false, 0, 0.75, 900), 0, "a guess");
        assert!(xp_for_review(Grade::Good, true, 9_000) > xp_for_review(Grade::Again, true, 9_000));
        assert_eq!(xp_for_review(Grade::Good, false, 9_000), XP_TRY, "again before it was due");
        assert_eq!(xp_for_review(Grade::Again, true, 900), 0);
        assert_eq!(xp_for_playing(Grade::Good, true, 90_000), 16);
        assert_eq!(xp_for_playing(Grade::Good, false, 90_000), XP_TRY);
    }
}
