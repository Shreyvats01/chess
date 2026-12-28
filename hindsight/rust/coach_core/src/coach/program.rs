//! The plan maker at work: making a plan, opening and closing its weeks,
//! changing it on the way, and saying what it came to.
//!
//! A plan never chooses positions. It says what the days are about
//! ([`Coach::program_day`]), and the planner fills today's session from what
//! is due and what is weak, as ever.

mod reminders;

pub use reminders::Reminder;

use std::{ops::Range, sync::Arc};

use super::{
    sessions::{CHECK_MODE, lesson_key},
    *,
};
use crate::{
    badges::{GAME_MOVES, LOSING, PUZZLES_ABOVE, WINNING},
    mistakes::habit::{self, HabitStatus},
    planner::ProgramDay,
    program::{
        self, Candidate, Choice, GoalKind, Intake, Measure, Purpose, Shape, Task, TaskKind, Verdict, WANTS, Want,
    },
    store::{GameFact, ProgramChangeRow, ProgramRow, ProgramWeekRow},
    util::MINUTE_MS,
};

/// What came before a plan is counted this far back.
const BEFORE_DAYS: i64 = 120;
/// This many games in this many days say enough to choose a goal by.
const KNOWN_GAMES: usize = 20;
const KNOWN_DAYS: i64 = 90;
/// Moves of the player's own for a game to be measured.
const JUDGED_MOVES: u32 = 10;
/// Moves in the endgame for a game to have had one.
const ENDGAME_MOVES: u32 = 5;
/// Full days without training after which a plan waits for the player.
const AWAY_DAYS: i64 = 7;
/// How far the success target moves when a week was too hard or too easy.
const FEEL_STEP: f64 = 0.05;
/// Chances that say whether training carries over to games.
const SETTLED: u32 = 8;

// ----------------------------------------------------------- for the app --

/// How a week was.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum Feel {
    TooEasy,
    Right,
    TooHard,
}

/// A change the player makes to their plan.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum PlanChange {
    /// Training days, Monday the lowest bit.
    Days(u32),
    Minutes(u32),
    /// What the session follows, and the minute of the day to be reminded.
    When(String, Option<u32>),
    Pause,
    Resume,
    /// Ends it, without a report.
    Stop,
    /// Takes the smaller plan that was offered, or leaves things as they are.
    TakeOffer,
    KeepAsIs,
    /// The report has been read.
    Seen,
    /// The latest change has been read.
    NoteSeen,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum PlanStatus {
    Active,
    Paused,
    Finished,
    Stopped,
}

