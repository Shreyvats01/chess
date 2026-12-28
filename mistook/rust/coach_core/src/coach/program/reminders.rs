//! Reminders for the days of the plan: when, and what they say.
//!
//! The app shows them on its own phone and nothing is sent anywhere. Each
//! names something that is waiting that day. They never speak of streaks,
//! of falling behind or of missing out. After five that went by without
//! training they stop, and the plan says so.

use super::*;
use crate::endgames;

/// Reminders set ahead, and how many may go by before they stop.
const AHEAD: u32 = 5;

/// One reminder: the local day, the minute of it, and what it says.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Reminder {
    pub day: i64,
    pub minute: u32,
    pub title: String,
    pub text: String,
}

/// What is known about a day that is still to come.
struct Ahead<'a> {
    day: i64,
    minutes: u32,
    /// Cards due by then, and those from the player's own games.
    due: u32,
    own: u32,
    endgame: Option<String>,
    /// A position to play out is due.
    playout: bool,
    main: Option<&'a Goal>,
    side: Option<&'a Goal>,
    /// The tasks of the running week that are still open. None when the day
    /// is in a later week.
    open: Option<&'a [Task]>,
    week: u32,
    weeks: u32,
    purpose: Purpose,
    first: bool,
    last: bool,
    /// A game that was not reviewed yet: against whom.
    game: Option<&'a str>,
    /// "Closer: 2 more to Bishop."
    badge: Option<&'a str>,
}

fn number(n: u32) -> String {
    capital(&in_words(n, "", "")).trim_end().to_string()
}

/// Everything that can be said about a day. The order does not matter:
/// they take turns.
fn lines(a: &Ahead<'_>) -> Vec<(&'static str, String)> {
    let mut out = Vec::new();
    let mut say = |id, text: String| out.push((id, text));
    let are = |n: u32| if n == 1 { "position is" } else { "positions are" };
    if a.due >= 2
        && let Some(e) = &a.endgame
    {
        say(
            "due_and_endgame",
            format!("{} positions are due, and an endgame: {}.", number(a.due), mistakes::uncapital(e)),
        );
    }
    if a.due > 0 {
        say("due", format!("{} {} due. Each comes back just before you would forget it.", number(a.due), are(a.due)));
    }
    if a.own > 0 {
        say(
            "own",
            format!(
                "{} from your own games {} due. Find the move this time.",
                plural(a.own, "position", "positions"),
                if a.own == 1 { "is" } else { "are" }
            ),
        );
    }
    if let Some(e) = &a.endgame {
        say("endgame", format!("{e} is due again. Play it out against the best defence."));
    }
    if a.playout {
        say(
            "playout",
            "A position from one of your games is due to be played out. Keep what you have this time.".into(),
        );
    }
    if let Some(g) = a.main {
        let noun = program::goal_noun(&g.id);
        if a.purpose.labelled() {
            say("goal", format!("{}, with a good share for {noun}.", plural(a.minutes, "minute", "minutes")));
        }
        if !program::focus(&g.id).is_empty() {
            say("focus", format!("To keep in mind today: {}", mistakes::uncapital(&program::focus(&g.id))));
        }
        if g.before.of >= 5
            && !counted(&g.id, &g.before).is_empty()
            && program::parse(&g.id).is_some_and(|(k, _)| k.counted())
        {
            say(
                "before",
                format!(
                    "{}: {} before this plan. That is what today works on.",
                    capital(&noun),
                    counted(&g.id, &g.before)
                ),
            );
        }
    }
    if let Some(g) = a.side {
        say("side", format!("Beside your goal, this week also has room for {}.", program::goal_noun(&g.id)));
    }
    if let Some(open) = a.open {
        let task = |k: TaskKind| open.iter().find(|t| t.kind == k);
        if let Some(u) = task(TaskKind::Lesson).and_then(|t| lessons::unit(&t.key)) {
            say("lesson", format!("This week's lesson: {}. {}", mistakes::uncapital(&u.title), u.summary));
        }
        if task(TaskKind::Games).is_some() {
            say("game", "Your week still wants a game, here or on Chess.com or Lichess.".into());
        }
        if task(TaskKind::Alone).is_some() {
            say("alone", "Your week still wants a game without help. That is where it shows.".into());
        }
        if task(TaskKind::Mixed).is_some() {
            say("mixed", "Mixed positions today, and nobody says what to look for.".into());
        }
        if task(TaskKind::Check).is_some() {
            say("check", "The closing check is near: ten puzzles like your first ten.".into());
        }
        if a.last {
            say("last", "The last day of this week's training, and then a short look back.".into());
        }
    } else if a.first {
        say("first", format!("Week {} of {} begins: {}.", a.week, a.weeks, mistakes::uncapital(a.purpose.about())));
    }
    if let Some(g) = a.main.filter(|_| a.open.is_some()) {
        say(
            "week",
            format!(
                "{}, week {} of {}: {}.",
                program::goal_title(&g.id),
                a.week,
                a.weeks,
                mistakes::uncapital(a.purpose.about())
            ),
        );
    }
    if let Some(name) = a.game {
        say("review", format!("Your game against {name} is waiting to be looked at."));
    }
    if let Some(b) = a.badge {
        say("badge", b.to_string());
    }
    out
}

