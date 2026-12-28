//! What a day of training adds up to: XP and the goal, the streak with its
//! freezes and repair, the level, and the week's race against the player's
//! own weeks.

use super::*;
use crate::{
    habits::DayMark,
    levels::{self, XpLevel},
};

/// The day a streak was last brought back.
const REPAIRED_KEY: &str = "streak.repaired";
const FREEZES_KEY: &str = "freezes";
/// Days trained in this streak since the last freeze was earned.
const FREEZE_DAYS_KEY: &str = "freeze.days";
/// The last length of a streak worth marking that was reached, until the
/// player has seen it.
const MILESTONE_KEY: &str = "streak.milestone";
/// The level the player last saw.
const LEVEL_SEEN_KEY: &str = "level.seen";
/// Set once the XP of games learned in the background was told apart.
const PASSIVE_KEY: &str = "xp.passive_told";
/// What such a game used to earn.
const PASSIVE_XP: i64 = 15;
/// Full weeks behind "your usual week".
const USUAL_WEEKS: usize = 4;

/// A level that was reached since the player last looked.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct LevelNews {
    pub from: u32,
    pub to: XpLevel,
    /// A pawn reached the eighth rank on the way.
    pub promoted: bool,
}

/// This week against the player's own weeks: Monday to Sunday, in XP.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Race {
    pub xp: i64,
    /// The middle one of the last full weeks. None before there is one.
    pub usual: Option<i64>,
    /// The best full week before this one.
    pub best: Option<i64>,
    /// Today is one of them.
    pub days_left: u32,
}

fn monday(day: i64) -> i64 {
    day - i64::from(crate::program::weekday(day))
}

/// The race of the week with `today`. `days` are all days of XP, ascending.
fn race(days: &[(i64, i64)], today: i64) -> Race {
    let start = monday(today);
    let mut out = Race { days_left: (start + 7 - today) as u32, ..Race::default() };
    let Some(first) = days.iter().find(|d| d.1 > 0).map(|d| monday(d.0)) else { return out };
    // A week the player did not train in is one of theirs all the same.
    let mut weeks = vec![0_i64; usize::try_from((start - first) / 7).unwrap_or(0)];
    for (day, xp) in days {
        if *day >= start {
            out.xp += xp;
        } else if let Some(w) = usize::try_from((day - first) / 7).ok().and_then(|i| weeks.get_mut(i)) {
            *w += xp;
        }
    }
    out.best = weeks.iter().copied().max().filter(|x| *x > 0);
    let mut last: Vec<i64> = weeks.iter().rev().take(USUAL_WEEKS).copied().collect();
    last.sort_unstable();
    let n = last.len();
    out.usual = (n > 0).then(|| (last[(n - 1) / 2] + last[n / 2]) / 2).filter(|x| *x > 0);
    out
}

impl Coach {
    /// Adds XP to today, and all that follows from it. `finished` is the day
    /// whose session was finished with it: yesterday, for one that went on
    /// past midnight. The one place that does this, so that nothing earned is
    /// lost on the way.
    pub(super) fn earn(&self, xp: i64, finished: Option<i64>, clock: Clock, fb: &mut Feedback) -> Result<()> {
        self.settle_passive(clock)?;
        let today = clock.local_day();
        let mut newly = 0;
        if let Some(day) = finished.filter(|d| *d != today) {
            let mut d = self.store.daily(day)?;
            newly += u32::from(!d.trained());
            d.session_done = true;
            self.store.save_daily(&d)?;
        }
        let mut d = self.store.daily(today)?;
        let trained = d.trained();
        d.xp += xp;
        d.session_done |= finished == Some(today);
        if !d.goal_met && d.xp >= self.goal_xp()? {
            d.goal_met = true;
            fb.goal_met_now = true;
        }
        newly += u32::from(d.trained() && !trained);
        self.store.save_daily(&d)?;
        self.settle_repair(today)?;
        fb.streak = self.streak(clock)?;
        for _ in 0..newly {
            self.freeze_day(fb.streak.current)?;
        }
        if newly > 0 && habits::is_milestone(fb.streak.current) {
            self.store.set_json(MILESTONE_KEY, &fb.streak.current)?;
        }
        Ok(())
    }

