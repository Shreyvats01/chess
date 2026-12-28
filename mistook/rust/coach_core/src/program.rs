//! The plan maker: a few weeks with one main goal and a side goal, weekly
//! targets and named days. In the app it is "your plan"; here it is a
//! program, because [`crate::planner::Plan`] already means one day's session.
//!
//! This module holds what can be worked out without the coach: what each
//! week is for and what it takes, which goal comes first, and what the
//! games say about it afterwards. `coach/program.rs` keeps it going.
//!
//! **What a plan can prove.** A goal is picked when it looks its worst, so
//! it tends to look better later even if nothing was learned. Two things
//! guard against saying so: what was counted before is weighed against the
//! player's usual rate, and a verdict asks for a high probability. The
//! numbers were set with `coach-tools simulate-program` (gate CE5).

use std::{collections::HashMap, sync::OnceLock};

use serde::{Deserialize, Serialize};

use crate::{
    lessons,
    mistakes::{self, habit},
    skills::{self, SkillGroup},
    util::{beta_cdf, normal_cdf},
};

/// What the player wants most.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum Want {
    WonGames,
    Blunders,
    Tactics,
    Endgames,
    Openings,
    /// To be ready on a day.
    Event,
}

pub const WANTS: [Want; 6] =
    [Want::WonGames, Want::Blunders, Want::Tactics, Want::Endgames, Want::Openings, Want::Event];

/// What the player answered.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Intake {
    pub want: Want,
    /// Training days: Monday is the lowest of seven bits.
    pub days: u32,
    pub minutes: u32,
    pub weeks: u32,
    /// The local day of the event.
    #[serde(default)]
    pub event_day: Option<i64>,
    /// What the session follows: "After dinner". Empty when not said.
    #[serde(default)]
    pub cue: String,
    /// The minute of the day to be reminded at.
    #[serde(default)]
    pub remind_at: Option<u32>,
    /// A rating to wish for.
    #[serde(default)]
    pub wish: Option<u32>,
}

pub const MINUTES: [u32; 4] = [5, 10, 20, 30];
const MAX_WEEKS: u32 = 8;

impl Intake {
    /// Whatever was answered, as something that can be planned.
    pub fn tidy(mut self, today: i64) -> Self {
        self.days &= 0x7F;
        if self.days == 0 {
            self.days = 0x7F;
        }
        self.minutes = self.minutes.clamp(MINUTES[0], 60);
        if self.want != Want::Event {
            self.event_day = None;
        }
        if let Some(day) = self.event_day {
            // The week of the event is the last one.
            self.weeks = u32::try_from((day - today).max(1)).unwrap_or(1).div_ceil(7);
        }
        self.weeks = self.weeks.clamp(1, MAX_WEEKS);
        self
    }

    pub fn trains_on(&self, day: i64) -> bool {
        trains_on(self.days, day)
    }
}

/// The day of the week: 0 for Monday.
pub fn weekday(day: i64) -> u32 {
    (day + 3).rem_euclid(7) as u32
}

pub fn trains_on(days: u32, day: i64) -> bool {
    days & (1 << weekday(day)) != 0
}

/// What a week is for.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum Purpose {
    /// Understand the idea.
    Learn,
    /// Do it reliably.
    Drill,
    /// Do it when nobody says that it is there.
    Apply,
    /// Do it in games. Nothing new.
    Prove,
}

impl Purpose {
    pub fn name(self) -> &'static str {
        ["Learn", "Drill", "Apply", "Prove"][self as usize]
    }

    pub fn about(self) -> &'static str {
        ["Understand the idea", "Do it reliably", "Do it when nobody says it is there", "Do it in your games"]
            [self as usize]
    }

    /// The idea is told: drills name what they are about.
    pub fn labelled(self) -> bool {
        matches!(self, Purpose::Learn | Purpose::Drill)
    }
}

/// What each week of a plan is for. From six weeks on it goes round twice,
/// the second time with a new main goal.
pub fn purposes(weeks: u32) -> Vec<Purpose> {
    use Purpose::{Apply, Drill, Learn, Prove};
    match weeks {
        0 | 1 => vec![Prove],
        2 => vec![Learn, Prove],
        3 => vec![Learn, Drill, Prove],
        4 => vec![Learn, Drill, Apply, Prove],
        5 => vec![Learn, Drill, Drill, Apply, Prove],
        n => [purposes(n.div_ceil(2)), purposes(n / 2)].concat(),
    }
}

