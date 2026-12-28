//! The daily planner: turns what the coach knows into a short session.
//!
//! A session is a list of blocks within the player's time budget:
//! warm-up, due reviews, a mistake from their own games, a focus block on
//! one skill (picked by Thompson sampling over the training priority), and
//! an interleaved mix. Inside the focus block a small bandit decides between
//! a lesson and plain practice, rewarded by rating gained per minute.
//! Endgames, positions from the player's games to play out and moves from
//! their openings take turns for a place beside the tactics, so none of them
//! waits long, and in a longer session every other day a game is the main
//! thing.
//! With a plan of some weeks ([`ProgramDay`]), the day is about its goals:
//! the main one until the week has had its share of it, the week's lesson,
//! and a game when one is due. In the weeks that ask to find things without
//! being told, the focus gives way to a mix that does not say.
//! Every block says why it is there, with the numbers behind it.

use std::collections::HashMap;

use serde::{Deserialize, Serialize};

use crate::{
    glicko::Glicko,
    lessons,
    model::{self, PUZZLE_RD},
    skills::{self, SkillDef},
    store::{ArmRow, LessonRow, SkillRow},
    util::Rng,
};

/// Expected score the planner aims for: hard enough to learn from, easy
/// enough to keep going.
pub const TARGET: f64 = 0.75;
pub const WARMUP_TARGET: f64 = 0.85;
pub const PLACEMENT_PUZZLES: u32 = 10;
/// Rough minutes per item, to fit a budget.
const MIN_PER_PUZZLE: f64 = 1.0;
const MIN_PER_REVIEW: f64 = 0.8;
const MIN_PER_LESSON: f64 = 6.0;
const MIN_PER_ENDGAME: f64 = 3.0;
const MIN_PER_PLAYOUT: f64 = 4.0;
/// A session this long has room for a game,
const GAME_BUDGET: f64 = 20.0;
/// which it gets when the last one was this many days ago.
const GAME_EVERY_DAYS: i64 = 2;
/// The session of the first day back after a long break, and how much
/// easier it is.
pub const EASY_MIN: u32 = 10;
const EASIER: f64 = 0.1;
/// How much more often the goals of a plan are the focus than what they
/// cost alone would make them.
const MAIN_WEIGHT: f64 = 2.0;
const SIDE_WEIGHT: f64 = 1.4;
/// Games to choose from: minutes on each clock, and what the game takes in
/// all (the bot is quick).
const GAMES: [(u32, f64); 2] = [(15, 20.0), (10, 13.0)];

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum BlockKind {
    Placement,
    Warmup,
    Review,
    OwnMistakes,
    Lesson,
    Focus,
    Mix,
    /// One habit from the mistake memory (see [`HabitStep`]).
    Habit,
    /// An endgame to play out on its own board ([`Block::item`]).
    Endgame,
    /// A position from one of the player's games to play on from
    /// ([`Block::item`]).
    Playout,
    /// Moves from the player's own openings.
    Opening,
    /// A game ([`Block::base_min`]). Any game played that day will do.
    Game,
    /// Puzzles like the first ones of the plan, to close it.
    Check,
}

impl BlockKind {
    /// Whether the block can be put off: it asks for more than a drill does.
    pub fn can_wait(self) -> bool {
        matches!(self, BlockKind::Endgame | BlockKind::Playout | BlockKind::Opening | BlockKind::Game)
    }
}

/// One drill of a habit block.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum HabitStep {
    /// A position from the player's own games.
    Own,
    /// What gave it away?
    Why,
    /// A new position with the same idea.
    Near,
    /// One with an idea that is easy to confuse with it.
    Other,
}

/// The habit chosen for today.
#[derive(Debug, Clone, PartialEq)]
pub struct HabitPick {
    /// "missed:fork"
    pub key: String,
    pub skill: String,
    /// "You miss forks"
    pub label: String,
    pub why: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Block {
    pub kind: BlockKind,
    pub skill: Option<String>,
    /// For a mix: the skills to interleave.
    pub mix: Vec<String>,
    pub count: u32,
    pub done: u32,
    pub solved: u32,
    pub ms: i64,
    pub target: f64,
    pub why: String,
    /// The skill's rating when the block started (bandit reward).
    pub rating_before: Option<f64>,
    /// For a habit: its key, and what each drill is.
    #[serde(default)]
    pub habit: Option<String>,
    #[serde(default)]
    pub steps: Vec<HabitStep>,
    /// For an endgame or a play-out: which one.
    #[serde(default)]
    pub item: Option<String>,
    /// For a game: the minutes on each clock.
    #[serde(default)]
    pub base_min: Option<u32>,
}

impl Block {
    fn new(kind: BlockKind, count: u32, target: f64, why: String) -> Self {
        Self {
            kind,
            skill: None,
            mix: Vec::new(),
            count,
            done: 0,
            solved: 0,
            ms: 0,
            target,
            why,
            rating_before: None,
            habit: None,
            steps: Vec::new(),
            item: None,
            base_min: None,
        }
    }

    /// Roughly how long the block takes.
    pub fn minutes(&self) -> f64 {
        let n = f64::from(self.count);
        match self.kind {
            BlockKind::Review | BlockKind::Opening => n * MIN_PER_REVIEW,
            BlockKind::Lesson => MIN_PER_LESSON,
            BlockKind::Endgame => n * MIN_PER_ENDGAME,
            BlockKind::Playout => n * MIN_PER_PLAYOUT,
            BlockKind::Game => GAMES.iter().find(|g| Some(g.0) == self.base_min).map_or(GAMES[1].1, |g| g.1),
            _ => n * MIN_PER_PUZZLE,
        }
    }