    fn freezes(&self) -> Result<u32> {
        Ok(self.store.get_json(FREEZES_KEY)?.unwrap_or(0))
    }

    /// Days trained since the last freeze. Before this was kept, one came
    /// with every seventh day of a streak.
    fn freeze_days(&self, streak: u32) -> Result<u32> {
        Ok(self.store.get_json(FREEZE_DAYS_KEY)?.unwrap_or(streak % habits::FREEZE_EVERY))
    }

    /// A day was trained that makes the streak `streak` days: every seventh
    /// such day earns a freeze. A frozen day does not count toward the next,
    /// and with all the freezes there can be, the count waits at none.
    fn freeze_day(&self, streak: u32) -> Result<()> {
        let have = self.freezes()?;
        let mut days = self.freeze_days(streak.saturating_sub(1))? + 1;
        if have >= habits::MAX_FREEZES {
            days = 0;
        } else if days >= habits::FREEZE_EVERY {
            self.store.set_json(FREEZES_KEY, &(have + 1))?;
            days = 0;
        }
        self.store.set_json(FREEZE_DAYS_KEY, &days)
    }

    /// Days of training to the next freeze. None with all there can be.
    pub(super) fn freeze_in(&self, streak: u32) -> Result<Option<u32>> {
        if self.freezes()? >= habits::MAX_FREEZES {
            return Ok(None);
        }
        Ok(Some(habits::FREEZE_EVERY.saturating_sub(self.freeze_days(streak)?).max(1)))
    }

    pub(super) fn settle_days(&self, clock: Clock) -> Result<()> {
        let today = clock.local_day();
        let Some(last) = self.store.get_json::<i64>("settled_day")? else {
            return self.store.set_json("settled_day", &(today - 1));
        };
        if last >= today - 1 {
            return Ok(());
        }
        let days = self.store.daily_range(last - 400, today)?;
        let (frozen, left) = habits::settle(&days, last, today, self.freezes()?);
        for d in frozen {
            let mut row = self.store.daily(d)?;
            row.freeze_used = true;
            self.store.save_daily(&row)?;
        }
        self.store.set_json(FREEZES_KEY, &left)?;
        self.store.set_json("settled_day", &(today - 1))?;
        // A streak that broke begins again with nothing toward a freeze.
        let streak = self.streak(clock)?.current;
        let days = if streak == 0 { 0 } else { self.freeze_days(streak)? };
        self.store.set_json(FREEZE_DAYS_KEY, &days)
    }

    /// A streak that broke in the last days, and what brings it back.
    pub(super) fn repair(&self, day: i64) -> Result<Option<(Vec<i64>, Repair)>> {
        let last: Option<i64> = self.store.get_json(REPAIRED_KEY)?;
        if last.is_some_and(|d| day - d < habits::REPAIR_EVERY) {
            return Ok(None);
        }
        let need = 2 * self.goal_xp()?;
        let left = (need - self.store.daily(day)?.xp).max(0);
        let broken = habits::broken(&self.store.daily_range(day - 1000, day)?, day);
        Ok(broken.map(|(missed, days)| (missed, Repair { days, xp_left: left })))
    }

    /// Brings a broken streak back after a day of twice the goal.
    pub(super) fn settle_repair(&self, day: i64) -> Result<()> {
        if self.store.daily(day)?.xp < 2 * self.goal_xp()? {
            return Ok(());
        }
        if let Some((missed, r)) = self.repair(day)?
            && r.xp_left == 0
        {
            for d in missed {
                let row = DailyRow { freeze_used: true, ..self.store.daily(d)? };
                self.store.save_daily(&row)?;
            }
            self.store.set_json(REPAIRED_KEY, &day)?;
        }
        Ok(())
    }

    pub fn streak(&self, clock: Clock) -> Result<Streak> {
        let today = clock.local_day();
        Ok(habits::streak(&self.store.daily_range(today - 1000, today)?, today))
    }

    /// What became of each day of this week, Monday first.
    pub(super) fn week_marks(&self, clock: Clock) -> Result<Vec<DayMark>> {
        let today = clock.local_day();
        let start = monday(today);
        let days = self.store.daily_range(start, start + 6)?;
        let first = self.store.first_day()?.unwrap_or(today);
        Ok(habits::week_marks(&days, start, today, first))
    }