// ------------------------------------------------------------- goals --

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum GoalKind {
    /// A habit to break: "habit:missed:fork".
    Habit,
    /// A skill that costs points: "skill:forks".
    Skill,
    /// Winning positions, won.
    Winning,
    /// Lost positions, saved.
    Saving,
    /// Points lost short of time.
    Clock,
    Endgames,
    Openings,
}

impl GoalKind {
    /// Whether it is counted in chances that went wrong, not in points.
    pub fn counted(self) -> bool {
        matches!(self, GoalKind::Habit | GoalKind::Winning | GoalKind::Saving)
    }

    fn tag(self) -> &'static str {
        ["habit", "skill", "winning", "saving", "clock", "endgames", "openings"][self as usize]
    }
}

/// The kind of a goal's id, and what comes after it.
pub fn parse(id: &str) -> Option<(GoalKind, &str)> {
    let (tag, rest) = id.split_once(':').unwrap_or((id, ""));
    let kind = [
        GoalKind::Habit,
        GoalKind::Skill,
        GoalKind::Winning,
        GoalKind::Saving,
        GoalKind::Clock,
        GoalKind::Endgames,
        GoalKind::Openings,
    ]
    .into_iter()
    .find(|k| k.tag() == tag)?;
    let known = match kind {
        GoalKind::Habit => habit::parse_key(rest).is_some(),
        GoalKind::Skill => skills::skill(rest).is_some(),
        _ => rest.is_empty(),
    };
    known.then_some((kind, rest))
}

const ENDGAMES: [&str; 4] = ["pawn_endgames", "rook_endgames", "minor_endgames", "queen_endgames"];

/// The skills that work towards a goal, the first one most.
pub fn goal_skills(id: &str) -> Vec<&'static str> {
    match parse(id) {
        Some((GoalKind::Habit, key)) => habit::parse_key(key).map(|(_, m)| vec![m.skill]).unwrap_or_default(),
        Some((GoalKind::Skill, s)) => skills::skill(s).map(|s| vec![s.id]).unwrap_or_default(),
        Some((GoalKind::Winning, _)) => vec!["conversion"],
        Some((GoalKind::Saving, _)) => vec!["defence"],
        Some((GoalKind::Clock, _)) => vec!["time"],
        Some((GoalKind::Endgames, _)) => ENDGAMES.to_vec(),
        Some((GoalKind::Openings, _)) => vec!["opening"],
        None => Vec::new(),
    }
}

/// Whether a goal is trained by playing positions out.
pub fn by_playing(id: &str) -> bool {
    matches!(parse(id), Some((GoalKind::Winning | GoalKind::Saving, _)))
}

#[derive(Debug, Deserialize)]
struct Texts {
    shares: Vec<Shares>,
    responds: HashMap<String, f64>,
    titles: HashMap<String, String>,
    focus: HashMap<String, String>,
}

/// How the week's time is shared out at a level. Reviews of what is due and
/// the openings take what they need from the rest.
#[derive(Debug, Clone, Copy, PartialEq, Deserialize)]
pub struct Shares {
    below: f64,
    pub games: f64,
    pub goal: f64,
    pub endgames: f64,
}

fn texts() -> &'static Texts {
    static ALL: OnceLock<Texts> = OnceLock::new();
    ALL.get_or_init(|| serde_json::from_str(include_str!("../data/program.json")).expect("program.json"))
}

/// The shares at a playing strength.
pub fn shares(level: f64) -> Shares {
    let all = &texts().shares;
    *all.iter().find(|s| level < s.below).unwrap_or(&all[all.len() - 1])
}

/// The goal in words: "Find forks".
pub fn goal_title(id: &str) -> String {
    if let Some(t) = texts().titles.get(id) {
        return t.clone();
    }
    match parse(id) {
        Some((GoalKind::Habit, key)) => {
            habit::parse_key(key).map_or(String::new(), |(_, m)| format!("Find {}", m.noun))
        }
        Some((GoalKind::Skill, s)) => {
            skills::skill(s).map_or(String::new(), |s| format!("Get better at {}", s.name.to_lowercase()))
        }
        _ => String::new(),
    }
}