/// One answer to "What do you want?".
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WantView {
    pub want: Want,
    pub title: String,
    /// What the player's games say about it. Empty when they say nothing.
    pub why: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PlanOptions {
    /// The coach's own pick first.
    pub wants: Vec<WantView>,
    /// The pick rests on the player's games.
    pub informed: bool,
    /// The minutes the player trains now.
    pub minutes: u32,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct GoalView {
    pub id: String,
    pub title: String,
    pub main: bool,
    /// The evidence it was chosen by.
    pub why: String,
    /// "missed 9 of 15", before and since. Empty when there is nothing yet.
    pub before: String,
    pub since: String,
    pub verdict: Verdict,
    /// Worked on until it held, or until its turn was over.
    pub over: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct TaskView {
    pub kind: TaskKind,
    pub title: String,
    pub detail: String,
    /// The skill of a lesson.
    pub key: String,
    pub target: u32,
    pub progress: u32,
    pub done: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WeekView {
    /// The first is 1.
    pub week: u32,
    pub purpose: Purpose,
    pub title: String,
    pub about: String,
    pub first_day: i64,
    pub last_day: i64,
    /// Training days, and those trained on.
    pub planned: u32,
    pub trained: u32,
    pub tasks: Vec<TaskView>,
    /// It has begun, and it is over.
    pub begun: bool,
    pub closed: bool,
}

/// What a plan would be, before it is started.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PlanPreview {
    pub intake: Intake,
    pub goals: Vec<GoalView>,
    pub weeks: Vec<WeekView>,
    /// Something costs far more than what was asked for.
    pub instead: Option<WantView>,
    /// The coach knows too few games, and looks at everything first.
    pub check: bool,
    /// How big the wish is. Empty without one.
    pub wish: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PlanView {
    pub id: i64,
    pub status: PlanStatus,
    pub intake: Intake,
    pub goals: Vec<GoalView>,
    pub weeks: Vec<WeekView>,
    /// The number of the week that is running, or the last one.
    pub week: u32,
    /// Today is a training day, and the next one after today.
    pub trains_today: bool,
    pub next_day: Option<i64>,
    /// The week can be looked back on.
    pub check_due: bool,
    /// A smaller plan is offered, and why.
    pub offer: String,
    /// What was changed and why, the latest first.
    pub changes: Vec<PlanNote>,
    /// The latest of them, when the player has not seen it.
    pub note: String,
    /// What to keep in mind in a game, in the weeks that are about games.
    pub focus: String,
    /// The report has not been read, or has something new to say.
    pub news: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PlanNote {
    pub at_ms: i64,
    pub text: String,
}

/// A plan that came to its end, for the list of them.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PastPlan {
    pub id: i64,
    pub first_day: i64,
    pub last_day: i64,
    /// Its first main goal.
    pub title: String,
}

/// A week looked back on.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct WeekCheck {
    pub week: WeekView,
    /// The one thing that moved.
    pub moved: String,
    /// What was changed for the next one.
    pub changes: Vec<String>,
    /// What comes next. None after the last week.
    pub next: Option<WeekView>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ReportLine {
    pub title: String,
    /// "You missed 3 of 14 chances (before: 9 of 15)."
    pub text: String,
    pub verdict: Verdict,
    /// Chances or games it still takes, when it can be said.
    pub more: Option<u32>,
    /// The puzzle rating of its skill, then and now.
    pub rating: Option<(f64, f64)>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PlanReport {
    pub id: i64,
    pub first_day: i64,
    pub last_day: i64,
    /// What was done, which is certain.
    pub planned: u32,
    pub trained: u32,
    pub minutes: u32,
    pub puzzles: u32,
    pub games: u32,
    pub reviews: u32,
    pub lessons: u32,
    /// Points lost a game to all mistakes. None without games to compare.
    pub lost: Option<ReportLine>,
    pub goals: Vec<ReportLine>,
    /// Of ten puzzles alike: solved at the start, solved at the end.
    pub check: Option<(u32, u32)>,
    /// What to do next.
    pub next: Option<WantView>,
}

// ------------------------------------------------------------- what is kept --

/// A goal, with what was counted when it was chosen.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
struct Goal {
    id: String,
    main: bool,
    from_ms: i64,
    /// The week it began in.
    week: u32,
    why: String,
    before: Measure,
    /// The puzzle rating of its first skill then.
    rating: Option<f64>,
    /// It is no longer worked on; and that is because it holds.
    #[serde(default)]
    over: bool,
    #[serde(default)]
    held: bool,
    /// The week in which its lesson comes back, because training did not
    /// carry over.
    #[serde(default)]
    again: Option<u32>,
    /// What the player was last told.
    #[serde(default)]
    told: Option<Verdict>,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
struct State {
    /// Days off are marked up to this day.
    marked: i64,
    /// The plan last began, or began again, on this day.
    since: i64,
    /// Moves the success target.
    shift: f64,
    /// The last week was a busy one, and how many were in a row.
    light: bool,
    busy: u32,
    /// The first day back is a short and easy one.
    easy: Option<i64>,
    offer: Option<(u32, u32)>,
    /// The first weeks look at everything.
    check: bool,
    /// The report was read.
    seen: bool,
    /// Changes up to here were read.
    #[serde(default)]
    noted_ms: i64,
    /// Reminders are on since this day.
    #[serde(default)]
    remind_from: i64,
}

struct Program {
    row: ProgramRow,
    intake: Intake,
    goals: Vec<Goal>,
    lost: Measure,
    state: State,
    weeks: Vec<ProgramWeekRow>,
}

impl Program {
    fn active(&self) -> bool {
        self.row.status == "active"
    }

    fn purpose(&self, week: u32) -> Purpose {
        let all = program::purposes(self.row.weeks);
        all[(week.max(1) as usize - 1).min(all.len() - 1)]
    }

    fn main(&self) -> Option<&Goal> {
        self.goals.iter().find(|g| g.main && !g.over)
    }

    fn side(&self) -> Option<&Goal> {
        self.goals.iter().find(|g| !g.main && !g.over)
    }

    /// The days of a week, without those before the plan began.
    fn span(&self, w: &ProgramWeekRow) -> (i64, i64) {
        (w.first_day.max(self.row.start_day), w.first_day + 6)
    }

    fn planned(&self, w: &ProgramWeekRow) -> u32 {
        let (first, last) = self.span(w);
        training_days(w.days, first, last)
    }
}

fn training_days(days: u32, first: i64, last: i64) -> u32 {
    (first..=last).filter(|d| program::trains_on(days, *d)).count() as u32
}

fn purpose_of(s: &str) -> Purpose {
    [Purpose::Learn, Purpose::Drill, Purpose::Apply, Purpose::Prove]
        .into_iter()
        .find(|p| p.name() == s)
        .unwrap_or(Purpose::Drill)
}

fn tasks_of(w: &ProgramWeekRow) -> Result<Vec<Task>> {
    Ok(serde_json::from_str(&w.tasks)?)
}

fn plural(n: u32, one: &str, many: &str) -> String {
    format!("{n} {}", if n == 1 { one } else { many })
}

pub(super) fn capital(s: &str) -> String {
    let mut c = s.chars();
    c.next().map_or_else(String::new, |f| f.to_uppercase().chain(c).collect())
}

/// Local days as a stretch of time.
fn time_of(first: i64, last: i64, clock: Clock) -> Range<i64> {
    let start = |day: i64| day * DAY_MS - i64::from(clock.utc_offset_min) * MINUTE_MS;
    start(first)..start(last + 1)
}

fn want_title(w: Want) -> &'static str {
    match w {
        Want::WonGames => "Stop losing won games",
        Want::Blunders => "Blunder less",
        Want::Tactics => "See more tactics",
        Want::Endgames => "Play better endgames",
        Want::Openings => "Know my openings",
        Want::Event => "Get ready for an event",
    }
}

/// What was counted for a goal, in a few words: "missed 9 of 15".
fn counted(id: &str, m: &Measure) -> String {
    if m.of == 0 {
        return String::new();
    }
    let good = m.of - m.bad as u32;
    match program::parse(id) {
        Some((GoalKind::Habit, key)) if key.starts_with("allowed:") => format!("in {} of {} games", m.bad, m.of),
        Some((GoalKind::Habit, _)) => format!("missed {} of {}", m.bad, m.of),
        Some((GoalKind::Winning, _)) => format!("won {good} of {}", m.of),
        Some((GoalKind::Saving, _)) => format!("saved {good} of {}", m.of),
        _ => format!("lost {:.2} points a game", m.rate()),
    }
}

/// The same as a sentence of the report.
fn told(id: &str, before: &Measure, since: &Measure) -> String {
    let was = |s: String| if before.of == 0 { ".".to_string() } else { format!(" (before: {s}).") };
    if since.of == 0 {
        return "No chance to see it in your games yet.".into();
    }
    let good = |m: &Measure| m.of - m.bad as u32;
    match program::parse(id) {
        Some((GoalKind::Habit, key)) if key.starts_with("allowed:") => {
            format!(
                "It happened in {} of {}{}",
                since.bad,
                plural(since.of, "game", "games"),
                was(format!("{} of {}", before.bad, before.of))
            )
        }
        Some((GoalKind::Habit, _)) => {
            format!(
                "You missed {} of {}{}",
                since.bad,
                plural(since.of, "chance", "chances"),
                was(format!("{} of {}", before.bad, before.of))
            )
        }
        Some((GoalKind::Winning, _)) => {
            format!(
                "You won {} of the {} you were winning{}",
                good(since),
                plural(since.of, "game", "games"),
                was(format!("{} of {}", good(before), before.of))
            )
        }
        Some((GoalKind::Saving, _)) => {
            format!(
                "You saved {} of the {} you were losing{}",
                good(since),
                plural(since.of, "game", "games"),
                was(format!("{} of {}", good(before), before.of))
            )
        }
        _ => format!("It cost {:.2} points a game{}", since.rate(), was(format!("{:.2}", before.rate()))),
    }
}

/// Everything a goal can be measured by, read once.
struct Evidence {
    games: Vec<GameFact>,
    past: Arc<Past>,
}

/// What the moves of the games come to. Working it out reads every moment,
/// so it is kept until a game changes it.
#[derive(Default)]
pub(super) struct Past {
    /// Points lost in each game: in all, and by skill.
    lost: HashMap<String, (f64, HashMap<String, f64>)>,
    /// The chances of each habit, and whether it happened.
    chances: HashMap<String, Vec<(i64, bool)>>,
}

impl Evidence {
    fn judged(&self, span: Range<i64>) -> impl Iterator<Item = &GameFact> {
        self.games.iter().filter(move |g| g.own_moves >= JUDGED_MOVES && span.contains(&g.at_ms))
    }

    fn points(&self, game: &GameFact, skills: &[&str]) -> f64 {
        self.past.lost.get(&game.game).map_or(0.0, |(_, by)| skills.iter().filter_map(|s| by.get(*s)).sum())
    }

    /// Points lost to all mistakes.
    fn all_lost(&self, span: Range<i64>) -> Measure {
        let mut m = Measure::default();
        for g in self.judged(span) {
            m.add(self.past.lost.get(&g.game).map_or(0.0, |l| l.0));
        }
        m.usual = m.rate();
        m
    }

    fn goal(&self, id: &str, span: Range<i64>) -> Measure {
        let mut m = Measure::default();
        let Some((kind, key)) = program::parse(id) else { return m };
        match kind {
            GoalKind::Habit => {
                for (_, bad) in self.past.chances.get(key).into_iter().flatten().filter(|(at, _)| span.contains(at)) {
                    m.add(f64::from(u8::from(*bad)));
                }
                // The same kind of thing with every idea.
                let prefix = key.split(':').next().unwrap_or_default();
                let mut all = Measure::default();
                for (_, bad) in self
                    .past
                    .chances
                    .iter()
                    .filter(|(k, _)| k.split(':').next() == Some(prefix))
                    .flat_map(|(_, c)| c)
                    .filter(|(at, _)| span.contains(at))
                {
                    all.add(f64::from(u8::from(*bad)));
                }
                m.usual = all.rate();
            }
            GoalKind::Winning => {
                for g in self.judged(span).filter(|g| g.best_ep.is_some_and(|e| e >= WINNING)) {
                    if let Some(r) = g.result {
                        m.add(f64::from(u8::from(r < 1.0)));
                    }
                }
                m.usual = 0.3;
            }
            GoalKind::Saving => {
                for g in self.judged(span).filter(|g| g.worst_ep.is_some_and(|e| e <= LOSING)) {
                    if let Some(r) = g.result {
                        m.add(f64::from(u8::from(r < 0.5)));
                    }
                }
                m.usual = 0.88;
            }
            GoalKind::Skill | GoalKind::Clock | GoalKind::Endgames | GoalKind::Openings => {
                let skills = program::goal_skills(id);
                let fits = |g: &GameFact| match kind {
                    GoalKind::Clock => g.timed,
                    GoalKind::Endgames => g.endgame_moves >= ENDGAME_MOVES,
                    _ => true,
                };
                // What a skill costs on average, over all of them.
                let mut all = 0.0;
                for g in self.judged(span).filter(|g| fits(g)) {
                    m.add(self.points(g, &skills));
                    all += self.past.lost.get(&g.game).map_or(0.0, |l| l.0);
                }
                m.usual = all / f64::from(m.of.max(1)) * skills.len() as f64 / skills::SKILLS.len() as f64;
            }
        }
        m
    }
}

impl Coach {
    // --------------------------------------------------------- reading --

    fn programs(&self) -> Result<Vec<Program>> {
        self.store.programs()?.into_iter().map(|row| self.program(row)).collect()
    }

    fn program(&self, row: ProgramRow) -> Result<Program> {
        Ok(Program {
            intake: serde_json::from_str(&row.intake)?,
            goals: serde_json::from_str(&row.goals)?,
            lost: serde_json::from_str(&row.baseline)?,
            state: serde_json::from_str(&row.state)?,
            weeks: self.store.program_weeks(row.id)?,
            row,
        })
    }

    /// The plan that is running, if one is.
    fn active_program(&self) -> Result<Option<Program>> {
        match self.store.programs()?.into_iter().next().filter(|p| p.status == "active") {
            Some(row) => Ok(Some(self.program(row)?)),
            None => Ok(None),
        }
    }

    fn save(&self, p: &mut Program) -> Result<()> {
        p.row.intake = serde_json::to_string(&p.intake)?;
        p.row.goals = serde_json::to_string(&p.goals)?;
        p.row.baseline = serde_json::to_string(&p.lost)?;
        p.row.state = serde_json::to_string(&p.state)?;
        p.row.id = self.store.save_program(&p.row)?;
        for w in &mut p.weeks {
            w.program = p.row.id;
            self.store.save_program_week(w)?;
        }
        Ok(())
    }

    fn note(&self, p: &Program, reason: &str, detail: String, clock: Clock) -> Result<()> {
        self.store
            .add_program_change(p.row.id, &ProgramChangeRow { at_ms: clock.now_ms, reason: reason.into(), detail })
    }

    fn evidence(&mut self) -> Result<Evidence> {
        self.habits()?; // Reads the moments again when the rules changed.
        let past = match &self.past {
            Some(p) => Arc::clone(p),
            None => {
                let p = Arc::new(self.read_past()?);
                self.past = Some(Arc::clone(&p));
                p
            }
        };
        Ok(Evidence { games: self.store.game_facts()?, past })
    }

    fn read_past(&self) -> Result<Past> {
        let mut lost: HashMap<String, (f64, HashMap<String, f64>)> = HashMap::new();
        for e in self.store.events(None)?.into_iter().filter(|e| e.kind == "mistake") {
            let (all, by) = lost.entry(e.game).or_default();
            *all += e.ep_loss;
            for s in &e.skills {
                *by.entry(s.clone()).or_default() += e.ep_loss / e.skills.len() as f64;
            }
        }
        Ok(Past {
            lost,
            chances: habit::chances(&self.store.moment_games()?, &self.store.moments(None)?, &self.forgotten()?),
        })
    }

    /// Playing strength, as near as it is known.
    fn level(&self, clock: Clock) -> Result<f64> {
        let puzzles = self.overall(clock)?;
        let bots = self.strengths(clock)?.into_iter().find(|s| s.rd.is_some());
        Ok(f64::from(strength::suggested_bot(bots.as_ref(), Some(puzzles.glicko.rating), PUZZLES_ABOVE)))
    }

    fn goal_rating(&self, id: &str) -> Result<Option<f64>> {
        let rows = self.store.skills()?;
        Ok(program::goal_skills(id).iter().find_map(|s| rows.get(*s)).filter(|r| r.n > 0).map(|r| r.glicko.rating))
    }

    /// All a plan could be about, with what the games say of each.
    fn candidates(&mut self, ev: &Evidence, clock: Clock) -> Result<Vec<Candidate>> {
        let mut out = Vec::new();
        let span = clock.now_ms - BEFORE_DAYS * DAY_MS..clock.now_ms + 1;
        let judged = ev.judged(span.clone()).count();
        // A few games say a little.
        let known = |n: u32| f64::from(n) / (f64::from(n) + 10.0);
        for h in self.habits()?.habits {
            if h.status != HabitStatus::Fixed && h.priority() > 0.0 {
                out.push(Candidate {
                    id: format!("habit:{}", h.key),
                    cost: h.cost,
                    still: h.active_p,
                    why: format!("{}. {}", h.label, h.summary),
                });
            }
        }
        let rows = self.store.skills()?;
        let overall = self.overall(clock)?.glicko;
        for def in skills::SKILLS {
            // These have goals of their own.
            if def.group == SkillGroup::Endgames || matches!(def.id, "conversion" | "opening" | "time") {
                continue;
            }
            let row = model::skill_or_new(&rows, def.id, &overall, clock.now_ms);
            let id = format!("skill:{}", def.id);
            if row.impact_games >= 5 && row.impact > 0.005 {
                let why =
                    format!("{} cost you about {:.2} points a game.", capital(&program::goal_noun(&id)), row.impact);
                out.push(Candidate { id, cost: row.impact, still: known(row.impact_games), why });
            } else {
                // Nothing to go by: the first ideas first, and what the
                // player's puzzles say is weak.
                let tier = lessons::unit(def.id).map_or(4, |u| u.tier);
                let weak = row.n >= 10 && overall.rating - row.glicko.rating > 80.0;
                let why = if weak {
                    format!(
                        "Your {} rating is {:.0} below your overall one.",
                        def.name.to_lowercase(),
                        overall.rating - row.glicko.rating
                    )
                } else {
                    String::new()
                };
                out.push(Candidate {
                    id,
                    cost: 0.1 * model::priority(&row, &overall) / f64::from(tier),
                    still: 0.5,
                    why,
                });
            }
        }
        let m = ev.goal("winning", span.clone());
        let lost_points: f64 = ev
            .judged(span.clone())
            .filter_map(|g| Some((g.best_ep.filter(|e| *e >= WINNING)?, g.result.filter(|r| *r < 1.0)?)))
            .map(|(best, result)| best.min(0.95) - result)
            .sum();
        out.push(if m.of >= 5 && m.bad >= 2.0 {
            let losses: Vec<&GameFact> = ev.judged(span.clone()).filter(|g| g.result == Some(0.0)).collect();
            let recent = &losses[losses.len().saturating_sub(20)..];
            let thrown = recent.iter().filter(|g| g.best_ep.is_some_and(|e| e >= WINNING)).count();
            let why = if recent.len() >= 10 && thrown >= 3 {
                format!("You were winning in {thrown} of your last {} losses.", recent.len())
            } else {
                format!("You won {} of the {} games you were winning.", m.of - m.bad as u32, m.of)
            };
            Candidate { id: "winning".into(), cost: lost_points / judged.max(1) as f64, still: known(m.of), why }
        } else {
            Candidate { id: "winning".into(), cost: 0.001, still: 0.5, why: String::new() }
        });
        let m = ev.goal("saving", span.clone());
        if m.of >= 10 && m.rate() > 0.9 {
            // Most lost games stay lost. One in eight or so can be saved.
            let cost = (m.rate() - 0.88) * f64::from(m.of) / judged.max(1) as f64;
            let why = format!("You saved {} of the {} games you were losing.", m.of - m.bad as u32, m.of);
            out.push(Candidate { id: "saving".into(), cost, still: known(m.of), why });
        }
        for (id, words) in [
            ("endgames", "Endgames cost you about"),
            ("openings", "The opening costs you about"),
            ("clock", "Short of time you lose about"),
        ] {
            let m = ev.goal(id, span.clone());
            let each = m.bad / judged.max(1) as f64;
            if m.of >= 5 && each > 0.005 {
                let whose = if id == "endgames" { "in each game that gets there" } else { "a game" };
                out.push(Candidate {
                    id: id.into(),
                    cost: each,
                    still: known(m.of),
                    why: format!("{words} {:.2} points {whose}.", m.rate()),
                });
            } else if id != "clock" {
                out.push(Candidate { id: id.into(), cost: 0.001, still: 0.5, why: String::new() });
            }
        }
        Ok(out)
    }

    /// Whether the coach has seen enough games to choose by.
    fn knows_enough(ev: &Evidence, clock: Clock) -> bool {
        ev.judged(clock.now_ms - KNOWN_DAYS * DAY_MS..clock.now_ms + 1).count() >= KNOWN_GAMES
    }

    fn goal_of(&self, c: &Candidate, main: bool, week: u32, ev: &Evidence, clock: Clock) -> Result<Goal> {
        Ok(Goal {
            id: c.id.clone(),
            main,
            from_ms: clock.now_ms,
            week,
            why: c.why.clone(),
            before: ev.goal(&c.id, clock.now_ms - BEFORE_DAYS * DAY_MS..clock.now_ms),
            rating: self.goal_rating(&c.id)?,
            over: false,
            held: false,
            again: None,
            told: None,
        })
    }

    // ---------------------------------------------------------- making --

    /// What the player can ask for, the coach's pick first.
    pub fn plan_options(&mut self, clock: Clock) -> Result<PlanOptions> {
        let ev = self.evidence()?;
        let all = self.candidates(&ev, clock)?;
        let mut wants: Vec<(f64, WantView)> = WANTS
            .into_iter()
            .map(|want| {
                let best = all
                    .iter()
                    .filter(|c| want != Want::Event && program::serves(want, &c.id))
                    .max_by(|a, b| a.value().total_cmp(&b.value()));
                let why = best.map_or(String::new(), |c| c.why.clone());
                let value = best.filter(|c| !c.why.is_empty()).map_or(0.0, Candidate::value);
                (value, WantView { want, title: want_title(want).into(), why })
            })
            .collect();
        let informed = wants.iter().any(|w| w.0 > 0.0);
        if let Some(top) = (0..wants.len()).max_by(|a, b| wants[*a].0.total_cmp(&wants[*b].0)).filter(|_| informed) {
            let pick = wants.remove(top);
            wants.insert(0, pick);
        }
        Ok(PlanOptions { wants: wants.into_iter().map(|w| w.1).collect(), informed, minutes: self.budget_min()? })
    }

    /// The plan these answers make, with nothing kept yet.
    fn draft(&mut self, intake: &Intake, clock: Clock) -> Result<(Program, Option<Candidate>)> {
        let today = clock.local_day();
        let intake = intake.clone().tidy(today);
        let ev = self.evidence()?;
        let all = self.candidates(&ev, clock)?;
        let Some(Choice { main, side, instead }) = program::choose(&all, intake.want, &[]) else {
            return Err(Error::NotFound("a goal".into()));
        };
        let mut goals = vec![self.goal_of(&main, true, 1, &ev, clock)?];
        if let Some(s) = side.filter(|s| s.value() > 0.0) {
            goals.push(self.goal_of(&s, false, 1, &ev, clock)?);
        }
        let mut p = Program {
            row: ProgramRow {
                id: 0,
                created_ms: clock.now_ms,
                start_day: today,
                weeks: intake.weeks,
                status: "active".into(),
                intake: String::new(),
                goals: String::new(),
                baseline: String::new(),
                state: String::new(),
                end_day: None,
            },
            lost: ev.all_lost(clock.now_ms - BEFORE_DAYS * DAY_MS..clock.now_ms),
            state: State {
                marked: today,
                since: today,
                remind_from: today,
                check: !Self::knows_enough(&ev, clock),
                ..State::default()
            },
            weeks: Vec::new(),
            goals,
            intake,
        };
        // The last week ends where the event begins.
        let first = p.intake.event_day.map_or(today, |day| (day - 7 * i64::from(p.row.weeks)).min(today));
        self.open_week(&mut p, first, clock)?;
        Ok((p, instead))
    }

    /// The plan these answers make. Nothing is kept.
    pub fn preview_plan(&mut self, intake: &Intake, clock: Clock) -> Result<PlanPreview> {
        let (p, instead) = self.draft(intake, clock)?;
        let wanted = |c: &Candidate| WANTS.into_iter().find(|w| *w != Want::Event && program::serves(*w, &c.id));
        let instead = instead.and_then(|c| {
            let want = wanted(&c)?;
            Some(WantView { want, title: want_title(want).into(), why: c.why })
        });
        Ok(PlanPreview {
            goals: self.goal_views(&p, None)?,
            weeks: self.week_views(&p, clock)?,
            instead,
            check: p.state.check,
            wish: self.wish(p.intake.wish, clock)?,
            intake: p.intake,
        })
    }

    /// How big a wished-for rating is.
    fn wish(&self, wish: Option<u32>, clock: Clock) -> Result<String> {
        let (Some(wish), Some(now)) = (
            wish,
            self.strengths(clock)?.into_iter().filter(|s| s.needs == 0).max_by_key(|s| (s.rd.is_none(), s.games)),
        ) else {
            return Ok(String::new());
        };
        let points = f64::from(wish) - now.rating;
        Ok(if points < 25.0 {
            format!("You are at {:.0} already ({}).", now.rating, now.name)
        } else {
            let size = if points <= 60.0 {
                "a small step"
            } else if points <= 175.0 {
                "a real step"
            } else {
                "a long way"
            };
            let games = program::games_to_show(points);
            let games = if games >= 100 { games.div_ceil(50) * 50 } else { games.div_ceil(5) * 5 };
            format!(
                "From {:.0} ({}) that is {:.0} points, {size}. It takes about {games} rated games before a change that size can be told from luck.",
                now.rating, now.name, points
            )
        })
    }

    /// Starts a plan. One that was running stops.
    pub fn start_plan(&mut self, intake: &Intake, clock: Clock) -> Result<PlanView> {
        let (mut p, _) = self.draft(intake, clock)?;
        self.store.begin()?;
        let today = clock.local_day();
        let done = self
            .stop_running(clock)
            .and_then(|()| self.save(&mut p))
            .and_then(|()| self.set_budget_min(p.intake.minutes))
            .and_then(|()| {
                // Days off begin tomorrow, so that no plan rescues a streak.
                if p.intake.trains_on(today) { self.mark_day(&p, today) } else { Ok(()) }
            });
        match done {
            Ok(()) => self.store.commit()?,
            Err(e) => {
                self.store.rollback();
                return Err(e);
            }
        }
        self.current_plan(clock)?.ok_or_else(|| Error::NotFound("the plan".into()))
    }

    fn stop_running(&mut self, clock: Clock) -> Result<()> {
        for mut row in self.store.programs()?.into_iter().filter(|r| matches!(r.status.as_str(), "active" | "paused")) {
            row.status = "stopped".into();
            row.end_day = Some(clock.local_day());
            self.store.save_program(&row)?;
        }
        Ok(())
    }

    // ----------------------------------------------------------- weeks --

    /// The lesson for a week: the goals' own first, then the next on the
    /// path.
    fn week_lesson(&self, p: &Program, week: u32) -> Result<Option<String>> {
        let purpose = p.purpose(week);
        if !self.has_puzzles() || purpose == Purpose::Prove {
            return Ok(None);
        }
        if let Some(g) = p.main().filter(|g| g.again == Some(week)) {
            return Ok(program::goal_skills(&g.id).first().map(|s| s.to_string()));
        }
        let done = self.store.lessons()?;
        let open = |s: &str| lessons::unit(s).is_some() && !done.get(s).is_some_and(|l| lessons::is_complete(l.step));
        let goals = p.main().into_iter().chain(p.side()).flat_map(|g| program::goal_skills(&g.id));
        // Lessons the weeks before have already planned, when this looks ahead.
        let planned: Vec<String> = p
            .weeks
            .iter()
            .filter(|w| w.closed_ms.is_none())
            .flat_map(|w| tasks_of(w).unwrap_or_default())
            .filter(|t| t.kind == TaskKind::Lesson)
            .map(|t| t.key)
            .collect();
        let mut path: Vec<&lessons::Unit> = lessons::units().iter().collect();
        path.sort_by_key(|u| u.tier);
        let mut all = goals.chain(path.into_iter().map(|u| u.skill.as_str()));
        Ok(all.find(|s| open(s) && !planned.iter().any(|p| p == s)).map(String::from))
    }

    fn week_tasks(&self, p: &Program, week: u32, days: u32, lesson: Option<String>, clock: Clock) -> Result<Vec<Task>> {
        let shape = Shape {
            days,
            minutes: p.intake.minutes,
            level: self.level(clock)?,
            puzzles: self.has_puzzles(),
            lesson,
            endgames: p.main().is_some_and(|g| g.id == "endgames"),
            playouts: self.playouts(clock)?.iter().filter(|v| v.due || v.attempts == 0).count() as u32,
            playing: p.main().is_some_and(|g| program::by_playing(&g.id)),
            light: p.state.light,
            check: p.state.check && week == 1,
        };
        let mut tasks = program::tasks(p.purpose(week), &shape);
        // Which goals the positions are about, so that they are counted the
        // same way whatever becomes of the goals.
        // Only a few moves of the player's openings are ever due.
        let one = p.purpose(week) == Purpose::Learn && p.main().is_some_and(|g| g.id != "openings");
        let ids: Vec<&str> = p.main().into_iter().chain(p.side().filter(|_| !one)).map(|g| g.id.as_str()).collect();
        for t in tasks.iter_mut().filter(|t| t.kind == TaskKind::Goal) {
            t.key = ids.join(",");
        }
        Ok(tasks)
    }

    fn open_week(&self, p: &mut Program, first_day: i64, clock: Clock) -> Result<()> {
        let week = p.weeks.last().map_or(1, |w| w.week + 1);
        let purpose = p.purpose(week);
        let mut w = ProgramWeekRow {
            program: p.row.id,
            week,
            purpose: purpose.name().into(),
            first_day,
            days: p.intake.days,
            tasks: String::new(),
            done: None,
            trained: 0,
            kept: false,
            feel: None,
            closed_ms: None,
        };
        let lesson = self.week_lesson(p, week)?;
        let planned = p.planned(&w).max(1);
        w.tasks = serde_json::to_string(&self.week_tasks(p, week, planned, lesson, clock)?)?;
        p.weeks.push(w);
        Ok(())
    }

    /// How far each of a week's tasks is.
    fn week_progress(&self, p: &Program, w: &ProgramWeekRow, tasks: &[Task], clock: Clock) -> Result<Vec<u32>> {
        if let Some(done) = &w.done {
            return Ok(serde_json::from_str(done)?);
        }
        let (first, last) = p.span(w);
        let span = time_of(first, last, clock);
        // Whatever was tried counts: a miss teaches too.
        let mut tried = HashSet::new();
        let attempts: Vec<AttemptRow> = self
            .store
            .attempts_between(first, last)?
            .into_iter()
            .filter(|a| a.mode != "rush" && tried.insert(a.pid.clone()))
            .collect();
        let reviews = self.store.reviews_between(span.clone())?;
        // Not the cards of a habit: those serve a puzzle, which is counted.
        let cards = |f: &dyn Fn(&str) -> bool| {
            let fits = |k: &CardKind, s: &Option<String>| match k {
                CardKind::Mistake | CardKind::Puzzle => f(s.as_deref().unwrap_or_default()),
                CardKind::Opening => f("opening"),
                _ => false,
            };
            reviews.iter().filter(|(k, s)| fits(k, s)).count()
        };
        let games: Vec<GameFact> = self.store.game_facts()?.into_iter().filter(|g| g.own_moves >= GAME_MOVES).collect();
        let played = |alone: bool| {
            games.iter().filter(|g| span.contains(&g.at_ms) && (!alone || !g.bot || g.unaided == Some(true))).count()
        };
        let lessons = self.store.lessons()?;
        tasks
            .iter()
            .map(|t| {
                Ok(match t.kind {
                    TaskKind::Lesson => {
                        let again =
                            self.store.get_json::<i64>(&lesson_key(&t.key))?.is_some_and(|at| span.contains(&at));
                        usize::from(
                            again
                                || lessons
                                    .get(&t.key)
                                    .is_some_and(|l| lessons::is_complete(l.step) && span.contains(&l.updated_ms)),
                        )
                    }
                    TaskKind::Goal => {
                        let of: Vec<&str> = t.key.split(',').flat_map(program::goal_skills).collect();
                        let defs: Vec<&SkillDef> = of.iter().filter_map(|s| skills::skill(s)).collect();
                        let puzzles = attempts.iter().filter(|a| defs.iter().any(|s| s.trained_by(&a.themes))).count();
                        puzzles + cards(&|s| of.contains(&s))
                    }
                    TaskKind::Mixed => attempts.len() + cards(&|_| true),
                    TaskKind::Check => attempts.iter().filter(|a| a.mode == CHECK_MODE).count(),
                    TaskKind::Endgames => reviews.iter().filter(|(k, _)| *k == CardKind::Endgame).count(),
                    TaskKind::Playouts => reviews.iter().filter(|(k, _)| *k == CardKind::Playout).count(),
                    TaskKind::Games => played(false),
                    TaskKind::Alone => played(true),
                    TaskKind::Reviews => {
                        games.iter().filter(|g| g.reviewed_ms.is_some_and(|at| span.contains(&at))).count()
                    }
                } as u32)
            })
            .collect()
    }

    /// Brings the plan up to today: days off, weeks that are over, and a
    /// player who has been away.
    pub(super) fn settle_program(&mut self, clock: Clock) -> Result<()> {
        let today = clock.local_day();
        let Some(mut p) = self.active_program()? else { return Ok(()) };
        if p.state.marked >= today {
            return Ok(());
        }
        self.store.begin()?;
        match self.settle_program_to(&mut p, today, clock).and_then(|()| self.save(&mut p)) {
            Ok(()) => self.store.commit(),
            Err(e) => {
                self.store.rollback();
                Err(e)
            }
        }
    }

    fn settle_program_to(&mut self, p: &mut Program, today: i64, clock: Clock) -> Result<()> {
        for day in (p.state.marked + 1).max(p.row.start_day)..=today {
            self.mark_day(p, day)?;
        }
        p.state.marked = today;
        let trained = self.store.last_trained(today)?;
        if today - trained.map_or(p.state.since, |d| d.max(p.state.since)) > AWAY_DAYS {
            // Someone who only looks in, week after week, is told once.
            let news = p.state.easy.is_none() || trained.is_some_and(|d| d >= p.state.since);
            self.come_back(p, news, today, clock)?;
        }
        while let Some(w) = p.weeks.last().filter(|w| today > w.first_day + 6).cloned() {
            if w.closed_ms.is_none() {
                self.close_week(p, None, clock)?;
            }
            if w.week >= p.row.weeks {
                return self.finish(p, w.first_day + 6);
            }
            self.open_week(p, w.first_day + 7, clock)?;
        }
        Ok(())
    }

    /// A day off is marked on the day, so that later changes to the plan
    /// leave it alone.
    fn mark_day(&self, p: &Program, day: i64) -> Result<()> {
        let rest = !p.intake.trains_on(day);
        let row = self.store.daily(day)?;
        if row.rest != rest {
            self.store.save_daily(&DailyRow { rest, ..row })?;
        }
        Ok(())
    }

    /// Seven days or more without training: the week begins again today, and
    /// today is short and easy. An event does not wait.
    fn come_back(&mut self, p: &mut Program, news: bool, today: i64, clock: Clock) -> Result<()> {
        p.state.since = today;
        p.state.easy = Some(today);
        let mut text = back_words(p.intake.minutes);
        if p.intake.event_day.is_none() {
            let Some(w) = p.weeks.last_mut() else { return Ok(()) };
            if w.closed_ms.is_none() {
                w.first_day = today;
                text.push_str(&format!(" Week {} starts again today.", w.week));
            } else if w.week < p.row.weeks {
                self.open_week(p, today, clock)?;
            }
        }
        if news {
            self.note(p, "back", text, clock)?;
        }
        Ok(())
    }

    /// Ends the running week: what was done is kept, and the plan is fitted
    /// to how it went.
    fn close_week(&mut self, p: &mut Program, feel: Option<Feel>, clock: Clock) -> Result<()> {
        let Some(mut w) = p.weeks.last().cloned() else { return Ok(()) };
        let tasks = tasks_of(&w)?;
        let (first, last) = p.span(&w);
        let planned = p.planned(&w);
        w.done = Some(serde_json::to_string(&self.week_progress(p, &w, &tasks, clock)?)?);
        w.trained = self.store.days_trained(first, last)?;
        w.kept = program::kept(w.trained, planned);
        w.feel = feel.map(|f| format!("{f:?}"));
        w.closed_ms = Some(clock.now_ms);
        let (week, trained) = (w.week, w.trained);
        *p.weeks.last_mut().expect("a week") = w;
        if week < p.row.weeks {
            self.adapt(p, week, feel, trained, planned, clock)?;
        }
        Ok(())
    }

    fn adapt(
        &mut self,
        p: &mut Program,
        week: u32,
        feel: Option<Feel>,
        trained: u32,
        planned: u32,
        clock: Clock,
    ) -> Result<()> {
        match feel {
            Some(Feel::TooHard) if p.state.shift < 0.15 => {
                p.state.shift += FEEL_STEP;
                let step = program::MINUTES.into_iter().rev().find(|m| *m < p.intake.minutes);
                let shorter = step.filter(|_| trained < planned);
                if let Some(m) = shorter {
                    p.intake.minutes = m;
                    self.set_budget_min(m)?;
                }
                let less = shorter.map_or(String::new(), |m| format!(", and {m} minutes a day"));
                self.note(p, "easier", format!("A little easier this week{less}."), clock)?;
            }
            Some(Feel::TooEasy) if p.state.shift > -0.1 => {
                p.state.shift -= FEEL_STEP;
                self.note(p, "harder", "A little harder this week.".into(), clock)?;
            }
            _ => {}
        }
        let busy = planned > 0 && f64::from(trained) < program::BUSY * f64::from(planned);
        p.state.light = busy;
        p.state.busy = if busy { p.state.busy + 1 } else { 0 };
        if p.state.busy >= 2 && p.state.offer.is_none() {
            p.state.offer = self.smaller(p, clock)?;
        }
        if busy {
            let kept = p.main().map(|g| program::goal_noun(&g.id)).unwrap_or_default();
            self.note(
                p,
                "busy",
                format!("A busy week. The next one keeps the work on {kept} and leaves the extras out."),
                clock,
            )?;
        }
        self.review_goals(p, week, clock)
    }

    /// A plan of the size the last two weeks had: the days that were used,
    /// and a step fewer minutes.
    fn smaller(&self, p: &Program, clock: Clock) -> Result<Option<(u32, u32)>> {
        let recent = &p.weeks[p.weeks.len().saturating_sub(2)..];
        let most = recent.iter().map(|w| w.trained).max().unwrap_or(0).max(1);
        let wanted = p.intake.days.count_ones();
        let days = most.min(wanted.saturating_sub(1).max(1));
        let mut used = [0u32; 7];
        let today = clock.local_day();
        for day in today - 14..today {
            used[program::weekday(day) as usize] += self.store.days_trained(day, day)?;
        }
        let mut order: Vec<u32> = (0..7).filter(|d| p.intake.days & (1 << d) != 0).collect();
        order.sort_by_key(|d| std::cmp::Reverse(used[*d as usize]));
        let mask = order.into_iter().take(days as usize).fold(0, |m, d| m | (1 << d));
        let minutes = program::MINUTES.into_iter().rev().find(|m| *m < p.intake.minutes).unwrap_or(p.intake.minutes);
        Ok((mask != p.intake.days || minutes != p.intake.minutes).then_some((mask, minutes)))
    }

    /// Moves on from a goal that holds, tries another way with one that does
    /// not move, and takes a new one when the weeks go round again.
    fn review_goals(&mut self, p: &mut Program, week: u32, clock: Clock) -> Result<()> {
        let Some(main) = p.main().cloned() else { return Ok(()) };
        let ev = self.evidence()?;
        let since = ev.goal(&main.id, main.from_ms..i64::MAX);
        let kind = program::parse(&main.id).map(|(k, _)| k);
        let counts = kind.is_some_and(GoalKind::counted);
        let clear = since.of >= SETTLED && program::verdict(counts, &main.before, &since) == Verdict::Clear;
        let holds = match main.id.strip_prefix("habit:") {
            Some(key) => self.habits()?.habits.iter().any(|h| h.key == key && h.status == HabitStatus::Fixed),
            None => clear,
        };
        let round = p.purpose(week + 1) == Purpose::Learn;
        let prove = p.purpose(week + 1) == Purpose::Prove;
        if round || (holds && !prove) {
            let noun = capital(&program::goal_noun(&main.id));
            let next = self.next_goal(p, week + 1, holds, &ev, clock)?;
            let text = match next {
                Some(id) if holds => {
                    let next = mistakes::uncapital(&program::goal_title(&id));
                    format!("{noun}: {}. That holds. Next: {next}.", counted(&main.id, &since))
                }
                Some(id) if id != main.id => format!("Next: {}.", mistakes::uncapital(&program::goal_title(&id))),
                Some(_) => format!("{noun}: still the most to gain, so this goal stays."),
                None => return Ok(()),
            };
            self.note(p, if holds { "held" } else { "round" }, text, clock)?;
        } else if main.again.is_none()
            && !prove
            && week + 1 - main.week >= 2
            && since.of >= SETTLED
            && program::better(counts, &main.before, &since) < 0.5
        {
            p.state.shift = (p.state.shift + FEEL_STEP).min(0.15);
            if let Some(g) = p.goals.iter_mut().find(|g| g.main && !g.over) {
                g.again = Some(week + 1);
            }
            self.note(
                p,
                "again",
                "The drills are not carrying over to your games yet. Back to the idea, with easier positions.".into(),
                clock,
            )?;
        }
        Ok(())
    }

    /// Chooses the goals again. One that `holds` makes way, and the side
    /// goal moves up; otherwise the most costly are taken as they are now,
    /// which may be the same. The main goal's id, if there is one.
    fn next_goal(
        &mut self,
        p: &mut Program,
        week: u32,
        holds: bool,
        ev: &Evidence,
        clock: Clock,
    ) -> Result<Option<String>> {
        let all = self.candidates(ev, clock)?;
        if let Some(g) = p.goals.iter_mut().find(|g| g.main && !g.over) {
            g.held |= holds;
            g.over |= holds;
        }
        let mut done: Vec<String> = p.goals.iter().filter(|g| g.held).map(|g| g.id.clone()).collect();
        let want = p.intake.want;
        let up = p
            .side()
            .filter(|_| holds)
            .map(|g| g.id.clone())
            .or_else(|| program::choose(&all, want, &done).map(|c| c.main.id));
        let Some(up) = up else { return Ok(None) };
        done.push(up.clone());
        let side = program::choose(&all, want, &done).map(|c| c.main.id);
        for g in &mut p.goals {
            // One that was the main goal stays that in the report.
            g.main = g.id == up || (g.main && side.as_ref() != Some(&g.id));
            g.over = g.held || !(g.id == up || side.as_ref() == Some(&g.id));
        }
        for (id, main) in [(Some(&up), true), (side.as_ref(), false)] {
            if let Some(id) = id
                && !p.goals.iter().any(|g| g.id == *id)
                && let Some(c) = all.iter().find(|c| c.id == *id)
            {
                p.goals.push(self.goal_of(c, main, week, ev, clock)?);
            }
        }
        Ok(Some(up))
    }

    fn finish(&mut self, p: &mut Program, last_day: i64) -> Result<()> {
        p.row.status = "finished".into();
        p.row.end_day = Some(last_day);
        Ok(())
    }

    // ------------------------------------------------------------- today --

    /// What the plan asks of today, for the planner.
    pub(super) fn program_day(&self, clock: Clock) -> Result<Option<ProgramDay>> {
        let today = clock.local_day();
        let Some(p) = self.active_program()? else { return Ok(None) };
        let Some(w) = p.weeks.last() else { return Ok(None) };
        let tasks = tasks_of(w)?;
        let done = self.week_progress(&p, w, &tasks, clock)?;
        let left = |kind: TaskKind| {
            tasks.iter().zip(&done).find(|(t, _)| t.kind == kind).map_or(0, |(t, n)| t.target.saturating_sub(*n))
        };
        let purpose = purpose_of(&w.purpose);
        let (first, last) = p.span(w);
        let days_left = training_days(w.days, today, last).max(1);
        let games = left(TaskKind::Games).max(left(TaskKind::Alone));
        let easy = p.state.easy == Some(today);
        let lesson = tasks
            .iter()
            .zip(&done)
            .find(|(t, n)| t.kind == TaskKind::Lesson && **n < t.target)
            .map(|(t, _)| t.key.clone());
        // The goal is owed time while it has had less than its share so far.
        let goal = tasks.iter().zip(&done).find(|(t, _)| t.kind == TaskKind::Goal);
        let gone = f64::from(training_days(w.days, first, today)) / f64::from(p.planned(w).max(1));
        let owed = goal.is_some_and(|(t, n)| f64::from(*n) < f64::from(t.target) * gone.min(1.0));
        // Endgames keep a day ahead: one may not fit beside a lesson or a game.
        let ahead = gone + 1.0 / f64::from(p.planned(w).max(1));
        let behind = |kind| {
            tasks.iter().zip(&done).any(|(t, n)| t.kind == kind && f64::from(*n) < f64::from(t.target) * ahead.min(1.0))
        };
        let main = p.main().map(|g| g.id.clone()).unwrap_or_default();
        let side = p.side().map(|g| g.id.clone());
        let skills = |id: &str| program::goal_skills(id).into_iter().map(String::from).collect::<Vec<_>>();
        Ok(Some(ProgramDay {
            main: self.weakest(skills(&main), clock)?,
            side: match &side {
                Some(id) => self.weakest(skills(id), clock)?,
                None => None,
            },
            habits: [Some(&main), side.as_ref()].map(|id| Some(id?.strip_prefix("habit:")?.to_string())),
            owed,
            labelled: purpose.labelled(),
            share: program::shares(self.level(clock)?).goal,
            // A new idea has its day to itself.
            game: games > 0 && (lesson.is_none() || games >= days_left),
            game_now: games >= days_left,
            lesson: lesson.filter(|_| !easy),
            endgame: behind(TaskKind::Endgames),
            playout: behind(TaskKind::Playouts),
            endgames: main == "endgames",
            openings: main == "openings",
            playouts: program::by_playing(&main),
            // On the last days, one more of them than it takes.
            check: if days_left <= 1 + program::CHECK.div_ceil(p.intake.minutes.max(1)) {
                left(TaskKind::Check)
            } else {
                0
            },
            shift: p.state.shift,
            easy,
        }))
    }

    /// Of the skills of a goal, the one that costs most.
    fn weakest(&self, of: Vec<String>, clock: Clock) -> Result<Option<String>> {
        if of.len() < 2 {
            return Ok(of.into_iter().next());
        }
        let rows = self.store.skills()?;
        let overall = self.overall(clock)?.glicko;
        let ranked = model::ranked(&rows, &overall, clock.now_ms);
        Ok(ranked.into_iter().map(|(d, _, _)| d.id).find(|id| of.iter().any(|s| s == id)).map(String::from))
    }

    /// The training days a week of the plan that is running.
    pub(super) fn planned_days(&self) -> Result<Option<u32>> {
        Ok(self.active_program()?.map(|p| p.intake.days.count_ones()))
    }

    /// What this week still wants that a quest can ask for, and its lesson.
    pub(super) fn week_wants(&self, clock: Clock) -> Result<(Vec<QuestKind>, Option<String>)> {
        let Some(p) = self.active_program()? else { return Ok((Vec::new(), None)) };
        let Some(w) = p.weeks.last() else { return Ok((Vec::new(), None)) };
        let tasks = tasks_of(w)?;
        let done = self.week_progress(&p, w, &tasks, clock)?;
        let open: Vec<&Task> = tasks.iter().zip(&done).filter(|(t, n)| **n < t.target).map(|(t, _)| t).collect();
        let quest = |t: &&Task| match t.kind {
            TaskKind::Lesson => Some(QuestKind::Lesson),
            TaskKind::Endgames => Some(QuestKind::Endgame),
            TaskKind::Playouts => Some(QuestKind::Playout),
            TaskKind::Games | TaskKind::Alone => Some(QuestKind::Game),
            TaskKind::Reviews => Some(QuestKind::Review),
            _ => None,
        };
        Ok((
            open.iter().filter_map(quest).collect(),
            open.iter().find(|t| t.kind == TaskKind::Lesson).map(|t| t.key.clone()),
        ))
    }

    /// What today is, when the plan has something to say about it.
    pub(super) fn program_line(&self, clock: Clock) -> Result<Option<String>> {
        let today = clock.local_day();
        let Some(p) = self.active_program()? else { return Ok(None) };
        if p.state.easy == Some(today) {
            return Ok(Some(back_words(p.intake.minutes)));
        }
        if !self.store.daily(today)?.rest {
            return Ok(None);
        }
        const DAYS: [&str; 7] = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"];
        let next = (today + 1..today + 8).find(|d| p.intake.trains_on(*d)).unwrap_or(today + 1);
        let when = if next == today + 1 {
            "tomorrow".to_string()
        } else {
            format!("on {}", DAYS[program::weekday(next) as usize])
        };
        Ok(Some(format!("A day off. Your plan goes on {when}.")))
    }

    /// What the week is about, on a training day like any other.
    pub(super) fn week_line(&self) -> Result<Option<String>> {
        let Some(p) = self.active_program()? else { return Ok(None) };
        let (Some(g), Some(w)) = (p.main(), p.weeks.last()) else { return Ok(None) };
        let about = mistakes::uncapital(purpose_of(&w.purpose).about());
        Ok(Some(format!("{}. This week: {about}.", program::goal_title(&g.id))))
    }

    /// The one of the plan's first ten puzzles that the next puzzle of its
    /// closing check is to be like: its rating, and what it was about.
    pub(super) fn check_like(&self, clock: Clock) -> Result<Option<(i32, Vec<String>)>> {
        let Some(p) = self.active_program()? else { return Ok(None) };
        let first = p.weeks.last().map_or(p.row.start_day, |w| w.first_day);
        let done =
            self.store.attempts_between(first, clock.local_day())?.iter().filter(|a| a.mode == CHECK_MODE).count();
        Ok(self.first_ten(&p)?.into_iter().nth(done).map(|a| (a.rating, a.themes)))
    }

    fn first_ten(&self, p: &Program) -> Result<Vec<AttemptRow>> {
        let mut tried = HashSet::new();
        let all = self.store.attempts_between(p.row.start_day, p.row.end_day.unwrap_or(i64::MAX))?;
        let session = |a: &AttemptRow| a.mode == "session" && a.at_ms >= p.row.created_ms;
        Ok(all
            .into_iter()
            .filter(|a| session(a) && tried.insert(a.pid.clone()))
            .take(program::CHECK as usize)
            .collect())
    }

    // ------------------------------------------------------------- views --

    fn goal_views(&mut self, p: &Program, ev: Option<&Evidence>) -> Result<Vec<GoalView>> {
        Ok(p.goals
            .iter()
            .map(|g| {
                let since = ev.map(|e| e.goal(&g.id, g.from_ms..i64::MAX)).unwrap_or_default();
                let counts = program::parse(&g.id).is_some_and(|(k, _)| k.counted());
                GoalView {
                    id: g.id.clone(),
                    title: program::goal_title(&g.id),
                    main: g.main,
                    why: g.why.clone(),
                    before: counted(&g.id, &g.before),
                    since: counted(&g.id, &since),
                    verdict: program::verdict(counts, &g.before, &since),
                    over: g.over,
                }
            })
            .collect())
    }

    fn task_view(&self, t: &Task, purpose: Purpose, progress: u32) -> TaskView {
        let n = t.target;
        let about = |ids: &str| ids.split(',').map(program::goal_noun).collect::<Vec<_>>().join(" and ");
        let (title, detail) = match t.kind {
            TaskKind::Lesson => (
                format!("Lesson: {}", lessons::unit(&t.key).map_or("", |u| u.title.as_str())),
                "The card, two examples and practice".into(),
            ),
            TaskKind::Goal => (plural(n, "position", "positions"), format!("On {}", about(&t.key))),
            TaskKind::Mixed => {
                (plural(n, "mixed position", "mixed positions"), "Without being told what to look for".into())
            }
            TaskKind::Endgames => {
                (format!("Play out {}", plural(n, "endgame", "endgames")), "Against the best defence".into())
            }
            TaskKind::Playouts => (
                format!("Play out {}", plural(n, "position", "positions")),
                "From your own games, where they turned".into(),
            ),
            TaskKind::Games => {
                (format!("Play {}", plural(n, "game", "games")), "Here, or brought in from Chess.com or Lichess".into())
            }
            TaskKind::Alone => (
                format!("Play {} without help", plural(n, "game", "games")),
                if purpose == Purpose::Prove {
                    "This is where it shows".into()
                } else {
                    "So your coach sees how you play".into()
                },
            ),
            TaskKind::Reviews => (
                format!("Review {} to the end", if n == 1 { "a game".into() } else { plural(n, "game", "games") }),
                "Every key moment, and your mistakes tried again".into(),
            ),
            TaskKind::Check => ("The closing check".into(), "Ten puzzles like your first ten".into()),
        };
        TaskView {
            kind: t.kind,
            title,
            detail,
            key: t.key.clone(),
            target: n,
            progress: progress.min(n),
            done: progress >= n,
        }
    }

    fn week_view(&self, p: &Program, w: &ProgramWeekRow, begun: bool, clock: Clock) -> Result<WeekView> {
        let tasks = tasks_of(w)?;
        let done = if begun { self.week_progress(p, w, &tasks, clock)? } else { vec![0; tasks.len()] };
        let (first_day, last_day) = p.span(w);
        let purpose = purpose_of(&w.purpose);
        Ok(WeekView {
            week: w.week,
            purpose,
            title: purpose.name().into(),
            about: purpose.about().into(),
            first_day,
            last_day,
            planned: p.planned(w),
            trained: if w.closed_ms.is_some() {
                w.trained
            } else if begun {
                self.store.days_trained(first_day, last_day)?
            } else {
                0
            },
            tasks: tasks.iter().zip(done).map(|(t, n)| self.task_view(t, purpose, n)).collect(),
            begun,
            closed: w.closed_ms.is_some(),
        })
    }

    /// Every week: those begun as they are, the others as they look now.
    fn week_views(&self, p: &Program, clock: Clock) -> Result<Vec<WeekView>> {
        // A preview has not begun.
        let begun = p.row.id != 0;
        let mut out: Vec<WeekView> =
            p.weeks.iter().map(|w| self.week_view(p, w, begun, clock)).collect::<Result<_>>()?;
        let mut ahead = Program {
            row: p.row.clone(),
            intake: p.intake.clone(),
            goals: p.goals.clone(),
            lost: p.lost.clone(),
            state: p.state.clone(),
            weeks: p.weeks.clone(),
        };
        while let Some(last) = ahead.weeks.last().filter(|w| w.week < p.row.weeks).cloned() {
            // Only the week after a busy one is light.
            if last.closed_ms.is_none() {
                ahead.state.light = false;
            }
            self.open_week(&mut ahead, last.first_day + 7, clock)?;
            let w = ahead.weeks.last().expect("a week").clone();
            out.push(self.week_view(&ahead, &w, false, clock)?);
        }
        Ok(out)
    }

    /// The plan that is running or paused, or one that is finished and has
    /// something to say.
    pub fn current_plan(&mut self, clock: Clock) -> Result<Option<PlanView>> {
        self.settle_program(clock)?;
        let Some(row) = self.store.programs()?.into_iter().next().filter(|r| r.status != "stopped") else {
            return Ok(None);
        };
        let p = self.program(row)?;
        let today = clock.local_day();
        let ev = self.evidence()?;
        let status = match p.row.status.as_str() {
            "active" => PlanStatus::Active,
            "paused" => PlanStatus::Paused,
            _ => PlanStatus::Finished,
        };
        let news = if status == PlanStatus::Finished { self.plan_news(&p, &ev) } else { String::new() };
        if status == PlanStatus::Finished && news.is_empty() {
            return Ok(None);
        }
        let trains_today = p.intake.trains_on(today);
        let changes: Vec<PlanNote> = self
            .store
            .program_changes(p.row.id)?
            .into_iter()
            .map(|c| PlanNote { at_ms: c.at_ms, text: c.detail })
            .collect();
        let plays =
            p.active() && p.weeks.last().is_some_and(|w| matches!(p.purpose(w.week), Purpose::Apply | Purpose::Prove));
        let offer = p.state.offer.filter(|_| p.active()).map_or(String::new(), |(days, minutes)| {
            format!("{} of {minutes} minutes would fit better.", capital(&in_words(days.count_ones(), "day", "days")))
        });
        Ok(Some(PlanView {
            id: p.row.id,
            status,
            goals: self.goal_views(&p, Some(&ev))?,
            weeks: self.week_views(&p, clock)?,
            week: p.weeks.last().map_or(1, |w| w.week),
            trains_today,
            next_day: (today + 1..today + 8).find(|d| p.intake.trains_on(*d)).filter(|_| p.active()),
            check_due: p.active() && self.check_due(&p, today)?,
            offer,
            note: changes.first().filter(|c| c.at_ms > p.state.noted_ms).map_or(String::new(), |c| c.text.clone()),
            changes,
            focus: p.main().filter(|_| plays).map_or(String::new(), |g| program::focus(&g.id)),
            news,
            intake: p.intake,
        }))
    }

    /// The week can be looked back on from its last training day, once that
    /// day's work is done.
    fn check_due(&self, p: &Program, today: i64) -> Result<bool> {
        let Some(w) = p.weeks.last().filter(|w| w.closed_ms.is_none()) else { return Ok(false) };
        let (first, last) = p.span(w);
        let Some(end) = (first..=last).rev().find(|d| program::trains_on(w.days, *d)) else { return Ok(false) };
        Ok(today > end || (today == end && self.store.days_trained(today, today)? > 0))
    }

    /// Closes the week with the player's word on how it was.
    pub fn check_week(&mut self, feel: Feel, clock: Clock) -> Result<Option<WeekCheck>> {
        self.settle_program(clock)?;
        let today = clock.local_day();
        let Some(mut p) = self.active_program()? else { return Ok(None) };
        if !self.check_due(&p, today)? {
            return Ok(None);
        }
        let before = self.store.program_changes(p.row.id)?.len();
        let moved = self.what_moved(&p, clock)?;
        self.store.begin()?;
        let done = self.close_week(&mut p, Some(feel), clock).and_then(|()| {
            if p.weeks.last().is_some_and(|w| w.week >= p.row.weeks) {
                self.finish(&mut p, today)?;
            }
            self.save(&mut p)
        });
        match done {
            Ok(()) => self.store.commit()?,
            Err(e) => {
                self.store.rollback();
                return Err(e);
            }
        }
        let weeks = self.week_views(&p, clock)?;
        let now = p.weeks.len();
        let changes = self.store.program_changes(p.row.id)?;
        // The player is about to read them.
        p.state.noted_ms = clock.now_ms;
        self.save(&mut p)?;
        Ok(Some(WeekCheck {
            week: weeks[now - 1].clone(),
            moved,
            changes: changes[..changes.len() - before].iter().rev().map(|c| c.detail.clone()).collect(),
            next: weeks.get(now).cloned(),
        }))
    }

    /// One true thing about the week that got better, or what was done.
    fn what_moved(&mut self, p: &Program, clock: Clock) -> Result<String> {
        let Some(w) = p.weeks.last() else { return Ok(String::new()) };
        let (first, last) = p.span(w);
        let span = time_of(first, last, clock);
        let ev = self.evidence()?;
        for g in p.goals.iter().filter(|g| !g.over) {
            let now = ev.goal(&g.id, span.clone());
            let kind = program::parse(&g.id).map(|(k, _)| k);
            if kind.is_some_and(GoalKind::counted) && now.of >= 2 && g.before.of > 0 && now.rate() < g.before.rate() {
                let line = told(&g.id, &g.before, &now);
                return Ok(match kind {
                    Some(GoalKind::Habit) => {
                        format!("{}: {}", capital(&program::goal_noun(&g.id)), mistakes::uncapital(&line))
                    }
                    _ => line,
                });
            }
        }
        let was = self.store.skills_as_of(first - 1)?;
        let rows = self.store.skills()?;
        let gained = p
            .goals
            .iter()
            .filter(|g| !g.over)
            .flat_map(|g| program::goal_skills(&g.id))
            .chain([OVERALL])
            .filter_map(|s| Some((s, was.get(s)?.0, rows.get(s)?.glicko.rating)))
            .find(|(_, a, b)| b - a >= 10.0);
        if let Some((s, a, b)) = gained {
            let name = skills::skill(s).map_or("puzzle".into(), |s| s.name.to_lowercase());
            return Ok(format!("Your {name} rating went from {a:.0} to {b:.0}."));
        }
        let tasks = tasks_of(w)?;
        let done = self.week_progress(p, w, &tasks, clock)?;
        let n = tasks.iter().zip(&done).filter(|(t, n)| **n >= t.target).count() as u32;
        Ok(if n > 0 {
            format!("You did {n} of the {} things this week asked for.", tasks.len())
        } else {
            "The ground is laid. The rest shows in your games.".into()
        })
    }

    /// Changes the plan that is running, or paused.
    pub fn change_plan(&mut self, change: &PlanChange, clock: Clock) -> Result<Option<PlanView>> {
        self.settle_program(clock)?;
        let today = clock.local_day();
        let Some(row) = self.store.programs()?.into_iter().next() else { return Ok(None) };
        let mut p = self.program(row)?;
        let open = matches!(p.row.status.as_str(), "active" | "paused");
        let mut resize = None;
        match change {
            PlanChange::Days(days) if open => resize = Some((*days, p.intake.minutes)),
            PlanChange::Minutes(m) if open => resize = Some((p.intake.days, *m)),
            PlanChange::TakeOffer if open => resize = p.state.offer.take(),
            PlanChange::KeepAsIs => {
                p.state.offer = None;
                p.state.busy = 0;
            }
            PlanChange::When(cue, at) => {
                p.intake.cue.clone_from(cue);
                p.intake.remind_at = at.map(|m| m % 1440);
                p.state.remind_from = today;
            }
            PlanChange::Pause if p.active() => p.row.status = "paused".into(),
            PlanChange::Resume if p.row.status == "paused" => {
                p.row.status = "active".into();
                p.state.remind_from = today;
                // The time away is not held against anyone.
                if p.state.marked < today {
                    p.state.marked = today - 1;
                    self.come_back(&mut p, true, today, clock)?;
                }
            }
            PlanChange::Stop if open => {
                p.row.status = "stopped".into();
                p.row.end_day = Some(today);
            }
            PlanChange::Seen => {
                let ev = self.evidence()?;
                p.state.seen = true;
                for g in &mut p.goals {
                    let counts = program::parse(&g.id).is_some_and(|(k, _)| k.counted());
                    g.told = Some(program::verdict(counts, &g.before, &ev.goal(&g.id, g.from_ms..i64::MAX)));
                }
            }
            PlanChange::NoteSeen => p.state.noted_ms = clock.now_ms,
            _ => {}
        }
        if let Some((days, minutes)) = resize {
            let sized = Intake { days, minutes, ..p.intake.clone() }.tidy(today);
            p.intake.days = sized.days;
            p.intake.minutes = sized.minutes;
            p.state.offer = None;
            p.state.busy = 0;
            self.set_budget_min(sized.minutes)?;
            // The running week is measured by what is asked for now.
            if let Some(mut w) = p.weeks.last().filter(|w| w.closed_ms.is_none()).cloned() {
                w.days = sized.days;
                let lesson = tasks_of(&w)?.into_iter().find(|t| t.kind == TaskKind::Lesson).map(|t| t.key);
                w.tasks = serde_json::to_string(&self.week_tasks(&p, w.week, p.planned(&w).max(1), lesson, clock)?)?;
                *p.weeks.last_mut().expect("a week") = w;
            }
            // Today can become a training day, but not a day off: that
            // would be a way to rescue a streak.
            if p.active() && p.intake.trains_on(today) {
                self.mark_day(&p, today)?;
            }
        }
        self.save(&mut p)?;
        self.settle_program(clock)?;
        self.current_plan(clock)
    }

    // ------------------------------------------------------------ report --

    /// Something the report has to say that the player has not read.
    fn plan_news(&self, p: &Program, ev: &Evidence) -> String {
        if !p.state.seen {
            return "Your plan is done. Here is what it came to.".into();
        }
        for g in &p.goals {
            let since = ev.goal(&g.id, g.from_ms..i64::MAX);
            let counts = program::parse(&g.id).is_some_and(|(k, _)| k.counted());
            if g.told.is_some_and(|t| t < Verdict::Clear)
                && program::verdict(counts, &g.before, &since) == Verdict::Clear
            {
                return format!(
                    "Now clear: {}, {} since your plan began.",
                    program::goal_noun(&g.id),
                    counted(&g.id, &since)
                );
            }
        }
        String::new()
    }

    /// What a plan came to. It goes on counting the games played since.
    pub fn plan_report(&mut self, id: i64, clock: Clock) -> Result<PlanReport> {
        let row = self
            .store
            .programs()?
            .into_iter()
            .find(|r| r.id == id)
            .ok_or_else(|| Error::NotFound(format!("plan {id}")))?;
        let p = self.program(row)?;
        let ev = self.evidence()?;
        let first_day = p.row.start_day;
        let last_day = p.row.end_day.unwrap_or_else(|| clock.local_day());
        let span = time_of(first_day, last_day, clock);
        let line = |title: String, text: String, counts: bool, before: &Measure, since: &Measure| ReportLine {
            title,
            text,
            verdict: program::verdict(counts, before, since),
            more: program::needed(counts, before, since),
            rating: None,
        };
        let goals = p
            .goals
            .iter()
            .map(|g| {
                let since = ev.goal(&g.id, g.from_ms..i64::MAX);
                let counts = program::parse(&g.id).is_some_and(|(k, _)| k.counted());
                let now = self.goal_rating(&g.id)?;
                Ok(ReportLine {
                    rating: g.rating.zip(now),
                    ..line(program::goal_title(&g.id), told(&g.id, &g.before, &since), counts, &g.before, &since)
                })
            })
            .collect::<Result<_>>()?;
        let since = ev.all_lost(p.row.created_ms..i64::MAX);
        let lost = (p.lost.of >= 5 && since.of >= 5).then(|| {
            let text =
                format!("{:.2} points a game, over {} games (before: {:.2}).", since.rate(), since.of, p.lost.rate());
            line("Points lost to mistakes".into(), text, false, &p.lost, &since)
        });
        let days = self.store.daily_range(first_day, last_day)?;
        let of_plan: Vec<&GameFact> = ev.games.iter().filter(|g| g.own_moves >= GAME_MOVES).collect();
        let done: Vec<u32> = self
            .store
            .attempts_between(first_day, last_day)?
            .iter()
            .filter(|a| a.mode == CHECK_MODE)
            .map(|a| u32::from(a.success))
            .collect();
        let start = self.first_ten(&p)?;
        let check = (done.len() == program::CHECK as usize && start.len() == done.len())
            .then(|| (start.iter().filter(|a| a.success && a.hints == 0).count() as u32, done.iter().sum()));
        let lessons = self.store.lessons()?;
        let next = self.plan_options(clock)?;
        Ok(PlanReport {
            id,
            first_day,
            last_day,
            planned: p.weeks.iter().map(|w| p.planned(w)).sum(),
            trained: self.store.days_trained(first_day, last_day)?,
            minutes: (days.iter().map(|d| d.ms).sum::<i64>() / MINUTE_MS) as u32,
            puzzles: days.iter().map(|d| d.puzzles).sum(),
            games: of_plan.iter().filter(|g| span.contains(&g.at_ms)).count() as u32,
            reviews: of_plan.iter().filter(|g| g.reviewed_ms.is_some_and(|at| span.contains(&at))).count() as u32,
            lessons: lessons.values().filter(|l| lessons::is_complete(l.step) && span.contains(&l.updated_ms)).count()
                as u32,
            lost,
            goals,
            check,
            next: next.wants.into_iter().next().filter(|_| next.informed),
        })
    }

    /// The plans that were finished, the latest first.
    pub fn finished_plans(&self) -> Result<Vec<PastPlan>> {
        Ok(self
            .programs()?
            .iter()
            .filter(|p| p.row.status == "finished")
            .map(|p| PastPlan {
                id: p.row.id,
                first_day: p.row.start_day,
                last_day: p.row.end_day.unwrap_or(p.row.start_day),
                title: p.goals.first().map_or(String::new(), |g| program::goal_title(&g.id)),
            })
            .collect())
    }
}

/// To someone who was away for a while.
fn back_words(minutes: u32) -> String {
    format!("Good to see you. {} minutes to get back in.", if minutes < planner::EASY_MIN { "Five" } else { "Ten" })
}

/// "three days".
fn in_words(n: u32, one: &str, many: &str) -> String {
    const WORDS: [&str; 8] = ["no", "one", "two", "three", "four", "five", "six", "seven"];
    let word = WORDS.get(n as usize).map_or_else(|| n.to_string(), |w| w.to_string());
    format!("{word} {}", if n == 1 { one } else { many })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::coach::sessions::tests::{at, coach};

    /// Monday 8 December 2025: `at(2)`.
    const MONDAY: i64 = 2;
    /// Monday to Friday.
    const WORKDAYS: u32 = 0b1_1111;

    fn intake(want: Want, days: u32, minutes: u32, weeks: u32) -> Intake {
        Intake { want, days, minutes, weeks, event_day: None, cue: "After dinner".into(), remind_at: None, wish: None }
    }

    /// A game on day `n` with one chance to fork, missed or found, and an
    /// advantage in it that was won or not.
    fn game(n: i64, i: i64, found: bool, result: f64) -> GameDigest {
        let k = (n * 7 + i).unsigned_abs();
        // A pawn elsewhere each time, so no two games share a position.
        let row = ["P7", "1P6", "2P5", "3P4", "4P3", "5P2", "6P1", "7P"][(k % 8) as usize];
        let board = |king: &str| {
            let mut rows = [king, "8", "8", "3N4", "8", "8", "8", "4K3"];
            rows[if k % 16 < 8 { 6 } else { 5 }] = row;
            rows.join("/")
        };
        let mut m = Moment {
            ply: 21,
            fen: format!("{} w - - 1 2", board("r3k3")),
            prev_fen: Some(format!("{} b - - 0 1", board("r2k4"))),
            prev_move: Some("d8e8".into()),
            played: "e1e2".into(),
            best: "d5c7".into(),
            best_line: vec!["d5c7".into(), "e8d7".into(), "c7a8".into()],
            punish_line: vec!["a8a2".into()],
            ep_before: 0.55,
            ep_loss: 0.35,
            only_move_gap: 0.3,
            class: "blunder".into(),
            phase: "middlegame".into(),
            clock_ms: Some(240_000),
            think_ms: Some(8_000),
            kind: "mistake".into(),
            ..Moment::default()
        };
        if found {
            m = Moment {
                played: m.best.clone(),
                ep_loss: 0.0,
                class: "best".into(),
                kind: "found".into(),
                punish_line: Vec::new(),
                ..m
            };
        }
        GameDigest {
            id: format!("g{n}-{i}"),
            side: "white".into(),
            result: Some(result),
            played_ms: Some(at(n).now_ms),
            plies: 60,
            base_ms: Some(600_000),
            usual_think_ms: Some(9_000),
            moments: vec![m],
            moves: (0..22)
                .map(|i| MoveFact {
                    ply: 21 + 2 * i,
                    ep_before: if i == 9 { 0.9 } else { 0.55 },
                    phase: "middlegame".into(),
                    ..MoveFact::default()
                })
                .collect(),
            ..GameDigest::default()
        }
    }

    /// A player who misses forks: `n` games in the weeks before.
    fn misses_forks(name: &str, n: i64) -> Coach {
        let mut c = coach(name);
        for i in 0..n {
            c.ingest_game(&game(MONDAY - 1 - i, 0, i % 5 == 0, 1.0), at(MONDAY - 1)).unwrap();
        }
        c
    }

    fn train(c: &mut Coach, clock: Clock) {
        c.today(clock).unwrap();
        c.quests(clock).unwrap();
        let s = c.start_session(None, clock).unwrap();
        while let Some(d) = c.session_next(s.id, clock).unwrap() {
            if d.kind == DrillKind::Game {
                let g = GameDigest {
                    mode: Some("bot".into()),
                    unaided: Some(true),
                    ..game(clock.local_day(), 9, true, 1.0)
                };
                c.ingest_game(&GameDigest { played_ms: Some(clock.now_ms), ..g }, clock).unwrap();
                c.game_played(60, 600_000, clock).unwrap();
                continue;
            }
            c.record(&d.id, DrillResult { success: true, ms: 20_000, hints: 0 }, clock).unwrap();
        }
    }

    fn plan(c: &mut Coach, day: i64) -> PlanView {
        c.current_plan(at(day)).unwrap().expect("a plan")
    }

    fn week(v: &PlanView, n: u32) -> &WeekView {
        &v.weeks[n as usize - 1]
    }

    #[test]
    fn a_preview_says_it_all_and_keeps_nothing() {
        let mut c = misses_forks("preview", 24);
        let o = c.plan_options(at(MONDAY)).unwrap();
        assert!(o.informed && o.wants.len() == WANTS.len());
        assert_eq!(
            (o.wants[0].want, o.wants[0].why.as_str()),
            (Want::Tactics, "You miss forks. You missed 8 of your last 10 chances.")
        );

        let p = c.preview_plan(&intake(Want::Tactics, WORKDAYS, 10, 4), at(MONDAY)).unwrap();
        assert_eq!(
            (p.goals[0].id.as_str(), p.goals[0].title.as_str(), p.goals[0].before.as_str()),
            ("habit:missed:fork", "Find forks", "missed 19 of 24")
        );
        assert!(p.goals.len() == 2 && p.goals[0].main && !p.goals[1].main && p.goals[1].id != "skill:forks");
        assert_eq!(
            p.weeks.iter().map(|w| w.purpose).collect::<Vec<_>>(),
            [Purpose::Learn, Purpose::Drill, Purpose::Apply, Purpose::Prove]
        );
        assert!(!p.check, "24 games say enough");
        let w = &p.weeks[0];
        assert_eq!((w.planned, w.last_day - w.first_day), (5, 6));
        assert_eq!((w.tasks[0].kind, w.tasks[0].key.as_str()), (TaskKind::Lesson, "forks"));
        assert!(w.tasks.iter().any(|t| t.kind == TaskKind::Goal && t.detail == "On forks"), "{:?}", w.tasks);
        assert!(p.weeks.iter().all(|w| !w.begun && w.tasks.iter().all(|t| t.progress == 0 && !t.title.is_empty())));
        // Every week has another lesson, and the last has none.
        let lessons: Vec<&str> = p
            .weeks
            .iter()
            .filter_map(|w| Some(w.tasks.iter().find(|t| t.kind == TaskKind::Lesson)?.key.as_str()))
            .collect();
        assert!(lessons.len() == 3 && lessons.iter().collect::<HashSet<_>>().len() == 3, "{lessons:?}");
        assert!(c.store.programs().unwrap().is_empty() && c.current_plan(at(MONDAY)).unwrap().is_none());

        // Asked for something that costs much less: told so, and heard.
        let p = c.preview_plan(&intake(Want::Openings, WORKDAYS, 10, 4), at(MONDAY)).unwrap();
        assert_eq!(p.goals[0].id, "openings");
        assert_eq!(p.instead.unwrap().want, Want::Tactics);
    }

    #[test]
    fn a_player_nobody_knows_yet_gets_a_plan_too() {
        let mut c = coach("unknown");
        let o = c.plan_options(at(MONDAY)).unwrap();
        assert!(!o.informed && o.wants.iter().all(|w| w.why.is_empty()));
        for want in WANTS {
            for weeks in [2, 4, 8] {
                let event = Intake { event_day: Some(at(MONDAY).local_day() + 17), ..intake(want, 0b101, 20, weeks) };
                let p = c.preview_plan(&event, at(MONDAY)).unwrap();
                assert!(p.check && !p.goals.is_empty() && p.instead.is_none(), "{want:?}: {:?}", p.goals);
                assert!(want == Want::Event || program::serves(want, &p.goals[0].id), "{want:?}: {}", p.goals[0].id);
                if want == Want::Event {
                    // Ready the day before, in the weeks there are.
                    assert_eq!((p.weeks.len(), p.weeks[2].last_day), (3, at(MONDAY).local_day() + 16));
                    assert_eq!(
                        (p.weeks[0].first_day, p.weeks[0].last_day),
                        (at(MONDAY).local_day(), at(MONDAY).local_day() + 2)
                    );
                } else {
                    assert_eq!(p.weeks.len(), weeks as usize);
                }
                assert!(p.weeks.iter().all(|w| !w.tasks.is_empty()));
            }
        }
        let first = &c.preview_plan(&intake(Want::Tactics, WORKDAYS, 10, 4), at(MONDAY)).unwrap().weeks[0];
        assert!(
            first.tasks.iter().any(|t| t.kind == TaskKind::Alone),
            "a game without help shows what to work on: {:?}",
            first.tasks
        );
    }

    #[test]
    fn whoever_trains_on_their_days_does_what_the_weeks_ask_for() {
        let mut c = misses_forks("plan-month", 24);
        c.start_plan(&intake(Want::Tactics, WORKDAYS, 20, 4), at(MONDAY)).unwrap();
        for day in MONDAY..MONDAY + 28 {
            let clock = at(day);
            if program::trains_on(WORKDAYS, clock.local_day()) {
                if day == MONDAY + 1 {
                    assert_eq!(c.today(clock).unwrap().coach_line, "Find forks. This week: understand the idea.");
                }
                train(&mut c, clock);
            } else {
                assert!(c.quests(clock).unwrap().quests.is_empty(), "a day off asks for nothing");
                assert!(c.today(clock).unwrap().coach_line.starts_with("A day off."));
            }
            let v = plan(&mut c, day);
            assert_eq!(v.week, 1 + ((day - MONDAY) / 7) as u32);
            assert_eq!(v.check_due, (day - MONDAY) % 7 >= 4, "day {day}");
        }
        // The day the games were brought in was no training.
        assert_eq!(c.streak(at(MONDAY + 27)).unwrap().current, 20, "days off neither add nor break");
        let v = plan(&mut c, MONDAY + 28);
        assert_eq!(v.status, PlanStatus::Finished);
        assert!(v.weeks.iter().all(|w| w.closed && w.trained == 5));
        for w in &v.weeks {
            let open: Vec<&TaskView> = w.tasks.iter().filter(|t| !t.done && t.kind != TaskKind::Reviews).collect();
            assert!(open.is_empty(), "week {}: {open:?}", w.week);
        }
        assert_eq!(c.store.kept_weeks().unwrap().len(), 4);
        assert!(v.changes.is_empty(), "{:?}", v.changes);

        let r = c.plan_report(v.id, at(MONDAY + 28)).unwrap();
        assert_eq!((r.planned, r.trained, r.last_day), (20, 20, at(MONDAY + 27).local_day()));
        assert!(r.games >= 4 && r.lessons >= 3 && r.puzzles > 100 && r.minutes > 60, "{r:?}");
        assert_eq!(r.check, Some((10, 10)));
        assert_eq!(r.goals.len(), v.goals.len());
        assert!(r.goals[0].text.starts_with("You missed 0 of "), "{}", r.goals[0].text);
        assert!(!c.finished_plans().unwrap().is_empty());

        // Read once, it goes; what becomes clear later is news again.
        assert!(c.change_plan(&PlanChange::Seen, at(MONDAY + 28)).unwrap().is_none());
    }

    #[test]
    fn what_becomes_clear_after_the_plan_is_told_once() {
        let mut c = misses_forks("later", 24);
        c.start_plan(&intake(Want::Tactics, WORKDAYS, 10, 2), at(MONDAY)).unwrap();
        for day in MONDAY..MONDAY + 14 {
            if program::trains_on(WORKDAYS, at(day).local_day()) {
                train(&mut c, at(day));
            }
        }
        let end = MONDAY + 14;
        assert_eq!(plan(&mut c, end).goals[0].verdict, Verdict::Open);
        assert!(c.change_plan(&PlanChange::Seen, at(end)).unwrap().is_none());
        for i in 0..12 {
            c.ingest_game(&game(end, i, true, 1.0), at(end)).unwrap();
        }
        let v = plan(&mut c, end + 1);
        assert_eq!(
            (v.news.as_str(), v.goals[0].verdict),
            ("Now clear: forks, missed 0 of 12 since your plan began.", Verdict::Clear)
        );
        assert!(c.change_plan(&PlanChange::Seen, at(end + 1)).unwrap().is_none());
    }

    #[test]
    fn a_week_is_looked_back_on_and_changes_the_next() {
        let mut c = misses_forks("check", 24);
        c.start_plan(&intake(Want::Tactics, 0b1_0101, 10, 4), at(MONDAY)).unwrap();
        assert!(c.check_week(Feel::Right, at(MONDAY)).unwrap().is_none(), "it has only begun");
        for day in [0, 2] {
            train(&mut c, at(MONDAY + day));
        }
        assert!(!plan(&mut c, MONDAY + 4).check_due, "the day's session comes first");
        train(&mut c, at(MONDAY + 4));
        let check = c.check_week(Feel::TooHard, at(MONDAY + 4)).unwrap().unwrap();
        assert!(check.week.closed && check.week.trained == 3 && !check.moved.is_empty());
        assert_eq!(check.changes, ["A little easier this week."]);
        assert_eq!(check.next.as_ref().map(|w| (w.week, w.purpose)), Some((2, Purpose::Drill)));
        let day = c.program_day(at(MONDAY + 7)).unwrap().unwrap();
        assert!((day.shift - FEEL_STEP).abs() < 1e-9);
        let v = plan(&mut c, MONDAY + 7);
        assert_eq!((v.week, v.check_due, v.intake.minutes), (2, false, 10));

        // Too hard, and not every day managed: shorter as well.
        train(&mut c, at(MONDAY + 7));
        train(&mut c, at(MONDAY + 9));
        c.settle_program(at(MONDAY + 13)).unwrap();
        let check = c.check_week(Feel::TooHard, at(MONDAY + 13)).unwrap().unwrap();
        assert_eq!(check.changes, ["A little easier this week, and 5 minutes a day."]);
        assert_eq!(c.budget_min().unwrap(), 5);
        // Too easy makes it harder, not longer.
        for day in [14, 16, 18] {
            train(&mut c, at(MONDAY + day));
        }
        let check = c.check_week(Feel::TooEasy, at(MONDAY + 18)).unwrap().unwrap();
        assert_eq!(check.changes, ["A little harder this week."]);
        assert_eq!(c.budget_min().unwrap(), 5);
        // The last week's check ends the plan.
        for day in [21, 23, 25] {
            train(&mut c, at(MONDAY + day));
        }
        assert!(c.check_week(Feel::Right, at(MONDAY + 25)).unwrap().unwrap().next.is_none());
        assert_eq!(plan(&mut c, MONDAY + 25).status, PlanStatus::Finished);
    }

    #[test]
    fn busy_weeks_make_the_plan_smaller_never_the_backlog_bigger() {
        let mut c = misses_forks("busy", 24);
        c.start_plan(&intake(Want::Tactics, WORKDAYS, 20, 4), at(MONDAY)).unwrap();
        let ask = |v: &PlanView, n| week(v, n).tasks.iter().map(|t| t.target).sum::<u32>();
        let full = plan(&mut c, MONDAY);
        // Two days out of five, two weeks running.
        for day in [0, 3, 7, 10] {
            train(&mut c, at(MONDAY + day));
        }
        let v = plan(&mut c, MONDAY + 7);
        assert_eq!(v.changes.len(), 1, "{:?}", v.changes);
        assert_eq!(v.changes[0].text, "A busy week. The next one keeps the work on forks and leaves the extras out.");
        assert!(ask(&v, 2) < ask(&full, 2), "{} not under {}", ask(&v, 2), ask(&full, 2));
        assert!(week(&v, 2).tasks.iter().any(|t| t.kind == TaskKind::Goal), "the goal stays");
        assert_eq!(week(&v, 3).tasks, week(&full, 3).tasks, "only the next week is lighter");
        assert!(v.offer.is_empty());
        let v = plan(&mut c, MONDAY + 14);
        assert_eq!(v.offer, "Two days of 10 minutes would fit better.");
        let v = c.change_plan(&PlanChange::TakeOffer, at(MONDAY + 14)).unwrap().unwrap();
        assert_eq!((v.intake.days, v.intake.minutes, v.offer.as_str()), (0b0_1001, 10, ""), "the days that were used");
        assert_eq!((week(&v, 3).planned, c.budget_min().unwrap()), (2, 10));
        assert!(ask(&v, 3) < ask(&full, 3));
    }

    #[test]
    fn after_a_long_break_the_week_begins_again_and_is_told_once() {
        let mut c = misses_forks("away", 24);
        c.start_plan(&intake(Want::Tactics, 0x7F, 20, 4), at(MONDAY)).unwrap();
        train(&mut c, at(MONDAY));
        let back = MONDAY + 12;
        let v = plan(&mut c, back);
        assert_eq!((v.week, week(&v, 1).first_day), (1, at(back).local_day()));
        assert_eq!(
            v.changes.iter().map(|c| c.text.as_str()).collect::<Vec<_>>(),
            ["Good to see you. Ten minutes to get back in. Week 1 starts again today."]
        );
        assert_eq!(c.today(at(back)).unwrap().coach_line, "Good to see you. Ten minutes to get back in.");
        let s = c.start_session(None, at(back)).unwrap();
        assert!(
            s.budget_min == 10 && !s.blocks.iter().any(|b| matches!(b.kind, BlockKind::Lesson | BlockKind::Game)),
            "{:?}",
            s.blocks
        );
        // Looking in now and then without training says nothing more.
        for day in [back + 1, back + 9, back + 20] {
            assert_eq!(plan(&mut c, day).changes.len(), 1);
        }
        // Training again, then away again: told again.
        train(&mut c, at(back + 20));
        assert_eq!(plan(&mut c, back + 40).changes.len(), 2);
        // An event does not wait.
        let mut c = misses_forks("event", 24);
        let event = at(MONDAY).local_day() + 28;
        c.start_plan(&Intake { event_day: Some(event), ..intake(Want::Event, 0x7F, 10, 4) }, at(MONDAY)).unwrap();
        let v = plan(&mut c, MONDAY + 15);
        assert_eq!((v.week, week(&v, 4).last_day), (3, event - 1));
    }

    #[test]
    fn days_off_cannot_rescue_a_streak() {
        let mut c = misses_forks("days", 24);
        let rest = |c: &Coach, day| c.store.daily(at(day).local_day()).unwrap().rest;
        // Started on a Monday for the other days: today still counts.
        c.start_plan(&intake(Want::Tactics, 0b111_1110, 10, 4), at(MONDAY)).unwrap();
        assert!(!rest(&c, MONDAY));
        plan(&mut c, MONDAY + 7);
        assert!(rest(&c, MONDAY + 7) && !rest(&c, MONDAY + 6));
        // Tuesday taken off on a Tuesday counts from the next.
        c.change_plan(&PlanChange::Days(0b111_1101), at(MONDAY + 8)).unwrap();
        assert!(!rest(&c, MONDAY + 8));
        // Monday made a training day on a Monday does at once.
        c.change_plan(&PlanChange::Days(0b111_1110), at(MONDAY + 13)).unwrap();
        plan(&mut c, MONDAY + 14);
        assert!(rest(&c, MONDAY + 14));
        c.change_plan(&PlanChange::Days(0x7F), at(MONDAY + 14)).unwrap();
        assert!(!rest(&c, MONDAY + 14));
        // Paused, every day is as it was without a plan.
        c.change_plan(&PlanChange::Days(1), at(MONDAY + 14)).unwrap();
        let v = c.change_plan(&PlanChange::Pause, at(MONDAY + 14)).unwrap().unwrap();
        assert_eq!((v.status, v.next_day), (PlanStatus::Paused, None));
        plan(&mut c, MONDAY + 15);
        assert!(!rest(&c, MONDAY + 15) && c.program_day(at(MONDAY + 15)).unwrap().is_none());
        let v = c.change_plan(&PlanChange::Resume, at(MONDAY + 16)).unwrap().unwrap();
        assert_eq!((v.status, week(&v, v.week).first_day), (PlanStatus::Active, at(MONDAY + 16).local_day()));
        assert!(c.change_plan(&PlanChange::Stop, at(MONDAY + 16)).unwrap().is_none());
        assert!(c.program_day(at(MONDAY + 16)).unwrap().is_none());
    }

    #[test]
    fn reminders_come_on_plan_days_only_and_name_what_waits() {
        let mut c = misses_forks("reminders", 24);
        assert!(c.reminders(at(MONDAY)).unwrap().is_empty(), "no plan, no reminders");
        let monday = at(MONDAY).local_day();
        let wish = Intake { remind_at: Some(19 * 60 + 30), ..intake(Want::Tactics, 0b1_0101, 10, 4) };
        c.start_plan(&wish, at(MONDAY)).unwrap();
        let r = c.reminders(at(MONDAY)).unwrap();
        // Monday, Wednesday, Friday, then the next week: one a day, and no
        // more than may go by before they stop.
        assert_eq!(r.iter().map(|r| r.day - monday).collect::<Vec<_>>(), [0, 2, 4, 7, 9]);
        assert!(r.iter().all(|r| r.minute == 1170 && r.title == "After dinner: 10 minutes of chess"), "{r:?}");
        let said: HashSet<&str> = r.iter().map(|r| r.text.as_str()).collect();
        assert_eq!(said.len(), 5, "each says something else: {said:?}");
        for r in &r {
            assert!(r.text.len() <= 120 && r.text.ends_with(['.', '?']), "{}", r.text);
            let low = r.text.to_lowercase();
            assert!(
                !["streak", "miss out", "!", "behind", "lose", "forget to", "last chance"]
                    .iter()
                    .any(|w| low.contains(w)),
                "{}",
                r.text
            );
        }
        // An endgame that is due is named, and a position to play out.
        assert_eq!(c.to_play_out(at(MONDAY + 60).now_ms).unwrap(), (None, false));
        c.ingest_game(&playouts::tests::thrown_away("away", MONDAY - 1), at(MONDAY)).unwrap();
        for d in [
            c.endgame_drill("krk-centre", at(MONDAY)).unwrap(),
            c.playout_drill("playout:away:45", at(MONDAY)).unwrap(),
        ] {
            c.record(&d.id, DrillResult { success: true, ms: 200_000, hints: 0 }, at(MONDAY)).unwrap();
        }
        let title = crate::endgames::get("krk-centre").unwrap().title.clone();
        assert_eq!(c.to_play_out(at(MONDAY + 60).now_ms).unwrap(), (Some(title), true));
        // Once today's session is done, today's reminder is gone.
        train(&mut c, at(MONDAY));
        assert_eq!(c.reminders(at(MONDAY)).unwrap()[0].day, monday + 2);
        // Past the time of day it is too late for one.
        let late = Clock::new(at(MONDAY + 2).now_ms + 15 * 3_600_000, 0);
        assert_eq!(c.reminders(late).unwrap()[0].day, monday + 4);
        // Paused: none, and none is held against anyone afterwards.
        c.change_plan(&PlanChange::Pause, at(MONDAY + 2)).unwrap();
        assert!(c.reminders(at(MONDAY + 2)).unwrap().is_empty());
        c.change_plan(&PlanChange::Resume, at(MONDAY + 3)).unwrap();
        assert_eq!(c.reminders(at(MONDAY + 3)).unwrap().len(), 5);
    }

    #[test]
    fn five_reminders_that_went_by_are_the_last() {
        let mut c = misses_forks("stops", 24);
        let wish = Intake { remind_at: Some(12 * 60), cue: String::new(), ..intake(Want::Tactics, 127, 10, 8) };
        c.start_plan(&wish, at(MONDAY)).unwrap();
        for (day, left) in [(0, 5), (1, 4), (3, 2), (4, 1)] {
            let r = c.reminders(at(MONDAY + day)).unwrap();
            assert_eq!(r.len(), left, "day {day}");
            assert_eq!(r[0].title, "Today's session, 10 minutes");
        }
        assert!(c.reminders(at(MONDAY + 5)).unwrap().is_empty());
        let v = plan(&mut c, MONDAY + 5);
        assert!(v.intake.remind_at.is_none() && v.note.contains("have stopped"), "{:?} {}", v.intake.remind_at, v.note);
        // Said once.
        let v = c.change_plan(&PlanChange::NoteSeen, at(MONDAY + 5)).unwrap().unwrap();
        assert!(v.note.is_empty() && v.changes.iter().any(|n| n.text.contains("have stopped")));
        // Turned on again, they start from nothing.
        c.change_plan(&PlanChange::When(String::new(), Some(720)), at(MONDAY + 5)).unwrap();
        assert_eq!(c.reminders(at(MONDAY + 5)).unwrap().len(), 5);
    }

    #[test]
    fn every_goal_has_a_line_for_the_board() {
        let ids =
            mistakes::MOTIFS.iter().flat_map(|m| [format!("habit:missed:{}", m.id), format!("habit:allowed:{}", m.id)]);
        let skills = crate::skills::SKILLS.iter().map(|s| format!("skill:{}", s.id));
        let rest = ["winning", "saving", "clock", "endgames", "openings"].map(String::from);
        for id in ids.chain(skills).chain(rest).filter(|id| program::parse(id).is_some()) {
            let f = program::focus(&id);
            assert!(!f.is_empty() && f.len() <= 100 && f.ends_with(['.', '?']), "{id}: {f}");
        }
    }

    #[test]
    fn a_goal_that_holds_makes_way_for_the_next() {
        let mut c = misses_forks("holds", 24);
        let v = c.start_plan(&intake(Want::Tactics, WORKDAYS, 10, 4), at(MONDAY)).unwrap();
        let side = v.goals[1].id.clone();
        for day in 0..5 {
            train(&mut c, at(MONDAY + day));
            for i in 0..4 {
                c.ingest_game(&game(MONDAY + day, i, true, 1.0), at(MONDAY + day)).unwrap();
            }
        }
        let check = c.check_week(Feel::Right, at(MONDAY + 4)).unwrap().unwrap();
        assert!(check.changes[0].starts_with("Forks: missed 0 of 20. That holds. Next: "), "{:?}", check.changes);
        let v = plan(&mut c, MONDAY + 7);
        let main = v.goals.iter().find(|g| g.main && !g.over).unwrap();
        assert_eq!(main.id, side, "the side goal moves up");
        assert!(v.goals[0].over && v.goals.len() == 3 && v.goals[2].id != side);

        // One that does not move goes back to the idea, once.
        let mut c = misses_forks("stuck", 24);
        c.start_plan(&intake(Want::Tactics, WORKDAYS, 10, 4), at(MONDAY)).unwrap();
        for day in 0..14 {
            if program::trains_on(WORKDAYS, at(MONDAY + day).local_day()) {
                train(&mut c, at(MONDAY + day));
            }
            c.ingest_game(&game(MONDAY + day, 0, false, 1.0), at(MONDAY + day)).unwrap();
        }
        let v = plan(&mut c, MONDAY + 14);
        assert_eq!(v.changes.len(), 1, "{:?}", v.changes);
        assert!(v.changes[0].text.starts_with("The drills are not carrying over"), "{:?}", v.changes);
        assert_eq!(week(&v, 3).tasks[0].key, "forks", "its lesson again: {:?}", week(&v, 3).tasks);
        assert!(!week(&v, 3).tasks[0].done);
    }

    #[test]
    fn a_long_plan_goes_round_and_chooses_again() {
        let mut c = misses_forks("long", 24);
        let v = c.start_plan(&intake(Want::Tactics, WORKDAYS, 10, 8), at(MONDAY)).unwrap();
        let (main, side) = (v.goals[0].id.clone(), v.goals[1].id.clone());
        for day in 0..29 {
            if program::trains_on(WORKDAYS, at(MONDAY + day).local_day()) {
                train(&mut c, at(MONDAY + day));
            }
        }
        let v = plan(&mut c, MONDAY + 28);
        assert_eq!((v.week, week(&v, 5).purpose), (5, Purpose::Learn));
        // Forks were not seen in a game since, and still cost the most.
        assert!(v.goals[0].id == main && v.goals[0].main && !v.goals[0].over);
        assert_eq!(
            v.changes.iter().map(|c| c.text.as_str()).collect::<Vec<_>>(),
            ["Forks: still the most to gain, so this goal stays."]
        );
        assert!(v.goals.iter().filter(|g| !g.over).count() == 2 && v.goals.iter().any(|g| g.id == side));
    }

    #[test]
    fn a_wish_is_sized_honestly() {
        let mut c = misses_forks("wish", 0);
        for i in 0..12 {
            let g = GameDigest {
                own_rating: Some(1200),
                site: "lichess".into(),
                time_control: Some("600+0".into()),
                ..game(MONDAY - 1 - i, 0, true, 1.0)
            };
            c.ingest_game(&g, at(MONDAY)).unwrap();
        }
        let wish = |c: &Coach, r| c.wish(Some(r), at(MONDAY)).unwrap();
        let far = wish(&c, 1500);
        assert!(
            far.starts_with("From 1200 (") && far.contains("300 points, a long way. It takes about 10 rated games"),
            "{far}"
        );
        assert!(wish(&c, 1250).contains("a small step"), "{}", wish(&c, 1250));
        assert!(wish(&c, 1200).starts_with("You are at 1200 already"), "{}", wish(&c, 1200));
        assert_eq!(c.wish(None, at(MONDAY)).unwrap(), "");
    }
}
