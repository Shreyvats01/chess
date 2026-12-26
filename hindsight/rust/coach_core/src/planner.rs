//! The daily planner: turns what the coach knows into a short session.
//!
//! A session is a list of blocks within the player's time budget:
//! warm-up, due reviews, a mistake from their own games, a focus block on
//! one skill (picked by Thompson sampling over the training priority), and
//! an interleaved mix. Inside the focus block a small bandit decides between
//! a lesson and plain practice, rewarded by rating gained per minute.
//! Endgames to play out and moves from the player's openings take turns for
//! a place beside the tactics, so neither waits long, and in a longer
//! session every other day a game is the main thing.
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
/// A session this long has room for a game,
const GAME_BUDGET: f64 = 20.0;
/// which it gets when the last one was this many days ago.
const GAME_EVERY_DAYS: i64 = 2;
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
    /// Moves from the player's own openings.
    Opening,
    /// A game ([`Block::base_min`]). Any game played that day will do.
    Game,
}

impl BlockKind {
    /// Whether the block can be put off: it asks for more than a drill does.
    pub fn can_wait(self) -> bool {
        matches!(self, BlockKind::Endgame | BlockKind::Opening | BlockKind::Game)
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
    /// For an endgame: which one.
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
    /// One of the two was practised yesterday.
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

/// A plan with one lesson: the concept card, worked examples, then
/// practice. Used when the player opens a unit from the skill path.
pub fn lesson_plan(skill: &str, rating_before: f64, now_ms: i64) -> Option<Plan> {
    let unit = lessons::unit(skill)?;
    let mut b = Block::new(
        BlockKind::Lesson,
        1 + lessons::EXAMPLES + lessons::PRACTICE,
        0.8,
        format!("{}: a short card, two examples, then practice.", unit.title),
    );
    b.skill = Some(skill.to_string());
    b.rating_before = Some(rating_before);
    Some(Plan { blocks: vec![b], ..Plan::new(5, now_ms) })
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
            def.name,
            row.impact,
            row.impact_games
        );
        if gap > 50.0 {
            s.push_str(&format!(", and your {name} rating ({:.0}) is {:.0} below your overall {:.0}.", row.glicko.rating, gap, overall.rating));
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
    if let Some(def) = inputs.focus.as_deref().and_then(skills::skill).filter(|s| s.has_drills()) {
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

/// What stands beside the tactics today: an endgame, opening moves, or
/// both. The one that has waited longer goes first, so they take turns, and
/// something new waits for what is due.
fn side_blocks(inputs: &Inputs<'_>, budget: f64, game: bool) -> Vec<Block> {
    // In a very short session either would be most of it. It gets that on
    // two days out of three at most, and still never waits over three days.
    let patience = match (budget < 10.0, inputs.side_yesterday) {
        (false, _) => 0,
        (true, false) => 2,
        (true, true) => 3,
    };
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
    if inputs.due_lines > 0 {
        let most = if budget < 10.0 { 2 } else if budget < 20.0 { 3 } else { 5 };
        let n = inputs.due_lines.min(most);
        let why = if n == 1 {
            "One move from your openings is due. It cost you points before.".to_string()
        } else {
            format!("{n} moves from your openings are due. Each cost you points before.")
        };
        side.push((false, inputs.lines_wait, Block::new(BlockKind::Opening, n, TARGET, why)));
    }
    side.retain(|(_, wait, _)| *wait >= patience);
    side.sort_by_key(|(new, wait, _)| (*new, -wait));
    side.truncate(if budget >= 15.0 && !game { 2 } else { 1 });
    side.into_iter().map(|(_, _, b)| b).collect()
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

    let budget = f64::from(inputs.budget_min.max(3));
    let mut left = budget;
    let game = budget >= GAME_BUDGET && inputs.game_wait.is_none_or(|d| d >= GAME_EVERY_DAYS);
    let side = side_blocks(inputs, budget, game);
    // Under a quarter of an hour, something beside the tactics takes the
    // place of the warm-up and the separate mistakes.
    let beside = !side.is_empty();
    let tight = beside && budget < 15.0;

    if inputs.has_puzzles && budget >= 10.0 && !tight && !game {
        let n = 2;
        p.blocks.push(Block::new(BlockKind::Warmup, n, WARMUP_TARGET, "Two easier puzzles to warm up.".into()));
        left -= f64::from(n) * MIN_PER_PUZZLE;
    }

    if inputs.due_cards > 0 {
        let share = if game { 0.25 } else { 0.35 };
        let fit = ((budget * share) / MIN_PER_REVIEW).floor().max(1.0) as u32;
        let n = inputs.due_cards.min(fit);
        let why = if n == 1 {
            "One position is due for review. Seeing it again just as you'd start to forget makes it stick.".to_string()
        } else {
            format!("{n} positions are due for review. Seeing them again just as you'd start to forget makes them stick.")
        };
        p.blocks.push(Block::new(BlockKind::Review, n, TARGET, why));
        left -= f64::from(n) * MIN_PER_REVIEW;
    }

    for b in side {
        left -= b.minutes();
        p.blocks.push(b);
    }
    let game = game.then(|| game_block(inputs.game_wait, left));
    left -= game.as_ref().map_or(0.0, Block::minutes);
    if !((tight || game.is_some()) && left < 3.0) {
        practice(&mut p, inputs, left, beside || game.is_some(), rng);
    }
    // The game comes last, with everything practised fresh in mind.
    p.blocks.extend(game);
    p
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
        p.blocks.push(Block::new(
            BlockKind::OwnMistakes,
            n,
            TARGET,
            "From your own games: find the move you missed.".into(),
        ));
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

    if let Some(focus) = choose_focus(inputs, rng) {
        let activity = choose_activity(inputs, focus.skill.id, rng);
        if beside && activity == "lesson" && budget - left + MIN_PER_LESSON > budget * 1.25 {
            // A new idea deserves its time: a few mixed puzzles today.
            let n = left.floor().max(2.0) as u32;
            p.blocks.push(mix_block(mix_skills(inputs, None), n));
            return;
        }
        p.focus = Some(focus.skill.id.to_string());
        p.activity = Some(activity.to_string());
        let mut focus_minutes = (left * 0.6).max(3.0);
        if activity == "lesson" {
            let unit = lessons::unit(focus.skill.id).expect("unit");
            let mut b = Block::new(
                BlockKind::Lesson,
                1 + lessons::EXAMPLES + lessons::PRACTICE,
                0.8,
                format!("{} New idea: {}. A short card, two examples, then practice.", focus.why, unit.title),
            );
            b.skill = Some(focus.skill.id.to_string());
            b.rating_before = Some(focus.row.glicko.rating);
            p.blocks.push(b);
            left -= MIN_PER_LESSON;
            focus_minutes -= MIN_PER_LESSON;
        }
        let n = (focus_minutes / MIN_PER_PUZZLE).round() as u32;
        if n > 0 {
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
        assert!(k.contains(&BlockKind::Opening) && k.contains(&BlockKind::Endgame) && k.contains(&BlockKind::Warmup), "{k:?}");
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
        for (budget, wait, base) in [(10, Some(9), None), (20, Some(1), None), (20, Some(2), Some(10)), (20, None, Some(10)), (30, Some(5), Some(15))] {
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
        let habit = HabitPick { key: "missed:fork".into(), skill: "forks".into(), label: "You miss forks".into(), why: "Why.".into() };
        for learned in [false, true] {
            if learned {
                for def in skills::SKILLS {
                    l.insert(def.id.to_string(), LessonRow { step: 1, stars: 0, updated_ms: 0 });
                }
            }
            for n in 0..512u32 {
                let bit = |b: u32| n >> b & 1 == 1;
                let mut i = inputs(&s, &l, &a);
                i.due_cards = if bit(0) { 40 } else { 0 };
                i.due_lines = if bit(1) { 40 } else { 0 };
                i.lines_wait = 3;
                i.endgame = lucena(bit(2), 4);
                i.new_mistakes = if bit(3) { 9 } else { 0 };
                i.habit = bit(4).then(|| habit.clone());
                i.game_wait = bit(5).then_some(1);
                i.budget_min = [5, 10, 15, 20, 30, 25, 8, 12][(n >> 6) as usize];
                let p = plan(&i, &mut Rng::new(u64::from(n)));
                let budget = f64::from(i.budget_min);
                // A lesson takes six minutes, also when only five were asked for.
                let alone = budget < 10.0 && !p.blocks.iter().any(|b| b.kind.can_wait());
                assert!(alone || p.minutes() <= budget * 1.25, "{} of {budget} minutes: {:?}", p.minutes(), kinds(&p));
                assert!(p.minutes() >= budget * 0.6, "{} of {budget} minutes: {:?}", p.minutes(), kinds(&p));
                assert!(p.blocks.iter().all(|b| b.count > 0 && !b.why.is_empty()));
            }
        }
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
        i.habit = Some(HabitPick { key: "missed:fork".into(), skill: "forks".into(), label: "You miss forks".into(), why: "Why.".into() });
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