/// The one thing to keep in mind during a game, in a sentence.
pub fn focus(id: &str) -> String {
    if let Some(t) = texts().focus.get(id) {
        return t.clone();
    }
    // The first question of the skill's lesson.
    goal_skills(id)
        .first()
        .and_then(|s| lessons::unit(s))
        .and_then(|u| u.checklist.first().cloned())
        .unwrap_or_default()
}

/// The same inside a sentence: "forks", "won games".
pub fn goal_noun(id: &str) -> String {
    match parse(id) {
        Some((GoalKind::Habit, key)) => habit::parse_key(key).map_or(String::new(), |(_, m)| m.noun.to_string()),
        Some((GoalKind::Skill, "blunder_check")) => "blunders".into(),
        Some((GoalKind::Skill, s)) => skills::skill(s).map_or(String::new(), |s| s.name.to_lowercase()),
        Some((GoalKind::Winning, _)) => "winning positions".into(),
        Some((GoalKind::Saving, _)) => "lost positions".into(),
        Some((GoalKind::Clock, _)) => "the clock".into(),
        Some((GoalKind::Endgames, _)) => "endgames".into(),
        Some((GoalKind::Openings, _)) => "openings".into(),
        None => String::new(),
    }
}

/// Whether a goal is what the player asked for.
pub fn serves(want: Want, id: &str) -> bool {
    let Some((kind, rest)) = parse(id) else { return false };
    let skill = goal_skills(id).first().copied().and_then(skills::skill);
    let group = skill.map(|s| s.group);
    match want {
        Want::WonGames => kind == GoalKind::Winning,
        Want::Blunders => match kind {
            GoalKind::Habit => rest.starts_with("allowed:") && group != Some(SkillGroup::Endgames),
            GoalKind::Skill => matches!(rest, "blunder_check" | "loose_pieces"),
            _ => false,
        },
        Want::Tactics => match kind {
            GoalKind::Habit => rest.starts_with("missed:") && group == Some(SkillGroup::Tactics),
            GoalKind::Skill => group == Some(SkillGroup::Tactics),
            _ => false,
        },
        Want::Endgames => kind == GoalKind::Endgames || group == Some(SkillGroup::Endgames),
        Want::Openings => kind == GoalKind::Openings,
        Want::Event => true,
    }
}

/// Something the plan could be about.
#[derive(Debug, Clone, PartialEq)]
pub struct Candidate {
    pub id: String,
    /// Expected points it costs a game.
    pub cost: f64,
    /// How likely it is that it still does.
    pub still: f64,
    /// The evidence, in a sentence. Empty when there is none yet.
    pub why: String,
}

impl Candidate {
    /// Points a game that working on it may save.
    pub fn value(&self) -> f64 {
        let kind = parse(&self.id).map_or("skill", |(k, _)| k.tag());
        self.cost * self.still * texts().responds.get(kind).copied().unwrap_or(0.5)
    }
}

/// What the player asked for counts this much more.
const ASKED: f64 = 2.0;

#[derive(Debug, Clone, PartialEq)]
pub struct Choice {
    pub main: Candidate,
    pub side: Option<Candidate>,
    /// Costs over twice as much as the main goal, and is not what the player
    /// asked for.
    pub instead: Option<Candidate>,
}

fn best<'a>(all: impl Iterator<Item = &'a Candidate>, want: Want) -> Option<&'a Candidate> {
    let worth = |c: &Candidate| c.value() * if want != Want::Event && serves(want, &c.id) { ASKED } else { 1.0 };
    all.max_by(|a, b| worth(a).total_cmp(&worth(b)))
}

/// Whether two goals are about the same thing.
fn alike(a: &str, b: &str) -> bool {
    let of_b = goal_skills(b);
    goal_skills(a).iter().any(|s| of_b.contains(s))
}

/// The main goal is what the player asked for, at its most costly. The side
/// goal is the best of the rest. `used` have had their turn.
pub fn choose(all: &[Candidate], want: Want, used: &[String]) -> Option<Choice> {
    let open = || all.iter().filter(|c| !used.iter().any(|u| alike(u, &c.id)));
    let asked = best(open().filter(|c| serves(want, &c.id)), want);
    let main = asked.or_else(|| best(open(), want))?;
    let rest = || open().filter(|c| !alike(&main.id, &c.id));
    let top = best(rest(), Want::Event);
    Some(Choice {
        main: main.clone(),
        side: best(rest(), want).cloned(),
        instead: top.filter(|t| !serves(want, &t.id) && t.value() > ASKED * main.value() && !t.why.is_empty()).cloned(),
    })
}