    pub fn finished(&self) -> bool {
        self.done >= self.count
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Plan {
    pub budget_min: u32,
    pub blocks: Vec<Block>,
    /// Rating offset from in-session adaptation.
    pub offset: f64,
    pub miss_run: u32,
    pub win_run: u32,
    /// Puzzle ids and card ids already served.
    pub served: Vec<String>,
    pub started_ms: i64,
    pub xp: i64,
    /// The focus skill and the activity chosen for it ("lesson"/"puzzles").
    pub focus: Option<String>,
    pub activity: Option<String>,
    /// Skills a plan of some weeks is about. Every other review and the
    /// first of the player's own mistakes are about them, if they can be.
    #[serde(default)]
    pub goals: Vec<String>,
}

impl Plan {
    fn new(budget_min: u32, now_ms: i64) -> Self {
        Self {
            budget_min,
            blocks: Vec::new(),
            offset: 0.0,
            miss_run: 0,
            win_run: 0,
            served: Vec::new(),
            started_ms: now_ms,
            xp: 0,
            focus: None,
            activity: None,
            goals: Vec::new(),
        }
    }

    pub fn total(&self) -> u32 {
        self.blocks.iter().map(|b| b.count).sum()
    }

    pub fn done(&self) -> u32 {
        self.blocks.iter().map(|b| b.done.min(b.count)).sum()
    }

    /// Roughly how long the session takes.
    pub fn minutes(&self) -> f64 {
        self.blocks.iter().map(Block::minutes).sum()
    }

    pub fn is_finished(&self) -> bool {
        self.blocks.iter().all(Block::finished)
    }

    pub fn current(&self) -> Option<usize> {
        self.blocks.iter().position(|b| !b.finished())
    }

    /// In-session difficulty: three misses in a row ease off, three quick
    /// clean solves push up.
    pub fn adapt(&mut self, success: bool, clean_and_quick: bool) {
        if success {
            self.miss_run = 0;
            self.win_run = if clean_and_quick { self.win_run + 1 } else { 0 };
        } else {
            self.win_run = 0;
            self.miss_run += 1;
        }
        if self.miss_run >= 3 {
            self.offset = (self.offset - 100.0).max(-400.0);
            self.miss_run = 0;
        }
        if self.win_run >= 3 {
            self.offset = (self.offset + 100.0).min(300.0);
            self.win_run = 0;
        }
    }
}

/// The endgame to play next: one that is due, or one not tried yet.
#[derive(Debug, Clone, PartialEq)]
pub struct EndgamePick {
    pub id: String,
    pub new: bool,
    /// Days it has waited: since it came due, or since the last endgame,
    /// whichever is less.
    pub wait: i64,
}

/// The position to play out next.
#[derive(Debug, Clone, PartialEq)]
pub struct PlayoutPick {
    /// "playout:<game>:<ply>"
    pub id: String,
    /// What it trains: "conversion" or "defence".
    pub skill: String,
    pub new: bool,
    /// As in [`EndgamePick::wait`].
    pub wait: i64,
    pub why: String,
}

/// What a plan of some weeks asks of today (see [`crate::program`]).
#[derive(Debug, Clone, Default, PartialEq)]
pub struct ProgramDay {
    /// The skill of the main goal, and of the side goal, that needs it most.
    pub main: Option<String>,
    pub side: Option<String>,
    /// Their habits, if that is what they are.
    pub habits: [Option<String>; 2],
    /// The main goal has had less than its share of the week.
    pub owed: bool,
    /// Drills say what they are about this week.
    pub labelled: bool,
    /// The share of the time that is the goal's.
    pub share: f64,
    /// The week's lesson, until it is done.
    pub lesson: Option<String>,
    /// The week still wants a game; and there are no more days than games.
    pub game: bool,
    pub game_now: bool,
    /// The week has had less than its share of endgames so far.
    pub endgame: bool,
    /// The same for positions to play out.
    pub playout: bool,
    /// The main goal is the endgames, the openings, or what is trained by
    /// playing positions out.
    pub endgames: bool,
    pub openings: bool,
    pub playouts: bool,
    /// Puzzles left of the closing check, when it is time for it.
    pub check: u32,
    /// Moves the success target, from what the player said of last week.
    pub shift: f64,
    /// The first day back after a long break.
    pub easy: bool,
}

impl ProgramDay {
    /// Whether a block on one habit has a place today: it says what it is
    /// about, and it does not go before a goal that is behind.
    pub fn wants_habit(&self) -> bool {
        self.labelled && !(self.owed && self.habits[0].is_none())
    }

    /// Whether the week has had less than its share of a kind of block that
    /// stands beside the tactics.
    fn wants(&self, kind: BlockKind) -> bool {
        match kind {
            BlockKind::Endgame => self.endgame,
            BlockKind::Playout => self.playout,
            _ => false,
        }
    }

    pub fn habit_weight(&self, key: &str) -> f64 {
        match &self.habits {
            [Some(h), _] if h == key => MAIN_WEIGHT,
            [Some(_), _] if self.owed => 0.0,
            [_, Some(h)] if h == key => SIDE_WEIGHT,
            _ => 1.0,
        }
    }

    fn skill_weight(&self, skill: &str) -> f64 {
        if self.main.as_deref() == Some(skill) {
            MAIN_WEIGHT
        } else if self.side.as_deref() == Some(skill) {
            SIDE_WEIGHT
        } else {
            1.0
        }
    }
}

/// Everything the planner looks at.
pub struct Inputs<'a> {
    pub budget_min: u32,
    pub now_ms: i64,
    pub overall: Glicko,
    pub skills: &'a HashMap<String, SkillRow>,
    /// Tactics due for review. The openings and endgames count for themselves.
    pub due_cards: u32,
    /// Moves from the player's openings that are due, and the days they have
    /// waited (as in [`EndgamePick::wait`]).
    pub due_lines: u32,
    pub lines_wait: i64,
    pub endgame: Option<EndgamePick>,
    pub playout: Option<PlayoutPick>,
    /// One of the three was practised yesterday.
    pub side_yesterday: bool,
    /// Days since the player's last game, None before the first.
    pub game_wait: Option<i64>,
    pub new_mistakes: u32,
    pub lessons: &'a HashMap<String, LessonRow>,
    pub arms: &'a HashMap<String, ArmRow>,
    pub has_puzzles: bool,
    pub placement_done: bool,
    pub games: u32,
    /// The habit most worth training, if there is one.
    pub habit: Option<HabitPick>,
    /// The skill to work on, when today's quests have named it already.
    pub focus: Option<String>,
    /// What the plan asks of today, if there is one.
    pub program: Option<ProgramDay>,
}

/// A block on one habit in about `minutes`: the player's own moment and what
/// gave it away, then new positions with the same idea and one that is easy
/// to confuse with it, then another of their own.
fn habit_block(h: &HabitPick, minutes: f64, has_puzzles: bool) -> Block {
    use HabitStep::{Near, Other, Own, Why};
    let steps: Vec<HabitStep> = match (has_puzzles, minutes) {
        (false, _) => vec![Own, Why, Own, Own],
        (true, m) if m >= 7.0 => vec![Own, Why, Near, Near, Other, Near, Own],
        (true, m) if m >= 5.0 => vec![Own, Why, Near, Other, Near],
        (true, _) => vec![Own, Why, Near],
    };
    let mut b = Block::new(BlockKind::Habit, steps.len() as u32, TARGET, h.why.clone());
    b.skill = Some(h.skill.clone());
    b.habit = Some(h.key.clone());
    b.steps = steps;
    b
}

/// A plan with one habit, for "Train" on the habit's card.
pub fn habit_plan(h: &HabitPick, has_puzzles: bool, now_ms: i64) -> Plan {
    Plan { blocks: vec![habit_block(h, 8.0, has_puzzles)], ..Plan::new(8, now_ms) }
}

/// The concept card, worked examples, then practice.
fn lesson_block(skill: &str, rating_before: f64, before: &str) -> Option<Block> {
    let unit = lessons::unit(skill)?;
    let why = format!("{before}{}: a short card, two examples, then practice.", unit.title);
    let mut b = Block::new(BlockKind::Lesson, 1 + lessons::EXAMPLES + lessons::PRACTICE, 0.8, why);
    b.skill = Some(skill.to_string());
    b.rating_before = Some(rating_before);
    Some(b)
}

/// A plan with one lesson. Used when the player opens a unit from the skill
/// path.
pub fn lesson_plan(skill: &str, rating_before: f64, now_ms: i64) -> Option<Plan> {
    Some(Plan { blocks: vec![lesson_block(skill, rating_before, "")?], ..Plan::new(5, now_ms) })
}

/// The rating to pitch a puzzle at for expected score `p`.
pub fn pitch(player: &Glicko, p: f64, offset: f64) -> f64 {
    (player.rating_for_expected(p, PUZZLE_RD) + offset).clamp(400.0, 3200.0)
}

pub struct Focus {
    pub skill: &'static SkillDef,
    pub row: SkillRow,
    pub why: String,
}

fn rating_words(row: &SkillRow) -> String {
    format!("{:.0} ± {:.0}", row.glicko.rating, row.glicko.rd)
}

/// Why a skill is the focus, in the coach's voice, with the numbers.
pub fn focus_reason(def: &SkillDef, row: &SkillRow, overall: &Glicko) -> String {
    let gap = overall.rating - row.glicko.rating;
    let name = def.name.to_lowercase();
    if row.impact_games >= 3 && row.impact >= 0.01 {
        let mut s = format!(
            "{} cost you about {:.2} points a game over your last {} analysed games",
            def.name, row.impact, row.impact_games
        );
        if gap > 50.0 {
            s.push_str(&format!(
                ", and your {name} rating ({:.0}) is {:.0} below your overall {:.0}.",
                row.glicko.rating, gap, overall.rating
            ));
        } else {
            s.push('.');
        }
        s
    } else if row.n == 0 {
        format!("You haven't trained {name} yet. A few puzzles will show where you stand.")
    } else if gap > 50.0 {
        format!("Your {name} rating ({}) is {gap:.0} below your overall {:.0}.", rating_words(row), overall.rating)
    } else {
        format!("{} ({}) is the skill with the most to gain right now.", def.name, rating_words(row))
    }
}

/// Picks the focus skill: one Thompson sample of each skill's priority.
pub fn choose_focus(inputs: &Inputs<'_>, rng: &mut Rng) -> Option<Focus> {
    // A goal that is a habit in training today has a block of its own.
    let day = inputs.program.as_ref();
    let own = |s: &str| inputs.habit.as_ref().is_some_and(|h| h.skill == s);
    let owed = day.filter(|d| d.owed).and_then(|d| d.main.as_deref()).filter(|s| !own(s));
    if let Some(def) = inputs.focus.as_deref().or(owed).and_then(skills::skill).filter(|s| s.has_drills()) {
        let row = model::skill_or_new(inputs.skills, def.id, &inputs.overall, inputs.now_ms);
        return Some(Focus { why: focus_reason(def, &row, &inputs.overall), skill: def, row });
    }
    let mut best: Option<(f64, &'static SkillDef, SkillRow)> = None;
    for def in skills::SKILLS.iter().filter(|s| s.has_drills()) {
        let row = model::skill_or_new(inputs.skills, def.id, &inputs.overall, inputs.now_ms);
        let mut p = model::sample_priority(&row, &inputs.overall, rng);
        // Without games yet, introduce unexplored skills in path order.
        if inputs.games == 0 && row.n < 5 {
            let tier = lessons::unit(def.id).map_or(4, |u| u.tier);
            p *= 1.0 / f64::from(tier);
        }
        if let Some(d) = day.filter(|_| !own(def.id)) {
            p *= d.skill_weight(def.id);
        }
        if best.as_ref().is_none_or(|(bp, _, _)| p > *bp) {
            best = Some((p, def, row));
        }
    }
    best.map(|(_, def, row)| Focus { why: focus_reason(def, &row, &inputs.overall), skill: def, row })
}

/// Chooses between a lesson and practice for the focus skill.
fn choose_activity(inputs: &Inputs<'_>, skill: &str, rng: &mut Rng) -> &'static str {
    let step = inputs.lessons.get(skill).map_or(0, |l| l.step);
    if lessons::is_complete(step) || lessons::unit(skill).is_none() {
        return "puzzles";
    }
    // One new idea at a time, and none in the weeks that put them to use.
    if inputs.program.as_ref().is_some_and(|d| d.lesson.is_some()) {
        return "puzzles";
    }
    if step == 0 {
        return "lesson"; // meet the idea before drilling it
    }
    let sample = |name: &str, rng: &mut Rng| {
        let a = inputs.arms.get(name).copied().unwrap_or_default();
        a.mean + (a.variance() / (a.n + 1.0)).sqrt() * rng.normal()
    };
    if sample("lesson", rng) > sample("puzzles", rng) { "lesson" } else { "puzzles" }
}

fn mix_skills(inputs: &Inputs<'_>, focus: Option<&str>) -> Vec<String> {
    model::ranked(inputs.skills, &inputs.overall, inputs.now_ms)
        .into_iter()
        .map(|(d, _, _)| d.id)
        .filter(|id| Some(*id) != focus)
        .take(3)
        .map(String::from)
        .collect()
}

/// What stands beside the tactics today: an endgame, a position to play out,
/// opening moves, or two of them. The one that has waited longest goes
/// first, so they take turns, and something new waits for what is due.
fn side_blocks(inputs: &Inputs<'_>, budget: f64, game: bool) -> Vec<Block> {
    let mut side = Vec::new();
    if let Some(e) = &inputs.endgame {
        let why = if e.new {
            "An ending worth knowing. You play it out against the best defence."
        } else {
            "This ending is due again. Playing it out now and then keeps the method."
        };
        let mut b = Block::new(BlockKind::Endgame, 1, TARGET, why.into());
        b.item = Some(e.id.clone());
        side.push((e.new, e.wait, b));
    }
    if let Some(o) = &inputs.playout {
        side.push((o.new, o.wait, playout_block(o, &o.why)));
    }
    if inputs.due_lines > 0 {
        let most = if budget < 10.0 {
            2
        } else if budget < 20.0 {
            3
        } else {
            5
        };
        let n = inputs.due_lines.min(most);
        let why = if n == 1 {
            "One move from your openings is due. It cost you points before.".to_string()
        } else {
            format!("{n} moves from your openings are due. Each cost you points before.")
        };
        side.push((false, inputs.lines_wait, Block::new(BlockKind::Opening, n, TARGET, why)));
    }
    // In a very short session any of them would be most of it. It gets that
    // on two days out of three at most, unless several are due, and still
    // none waits over three days.
    let several = side.iter().filter(|(new, _, _)| !new).count() > 1;
    let patience = match (budget < 10.0, inputs.side_yesterday) {
        (false, _) => 0,
        (true, true) if !several => 3,
        (true, _) => 2,
    };
    // What the plan is about does not wait.
    let day = inputs.program.as_ref();
    let goal = |b: &Block| {
        day.is_some_and(|d| match b.kind {
            BlockKind::Endgame => d.endgames,
            BlockKind::Playout => d.playouts,
            _ => d.openings,
        })
    };
    side.retain(|(_, wait, b)| *wait >= patience || goal(b));
    // Then comes what its week still wants, or has waited for long.
    let wanted = |wait: i64, new: bool, b: &Block| (!new && wait >= 3) || day.is_some_and(|d| d.wants(b.kind));
    side.sort_by_key(|(new, wait, b)| (!goal(b), day.is_some() && !wanted(*wait, *new, b), *new, -wait));
    side.truncate(if budget >= 15.0 && !game { 2 } else { 1 });
    side.into_iter().map(|(_, _, b)| b).collect()
}

fn playout_block(o: &PlayoutPick, why: &str) -> Block {
    let mut b = Block::new(BlockKind::Playout, 1, TARGET, why.into());
    b.item = Some(o.id.clone());
    b.skill = Some(o.skill.clone());
    b
}

/// The game of a longer session, the longest that fits `minutes`.
fn game_block(wait: Option<i64>, minutes: f64) -> Block {
    let (base, _) = GAMES.into_iter().find(|(_, takes)| *takes <= minutes).unwrap_or(GAMES[1]);
    let why = match wait {
        None => "A game shows what to work on. Play one, and your coach takes it from there.".to_string(),
        Some(d) => format!("Your last game was {d} days ago. What you practise only counts once it shows in a game."),
    };
    let mut b = Block::new(BlockKind::Game, 1, TARGET, why);
    b.base_min = Some(base);
    b
}

/// Builds today's plan.
pub fn plan(inputs: &Inputs<'_>, rng: &mut Rng) -> Plan {
    let mut p = Plan::new(inputs.budget_min, inputs.now_ms);
    if inputs.has_puzzles && !inputs.placement_done {
        p.blocks.push(Block::new(
            BlockKind::Placement,
            PLACEMENT_PUZZLES,
            0.5,
            "Ten puzzles of all kinds to find your level. They get harder or easier as you go.".into(),
        ));
        return p;
    }

    if let Some(day) = &inputs.program {
        program_session(&mut p, inputs, day, rng);
        return p;
    }

    let budget = f64::from(inputs.budget_min.max(3));
    let mut left = budget;
    let game = budget >= GAME_BUDGET && inputs.game_wait.is_none_or(|d| d >= GAME_EVERY_DAYS);
    let side = side_blocks(inputs, budget, game);
    // Under a quarter of an hour, something beside the tactics takes the
    // place of the warm-up and the separate mistakes.
    let beside = !side.is_empty();
    let tight = beside && budget < 15.0;
    // So do two positions to play out.
    let full = side.iter().map(Block::minutes).sum::<f64>() > budget * 0.45;
    if inputs.has_puzzles && budget >= 10.0 && !tight && !full && !game {
        p.blocks.push(warm_up());
        left -= p.blocks[0].minutes();
    }

    if inputs.due_cards > 0 {
        let share = if game { 0.25 } else { 0.35 };
        let fit = ((budget * share) / MIN_PER_REVIEW).floor().max(1.0) as u32;
        let b = review_block(inputs.due_cards.min(fit));
        left -= b.minutes();
        p.blocks.push(b);
    }

    for b in side {
        left -= b.minutes();
        p.blocks.push(b);
    }
    let game = game.then(|| game_block(inputs.game_wait, left));
    left -= game.as_ref().map_or(0.0, Block::minutes);
    if !((tight || game.is_some()) && left < 2.5) {
        practice(&mut p, inputs, left, beside || game.is_some(), rng);
    }
    // The game comes last, with everything practised fresh in mind.
    p.blocks.extend(game);
    p
}

/// A day of a plan. What the week asks of it comes first (the check, the
/// lesson, a game), then the goal has its share of the time, and what is
/// due and new fits around that.
fn program_session(p: &mut Plan, inputs: &Inputs<'_>, day: &ProgramDay, rng: &mut Rng) {
    /// The least a block on the goal takes.
    const LEAST: f64 = 3.0;
    let budget = f64::from(inputs.budget_min.max(3));
    let mut left = budget;
    p.goals = [&day.main, &day.side].into_iter().flatten().cloned().collect();

    if day.check > 0 && inputs.has_puzzles {
        let why = "Puzzles like the first ones of your plan, to see what has changed.".into();
        let b = Block::new(BlockKind::Check, day.check.min(budget as u32), TARGET, why);
        left -= b.minutes();
        p.blocks.push(b);
        if left < LEAST {
            return;
        }
    }
    let checked = !p.blocks.is_empty();
    let lesson = day.lesson.as_deref().filter(|_| inputs.has_puzzles && !checked).and_then(|s| {
        let row = model::skill_or_new(inputs.skills, s, &inputs.overall, inputs.now_ms);
        lesson_block(s, row.glicko.rating, "This week's lesson. ")
    });
    left -= lesson.as_ref().map_or(0.0, Block::minutes);
    // As every other day without a plan, or when there is no day to spare.
    let turn = inputs.game_wait.is_none_or(|d| d >= GAME_EVERY_DAYS) || (day.game_now && inputs.game_wait != Some(0));
    let game = (budget >= GAME_BUDGET && day.game && turn && left >= GAMES[1].1)
        .then(|| game_block(inputs.game_wait, left - LEAST));
    left -= game.as_ref().map_or(0.0, Block::minutes);

    let whole = !checked && lesson.is_none() && game.is_none();
    let mut side = if checked || (lesson.is_some() && budget < GAME_BUDGET) {
        Vec::new()
    } else {
        side_blocks(inputs, budget, !whole)
    };
    // Endgames keep to their share too, and still never wait for long.
    if !day.endgame && !day.endgames && inputs.endgame.as_ref().is_some_and(|e| e.new || e.wait < 3) {
        side.retain(|b| b.kind != BlockKind::Endgame);
    }
    if !day.playout && !day.playouts && inputs.playout.as_ref().is_some_and(|o| o.new || o.wait < 3) {
        side.retain(|b| b.kind != BlockKind::Playout);
    }
    // In a very short session it is one or the other.
    let instead = budget < 10.0 && !side.is_empty();
    let share = budget * if day.labelled { day.share } else { day.share + 0.1 };
    let goal = match (instead, whole) {
        (true, _) => 0.0,
        (_, true) => share.max(LEAST).ceil(),
        _ if left >= LEAST => LEAST,
        _ => 0.0,
    };

    let beside = side.first().filter(|b| !instead && (whole || day.wants(b.kind))).map_or(0.0, Block::minutes);
    let room = (left - goal - beside).min(budget * if instead { 0.35 } else { 0.3 });
    let reviews = inputs.due_cards.min((room / MIN_PER_REVIEW + 1e-6) as u32);
    let reviews = (reviews > 0).then(|| review_block(reviews));
    left -= reviews.as_ref().map_or(0.0, Block::minutes);
    side.retain(|b| {
        let fits = instead || left - b.minutes() >= goal;
        left -= if fits { b.minutes() } else { 0.0 };
        fits
    });
    if whole && inputs.has_puzzles && budget >= GAME_BUDGET && left - 2.0 >= goal {
        p.blocks.push(warm_up());
        left -= 2.0;
    }
    p.blocks.extend(reviews.into_iter().chain(lesson).chain(side));
    if !instead || left >= LEAST {
        let own =
            if instead { left as u32 } else { ((budget * 0.15) as u32).max(1).min((left - goal).max(0.0) as u32) };
        let own = inputs.new_mistakes.min(own);
        if own > 0 {
            p.blocks.push(own_block(own));
            left -= f64::from(own) * MIN_PER_PUZZLE;
        }
        if !day.labelled {
            if inputs.has_puzzles && left >= 1.0 {
                p.blocks.push(quiet_block(inputs, day, (left as u32).min(20)));
            }
        } else if left >= LEAST {
            if let Some(h) = &inputs.habit {
                let most = goal.max(left * 0.6);
                let b = habit_block(h, if left - most < 2.0 { left } else { most }, inputs.has_puzzles);
                left -= f64::from(b.count) * MIN_PER_PUZZLE;
                p.blocks.push(b);
            }
            if inputs.has_puzzles && (inputs.habit.is_none() || left >= LEAST) {
                // With the habit's own block the goal has had its share.
                let least = if inputs.habit.is_none() { goal.min(left) } else { LEAST };
                focus_and_mix(p, inputs, left, least, true, rng);
            } else if inputs.has_puzzles && left >= 2.0 {
                p.blocks.push(mix_block(mix_skills(inputs, day.main.as_deref()), left as u32));
            }
        }
    }
    p.blocks.extend(game);
    let shift = day.shift + if day.easy { EASIER } else { 0.0 };
    for b in p.blocks.iter_mut().filter(|b| b.kind != BlockKind::Check) {
        b.target = (b.target + shift).clamp(0.6, 0.92);
    }
}

fn warm_up() -> Block {
    Block::new(BlockKind::Warmup, 2, WARMUP_TARGET, "Two easier puzzles to warm up.".into())
}

fn review_block(n: u32) -> Block {
    let why = if n == 1 {
        "One position is due for review. Seeing it again just as you'd start to forget makes it stick.".to_string()
    } else {
        format!("{n} positions are due for review. Seeing them again just as you'd start to forget makes them stick.")
    };
    Block::new(BlockKind::Review, n, TARGET, why)
}

fn own_block(n: u32) -> Block {
    Block::new(BlockKind::OwnMistakes, n, TARGET, "From your own games: find the move you missed.".into())
}

/// Fills what is `left` of a session with the player's own mistakes, a
/// habit, the focus skill and a mix. `beside`: something else already has a
/// place in it, so there is no running over.
fn practice(p: &mut Plan, inputs: &Inputs<'_>, mut left: f64, beside: bool, rng: &mut Rng) {
    let budget = f64::from(inputs.budget_min.max(3));
    let tight = beside && budget < 15.0;
    // A habit starts with the player's own mistakes; a short session has no
    // time for both.
    if inputs.new_mistakes > 0 && (inputs.habit.is_none() || (budget >= 10.0 && !tight)) {
        let n = inputs.new_mistakes.min(((budget * 0.15) as u32).max(1));
        p.blocks.push(own_block(n));
        left -= f64::from(n) * MIN_PER_PUZZLE;
    }

    if let Some(h) = &inputs.habit
        && left >= 3.0
    {
        let b = habit_block(h, left * 0.6, inputs.has_puzzles);
        left -= f64::from(b.count) * MIN_PER_PUZZLE;
        p.blocks.push(b);
    }

    // A short session that has a habit to fix needs no second subject.
    if !inputs.has_puzzles || (inputs.habit.is_some() && left < 3.0) {
        return;
    }

    focus_and_mix(p, inputs, left, 3.0, beside, rng);
}

/// The focus skill for `least` minutes or more, with a lesson or without,
/// and a mix of others.
fn focus_and_mix(p: &mut Plan, inputs: &Inputs<'_>, mut left: f64, least: f64, beside: bool, rng: &mut Rng) {
    let budget = f64::from(inputs.budget_min.max(3));
    if let Some(focus) = choose_focus(inputs, rng) {
        // The way back in after a break brings nothing new.
        let easy = inputs.program.as_ref().is_some_and(|d| d.easy);
        let activity = if easy { "drill" } else { choose_activity(inputs, focus.skill.id, rng) };
        if beside && activity == "lesson" && budget - left + MIN_PER_LESSON > budget * 1.25 {
            // A new idea deserves its time: a few mixed puzzles today.
            let n = left.floor().max(2.0) as u32;
            p.blocks.push(mix_block(mix_skills(inputs, None), n));
            return;
        }
        p.focus = Some(focus.skill.id.to_string());
        // Next to a lesson of the plan's, there was nothing to choose.
        let planned = inputs.program.as_ref().is_some_and(|d| d.lesson.is_some());
        p.activity = (!planned).then(|| activity.to_string());
        let mut focus_minutes = (left * 0.6).max(least);
        if activity == "lesson" {
            let before = format!("{} New idea. ", focus.why);
            p.blocks.push(lesson_block(focus.skill.id, focus.row.glicko.rating, &before).expect("unit"));
            left -= MIN_PER_LESSON;
            focus_minutes -= MIN_PER_LESSON;
        }
        // Winning won games is trained by winning them.
        let played = inputs.playout.as_ref().filter(|o| {
            focus.skill.id == "conversion"
                && o.skill == "conversion"
                && !p.blocks.iter().any(|b| b.kind == BlockKind::Playout)
        });
        let n = (focus_minutes / MIN_PER_PUZZLE).round() as u32;
        if let Some(o) = played.filter(|_| left >= MIN_PER_PLAYOUT) {
            p.activity = None;
            left -= MIN_PER_PLAYOUT;
            p.blocks.push(playout_block(o, &focus.why));
        } else if n > 0 {
            let mut b = Block::new(BlockKind::Focus, n.min(15), TARGET, focus.why.clone());
            b.skill = Some(focus.skill.id.to_string());
            b.rating_before = Some(focus.row.glicko.rating);
            left -= f64::from(b.count) * MIN_PER_PUZZLE;
            p.blocks.push(b);
        }
    }

    let n = (left / MIN_PER_PUZZLE).floor() as u32;
    if n >= 2 {
        p.blocks.push(mix_block(mix_skills(inputs, p.focus.as_deref()), n.min(15)));
    }
}

/// A mix with the main goal in every other place, which does not say so.
fn quiet_block(inputs: &Inputs<'_>, day: &ProgramDay, n: u32) -> Block {
    let mut others: Vec<String> = day.side.iter().filter(|s| Some(*s) != day.main.as_ref()).cloned().collect();
    others.extend(mix_skills(inputs, day.main.as_deref()).into_iter().filter(|s| Some(s) != day.side.as_ref()));
    others.truncate(3);
    let mix = match &day.main {
        Some(main) => others.iter().flat_map(|o| [main.clone(), o.clone()]).collect(),
        None => others,
    };
    let why = "All kinds of ideas, and nobody says which. In a game nobody does either.".into();
    Block { mix, ..Block::new(BlockKind::Mix, n, TARGET, why) }
}

fn mix_block(mix: Vec<String>, n: u32) -> Block {
    let names: Vec<String> = mix.iter().filter_map(|id| skills::skill(id).map(|s| s.name.to_lowercase())).collect();
    let why = format!("A mix of {}: telling which idea fits is a skill of its own.", names.join(", "));
    Block { mix, ..Block::new(BlockKind::Mix, n, TARGET, why) }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn inputs<'a>(
        skills: &'a HashMap<String, SkillRow>,
        lessons: &'a HashMap<String, LessonRow>,
        arms: &'a HashMap<String, ArmRow>,
    ) -> Inputs<'a> {
        Inputs {
            budget_min: 10,
            now_ms: 0,
            overall: Glicko::new(1500.0, 80.0),
            skills,
            due_cards: 4,
            due_lines: 0,
            lines_wait: 0,
            endgame: None,
            playout: None,
            side_yesterday: false,
            game_wait: Some(0),
            new_mistakes: 2,
            lessons,
            arms,
            has_puzzles: true,
            placement_done: true,
            games: 10,
            habit: None,
            focus: None,
            program: None,
        }
    }

    #[test]
    fn new_players_start_with_placement() {
        let (s, l, a) = (HashMap::new(), HashMap::new(), HashMap::new());
        let mut i = inputs(&s, &l, &a);
        i.placement_done = false;
        let p = plan(&i, &mut Rng::new(1));
        assert_eq!(p.blocks.len(), 1);
        assert_eq!(p.blocks[0].kind, BlockKind::Placement);
    }

    #[test]
    fn plans_fit_the_budget_and_explain_themselves() {
        let mut s = HashMap::new();
        let mut forks = SkillRow::new("forks", Glicko::new(1250.0, 70.0), 0);
        forks.impact = 0.3;
        forks.impact_games = 12;
        forks.n = 40;
        s.insert("forks".to_string(), forks);
        let mut l = HashMap::new();
        l.insert("forks".to_string(), LessonRow { step: 3, stars: 3, updated_ms: 0 });
        let a = HashMap::new();
        let i = inputs(&s, &l, &a);
        let mut focus_forks = 0;
        for seed in 0..50 {
            let p = plan(&i, &mut Rng::new(seed));
            let kinds: Vec<_> = p.blocks.iter().map(|b| b.kind).collect();
            assert!(kinds.contains(&BlockKind::Review) && kinds.contains(&BlockKind::OwnMistakes));
            let minutes = p.minutes();
            assert!(minutes <= 12.5, "{minutes} minutes: {kinds:?}");
            assert!(p.blocks.iter().all(|b| !b.why.is_empty()));
            if p.focus.as_deref() == Some("forks") {
                focus_forks += 1;
                let b = p.blocks.iter().find(|b| b.kind == BlockKind::Focus).unwrap();
                assert!(b.why.contains("0.30 points a game"), "{}", b.why);
            }
        }
        assert!(focus_forks > 35, "forks focused {focus_forks}/50");
    }

    fn lucena(new: bool, wait: i64) -> Option<EndgamePick> {
        Some(EndgamePick { id: "lucena".into(), new, wait })
    }

    fn won_game(new: bool, wait: i64) -> PlayoutPick {
        PlayoutPick {
            id: "playout:g:41".into(),
            skill: "conversion".into(),
            new,
            wait,
            why: "You were winning here.".into(),
        }
    }

    #[test]
    fn a_win_that_got_away_has_its_turn_and_goes_before_puzzles_about_it() {
        let (s, mut l, a) = (HashMap::new(), HashMap::new(), HashMap::new());
        l.insert("conversion".to_string(), LessonRow { step: 3, stars: 3, updated_ms: 0 });
        let mut i = inputs(&s, &l, &a);
        i.endgame = lucena(false, 1);
        i.playout = Some(won_game(false, 2));
        let p = plan(&i, &mut Rng::new(1));
        assert_eq!((kinds(&p)[1], p.blocks[1].item.as_deref()), (BlockKind::Playout, Some("playout:g:41")));
        // The openings' turn, but converting wins is the subject of the day.
        i.focus = Some("conversion".into());
        i.endgame = None;
        i.playout = Some(won_game(true, 4));
        (i.due_lines, i.lines_wait) = (9, 3);
        i.budget_min = 14;
        let p = plan(&i, &mut Rng::new(1));
        let k = kinds(&p);
        assert!(
            k.contains(&BlockKind::Opening) && k.contains(&BlockKind::Playout) && !k.contains(&BlockKind::Focus),
            "{k:?}"
        );
        let b = p.blocks.iter().find(|b| b.kind == BlockKind::Playout).unwrap();
        assert!(b.why.contains("onver") && b.count == 1, "{}", b.why);
    }

    fn kinds(p: &Plan) -> Vec<BlockKind> {
        p.blocks.iter().map(|b| b.kind).collect()
    }

    #[test]
    fn endgames_and_openings_take_turns_beside_the_tactics() {
        let (s, l, a) = (HashMap::new(), HashMap::new(), HashMap::new());
        let mut i = inputs(&s, &l, &a);
        i.endgame = lucena(false, 1);
        i.due_lines = 9;
        i.lines_wait = 2;
        let p = plan(&i, &mut Rng::new(1));
        assert_eq!(kinds(&p)[..2], [BlockKind::Review, BlockKind::Opening]);
        assert!(!kinds(&p).contains(&BlockKind::Endgame) && !kinds(&p).contains(&BlockKind::Warmup), "{:?}", kinds(&p));
        assert_eq!(p.blocks[1].count, 3);
        // The other one's turn; something new waits for what is due.
        i.lines_wait = 0;
        assert_eq!(plan(&i, &mut Rng::new(1)).blocks[1].item.as_deref(), Some("lucena"));
        i.endgame = lucena(true, 5);
        assert_eq!(kinds(&plan(&i, &mut Rng::new(1)))[1], BlockKind::Opening);
        // Room for both.
        i.budget_min = 15;
        let k = kinds(&plan(&i, &mut Rng::new(1)));
        assert!(
            k.contains(&BlockKind::Opening) && k.contains(&BlockKind::Endgame) && k.contains(&BlockKind::Warmup),
            "{k:?}"
        );
        // Five minutes: not every day, and never put off for long.
        i.budget_min = 5;
        i.endgame = None;
        for (wait, yesterday, served) in [(1, false, false), (2, false, true), (2, true, false), (3, true, true)] {
            (i.lines_wait, i.side_yesterday) = (wait, yesterday);
            assert_eq!(kinds(&plan(&i, &mut Rng::new(1))).contains(&BlockKind::Opening), served, "after {wait} days");
        }
    }

    #[test]
    fn a_game_is_the_main_thing_of_a_longer_session_every_other_day() {
        let (s, l, a) = (HashMap::new(), HashMap::new(), HashMap::new());
        let mut i = inputs(&s, &l, &a);
        i.endgame = lucena(false, 1);
        i.due_lines = 2;
        for (budget, wait, base) in [
            (10, Some(9), None),
            (20, Some(1), None),
            (20, Some(2), Some(10)),
            (20, None, Some(10)),
            (30, Some(5), Some(15)),
        ] {
            (i.budget_min, i.game_wait) = (budget, wait);
            let p = plan(&i, &mut Rng::new(1));
            let game = p.blocks.last().filter(|b| b.kind == BlockKind::Game);
            assert_eq!(game.map(|b| b.base_min), base.map(Some), "{budget} minutes, {wait:?} days: {:?}", kinds(&p));
            if base == Some(10) {
                assert_eq!(kinds(&p), [BlockKind::Review, BlockKind::Endgame, BlockKind::Game]);
            }
        }
    }

    #[test]
    fn whatever_is_due_the_session_keeps_to_its_time() {
        let (s, mut l, a) = (HashMap::new(), HashMap::new(), HashMap::new());
        let habit = HabitPick {
            key: "missed:fork".into(),
            skill: "forks".into(),
            label: "You miss forks".into(),
            why: "Why.".into(),
        };
        let goal = |lesson: bool, check, game, labelled| ProgramDay {
            lesson: lesson.then(|| "pins".to_string()),
            check,
            game,
            game_now: game,
            labelled,
            owed: labelled,
            endgames: !labelled,
            share: if labelled { 0.4 } else { 0.2 },
            ..forks_plan()
        };
        let plans = [
            None,
            Some(goal(true, 0, false, true)),
            Some(goal(false, 0, true, true)),
            Some(goal(true, 0, true, false)),
            Some(goal(false, 10, true, false)),
            Some(goal(false, 0, false, false)),
        ];
        for (learned, program) in [false, true].into_iter().flat_map(|l| plans.iter().map(move |p| (l, p))) {
            if learned {
                for def in skills::SKILLS {
                    l.insert(def.id.to_string(), LessonRow { step: 1, stars: 0, updated_ms: 0 });
                }
            }
            for n in 0..1024u32 {
                let bit = |b: u32| n >> b & 1 == 1;
                let mut i = inputs(&s, &l, &a);
                i.due_cards = if bit(0) { 40 } else { 0 };
                i.due_lines = if bit(1) { 40 } else { 0 };
                i.lines_wait = 3;
                i.endgame = lucena(bit(2), 4);
                i.playout = bit(9).then(|| won_game(bit(2), if bit(1) { 5 } else { 3 }));
                i.new_mistakes = if bit(3) { 9 } else { 0 };
                i.habit = bit(4).then(|| habit.clone());
                i.game_wait = bit(5).then_some(1);
                i.program = program.clone();
                i.budget_min = [5, 10, 15, 20, 30, 25, 8, 12][(n >> 6 & 7) as usize];
                let p = plan(&i, &mut Rng::new(u64::from(n)));
                let budget = f64::from(i.budget_min);
                // A lesson takes six minutes, also when only five were asked for.
                let alone = budget < 10.0 && !p.blocks.iter().any(|b| b.kind.can_wait());
                assert!(
                    alone || p.minutes() <= budget * 1.25,
                    "{} of {budget} minutes: {:?} {program:?}",
                    p.minutes(),
                    kinds(&p)
                );
                assert!(p.minutes() >= budget * 0.6, "{} of {budget} minutes: {:?}", p.minutes(), kinds(&p));
                assert!(p.blocks.iter().all(|b| b.count > 0 && !b.why.is_empty()));
            }
        }
    }

    /// Main goal forks, side goal pins.
    fn forks_plan() -> ProgramDay {
        ProgramDay {
            main: Some("forks".into()),
            side: Some("pins".into()),
            labelled: true,
            owed: true,
            share: 0.3,
            ..ProgramDay::default()
        }
    }

    #[test]
    fn a_plan_puts_its_goal_first_until_the_week_has_its_share() {
        let (s, l, a) = (HashMap::new(), HashMap::new(), HashMap::new());
        let mut i = inputs(&s, &l, &a);
        i.program = Some(forks_plan());
        let focus = |i: &Inputs<'_>, seed| plan(i, &mut Rng::new(seed)).focus;
        assert!((0..50).all(|seed| focus(&i, seed).as_deref() == Some("forks")));
        // Then the goals come more often, and not only they.
        i.program = Some(ProgramDay { owed: false, ..forks_plan() });
        let n = |id: &str| (0..300).filter(|seed| focus(&i, *seed).as_deref() == Some(id)).count();
        let (main, side, other) = (n("forks"), n("pins"), n("discovered"));
        i.program = None;
        let before = (0..300).filter(|seed| focus(&i, *seed).as_deref() == Some("forks")).count();
        assert!(main > side && side > other && main < 200, "{main} {side} {other}");
        assert!(main > before, "{main}, not {before}");
        // What today's quest names goes before both.
        i.program = Some(forks_plan());
        i.focus = Some("mates".into());
        assert_eq!(focus(&i, 1).as_deref(), Some("mates"));
    }

    #[test]
    fn a_plan_says_what_it_is_about_only_while_that_helps() {
        let (s, l, a) = (HashMap::new(), HashMap::new(), HashMap::new());
        let mut i = inputs(&s, &l, &a);
        i.program = Some(ProgramDay { labelled: false, owed: false, ..forks_plan() });
        for seed in 0..20 {
            let p = plan(&i, &mut Rng::new(seed));
            assert!(
                !kinds(&p).iter().any(|k| matches!(k, BlockKind::Focus | BlockKind::Lesson | BlockKind::Habit)),
                "{:?}",
                kinds(&p)
            );
            let mix = p.blocks.iter().find(|b| b.kind == BlockKind::Mix).unwrap();
            assert!(
                mix.mix.iter().step_by(2).all(|s| s == "forks")
                    && mix.mix.iter().skip(1).step_by(2).all(|s| s != "forks"),
                "{:?}",
                mix.mix
            );
            assert_eq!(mix.mix[1], "pins");
            assert!(!mix.why.to_lowercase().contains("fork"), "{}", mix.why);
        }
        let d = |labelled, owed, habit: Option<&str>| ProgramDay {
            labelled,
            owed,
            habits: [habit.map(String::from), None],
            ..forks_plan()
        };
        assert!(d(true, true, Some("missed:fork")).wants_habit() && d(true, false, None).wants_habit());
        assert!(!d(false, false, Some("missed:fork")).wants_habit(), "it would say what to look for");
        assert!(!d(true, true, None).wants_habit(), "the goal goes first");
        assert_eq!(d(true, true, Some("missed:fork")).habit_weight("missed:pin"), 0.0);
        assert!(
            d(true, false, Some("missed:fork")).habit_weight("missed:fork")
                > d(true, false, Some("missed:fork")).habit_weight("missed:pin")
        );
    }

    #[test]
    fn a_plan_schedules_its_lesson_its_games_and_its_check() {
        let (s, l, a) = (HashMap::new(), HashMap::new(), HashMap::new());
        let mut i = inputs(&s, &l, &a);
        i.program = Some(ProgramDay { lesson: Some("forks".into()), ..forks_plan() });
        let p = plan(&i, &mut Rng::new(1));
        assert_eq!(kinds(&p), [BlockKind::Review, BlockKind::Lesson, BlockKind::Focus]);
        assert!(p.activity.is_none(), "it was not the bandit's choice");
        // One new idea at a time.
        i.budget_min = 30;
        for seed in 0..20 {
            let p = plan(&i, &mut Rng::new(seed));
            assert_eq!(kinds(&p).iter().filter(|k| **k == BlockKind::Lesson).count(), 1, "{:?}", kinds(&p));
        }
        // A game when the week wants one and the last is not of yesterday,
        // or when there is no day to spare.
        let game = |i: &Inputs<'_>| kinds(&plan(i, &mut Rng::new(1))).contains(&BlockKind::Game);
        for (wants, now, wait, expected) in [
            (false, false, 9, false),
            (true, false, 1, false),
            (true, false, 2, true),
            (true, true, 1, true),
            (true, true, 0, false),
        ] {
            i.program = Some(ProgramDay { game: wants, game_now: now, ..forks_plan() });
            i.game_wait = Some(wait);
            assert_eq!(game(&i), expected, "{wants} {now} {wait}");
        }
        // The check has the day to itself, and as much of it as there is.
        for (budget, n) in [(5, 5), (10, 10), (30, 10)] {
            i.budget_min = budget;
            i.program = Some(ProgramDay { check: 10, labelled: false, owed: false, ..forks_plan() });
            let p = plan(&i, &mut Rng::new(1));
            assert_eq!((p.blocks[0].kind, p.blocks[0].count), (BlockKind::Check, n));
            assert_eq!(p.blocks.len() > 1, budget == 30, "{:?}", kinds(&p));
        }
    }

    #[test]
    fn the_goal_has_its_share_whatever_else_is_due() {
        let (s, l, a) = (HashMap::new(), HashMap::new(), HashMap::new());
        let mut i = inputs(&s, &l, &a);
        i.due_cards = 40;
        i.new_mistakes = 20;
        i.due_lines = 9;
        i.lines_wait = 1;
        i.endgame = lucena(false, 1);
        let forks = HabitPick {
            key: "missed:fork".into(),
            skill: "forks".into(),
            label: "You miss forks".into(),
            why: "Why.".into(),
        };
        for budget in [10, 15, 20, 30, 45] {
            i.budget_min = budget;
            for habit in [None, Some(forks.clone())] {
                i.habit = habit;
                i.program = Some(forks_plan());
                let p = plan(&i, &mut Rng::new(1));
                let on: f64 = p.blocks.iter().filter(|b| b.skill.as_deref() == Some("forks")).map(Block::minutes).sum();
                // One habit fills seven minutes at most.
                let share =
                    if i.habit.is_some() { 7.0f64.min(0.3 * f64::from(budget)) } else { 0.3 * f64::from(budget) };
                assert!(on >= 3.0f64.max(share - 1.0), "{on} of {budget} minutes: {:?}", kinds(&p));
                i.program = Some(ProgramDay { labelled: false, owed: false, ..forks_plan() });
                i.habit = None;
                let mix = plan(&i, &mut Rng::new(1)).blocks.into_iter().find(|b| b.kind == BlockKind::Mix).unwrap();
                assert!(f64::from(mix.count) >= 0.4 * f64::from(budget) - 1.0, "{} of {budget}", mix.count);
            }
        }
    }

    #[test]
    fn a_plan_can_be_easier_or_harder() {
        let (s, l, a) = (HashMap::new(), HashMap::new(), HashMap::new());
        let mut i = inputs(&s, &l, &a);
        let target = |i: &Inputs<'_>| {
            plan(i, &mut Rng::new(1)).blocks.iter().find(|b| b.kind == BlockKind::OwnMistakes).unwrap().target
        };
        assert_eq!(target(&i), TARGET);
        i.program = Some(ProgramDay { shift: -0.05, ..forks_plan() });
        assert!((target(&i) - 0.70).abs() < 1e-9);
        i.program = Some(ProgramDay { easy: true, ..forks_plan() });
        assert!((target(&i) - 0.85).abs() < 1e-9);
    }

