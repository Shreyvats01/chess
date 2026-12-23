//! The daily planner: turns what the coach knows into a short session.
//!
//! A session is a list of blocks within the player's time budget:
//! warm-up, due reviews, a mistake from their own games, a focus block on
//! one skill (picked by Thompson sampling over the training priority), and
//! an interleaved mix. Inside the focus block a small bandit decides between
//! a lesson and plain practice, rewarded by rating gained per minute.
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
}

impl Block {
    fn new(kind: BlockKind, count: u32, target: f64, why: String) -> Self {
        Self { kind, skill: None, mix: Vec::new(), count, done: 0, solved: 0, ms: 0, target, why, rating_before: None, habit: None, steps: Vec::new() }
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

/// Everything the planner looks at.
pub struct Inputs<'a> {
    pub budget_min: u32,
    pub now_ms: i64,
    pub overall: Glicko,
    pub skills: &'a HashMap<String, SkillRow>,
    pub due_cards: u32,
    pub new_mistakes: u32,
    pub lessons: &'a HashMap<String, LessonRow>,
    pub arms: &'a HashMap<String, ArmRow>,
    pub has_puzzles: bool,
    pub placement_done: bool,
    pub games: u32,
    /// The habit most worth training, if there is one.
    pub habit: Option<HabitPick>,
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

    if inputs.has_puzzles && budget >= 10.0 {
        let n = 2;
        p.blocks.push(Block::new(BlockKind::Warmup, n, WARMUP_TARGET, "Two easier puzzles to warm up.".into()));
        left -= f64::from(n) * MIN_PER_PUZZLE;
    }

    if inputs.due_cards > 0 {
        let fit = ((budget * 0.35) / MIN_PER_REVIEW).floor().max(1.0) as u32;
        let n = inputs.due_cards.min(fit);
        let why = if n == 1 {
            "One position is due for review. Seeing it again just as you'd start to forget makes it stick.".to_string()
        } else {
            format!("{n} positions are due for review. Seeing them again just as you'd start to forget makes them stick.")
        };
        p.blocks.push(Block::new(BlockKind::Review, n, TARGET, why));
        left -= f64::from(n) * MIN_PER_REVIEW;
    }

    // A habit starts with the player's own mistakes; a short session has no
    // time for both.
    if inputs.new_mistakes > 0 && (inputs.habit.is_none() || budget >= 10.0) {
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
        return p;
    }

    if let Some(focus) = choose_focus(inputs, rng) {
        let activity = choose_activity(inputs, focus.skill.id, rng);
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
        let mix = mix_skills(inputs, p.focus.as_deref());
        let names: Vec<String> = mix
            .iter()
            .filter_map(|id| skills::skill(id).map(|s| s.name.to_lowercase()))
            .collect();
        let mut b = Block::new(
            BlockKind::Mix,
            n.min(15),
            TARGET,
            format!("A mix of {}: telling which idea fits is a skill of its own.", names.join(", ")),
        );
        b.mix = mix;
        p.blocks.push(b);
    }
    p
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
            new_mistakes: 2,
            lessons,
            arms,
            has_puzzles: true,
            placement_done: true,
            games: 10,
            habit: None,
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
            let minutes: f64 = p
                .blocks
                .iter()
                .map(|b| match b.kind {
                    BlockKind::Review => f64::from(b.count) * MIN_PER_REVIEW,
                    BlockKind::Lesson => MIN_PER_LESSON,
                    _ => f64::from(b.count) * MIN_PER_PUZZLE,
                })
                .sum();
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