// ------------------------------------------------------------- weeks --

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum TaskKind {
    /// A lesson with its practice.
    Lesson,
    /// Positions about the goal.
    Goal,
    /// Positions of all kinds, that do not say which.
    Mixed,
    /// Endgames played out.
    Endgames,
    /// Positions from the player's games, played on from.
    Playouts,
    Games,
    /// Games without help.
    Alone,
    /// Games reviewed to the end.
    Reviews,
    /// Ten puzzles like the first ten.
    Check,
}

/// What a week asks for.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Task {
    pub kind: TaskKind,
    /// For a lesson, its skill.
    #[serde(default)]
    pub key: String,
    pub target: u32,
}

/// What a week's targets depend on, besides what the week is for.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct Shape {
    /// Training days, and minutes on each.
    pub days: u32,
    pub minutes: u32,
    /// Playing strength, roughly.
    pub level: f64,
    pub puzzles: bool,
    /// The lesson of the week, if there is one to do.
    pub lesson: Option<String>,
    /// The main goal is the endgame.
    pub endgames: bool,
    /// Positions from the player's games that wait to be played out, and
    /// whether the main goal is trained by that.
    pub playouts: u32,
    pub playing: bool,
    /// The last week was too busy: only what matters most.
    pub light: bool,
    /// The coach knows too few games to go by: a look at everything first.
    pub check: bool,
}

/// Puzzles of the check that closes a plan.
pub const CHECK: u32 = 10;
/// Minutes for a game and its review.
const GAME_MIN: f64 = 25.0;
const LESSON_MIN: f64 = 6.0;
const ENDGAME_MIN: f64 = 3.0;
const PLAYOUT_MIN: f64 = 4.0;
/// Sessions this long have room for a game. In shorter ones games are
/// played beside the plan, and one a week is all it asks for.
const GAME_SESSION: u32 = 20;

/// What a week asks for, the most valuable first.
pub fn tasks(purpose: Purpose, s: &Shape) -> Vec<Task> {
    let week = f64::from(s.days * s.minutes);
    let share = shares(s.level);
    let task = |kind, target: f64| Task { kind, key: String::new(), target: target.round().max(1.0) as u32 };
    let games = if s.minutes >= GAME_SESSION {
        (week * share.games / GAME_MIN).round().clamp(1.0, f64::from(s.days))
    } else {
        1.0
    };
    // A session holds one, and not every session does.
    let most = if s.endgames { s.days } else { s.days.div_ceil(2) };
    let endgames = |share: f64, most: u32| (week * share / ENDGAME_MIN).clamp(1.0, f64::from(most.max(1)));
    let beside = share.endgames * if s.endgames { 1.5 } else { 1.0 };
    let mut out = Vec::new();
    let lesson =
        s.lesson.as_ref().filter(|_| s.puzzles && purpose != Purpose::Prove && !(s.light && purpose != Purpose::Learn));
    out.extend(lesson.map(|key| Task { kind: TaskKind::Lesson, key: key.clone(), target: 1 }));
    // What a light week leaves out is not made up for.
    let mut goal = (week * share.goal - if lesson.is_some() || s.light { LESSON_MIN } else { 0.0 }).max(4.0);
    // Played out in the weeks that put things to use, and before that when
    // the goal is about it. They share the endgames' time, or the goal's.
    let played = match purpose {
        Purpose::Drill if s.playing => 0.3 * goal,
        Purpose::Apply if s.playing => 0.5 * goal,
        Purpose::Apply => 0.5 * week * beside,
        _ => 0.0,
    };
    let playouts = if s.light || s.playouts == 0 || played == 0.0 {
        0.0
    } else {
        (played / PLAYOUT_MIN)
            .round()
            .clamp(1.0, f64::from(s.playouts.min(if s.playing { most } else { s.days / 2 }).max(1)))
    };
    if playouts > 0.0 && s.playing {
        goal = (goal - playouts * PLAYOUT_MIN).max(4.0);
    }
    match purpose {
        Purpose::Learn | Purpose::Drill => {
            if s.puzzles {
                out.push(task(TaskKind::Goal, goal));
            }
            if !s.light && (purpose == Purpose::Drill || s.endgames || s.check) {
                out.push(task(
                    TaskKind::Endgames,
                    if s.check { endgames(beside, most).min(2.0) } else { endgames(beside, most) },
                ));
            }
            if playouts > 0.0 {
                out.push(task(TaskKind::Playouts, playouts));
            }
            out.push(if s.check { task(TaskKind::Alone, 1.0) } else { task(TaskKind::Games, games) });
            out.push(task(TaskKind::Reviews, if s.check { 1.0 } else { games }));
        }
        Purpose::Apply => {
            if s.puzzles {
                out.push(task(TaskKind::Mixed, (goal + week * 0.1).max(5.0)));
            }
            if playouts > 0.0 {
                out.push(task(TaskKind::Playouts, playouts));
            }
            if !s.light {
                let endgames = if playouts > 0.0 { endgames(0.5 * beside, s.days / 2) } else { endgames(beside, most) };
                out.push(task(TaskKind::Endgames, endgames));
            }
            out.push(task(TaskKind::Games, games));
            out.push(task(TaskKind::Reviews, games));
        }
        Purpose::Prove => {
            out.push(task(TaskKind::Alone, games));
            out.push(task(TaskKind::Reviews, games));
            if s.puzzles {
                out.push(task(TaskKind::Check, f64::from(CHECK)));
            }
        }
    }
    out
}