    /// Games used to earn XP for being learned, so a night's import could
    /// meet the goal. Tells that part of the past apart, once: the days stay
    /// as they were, and levels and weeks count what was worked for.
    pub(super) fn settle_passive(&self, clock: Clock) -> Result<()> {
        if self.store.get(PASSIVE_KEY)?.is_some() {
            return Ok(());
        }
        let mut games: HashMap<i64, i64> = HashMap::new();
        for ms in self.store.own_games_added()? {
            *games.entry(Clock { now_ms: ms, ..clock }.local_day()).or_default() += 1;
        }
        // Cut off halfway, it comes to the same the next time.
        for (day, n) in games {
            let mut d = self.store.daily(day)?;
            if d.xp > 0 {
                d.passive = (n * PASSIVE_XP).min(d.xp);
                self.store.save_daily(&d)?;
            }
        }
        self.store.set(PASSIVE_KEY, "1")
    }

    pub fn xp_level(&self, clock: Clock) -> Result<XpLevel> {
        self.settle_passive(clock)?;
        Ok(levels::level(self.store.xp_earned()?))
    }

    /// The level reached since the player last looked.
    pub(super) fn level_news(&self, clock: Clock) -> Result<Option<LevelNews>> {
        let to = self.xp_level(clock)?;
        let from = self.store.get_json(LEVEL_SEEN_KEY)?.unwrap_or(1);
        Ok((to.level > from).then(|| LevelNews { from, to, promoted: (from + 1..=to.level).any(levels::promotes) }))
    }

    /// The length of the streak, when it has just become one worth marking.
    /// Not once that streak has ended: it would be told of the wrong one.
    pub(super) fn milestone_news(&self, clock: Clock) -> Result<Option<u32>> {
        let mark: Option<u32> = self.store.get_json::<Option<u32>>(MILESTONE_KEY)?.flatten();
        let now = self.streak(clock)?.current;
        Ok(mark.filter(|m| *m <= now))
    }

    pub(super) fn see_days(&self, clock: Clock) -> Result<()> {
        self.store.set_json(LEVEL_SEEN_KEY, &self.xp_level(clock)?.level)?;
        self.store.set_json(MILESTONE_KEY, &None::<u32>)
    }

