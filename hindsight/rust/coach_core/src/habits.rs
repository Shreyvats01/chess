//! Habits: XP, the daily goal and the streak (with freezes), in the spirit
//! of Duolingo but without leagues (no server).

use serde::{Deserialize, Serialize};

use crate::{memory::Grade, store::DailyRow};

pub const DEFAULT_GOAL_XP: i64 = 50;
pub const GOAL_CHOICES: [i64; 4] = [20, 50, 100, 150];
/// A freeze is earned every this many streak days.
pub const FREEZE_EVERY: u32 = 7;
pub const MAX_FREEZES: u32 = 2;
/// A streak can be brought back while no more than this many days were
/// missed, once in [`REPAIR_EVERY`] days, by a day of twice the goal.
pub const REPAIR_WITHIN: usize = 2;
pub const REPAIR_EVERY: i64 = 30;

pub const XP_LESSON_STEP: i64 = 10;
pub const XP_GAME_LEARNED: i64 = 15;
pub const XP_SESSION_DONE: i64 = 20;
pub const XP_QUESTION: i64 = 3;

pub fn xp_for_puzzle(success: bool, hints: u32) -> i64 {
    if success { (10 - 3 * i64::from(hints)).max(4) } else { 2 }
}

pub fn xp_for_review(grade: Grade) -> i64 {
    match grade {
        Grade::Again => 2,
        Grade::Hard => 5,
        Grade::Good | Grade::Easy => 8,
    }
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Streak {
    /// Days in a row with the goal met (or frozen), including today if met.
    pub current: u32,
    pub best: u32,
    pub today_met: bool,
}

fn kept(d: &DailyRow) -> bool {
    d.goal_met || d.freeze_used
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
    let today_met = by_day.get(&today).is_some_and(|d| d.goal_met);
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
    fn xp_rewards_clean_solves() {
        assert_eq!(xp_for_puzzle(true, 0), 10);
        assert_eq!(xp_for_puzzle(true, 3), 4);
        assert_eq!(xp_for_puzzle(false, 0), 2);
        assert!(xp_for_review(Grade::Good) > xp_for_review(Grade::Again));
    }
}
