//! Three small goals for a training day, and the month's badge they add up
//! to.
//!
//! Quests are made when the day is first looked at, and stay. How far one
//! is comes from what the player did that day, so it does not matter where
//! they did it.

use super::*;
use crate::{
    endgames,
    store::QuestRow,
    util::{MINUTE_MS, civil, days_in_month},
};

/// The day a quest was swapped.
const SWAPPED_KEY: &str = "quest.swapped";
/// A game this many days old is not worth a quest any more.
const REVIEW_WITHIN_DAYS: i64 = 14;
/// Sessions this long can hold a game.
const GAME_BUDGET: u32 = 20;
/// Share of the month's quests its badge takes, and the least it does.
const MONTH_SHARE: f64 = 0.6;
const MONTH_LEAST: f64 = 12.0;
/// Days a week, when the player has not shown yet how often they train.
const USUAL_DAYS: f64 = 4.0;
pub const SLOTS: u32 = 3;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum QuestKind {
    /// Today's session.
    Session,
    /// Puzzles of one skill, at the first try.
    Skill,
    /// Own mistakes that are due.
    Mistakes,
    /// The last game, reviewed to the end.
    Review,
    Endgame,
    /// A position from one of the player's games, played on from.
    Playout,
    /// Moves from the player's openings that are due.
    Opening,
    Lesson,
    /// A game against the coach without help.
    Game,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Quest {
    pub slot: u32,
    pub kind: QuestKind,
    /// The skill, endgame, lesson or game it is about.
    pub key: String,
    pub title: String,
    pub detail: String,
    pub target: u32,
    pub progress: u32,
    pub done: bool,
}

/// The badge of one month.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct MonthView {
    pub year: i32,
    /// 1 to 12.
    pub month: u32,
    pub points: u32,
    pub target: u32,
    pub earned: bool,
    /// It can still be earned.
    pub open: bool,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Quests {
    pub quests: Vec<Quest>,
    /// One may still be swapped for another today.
    pub can_swap: bool,
    pub month: MonthView,
    /// The sealed move two of them earn.
    pub envelope: Option<Envelope>,
}

/// Months since year 0, the key of `month_badge`.
fn month_of(day: i64) -> i64 {
    let (y, m, _) = civil(day);
    i64::from(y) * 12 + i64::from(m) - 1
}

/// First and last day of a month.
fn month_days(month: i64) -> (i64, i64) {
    let (y, m) = (month.div_euclid(12) as i32, month.rem_euclid(12) as u32 + 1);
    let first = crate::util::day_of(y, m, 1);
    (first, first + i64::from(days_in_month(y, m)) - 1)
}

/// What the month's badge takes for someone who trains `per_week` days a
/// week, with `left` of its `length` days to go when they began.
fn month_target(per_week: f64, left: i64, length: i64) -> u32 {
    let share = left as f64 / length as f64;
    let days = per_week * left as f64 / 7.0;
    let target = (MONTH_SHARE * f64::from(SLOTS) * days).ceil().max((MONTH_LEAST * share).ceil());
    target.clamp(1.0, f64::from(SLOTS) * left as f64) as u32
}

impl Coach {
    /// Today's quests and the month. Makes them if the day has none yet.
    pub fn quests(&mut self, clock: Clock) -> Result<Quests> {
        self.settle_program(clock)?;
        let today = clock.local_day();
        // A day off asks for nothing. Trained on all the same, it is a day
        // like any other: days may be swapped.
        let asks = !self.store.daily(today)?.rest || self.store.session_for_day(today)?.is_some();
        if asks && self.store.quests(today)?.is_empty() {
            for (slot, pick) in [
                (0, Some((QuestKind::Session, String::new(), 1))),
                (1, self.skill_quest(&[], clock)?),
                (2, self.stretch_quest(&[], clock)?),
            ] {
                if let Some((kind, key, target)) = pick {
                    self.store.save_quest(&QuestRow {
                        day: today,
                        slot,
                        kind: tag(kind),
                        key,
                        target,
                        progress: 0,
                        done_ms: None,
                    })?;
                }
            }
        }
        self.settle_quests(clock)?;
        let month = self.month(clock)?;
        let mut out = Vec::new();
        for q in self.store.quests(today)? {
            if let Some(view) = self.quest_view(&q)? {
                out.push(view);
            }
        }
        let swapped = self.store.get_json::<i64>(SWAPPED_KEY)? == Some(today);
        let envelope = self.envelope(clock)?;
        Ok(Quests { can_swap: !swapped && out.iter().any(|q| q.slot > 0 && !q.done), quests: out, month, envelope })
    }

    /// Swaps one of today's quests for another, once a day. Finishing the
    /// session stays.
    pub fn swap_quest(&mut self, slot: u32, clock: Clock) -> Result<Quests> {
        let today = clock.local_day();
        let had = self.store.quests(today)?;
        let old = had.iter().find(|q| q.slot == slot && q.done_ms.is_none());
        if slot > 0
            && let Some(old) = old
            && self.store.get_json::<i64>(SWAPPED_KEY)? != Some(today)
        {
            let not = [(old.kind.as_str(), old.key.as_str())];
            let pick = if slot == 1 { self.skill_quest(&not, clock)? } else { self.stretch_quest(&not, clock)? };
            if let Some((kind, key, target)) = pick {
                self.store.save_quest(&QuestRow { kind: tag(kind), key, target, ..old.clone() })?;
                self.store.set_json(SWAPPED_KEY, &today)?;
            }
        }
        self.quests(clock)
    }

    /// The skill today's session should work on, if a quest names one that
    /// is not done.
    pub(super) fn quest_focus(&self, clock: Clock) -> Result<Option<String>> {
        let skill = tag(QuestKind::Skill);
        Ok(self
            .store
            .quests(clock.local_day())?
            .into_iter()
            .find(|q| q.kind == skill && q.done_ms.is_none())
            .map(|q| q.key))
    }

    /// The skill of the plan's goal, of the habit in training, or the one
    /// the planner would choose for the session.
    fn skill_quest(&mut self, not: &[(&str, &str)], clock: Clock) -> Result<Option<(QuestKind, String, u32)>> {
        if !self.has_puzzles() || !self.placement_done()? {
            return Ok(None);
        }
        let budget = self.budget_min()?;
        // The session has few of any one skill: the rest is to fit in five minutes.
        let target = (1.0 + f64::from(budget) / 10.0).round().clamp(2.0, 5.0) as u32;
        let taken = |s: &str| not.iter().any(|(_, key)| *key == s);
        let day = self.program_day(clock)?;
        if let Some(d) = &day {
            let goals = if d.owed { [&d.main, &d.side] } else { [&d.side, &d.main] };
            for s in goals.into_iter().flatten().filter(|s| !taken(s)) {
                if self.can_ask(s, clock)? {
                    return Ok(Some((QuestKind::Skill, s.clone(), target)));
                }
            }
        }
        if let Some(h) = self.pick_habit(day.as_ref(), clock)?
            && !taken(&h.skill)
            && self.can_ask(&h.skill, clock)?
        {
            return Ok(Some((QuestKind::Skill, h.skill, target)));
        }
        let choices = self.with_inputs(budget, clock, |inputs, rng| {
            inputs.focus = None;
            (0..20).filter_map(|_| planner::choose_focus(inputs, rng).map(|f| f.skill.id)).collect::<Vec<_>>()
        })?;
        let mut tried = HashSet::new();
        for s in choices.into_iter().filter(|s| !taken(s)) {
            if tried.insert(s) && self.can_ask(s, clock)? {
                return Ok(Some((QuestKind::Skill, s.to_string(), target)));
            }
        }
        Ok(None)
    }

    /// Whether the puzzles have something for the skill: no quest asks for
    /// what cannot be done.
    fn can_ask(&mut self, skill: &str, clock: Clock) -> Result<bool> {
        let Some(def) = skills::skill(skill).filter(|s| s.has_drills()) else { return Ok(false) };
        let level = self.skill_rating(Some(def), clock)?.rating;
        Ok(self.find_puzzle(level, Some(def), None, &[])?.is_some())
    }

    /// Something beside the session, or a part of it worth naming: what the
    /// week of the plan still wants, then what was asked for longest ago
    /// among what makes sense today.
    fn stretch_quest(&mut self, not: &[(&str, &str)], clock: Clock) -> Result<Option<(QuestKind, String, u32)>> {
        let today = clock.local_day();
        let (wants, lesson) = self.week_wants(clock)?;
        let mut open: Vec<(QuestKind, String, u32)> = Vec::new();
        if let Some(g) =
            self.store.unreviewed_game(clock.now_ms - REVIEW_WITHIN_DAYS * DAY_MS, crate::badges::GAME_MOVES)?
        {
            open.push((QuestKind::Review, g, 1));
        }
        let mistakes = self.store.waiting(CardKind::Mistake, clock.now_ms)?.due;
        if mistakes >= 2 {
            open.push((QuestKind::Mistakes, String::new(), mistakes.min(3)));
        }
        if self.placement_done()? {
            if let Some(e) = self.next_endgame(clock)? {
                open.push((QuestKind::Endgame, e, 1));
            }
            if self.next_playout(None, clock)?.0.is_some() {
                open.push((QuestKind::Playout, String::new(), 1));
            }
            let lessons = self.store.lessons()?;
            let mut units: Vec<_> = lessons::units()
                .iter()
                .filter(|u| !lessons.get(&u.skill).is_some_and(|l| lessons::is_complete(l.step)))
                .collect();
            units.sort_by_key(|u| u.tier);
            if self.has_puzzles()
                && let Some(skill) = lesson.or_else(|| units.first().map(|u| u.skill.clone()))
            {
                open.push((QuestKind::Lesson, skill, 1));
            }
            let lines = self.store.waiting(CardKind::Opening, clock.now_ms)?.due;
            if lines >= 3 {
                open.push((QuestKind::Opening, String::new(), 3));
            }
            let room = self.budget_min()? >= GAME_BUDGET || wants.contains(&QuestKind::Game);
            if room && self.game_wait(clock)?.is_none_or(|d| d >= 2) {
                open.push((QuestKind::Game, String::new(), 1));
            }
        }
        open.retain(|(kind, _, _)| !not.iter().any(|(k, _)| *k == tag(*kind)));
        let last = self.store.last_quest_days()?;
        // The first of equals: the list is in order of worth.
        open.sort_by_key(|(kind, _, _)| {
            let asked = last.get(&tag(*kind)).map_or(i64::MIN, |d| if *d == today { i64::MAX } else { *d });
            (asked == i64::MAX || !wants.contains(kind), asked)
        });
        Ok(open.into_iter().next())
    }

    /// Looks again at the quests of the last days that are not done.
    pub(super) fn settle_quests(&mut self, clock: Clock) -> Result<()> {
        let today = clock.local_day();
        for q in self.store.open_quests(today - 2)? {
            let Some(kind) = kind_of(&q.kind) else { continue };
            let from = q.day * DAY_MS - i64::from(clock.utc_offset_min) * MINUTE_MS;
            let span = from..from + DAY_MS;
            let n = match kind {
                QuestKind::Session => u32::from(self.store.session_done(q.day)?),
                QuestKind::Skill => {
                    let (mut solved, mut tried) = (0, HashSet::new());
                    let skill = skills::skill(&q.key);
                    for a in self.store.attempts_on(q.day)? {
                        let of_skill = skill.is_some_and(|s| s.trained_by(&a.themes));
                        let first = tried.insert(a.pid);
                        solved += u32::from(first && a.success && a.hints == 0 && a.mode != "rush" && of_skill);
                    }
                    solved
                }
                QuestKind::Mistakes => self.store.solved_when_due(CardKind::Mistake, span)?,
                QuestKind::Opening => self.store.solved_when_due(CardKind::Opening, span)?,
                QuestKind::Playout => self.store.solved_when_due(CardKind::Playout, span)?,
                QuestKind::Endgame => u32::from(self.store.played_well(&format!("endgame:{}", q.key), span)?),
                QuestKind::Review => u32::from(self.store.reviewed_ms(&q.key)?.is_some()),
                QuestKind::Lesson => {
                    let l = self.store.lessons()?;
                    u32::from(
                        l.get(&q.key).is_some_and(|l| lessons::is_complete(l.step) && span.contains(&l.updated_ms)),
                    )
                }
                QuestKind::Game => u32::from(self.store.game_extras()?.iter().any(|g| {
                    span.contains(&g.at_ms) && g.unaided == Some(true) && g.own_moves >= crate::badges::GAME_MOVES
                })),
            };
            let progress = n.min(q.target);
            let done_ms = (progress >= q.target).then(|| clock.now_ms.min(from + DAY_MS - 1));
            if progress != q.progress || done_ms.is_some() {
                self.store.save_quest(&QuestRow { progress, done_ms, ..q })?;
            }
        }
        Ok(())
    }

    fn quest_view(&self, q: &QuestRow) -> Result<Option<Quest>> {
        let Some(kind) = kind_of(&q.kind) else { return Ok(None) };
        let (title, detail) = match kind {
            QuestKind::Session if !self.placement_done()? => ("Find your level".into(), "Ten puzzles".into()),
            QuestKind::Session => ("Finish today's session".into(), String::new()),
            QuestKind::Skill => {
                let name = skills::skill(&q.key).map_or("Puzzles", |s| s.name);
                (format!("{name}: {} at the first try", q.target), "In the session, or from Train".into())
            }
            QuestKind::Mistakes => {
                (format!("Solve {} of your own mistakes", q.target), "Positions from your games that are due".into())
            }
            QuestKind::Opening => {
                (format!("Go over {} of your opening moves", q.target), "The ones that are due".into())
            }
            QuestKind::Review => {
                let against =
                    self.store.game(&q.key)?.and_then(|g| g.opponent).map_or(String::new(), |o| format!("Against {o}"));
                ("Review your last game to the end".into(), against)
            }
            QuestKind::Endgame => match endgames::get(&q.key) {
                Some(e) => ("Play out an endgame".into(), e.title.clone()),
                None => return Ok(None),
            },
            QuestKind::Playout => ("Play out a position from your games".into(), "Do better than the game did".into()),
            QuestKind::Lesson => match lessons::unit(&q.key) {
                Some(u) => ("Finish a lesson".into(), u.title.clone()),
                None => return Ok(None),
            },
            QuestKind::Game => ("Play a game without help".into(), "20 moves or more".into()),
        };
        Ok(Some(Quest {
            slot: q.slot,
            kind,
            key: q.key.clone(),
            title,
            detail,
            target: q.target,
            progress: q.progress,
            done: q.done_ms.is_some(),
        }))
    }

    // ------------------------------------------------------- the month --

    /// How often the player trains, in days a week.
    fn days_a_week(&self, today: i64) -> Result<f64> {
        const WEEKS: i64 = 4;
        if let Some(days) = self.planned_days()? {
            return Ok(f64::from(days));
        }
        let from = today - 7 * WEEKS;
        let seen = self.store.daily_range(from, today - 1)?.first().map_or(0, |d| today - d.day);
        if seen < 14 {
            return Ok(USUAL_DAYS);
        }
        let trained = self.store.days_trained(from, today - 1)?;
        Ok((f64::from(trained) * 7.0 / seen as f64).round().clamp(3.0, 7.0))
    }

    /// This month's badge, brought up to date.
    pub(super) fn month(&mut self, clock: Clock) -> Result<MonthView> {
        let today = clock.local_day();
        let key = month_of(today);
        let (first, last) = month_days(key);
        // Quests done just before midnight still count for their month.
        for m in [key - 1, key] {
            let Some(mut row) = self.store.month_badge(m)? else { continue };
            let (first, last) = month_days(m);
            row.points = self.store.quests_done(first, last)?;
            if row.points >= row.target {
                row.earned_ms.get_or_insert(clock.now_ms);
            }
            self.store.save_month_badge(&row)?;
        }
        let row = match self.store.month_badge(key)? {
            Some(row) => row,
            None => {
                // Whoever begins in the middle of the month needs less.
                let new = self.store.month_badges()?.is_empty();
                let left = if new { last - today + 1 } else { last - first + 1 };
                let target = month_target(self.days_a_week(today)?, left, last - first + 1);
                let row = crate::store::MonthRow {
                    month: key,
                    target,
                    points: self.store.quests_done(first, last)?,
                    earned_ms: None,
                };
                self.store.save_month_badge(&row)?;
                row
            }
        };
        let today_left = self.store.quests(today)?.iter().filter(|q| q.done_ms.is_none()).count() as i64;
        let could = i64::from(row.points) + today_left + i64::from(SLOTS) * (last - today);
        Ok(MonthView { open: could >= i64::from(row.target), ..month_view(&row) })
    }

    /// Every month's badge the player earned, oldest first.
    pub fn earned_months(&self) -> Result<Vec<MonthView>> {
        Ok(self.store.month_badges()?.iter().filter(|m| m.earned_ms.is_some()).map(month_view).collect())
    }
}

pub(super) fn month_view(row: &crate::store::MonthRow) -> MonthView {
    MonthView {
        year: row.month.div_euclid(12) as i32,
        month: row.month.rem_euclid(12) as u32 + 1,
        points: row.points,
        target: row.target,
        earned: row.earned_ms.is_some(),
        open: true,
    }
}

const KINDS: [QuestKind; 9] = [
    QuestKind::Session,
    QuestKind::Skill,
    QuestKind::Mistakes,
    QuestKind::Review,
    QuestKind::Endgame,
    QuestKind::Playout,
    QuestKind::Opening,
    QuestKind::Lesson,
    QuestKind::Game,
];

fn tag(kind: QuestKind) -> String {
    format!("{kind:?}").to_lowercase()
}

fn kind_of(s: &str) -> Option<QuestKind> {
    KINDS.into_iter().find(|k| tag(*k) == s)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        coach::sessions::tests::{at, coach},
        util::day_of,
    };

    fn on(y: i32, m: u32, d: u32) -> Clock {
        Clock::new(day_of(y, m, d) * DAY_MS + 43_200_000, 0)
    }

    fn game(id: &str, c: Clock) -> GameDigest {
        GameDigest {
            id: id.into(),
            side: "white".into(),
            result: Some(0.0),
            opponent: Some("Anna".into()),
            plies: 60,
            played_ms: Some(c.now_ms),
            ..GameDigest::default()
        }
    }

    fn quest(q: &Quests, slot: u32) -> &Quest {
        q.quests.iter().find(|x| x.slot == slot).unwrap()
    }

    fn train(c: &mut Coach, success: bool, clock: Clock) -> SessionView {
        let s = c.start_session(Some(10), clock).unwrap();
        while let Some(d) = c.session_next(s.id, clock).unwrap() {
            c.record(&d.id, DrillResult { success, ms: 9_000, hints: 0 }, clock).unwrap();
        }
        c.session(s.id).unwrap()
    }

    #[test]
    fn a_day_has_three_quests_and_the_session_works_on_them() {
        let mut c = coach("quests");
        let now = at(0);
        c.ingest_game(&game("lost", now), now).unwrap();
        let q = c.quests(now).unwrap();
        assert_eq!(
            q.quests.iter().map(|q| q.kind).collect::<Vec<_>>(),
            [QuestKind::Session, QuestKind::Skill, QuestKind::Review]
        );
        assert!(q.can_swap && q.quests.iter().all(|q| !q.done && q.progress == 0));
        assert_eq!(quest(&q, 2).detail, "Against Anna");
        assert_eq!(c.quests(now).unwrap(), q, "they stay for the day");

        let skill = quest(&q, 1).key.clone();
        let s = train(&mut c, true, now);
        let name = skills::skill(&skill).unwrap().name;
        assert!(s.blocks.iter().any(|b| b.skill_name.as_deref() == Some(name)), "{name}: {:?}", s.blocks);
        c.mark_reviewed("lost", now).unwrap();
        let q = c.quests(now).unwrap();
        assert!(quest(&q, 0).done && quest(&q, 2).done);
        assert!(quest(&q, 1).progress > 0);
        assert_eq!(q.month.points as usize, q.quests.iter().filter(|q| q.done).count());

        // Another day, another stretch.
        let q = c.quests(at(1)).unwrap();
        assert!(q.quests.iter().all(|q| !q.done) && quest(&q, 2).kind != QuestKind::Review);
    }

    #[test]
    fn only_first_tries_of_the_skill_count() {
        let mut c = coach("first-tries");
        let now = at(0);
        let q = c.quests(now).unwrap();
        let q = quest(&q, 1).clone();
        let try_one = |c: &mut Coach, mode: TrainMode, success, hints| {
            let d = c.next(&mode, now).unwrap().unwrap();
            c.record(&d.id, DrillResult { success, ms: 9_000, hints }, now).unwrap();
        };
        let mine = || TrainMode::Skill(q.key.clone());
        let done = |c: &mut Coach| quest(&c.quests(now).unwrap(), 1).progress;
        try_one(&mut c, mine(), false, 0);
        try_one(&mut c, mine(), true, 1);
        try_one(&mut c, TrainMode::Rush(3), true, 0);
        assert_eq!(done(&mut c), 0);
        for _ in 0..q.target {
            try_one(&mut c, mine(), true, 0);
        }
        assert_eq!(done(&mut c), q.target);
        assert!(quest(&c.quests(now).unwrap(), 1).done);
    }

    #[test]
    fn one_quest_can_be_swapped_a_day() {
        let mut c = coach("swap");
        let first = c.quests(at(0)).unwrap();
        assert_eq!(c.swap_quest(0, at(0)).unwrap(), first, "the session stays");
        let q = c.swap_quest(1, at(0)).unwrap();
        assert_ne!(quest(&q, 1).key, quest(&first, 1).key);
        assert!(!q.can_swap);
        assert_eq!(c.swap_quest(2, at(0)).unwrap(), q, "one is enough");
        assert!(c.quests(at(1)).unwrap().can_swap);
    }

    #[test]
    fn a_day_off_has_none() {
        let mut c = coach("rest");
        c.store.save_daily(&DailyRow { day: at(0).local_day(), rest: true, ..DailyRow::default() }).unwrap();
        assert!(c.quests(at(0)).unwrap().quests.is_empty());
        c.today(at(0)).unwrap();
        assert!(c.quests(at(0)).unwrap().quests.is_empty(), "looking in is not training");
        c.start_session(None, at(0)).unwrap();
        assert_eq!(c.quests(at(0)).unwrap().quests.len(), 3, "trained on all the same");
    }

    #[test]
    fn a_month_takes_what_its_days_can_give() {
        // Three days a week, five, and every day.
        assert_eq!([3.0, 5.0, 7.0].map(|d| month_target(d, 30, 30)), [24, 39, 54]);
        assert_eq!(month_target(1.0, 30, 30), 12, "at least twelve");
        // The last week, and the last day.
        assert_eq!((month_target(4.0, 7, 31), month_target(4.0, 1, 31)), (8, 2));
        for left in 1..=31 {
            assert!(month_target(7.0, left, 31) <= 3 * left as u32);
        }
    }

    #[test]
    fn a_month_is_earned_once_and_unfinished_ones_are_absent() {
        let mut c = coach("month");
        // Begins on the 29th: three days to go.
        let q = c.quests(on(2026, 1, 29)).unwrap();
        assert_eq!((q.month.year, q.month.month, q.month.target, q.month.open), (2026, 1, 4, true));
        c.see_moments(on(2026, 1, 29)).unwrap();
        for d in 29..=31 {
            c.ingest_game(&game(&format!("g{d}"), on(2026, 1, d)), on(2026, 1, d)).unwrap();
            c.quests(on(2026, 1, d)).unwrap();
            train(&mut c, true, on(2026, 1, d));
            c.mark_reviewed(&format!("g{d}"), on(2026, 1, d)).unwrap();
        }
        // First looked at the next day, it still belongs to January.
        let m = c.moments(on(2026, 2, 1)).unwrap();
        assert_eq!(m.months.iter().map(|m| (m.month, m.earned)).collect::<Vec<_>>(), [(1, true)], "{m:?}");
        c.see_moments(on(2026, 2, 1)).unwrap();
        assert!(c.moments(on(2026, 2, 1).plus_ms(1)).unwrap().months.is_empty());

        // February is a whole month, out of reach by its last day.
        let q = c.quests(on(2026, 2, 28)).unwrap();
        assert!(q.month.target >= 12 && !q.month.open && !q.month.earned);
        c.quests(on(2026, 3, 1)).unwrap();
        assert_eq!(c.earned_months().unwrap().iter().map(|m| m.month).collect::<Vec<_>>(), [1]);
    }

    #[test]
    fn a_long_day_brings_a_streak_back_once() {
        let mut c = coach("repair");
        c.set_goal_xp(20).unwrap();
        c.today(at(0)).unwrap();
        for d in 0..3 {
            train(&mut c, true, at(d));
        }
        // Day 3 was missed.
        let t = c.today(at(4)).unwrap();
        let r = t.repair.unwrap();
        assert_eq!((t.streak.current, t.streak.best, r.days, r.xp_left, t.days_met), (0, 3, 3, 40, 3));
        train(&mut c, true, at(4));
        let t = c.today(at(4)).unwrap();
        assert!(t.xp_today >= 40);
        assert_eq!((t.streak.current, t.repair), (5, None));
        // Not again within the month.
        train(&mut c, true, at(6));
        let t = c.today(at(6)).unwrap();
        assert_eq!((t.streak.current, t.repair), (1, None));
    }
}