impl Coach {
    /// The endgame that is due by then, and whether a position from the
    /// player's games is.
    pub(super) fn to_play_out(&self, by_ms: i64) -> Result<(Option<String>, bool)> {
        let endgame = self.store.due_of(CardKind::Endgame, by_ms, 1)?;
        let title =
            endgame.first().and_then(|c| endgames::get(c.reference.strip_prefix("endgame:")?)).map(|e| e.title.clone());
        Ok((title, self.store.waiting(CardKind::Playout, by_ms)?.due > 0))
    }

    /// The reminders to set now, in place of any set before. Empty when the
    /// player wants none, or has no plan that runs.
    pub fn reminders(&mut self, clock: Clock) -> Result<Vec<Reminder>> {
        self.settle_program(clock)?;
        let Some(mut p) = self.active_program()? else { return Ok(Vec::new()) };
        let Some(at) = p.intake.remind_at else { return Ok(Vec::new()) };
        let today = clock.local_day();
        let start = |day: i64| time_of(day, day, clock).start;
        let past = |day: i64| start(day) + i64::from(at) * MINUTE_MS <= clock.now_ms;

        let trained = self.store.last_trained(today + 1)?;
        let from = trained.map_or(i64::MIN, |d| d + 1).max(p.state.remind_from);
        let passed = (from..=today).filter(|d| p.intake.trains_on(*d) && past(*d)).count() as u32;
        if passed >= AHEAD {
            p.intake.remind_at = None;
            self.save(&mut p)?;
            self.note(
                &p,
                "reminders",
                "The last five reminders did not help, so they have stopped. You can turn them on again in your plan."
                    .into(),
                clock,
            )?;
            return Ok(Vec::new());
        }

        let Some(w) = p.weeks.last().cloned() else { return Ok(Vec::new()) };
        let (_, last) = p.span(&w);
        let all = tasks_of(&w)?;
        let done = self.week_progress(&p, &w, &all, clock)?;
        let open: Vec<Task> = all.into_iter().zip(done).filter(|(t, n)| *n < t.target).map(|(t, _)| t).collect();
        let game = match self.store.unreviewed_game(clock.now_ms - 14 * DAY_MS, GAME_MOVES)? {
            Some(id) => self.store.game(&id)?.and_then(|g| g.opponent).filter(|o| !o.is_empty()),
            None => None,
        };
        let badge = if self.badges_shown()? {
            let near = self
                .badges()?
                .into_iter()
                .filter(|b| b.step > 0 && b.next.is_some() && b.left <= 3)
                .min_by_key(|b| b.left);
            near.map(|b| format!("{}: {}", b.name, b.to_next))
        } else {
            None
        };
        let ends = w.first_day + 7 * i64::from(p.row.weeks - w.week) + 6;
        let days = (today..=ends).filter(|d| p.intake.trains_on(*d) && !past(*d) && Some(*d) != trained);
        let mut out: Vec<Reminder> = Vec::new();
        let mut used: Vec<&str> = Vec::new();
        for day in days.take((AHEAD - passed) as usize) {
            let ms = start(day) + i64::from(at) * MINUTE_MS;
            let (endgame, playout) = self.to_play_out(ms)?;
            let later = u32::try_from((day - w.first_day).div_euclid(7)).unwrap_or(0);
            let first_day = w.first_day + 7 * i64::from(later);
            let week = w.week + later;
            let trains = |span: std::ops::RangeInclusive<i64>| span.into_iter().any(|d| p.intake.trains_on(d));
            let a = Ahead {
                day,
                minutes: p.intake.minutes,
                due: self.store.count_due(ms)?,
                own: self.store.waiting(CardKind::Mistake, ms)?.due,
                endgame,
                playout,
                main: p.main(),
                side: p.side().filter(|_| p.purpose(week) != Purpose::Learn),
                open: (later == 0).then_some(open.as_slice()),
                week,
                weeks: p.row.weeks,
                purpose: p.purpose(week),
                first: !trains(first_day..=day - 1),
                last: later == 0 && !trains(day + 1..=last),
                game: game.as_deref(),
                badge: badge.as_deref(),
            };
            let mut can = lines(&a);
            can.retain(|(id, _)| !used.contains(id));
            if can.is_empty() {
                used.clear();
                can = lines(&a);
            }
            let Some((id, text)) = can.get((a.day.rem_euclid(97) as usize * 5) % can.len().max(1)).cloned() else {
                continue;
            };
            used.push(id);
            let title = if p.intake.cue.is_empty() {
                format!("Today's session, {} minutes", a.minutes)
            } else {
                format!("{}: {} minutes of chess", p.intake.cue, a.minutes)
            };
            out.push(Reminder { day, minute: at, title, text });
        }
        Ok(out)
    }
}