/// A week is kept with all its days, or all but one of three or more.
pub fn kept(trained: u32, planned: u32) -> bool {
    planned > 0 && trained >= if planned >= 3 { planned - 1 } else { planned }
}

/// Under this share of its days, a week was a busy one.
pub const BUSY: f64 = 0.6;

// ----------------------------------------------------------- verdicts --

/// What was counted about a goal in a stretch of games.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct Measure {
    /// Chances, or games.
    pub of: u32,
    /// How many went wrong, or the points they cost.
    pub bad: f64,
    /// For points, the sum of their squares.
    #[serde(default)]
    pub squares: f64,
    /// What is usual for this player, whatever the goal: few chances say
    /// little against it.
    #[serde(default)]
    pub usual: f64,
}

impl Measure {
    pub fn add(&mut self, bad: f64) {
        self.of += 1;
        self.bad += bad;
        self.squares += bad * bad;
    }

    /// As counted: a share, or points a game.
    pub fn rate(&self) -> f64 {
        if self.of == 0 { 0.0 } else { self.bad / f64::from(self.of) }
    }
}

/// How surely the games show a change.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
pub enum Verdict {
    /// Too little to tell, or no better.
    Open,
    Likely,
    Clear,
}

/// Chances the player's usual rate counts for, before; and what was
/// believed before, afterwards.
const WEIGHT_BEFORE: f64 = 12.0;
const WEIGHT_AFTER: f64 = 3.0;
/// The least probability for each verdict.
pub const CLEAR: f64 = 0.9;
pub const LIKELY: f64 = 0.75;
/// The fewest chances that say anything.
const FEWEST: u32 = 4;

/// The probability that things are better after than before.
pub fn better(counted: bool, before: &Measure, after: &Measure) -> f64 {
    let n = f64::from(before.of);
    // A bad stretch is drawn towards the usual. A good one is not: that
    // would make staying the same look like getting better.
    let usual = if before.of == 0 { before.usual } else { before.usual.min(before.rate()) };
    let was = (WEIGHT_BEFORE * usual + before.bad) / (WEIGHT_BEFORE + n);
    if counted {
        let (a0, b0) = (WEIGHT_BEFORE * usual + before.bad, WEIGHT_BEFORE * (1.0 - usual) + n - before.bad);
        let (a1, b1) = (WEIGHT_AFTER * was + after.bad, WEIGHT_AFTER * (1.0 - was) + f64::from(after.of) - after.bad);
        const STEPS: u32 = 200;
        let mut p = 0.0;
        let mut below = 0.0;
        for i in 1..=STEPS {
            let x = f64::from(i) / f64::from(STEPS);
            let up_to = beta_cdf(a0, b0, x);
            p += (up_to - below) * beta_cdf(a1, b1, x - 0.5 / f64::from(STEPS));
            below = up_to;
        }
        return p;
    }
    let m = f64::from(after.of);
    let now = (WEIGHT_AFTER * was + after.bad) / (WEIGHT_AFTER + m);
    // Points a game are many zeros and a few large losses: about as spread
    // as they are large, until the games say otherwise.
    let spread = |mean: f64, weight: f64, x: &Measure| {
        let games = f64::from(x.of) + weight;
        ((x.squares + 2.0 * mean * mean * weight) / games - mean * mean).max(1e-6) / games
    };
    normal_cdf((was - now) / (spread(was, WEIGHT_BEFORE, before) + spread(was, WEIGHT_AFTER, after)).sqrt())
}