    #[test]
    fn unseen_skills_start_with_their_lesson() {
        let (s, l, a) = (HashMap::new(), HashMap::new(), HashMap::new());
        let mut i = inputs(&s, &l, &a);
        i.games = 0;
        let p = plan(&i, &mut Rng::new(7));
        assert_eq!(p.activity.as_deref(), Some("lesson"));
        assert!(p.blocks.iter().any(|b| b.kind == BlockKind::Lesson));
    }

    #[test]
    fn adapts_within_a_session() {
        let (s, l, a) = (HashMap::new(), HashMap::new(), HashMap::new());
        let mut p = plan(&inputs(&s, &l, &a), &mut Rng::new(1));
        for _ in 0..3 {
            p.adapt(false, false);
        }
        assert_eq!(p.offset, -100.0);
        for _ in 0..3 {
            p.adapt(true, true);
        }
        assert_eq!(p.offset, 0.0);
        let me = Glicko::new(1500.0, 60.0);
        assert!(pitch(&me, TARGET, 0.0) < 1350.0);
        assert!(pitch(&me, 0.5, 0.0) == 1500.0);
    }

    #[test]
    fn a_habit_gets_its_block_within_the_budget() {
        let (s, l, a) = (HashMap::new(), HashMap::new(), HashMap::new());
        let mut i = inputs(&s, &l, &a);
        i.habit = Some(HabitPick {
            key: "missed:fork".into(),
            skill: "forks".into(),
            label: "You miss forks".into(),
            why: "Why.".into(),
        });
        for budget in [3, 5, 10, 15, 30] {
            i.budget_min = budget;
            for seed in 0..20 {
                let p = plan(&i, &mut Rng::new(seed));
                let Some(b) = p.blocks.iter().find(|b| b.kind == BlockKind::Habit) else {
                    assert!(budget < 5, "no habit block in {budget} minutes");
                    continue;
                };
                assert_eq!((b.count as usize, b.steps[0], b.steps[1]), (b.steps.len(), HabitStep::Own, HabitStep::Why));
                assert!(p.total() <= budget + 4, "{} drills in {budget} minutes", p.total());
                if budget >= 15 {
                    assert!(p.blocks.iter().any(|b| matches!(b.kind, BlockKind::Focus | BlockKind::Lesson)));
                }
            }
        }
        // Without the puzzle library, the player's own positions do.
        let p = habit_plan(i.habit.as_ref().unwrap(), false, 0);
        assert!(p.blocks[0].steps.iter().all(|s| matches!(s, HabitStep::Own | HabitStep::Why)));
        // A plan stored before habits existed still loads.
        let old = r#"{"kind":"Focus","skill":"forks","mix":[],"count":3,"done":1,"solved":1,"ms":5,"target":0.75,"why":"w","rating_before":1500.0}"#;
        assert_eq!(serde_json::from_str::<Block>(old).unwrap().steps, Vec::new());
    }
}
