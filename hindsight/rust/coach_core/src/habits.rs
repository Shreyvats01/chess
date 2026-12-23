//! Habits: XP, the daily goal and the streak (with freezes), in the spirit
//! of Duolingo but without leagues (no server).

use serde::{Deserialize, Serialize};

use crate::{memory::Grade, store::DailyRow};

pub const DEFAULT_GOAL_XP: i64 = 50;
pub const GOAL_CHOICES: [i64; 4] = [20, 50, 100, 150];
/// A freeze is earned every this many streak days.
pub const FREEZE_EVERY: u32 = 7;
pub const MAX_FREEZES: u32 = 2;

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

/// The streak as of `today`, from daily rows in ascending day order.
pub fn streak(days: &[DailyRow], today: i64) -> Streak {
    let by_day: std::collections::HashMap<i64, &DailyRow> = days.iter().map(|d| (d.day, d)).collect();
    let today_met = by_day.get(&today).is_some_and(|d| d.goal_met);
    let mut current = 0;
    let mut day = if today_met { today } else { today - 1 };
    while by_day.get(&day).is_some_and(|d| kept(d)) {
        current += 1;
        day -= 1;
    }
    let mut best = 0;
    let mut run = 0;
    let mut prev: Option<i64> = None;
    for d in days {
        if kept(d) {
            run = if prev == Some(d.day - 1) { run + 1 } else { 1 };
            prev = Some(d.day);
            best = best.max(run);
        }
    }
    Streak { current, best: best.max(current), today_met }
}

/// What to do about the days between the last settled day and today:
/// each missed day uses a freeze if the streak is alive and one is left.
/// Returns the days to mark frozen and the freezes left.
pub fn settle(days: &[DailyRow], last_settled: i64, today: i64, freezes: u32) -> (Vec<i64>, u32) {
    let by_day: std::collections::HashMap<i64, &DailyRow> = days.iter().map(|d| (d.day, d)).collect();
    let mut frozen = Vec::new();
    let mut left = freezes;
    let mut alive = by_day.get(&last_settled).is_some_and(|d| kept(d));
    for day in (last_settled + 1)..today {
        let met = by_day.get(&day).is_some_and(|d| kept(d));
        if met {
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

    #[test]
    fn xp_rewards_clean_solves() {
        assert_eq!(xp_for_puzzle(true, 0), 10);
        assert_eq!(xp_for_puzzle(true, 3), 4);
        assert_eq!(xp_for_puzzle(false, 0), 2);
        assert!(xp_for_review(Grade::Good) > xp_for_review(Grade::Again));
    }
}