pub fn verdict(counted: bool, before: &Measure, after: &Measure) -> Verdict {
    if after.of < FEWEST {
        return Verdict::Open;
    }
    match better(counted, before, after) {
        p if p >= CLEAR => Verdict::Clear,
        p if p >= LIKELY => Verdict::Likely,
        _ => Verdict::Open,
    }
}

/// How many more chances, going on like this, would make it clear. None
/// when it is, or when that is too far off to say.
pub fn needed(counted: bool, before: &Measure, after: &Measure) -> Option<u32> {
    const FAR: u32 = 60;
    if after.of == 0 || verdict(counted, before, after) == Verdict::Clear {
        return None;
    }
    let grown = |more: u32| {
        let k = f64::from(after.of + more) / f64::from(after.of);
        Measure { of: after.of + more, bad: after.bad * k, squares: after.squares * k, usual: after.usual }
    };
    (1..=FAR).find(|n| verdict(counted, before, &grown(*n)) == Verdict::Clear)
}

/// Rated games it takes before a change of `points` can be told from luck,
/// counted since it began. A rating from n even games is within 681/√n of
/// the truth 95 times in 100, and there are two to compare.
pub fn games_to_show(points: f64) -> u32 {
    (2.0 * (681.0 / points.max(1.0)).powi(2)).round() as u32
}