    pub fn race(&self, clock: Clock) -> Result<Race> {
        self.settle_passive(clock)?;
        let today = clock.local_day();
        let days: Vec<(i64, i64)> = self.store.daily_range(0, today)?.iter().map(|d| (d.day, d.earned())).collect();
        Ok(race(&days, today))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn clock(day: i64) -> Clock {
        Clock::new(day * DAY_MS + 12 * 3_600_000, 0)
    }

    fn coach() -> Coach {
        Coach::in_memory(1).unwrap()
    }

    /// Earns `xp` on `day`, as the app would: it looks at the day first.
    fn train(c: &mut Coach, day: i64, xp: i64) -> Feedback {
        c.today(clock(day)).unwrap();
        let mut fb = Feedback::default();
        c.earn(xp, None, clock(day), &mut fb).unwrap();
        fb
    }

    #[test]
    fn a_freeze_takes_seven_days_of_training() {
        let mut c = coach();
        let left = |c: &Coach, s: u32| (c.freezes().unwrap(), c.freeze_in(s).unwrap());
        for day in 100..106 {
            assert!(train(&mut c, day, 50).goal_met_now);
        }
        assert_eq!(left(&c, 6), (0, Some(1)));
        train(&mut c, 106, 50);
        assert_eq!(left(&c, 7), (1, Some(7)));
        // More on the same day adds nothing.
        train(&mut c, 106, 50);
        assert_eq!(left(&c, 7), (1, Some(7)));
        // A frozen day keeps the streak but is no training: six more to go.
        let fb = train(&mut c, 108, 50);
        assert_eq!((fb.streak.current, left(&c, 9)), (9, (0, Some(6))));
        for day in 109..115 {
            train(&mut c, day, 50);
        }
        assert_eq!(c.freezes().unwrap(), 1, "however the days fall");
        for day in 115..130 {
            train(&mut c, day, 50);
        }
        assert_eq!(left(&c, 1), (2, None), "two at most");
        // Broken: it begins again.
        c.today(clock(140)).unwrap();
        assert_eq!(left(&c, 0), (0, Some(7)));
    }

    #[test]
    fn a_streak_from_before_goes_on_to_its_freeze() {
        let mut c = coach();
        for day in 100..106 {
            c.store.save_daily(&DailyRow { day, xp: 50, goal_met: true, ..DailyRow::default() }).unwrap();
        }
        c.store.set_json("settled_day", &104).unwrap();
        train(&mut c, 106, 50);
        assert_eq!(c.freezes().unwrap(), 1);
    }

    #[test]
    fn milestones_and_levels_are_told_once() {
        let mut c = coach();
        for day in 100..103 {
            train(&mut c, day, 50);
        }
        let m = c.moments(clock(102)).unwrap();
        assert_eq!(m.streak, Some(3));
        let l = m.level.unwrap();
        assert_eq!((l.from, l.to.level > 2, l.promoted), (1, true, false));
        c.see_moments(clock(102)).unwrap();
        let m = c.moments(clock(102)).unwrap();
        assert_eq!((m.streak, m.level), (None, None));
        train(&mut c, 103, 400);
        assert!(c.moments(clock(103)).unwrap().level.unwrap().promoted);
    }

    #[test]
    fn a_mark_is_not_told_once_its_streak_has_ended() {
        let mut c = coach();
        for day in 100..103 {
            train(&mut c, day, 50);
        }
        // Nobody looked, and a week went by.
        train(&mut c, 110, 50);
        assert_eq!(c.streak(clock(110)).unwrap().current, 1);
        assert_eq!(c.moments(clock(110)).unwrap().streak, None);
    }

    #[test]
    fn what_is_shown_is_what_is_kept() {
        let mut c = super::super::sessions::tests::coach("days-session");
        c.set_goal_xp(500).unwrap();
        let now = super::super::sessions::tests::at(0);
        let day = now.local_day();
        let mut shown = 0;
        // A lesson, whose last drill earns more than the drill.
        let lesson = c.start_lesson("forks", now).unwrap().id;
        while let Some(d) = c.session_next(lesson, now).unwrap() {
            shown += c.record(&d.id, DrillResult { success: true, ms: 9_000, hints: 0 }, now).unwrap().xp;
        }
        assert_eq!(c.store.daily(day).unwrap().xp, shown);
        assert_eq!(c.session(lesson).unwrap().xp, shown);
        assert_eq!(c.streak(now).unwrap().current, 0, "a lesson alone is not the day's session");
        // The day's session keeps the day, far from the goal.
        let id = c.start_session(Some(5), now).unwrap().id;
        let mut of_session = 0;
        while let Some(d) = c.session_next(id, now).unwrap() {
            let fb = c.record(&d.id, DrillResult { success: true, ms: 9_000, hints: 0 }, now).unwrap();
            of_session += fb.xp;
            assert!(!fb.goal_met_now);
            assert_eq!(fb.streak.today_met, fb.session_done);
        }
        assert_eq!(c.session(id).unwrap().xp, of_session);
        assert_eq!(c.store.daily(day).unwrap().xp, shown + of_session);
        let t = c.today(now).unwrap();
        assert_eq!((t.trained, t.goal_met, t.streak.current), (true, false, 1));
        assert_eq!(t.week[crate::program::weekday(day) as usize], DayMark::Kept);
    }

    #[test]
    fn a_goal_met_by_the_session_itself_earns_its_freeze() {
        let mut c = super::super::sessions::tests::coach("days-freeze");
        let at = super::super::sessions::tests::at;
        for i in 0..7 {
            // Only the bonus at the end of the session is left to earn.
            let goal = 30;
            c.set_goal_xp(goal).unwrap();
            c.today(at(i)).unwrap();
            let id = c.start_session(Some(3), at(i)).unwrap().id;
            while let Some(d) = c.session_next(id, at(i)).unwrap() {
                c.record(&d.id, DrillResult { success: false, ms: 900, hints: 0 }, at(i)).unwrap();
            }
        }
        assert_eq!(c.freezes().unwrap(), 1);
    }

    #[test]
    fn a_session_past_midnight_counts_for_its_own_day() {
        let mut c = coach();
        let late = clock(300);
        let id = c.start_session(Some(5), late).unwrap().id;
        assert_eq!(c.store.plan_day(id).unwrap(), Some(300));
        c.today(late).unwrap();
        let mut fb = Feedback::default();
        c.earn(20, Some(300), clock(301), &mut fb).unwrap();
        assert_eq!((fb.streak.current, fb.streak.today_met), (1, false));
        assert_eq!((c.store.daily(300).unwrap().session_done, c.store.daily(301).unwrap().xp), (true, 20));
    }

    #[test]
    fn a_game_earns_when_it_is_played_here_or_reviewed() {
        let mut c = coach();
        let game = |id: &str, mode: &str, plies: u32| GameDigest {
            id: id.into(),
            side: "white".into(),
            mode: Some(mode.into()),
            plies,
            ..GameDigest::default()
        };
        let now = clock(100);
        assert_eq!(c.ingest_game(&game("own", "own", 80), now).unwrap().xp, 0);
        assert_eq!(c.store.daily(100).unwrap().xp, 0, "learned in the background");
        assert_eq!(c.ingest_game(&game("bot", "bot", 80), now).unwrap().xp, habits::XP_GAME_PLAYED);
        assert_eq!(c.ingest_game(&game("two moves", "bot", 4), now).unwrap().xp, 0);
        assert_eq!(c.mark_reviewed("own", now).unwrap().unwrap().xp, habits::XP_GAME_REVIEWED);
        assert_eq!(c.mark_reviewed("own", now).unwrap(), None);
        assert_eq!(c.store.daily(100).unwrap().xp, habits::XP_GAME_PLAYED + habits::XP_GAME_REVIEWED);
    }

    #[test]
    fn games_from_elsewhere_count_for_no_level() {
        let c = coach();
        let day = 200;
        for i in 0..4 {
            let g = GameRow { id: format!("g{i}"), added_ms: clock(day).now_ms, ..GameRow::default() };
            c.store.add_game(&g).unwrap();
            let x = crate::store::GameExtra { game: g.id, mode: "own".into(), ..Default::default() };
            c.store.add_game_extra(&x).unwrap();
        }
        c.store.save_daily(&DailyRow { day, xp: 85, goal_met: true, ..DailyRow::default() }).unwrap();
        c.store.save_daily(&DailyRow { day: day + 1, xp: 40, ..DailyRow::default() }).unwrap();
        let l = c.xp_level(clock(day + 1)).unwrap();
        assert_eq!(l, levels::level(25 + 40));
        assert_eq!(c.race(clock(day + 1)).unwrap().xp, 65);
        let d = c.store.daily(day).unwrap();
        assert_eq!((d.xp, d.goal_met, d.passive), (85, true, 60), "the day stays as it was");
        // Only the past: once told, never again.
        c.store.save_daily(&DailyRow { passive: 0, ..d }).unwrap();
        c.xp_level(clock(day + 1)).unwrap();
        assert_eq!(c.store.daily(day).unwrap().passive, 0);
    }

    #[test]
    fn the_race_is_against_the_players_own_weeks() {
        // A Monday.
        let m = 20_000 - i64::from(crate::program::weekday(20_000));
        assert_eq!(race(&[], m), Race { days_left: 7, ..Race::default() });
        let r = race(&[(m + 1, 30)], m + 2);
        assert_eq!((r.xp, r.usual, r.best, r.days_left), (30, None, None, 5), "the first week has no other");
        let week = |i: i64, xp: i64| (m + 7 * i + 3, xp);
        let days = [week(0, 500), week(1, 100), week(2, 200), week(4, 300), week(5, 80)];
        let r = race(&days, m + 7 * 5 + 6);
        assert_eq!((r.xp, r.usual, r.best, r.days_left), (80, Some(150), Some(500), 1));
        let long: Vec<_> = (0..20).map(|i| week(i, i + 1)).collect();
        let r = race(&long, m + 7 * 20);
        assert_eq!((r.usual, r.best), (Some(18), Some(20)), "the usual week is one of the last four");
    }
}