/// The habit's motif, for a goal that is one.
pub fn goal_habit(id: &str) -> Option<(habit::HabitKind, &'static mistakes::Motif)> {
    match parse(id)? {
        (GoalKind::Habit, key) => habit::parse_key(key),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::util::day_of;

    fn intake(want: Want) -> Intake {
        Intake {
            want,
            days: 0b010_1010,
            minutes: 15,
            weeks: 4,
            event_day: None,
            cue: String::new(),
            remind_at: None,
            wish: None,
        }
    }

    fn candidate(id: &str, cost: f64) -> Candidate {
        Candidate { id: id.into(), cost, still: 1.0, why: format!("{id} costs {cost}") }
    }

    #[test]
    fn days_of_the_week() {
        // 28 December 2026 is a Monday.
        let monday = day_of(2026, 12, 28);
        assert_eq!((0..7).map(|i| weekday(monday + i)).collect::<Vec<_>>(), [0, 1, 2, 3, 4, 5, 6]);
        assert_eq!(weekday(0), 3, "1 January 1970 was a Thursday");
        let i = intake(Want::Tactics);
        assert_eq!((0..7).filter(|d| i.trains_on(monday + d)).collect::<Vec<_>>(), [1, 3, 5]);
    }

    #[test]
    fn answers_are_made_to_fit() {
        let day = 20_000;
        let odd =
            Intake { days: 0, minutes: 500, weeks: 40, event_day: Some(day + 3), ..intake(Want::Tactics) }.tidy(day);
        assert_eq!((odd.days, odd.minutes, odd.weeks, odd.event_day), (0x7F, 60, 8, None));
        // An event sets the weeks, and falls in the last one.
        for (left, weeks) in [(-4, 1), (1, 1), (7, 1), (8, 2), (28, 4), (200, 8)] {
            let i = Intake { event_day: Some(day + left), ..intake(Want::Event) }.tidy(day);
            assert_eq!(i.weeks, weeks, "{left} days left");
        }
    }

    #[test]
    fn every_length_ends_in_games_and_starts_with_the_idea() {
        for weeks in 1..=8 {
            let p = purposes(weeks);
            assert_eq!(p.len(), weeks as usize);
            assert_eq!(p.last(), Some(&Purpose::Prove));
            assert!(weeks == 1 || p[0] == Purpose::Learn);
        }
        assert_eq!(purposes(8).iter().filter(|p| **p == Purpose::Learn).count(), 2);
    }

    #[test]
    fn every_goal_has_words_and_something_to_train() {
        let mut ids: Vec<String> = ["winning", "saving", "clock", "endgames", "openings"].map(String::from).to_vec();
        ids.extend(skills::SKILLS.iter().map(|s| format!("skill:{}", s.id)));
        for m in mistakes::MOTIFS {
            ids.push(format!("habit:missed:{}", m.id));
            if !m.allowed.is_empty() {
                ids.push(format!("habit:allowed:{}", m.id));
            }
        }
        for id in &ids {
            assert!(parse(id).is_some(), "{id}");
            assert!(!goal_title(id).is_empty() && !goal_noun(id).is_empty(), "{id}");
            assert!(!goal_skills(id).is_empty(), "{id}");
        }
        for known in texts().titles.keys() {
            assert!(ids.contains(known), "a title for {known}, which is no goal");
        }
        for bad in ["", "forks", "skill:", "skill:juggling", "habit:missed:nothing", "winning:more"] {
            assert!(parse(bad).is_none(), "{bad}");
        }
        for w in WANTS {
            assert!(ids.iter().any(|id| serves(w, id)), "{w:?}");
        }
    }

    #[test]
    fn the_player_is_heard_and_told_when_something_costs_more() {
        let all = [
            candidate("skill:forks", 0.2),
            candidate("habit:missed:fork", 0.25),
            candidate("endgames", 0.3),
            candidate("openings", 0.05),
        ];
        let c = choose(&all, Want::Tactics, &[]).unwrap();
        assert_eq!((c.main.id.as_str(), c.side.unwrap().id.as_str()), ("habit:missed:fork", "endgames"));
        assert!(c.instead.is_none(), "endgames cost more, but not twice as much");
        let c = choose(&all, Want::Openings, &[]).unwrap();
        assert_eq!((c.main.id.as_str(), c.instead.unwrap().id.as_str()), ("openings", "habit:missed:fork"));
        // Whoever has no wish gets what costs most.
        assert_eq!(choose(&all, Want::Event, &[]).unwrap().main.id, "habit:missed:fork");
        // A goal that had its turn, and all that is about the same, is over.
        let c = choose(&all, Want::Tactics, &["skill:forks".into()]).unwrap();
        assert_eq!(c.main.id, "endgames");
        assert!(choose(&[], Want::Tactics, &[]).is_none());
    }

    #[test]
    fn a_week_fits_the_time_it_is_given() {
        for days in 1..=7 {
            for minutes in MINUTES {
                for level in [500.0, 1000.0, 1500.0, 2200.0] {
                    for (p, (playouts, playing)) in
                        purposes(4).into_iter().flat_map(|p| [(0, false), (9, false), (9, true)].map(|o| (p, o)))
                    {
                        let s = Shape {
                            days,
                            minutes,
                            level,
                            puzzles: true,
                            lesson: Some("forks".into()),
                            playouts,
                            playing,
                            ..Shape::default()
                        };
                        let tasks = tasks(p, &s);
                        let games = minutes >= GAME_SESSION;
                        let takes: f64 = tasks
                            .iter()
                            .map(|t| {
                                f64::from(t.target)
                                    * match t.kind {
                                        TaskKind::Lesson => LESSON_MIN,
                                        TaskKind::Goal | TaskKind::Mixed | TaskKind::Check => 1.0,
                                        TaskKind::Endgames => ENDGAME_MIN,
                                        TaskKind::Playouts => PLAYOUT_MIN,
                                        TaskKind::Games | TaskKind::Alone if games => GAME_MIN,
                                        _ => 0.0,
                                    }
                            })
                            .sum();
                        let time = f64::from(days * minutes);
                        // Under an hour a week, the smallest of each is more.
                        assert!(
                            takes <= time.max(60.0) * 1.1,
                            "{days} days of {minutes} at {level}, {p:?}: {takes} minutes, {tasks:?}"
                        );
                        assert!(tasks.iter().all(|t| t.target > 0));
                    }
                }
            }
        }
        let s = Shape {
            days: 4,
            minutes: 20,
            level: 1150.0,
            puzzles: true,
            lesson: Some("forks".into()),
            ..Shape::default()
        };
        let light = tasks(Purpose::Drill, &Shape { light: true, ..s.clone() });
        assert!(light.iter().any(|t| t.kind == TaskKind::Goal), "the goal stays");
        assert!(light.len() < tasks(Purpose::Drill, &s).len());
        assert!(!tasks(Purpose::Prove, &s).iter().any(|t| t.kind == TaskKind::Lesson), "nothing new at the end");
    }

    #[test]
    fn positions_are_played_out_when_things_are_put_to_use() {
        let s = Shape { days: 4, minutes: 20, level: 1150.0, puzzles: true, playouts: 9, ..Shape::default() };
        let n = |p, s: &Shape, kind| tasks(p, s).iter().find(|t| t.kind == kind).map_or(0, |t| t.target);
        let weeks = |s: &Shape| purposes(4).into_iter().map(|p| n(p, s, TaskKind::Playouts)).collect::<Vec<_>>();
        assert_eq!(weeks(&s), [0, 0, 2, 0]);
        // Sooner, and in place of puzzles, when the goal is to win won games.
        let goal = Shape { playing: true, ..s.clone() };
        assert_eq!(weeks(&goal), [0, 2, 2, 0]);
        assert!(n(Purpose::Drill, &goal, TaskKind::Goal) < n(Purpose::Drill, &s, TaskKind::Goal));
        // Never more than there are, and none in a busy player's week.
        assert_eq!(weeks(&Shape { playouts: 1, ..goal.clone() }), [0, 1, 1, 0]);
        assert_eq!(weeks(&Shape { playouts: 0, ..goal.clone() }), [0, 0, 0, 0]);
        assert_eq!(weeks(&Shape { light: true, ..goal }), [0, 0, 0, 0]);
    }

    #[test]
    fn a_week_is_kept_with_one_day_to_spare() {
        assert!(kept(4, 5) && kept(2, 3) && kept(2, 2) && kept(1, 1) && kept(7, 5));
        assert!(!kept(3, 5) && !kept(1, 2) && !kept(0, 1) && !kept(0, 0));
    }

    fn share(bad: u32, of: u32, usual: f64) -> Measure {
        Measure { of, bad: f64::from(bad), squares: f64::from(bad), usual }
    }

    #[test]
    fn verdicts_ask_for_evidence() {
        let before = share(12, 20, 0.4);
        assert_eq!(verdict(true, &before, &share(0, 3, 0.0)), Verdict::Open, "three chances say little");
        assert_eq!(verdict(true, &before, &share(1, 14, 0.0)), Verdict::Clear);
        assert_eq!(verdict(true, &before, &share(6, 10, 0.0)), Verdict::Open);
        assert_eq!(verdict(true, &before, &share(9, 10, 0.0)), Verdict::Open);
        // Going on well makes it clear in time, and going on badly never.
        let so_far = share(1, 5, 0.0);
        let more = needed(true, &before, &so_far).expect("a way there");
        assert!((1..30).contains(&more), "{more}");
        assert_eq!(needed(true, &before, &share(6, 10, 0.0)), None);
        assert_eq!(needed(true, &before, &share(1, 14, 0.0)), None);
        // The worst of a few chances is not believed: the usual counts too.
        assert!(better(true, &share(4, 5, 0.3), &share(4, 12, 0.0)) < 0.8);
        // Better than usual before, and as good since: no change.
        assert!(better(true, &share(4, 40, 0.4), &share(4, 40, 0.0)) < 0.6);
    }

    #[test]
    fn points_are_compared_by_game() {
        let games = |per_game: &[f64], n: u32, usual: f64| {
            let mut m = Measure { usual, ..Measure::default() };
            for i in 0..n {
                m.add(per_game[i as usize % per_game.len()]);
            }
            m
        };
        let before = games(&[0.0, 0.5, 0.0, 0.7], 40, 0.3);
        assert!((before.rate() - 0.3).abs() < 1e-9);
        assert_eq!(verdict(false, &before, &games(&[0.0, 0.0, 0.0, 0.2], 30, 0.0)), Verdict::Clear);
        assert_eq!(verdict(false, &before, &games(&[0.0, 0.5, 0.0, 0.6], 30, 0.0)), Verdict::Open);
        assert!(better(false, &before, &games(&[0.5, 0.7], 30, 0.0)) < 0.1);
    }

    #[test]
    fn a_wish_takes_its_games() {
        assert_eq!(games_to_show(150.0), 41);
        assert!(games_to_show(50.0) > 350);
    }
}
