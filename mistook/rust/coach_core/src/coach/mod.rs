//! The coach: the one object the app talks to. It owns coach.sqlite, the
//! puzzle packs and the scheduler, and ties the model, planner, memory and
//! habits together. Every call takes a [`Clock`], so behaviour over days is
//! testable.

use std::{
    collections::{HashMap, HashSet},
    path::{Path, PathBuf},
    sync::Arc,
};

use serde::{Deserialize, Serialize};
use shakmaty::Position;

use crate::{
    Error, Result, chess,
    glicko::Glicko,
    habits::{self, DayMark, Streak},
    knowledge::{Context, Knowledge, KnowledgeReport},
    lessons::{self, Unit},
    levels::XpLevel,
    memory::{self, CardMemory, Grade, LoggedReview, Memory},
    mistakes,
    model::{self, MOMENT_RD, MomentFeatures, PUZZLE_RD},
    pack::{Pack, Puzzle, PuzzleFilter},
    planner::{self, Block, BlockKind, HabitStep, Plan},
    skills::{self, OVERALL, SkillDef, SkillGroup},
    store::{AttemptRow, CardKind, CardRow, DailyRow, EventRow, GameRow, LessonRow, SkillRow, Store},
    strength::{self, Strength},
    tagger, themes,
    util::{Clock, DAY_MS, Rng},
};

mod badges;
mod checks;
mod days;
mod deja_vu;
mod drills;
mod endgames;
mod facts;
mod finds;
mod fit;
mod games;
mod habit_memory;
mod moments;
mod openings;
mod playouts;
mod program;
mod quests;
mod sealed;
mod sessions;
mod views;

pub use crate::mistakes::low_clock;
pub use badges::{BadgeNews, BadgeStep, BadgeView, Moments, ProofItem};
pub use checks::{CheckRecord, CheckView};
pub use days::{LevelNews, Race};
pub use deja_vu::Lookalike;
pub use endgames::EndgameView;
pub use facts::{MIN_FACTS, SlipPattern, SlipReport};
pub use finds::{Find, Record};
pub use fit::{FittedParams, OptimiseJob};
pub use openings::{OpeningGame, OpeningRecord, OpeningVariation, OpeningVerdict, RepertoireMove};
pub use playouts::{PlayoutGoal, PlayoutView};
pub use program::{
    Feel, GoalView, PastPlan, PlanChange, PlanNote, PlanOptions, PlanPreview, PlanReport, PlanStatus, PlanView,
    Reminder, ReportLine, TaskView, WantView, WeekCheck, WeekView,
};
pub use quests::{MonthView, Quest, QuestKind, Quests};
pub use sealed::{Album, Envelope, SealedKind, SealedMove};

/// Puzzles attempted this recently are not served again.
const SEEN_DAYS: i64 = 90;
/// A solve faster than this, with no hints, counts as quick.
const QUICK_MS: u64 = 20_000;
/// Smallest loss (expected points) that makes a game moment a card.
const CARD_MIN_LOSS: f64 = 0.1;
/// Best and second best this far apart: the move is an only move.
const ONLY_MOVE_GAP: f64 = 0.15;
/// A card failed this often is taken out of review.
const LEECH_LAPSES: u32 = 8;

// ---------------------------------------------------------------- types --

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum TrainMode {
    /// Puzzles at your level, any theme.
    Adaptive,
    Theme(String),
    Skill(String),
    /// Puzzle Rush: the n-th puzzle of a run, getting harder; unrated.
    Rush(u32),
    /// Failed puzzles and mistakes, due ones first.
    Review,
}

impl TrainMode {
    fn tag(&self) -> &'static str {
        match self {
            TrainMode::Adaptive => "adaptive",
            TrainMode::Theme(_) => "theme",
            TrainMode::Skill(_) => "skill",
            TrainMode::Rush(_) => "rush",
            TrainMode::Review => "review",
        }
    }
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub enum DrillKind {
    #[default]
    Puzzle,
    /// A card: a failed puzzle or a position from the player's game.
    Card,
    /// A lesson's concept card.
    Concept,
    /// A worked example: shown with the solution available.
    Example,
    /// An endgame to play out (see [`Coach::endgame_drill`]).
    Endgame,
    /// A moment from the player's game that belongs to a habit: solved like
    /// a puzzle, sometimes from the opponent's side.
    Moment,
    /// A question about the position just solved ([`Drill::question`]).
    Question,
    /// A game to play ([`Drill::base_min`] on each clock). Playing one is
    /// told to [`Coach::game_played`].
    Game,
    /// A position from one of the player's games to play on from (see
    /// [`Coach::playout_drill`]).
    Playout,
}

/// A question with one right answer.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Question {
    pub prompt: String,
    pub options: Vec<String>,
    /// Index of the right one.
    pub answer: u32,
    /// Shown once answered.
    pub explain: String,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct Drill {
    /// Pass back to [`Coach::record`].
    pub id: String,
    pub kind: DrillKind,
    pub puzzle: Option<Puzzle>,
    pub card_id: Option<i64>,
    /// Other first moves that also solve it (cards from games).
    pub accepted: Vec<String>,
    /// What happened in the game, for cards from games.
    pub note: Option<String>,
    pub unit: Option<Unit>,
    pub question: Option<Question>,
    pub skill: Option<String>,
    pub skill_name: Option<String>,
    /// First-level hint: the idea.
    pub idea: String,
    pub why: String,
    /// For a game: the minutes on each clock.
    #[serde(default)]
    pub base_min: Option<u32>,
    pub session: Option<i64>,
    pub block: Option<BlockKind>,
    pub rated: bool,
    /// Progress through the session (done, total).
    pub step: u32,
    pub steps: u32,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct DrillResult {
    pub success: bool,
    pub ms: u32,
    /// Hints used: 1 idea, 2 piece, 3 move (or the solution shown).
    pub hints: u32,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SkillChange {
    pub skill: String,
    pub name: String,
    pub before: f64,
    pub after: f64,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct Feedback {
    pub xp: i64,
    pub rating_before: Option<f64>,
    pub rating_after: Option<f64>,
    pub skills: Vec<SkillChange>,
    /// For cards: days until it comes back.
    pub next_review_days: Option<f32>,
    /// The card was missed so often that it is not worth repeating: it is
    /// out of review, and other positions will teach the idea.
    pub retired: bool,
    pub goal_met_now: bool,
    pub streak: Streak,
    pub session_done: bool,
    pub session_xp: i64,
}

/// One of the player's moments from a reviewed game, prepared by the app
/// from its review (engine lines and expected points).
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct Moment {
    pub ply: u32,
    /// Before the player's move.
    pub fen: String,
    /// The opponent's move into `fen` and the position before it.
    pub prev_fen: Option<String>,
    pub prev_move: Option<String>,
    pub played: String,
    pub best: String,
    /// Engine line from `fen`, starting with `best`.
    pub best_line: Vec<String>,
    /// Engine line after `played`, starting with the opponent's reply.
    pub punish_line: Vec<String>,
    /// First moves within a small margin of `best`.
    pub accepted: Vec<String>,
    /// Player's expected points before the move (0..1).
    pub ep_before: f64,
    pub ep_loss: f64,
    /// Expected points between the best and second-best moves.
    pub only_move_gap: f64,
    pub class: String,
    /// "opening", "middlegame" or "endgame".
    pub phase: String,
    pub motif: Option<String>,
    pub clock_ms: Option<i64>,
    /// How long the player thought, when the game recorded clocks.
    #[serde(default)]
    pub think_ms: Option<i64>,
    /// "mistake"; "found" for a critical move the player got right; or
    /// "caught" for a mistake the blunder check stopped in a game against a
    /// bot. A caught mistake counts against the skills and becomes a card,
    /// but was not played, so it is left out of the game's own figures.
    pub kind: String,
    /// The review's one-line explanation.
    pub note: String,
    /// A found moment beyond the few a game is credited for. It counts only
    /// as a chance taken, so chances taken and missed are counted alike.
    #[serde(default)]
    pub extra: bool,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct GameDigest {
    pub id: String,
    pub site: String,
    pub played_ms: Option<i64>,
    pub side: String,
    pub result: Option<f64>,
    pub accuracy: Option<f64>,
    pub opponent: Option<String>,
    pub opponent_rating: Option<i32>,
    pub opening: Option<String>,
    pub time_control: Option<String>,
    pub plies: u32,
    pub accuracy_opening: Option<f64>,
    pub accuracy_middlegame: Option<f64>,
    pub accuracy_endgame: Option<f64>,
    /// Start of the game's clock, to judge time trouble.
    pub base_ms: Option<i64>,
    /// The player's median thinking time per move in this game.
    #[serde(default)]
    pub usual_think_ms: Option<i64>,
    pub moments: Vec<Moment>,
    /// The game's first moves, both sides', for the opening repertoire.
    #[serde(default)]
    pub opening_plies: Vec<OpeningPly>,
    /// Every judged move of the player's (not book, not forced), for the
    /// personal record of how they play.
    #[serde(default)]
    pub moves: Vec<MoveFact>,
    /// "bot" for a game played in the app, else the player's own from
    /// elsewhere.
    #[serde(default)]
    pub mode: Option<String>,
    /// Against a bot: played without any help. None when that is not known.
    #[serde(default)]
    pub unaided: Option<bool>,
    /// Against a bot: how strong it plays, on the bots' own scale.
    #[serde(default)]
    pub bot_strength: Option<i32>,
    /// The player's own rating, as the site gave it in this game.
    #[serde(default)]
    pub own_rating: Option<i32>,
}

/// One of the player's own moves: the position, the move, what it cost and
/// the clock. Facts do not depend on any model; what is learned from them is
/// derived and can be rebuilt.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct MoveFact {
    pub ply: u32,
    /// The position before the move.
    pub fen: String,
    pub played: String,
    pub best: Option<String>,
    /// The player's expected points before the move, and what it lost.
    pub ep_before: f64,
    pub ep_loss: f64,
    /// The review's class ("good", "inaccuracy", "mistake", "blunder", ...).
    pub class: String,
    pub phase: String,
    /// The player's clock after the move.
    pub clock_ms: Option<i64>,
}

/// One move of a game's opening, for the repertoire.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct OpeningPly {
    /// 1 for White's first move.
    pub ply: u32,
    /// The position before the move.
    pub fen: String,
    pub uci: String,
    pub san: String,
    /// The player's own move (not the opponent's).
    pub mine: bool,
    /// The review counted it as a book move.
    pub book: bool,
    /// For the player's moves: expected points lost.
    pub ep_loss: Option<f64>,
    /// For the player's moves: the engine's choice.
    pub best: Option<String>,
    /// For the player's moves: other moves about as good as `best`.
    pub accepted: Vec<String>,
    /// For a costly move of the player's: what kind of mistake it was
    /// (review_core's OpeningMistakeKind), and the engine's line after it.
    #[serde(default)]
    pub kind: Option<String>,
    #[serde(default)]
    pub reply: Vec<String>,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct Cost {
    pub skill: String,
    pub name: String,
    pub points: f64,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct IngestReport {
    pub already_known: bool,
    pub mistakes: u32,
    pub found: u32,
    pub cards_created: u32,
    /// Opening moves that cost points: new cards, or old ones brought due
    /// again because the move was repeated.
    pub opening_leaks: u32,
    /// Points this game lost, by skill (largest first).
    pub costs: Vec<Cost>,
    pub skills: Vec<SkillChange>,
    pub xp: i64,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct BlockView {
    pub kind: BlockKind,
    pub title: String,
    pub why: String,
    pub skill_name: Option<String>,
    pub count: u32,
    pub done: u32,
    pub solved: u32,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SessionView {
    pub id: i64,
    pub budget_min: u32,
    pub blocks: Vec<BlockView>,
    pub done: bool,
    pub xp: i64,
    pub step: u32,
    pub steps: u32,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct Weekly {
    pub xp: i64,
    pub active_days: u32,
    pub puzzles: u32,
    pub solved: u32,
    pub reviews: u32,
    pub minutes: f64,
    pub rating_change: f64,
    pub most_improved: Option<SkillChange>,
}

/// A streak that broke in the last two days. Twice the daily goal in one
/// day brings it back.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Repair {
    /// How long it was.
    pub days: u32,
    /// XP still to earn today for it.
    pub xp_left: i64,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Today {
    pub coach_line: String,
    pub streak: Streak,
    /// The last streak can still be brought back.
    pub repair: Option<Repair>,
    /// Days the goal was met, in all.
    pub days_met: u32,
    /// Quests, badges and streaks are shown.
    pub badges_shown: bool,
    pub freezes: u32,
    pub xp_today: i64,
    pub goal_xp: i64,
    pub goal_met: bool,
    /// Today counts for the streak: its session is finished, or its goal met.
    pub trained: bool,
    /// What became of each day of this week, Monday first.
    pub week: Vec<DayMark>,
    /// The next length of the streak worth marking.
    pub milestone: u32,
    /// Days of training to the next freeze. None with all there can be.
    pub freeze_in: Option<u32>,
    pub level: XpLevel,
    pub race: Race,
    pub due_cards: u32,
    pub new_mistakes: u32,
    pub budget_min: u32,
    pub session: Option<SessionView>,
    pub has_puzzles: bool,
    pub placement_done: bool,
    pub games: u32,
    pub rating: f64,
    pub rating_rd: f64,
    pub weekly: Weekly,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SkillView {
    pub id: String,
    pub name: String,
    pub blurb: String,
    pub group: String,
    pub rating: f64,
    pub rd: f64,
    pub provisional: bool,
    pub evidence: u32,
    pub points_per_game: f64,
    pub games: u32,
    pub priority: f64,
    pub change_30d: f64,
    pub lesson_step: u32,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct OpeningView {
    pub name: String,
    pub games: u32,
    pub score: f64,
    pub accuracy: Option<f64>,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct GamesSummary {
    pub games: u32,
    pub accuracy: Option<f64>,
    /// Accuracy of recent games, oldest first.
    pub recent_accuracy: Vec<f64>,
    pub mistakes_per_game: f64,
    pub blunders_per_game: f64,
    pub accuracy_by_phase: Vec<Option<f64>>,
    /// Mistakes made with little time left, and their share of points lost.
    pub time_trouble_mistakes: u32,
    pub time_trouble_share: f64,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct Progress {
    pub rating: f64,
    pub rating_rd: f64,
    /// (day, rating) of the overall puzzle rating, oldest first.
    pub rating_history: Vec<(i64, f64)>,
    pub skills: Vec<SkillView>,
    pub costs: Vec<Cost>,
    pub games: GamesSummary,
    pub openings: Vec<OpeningView>,
    pub puzzles: u32,
    pub puzzles_solved_30d: u32,
    pub puzzles_30d: u32,
    pub cards: u32,
    pub due_cards: u32,
    pub reviews: u32,
    /// Where the player's mistakes cluster, from their own moves.
    pub slips: SlipReport,
    /// How forgetting, fatigue and form change their results, and whether
    /// the coach uses it (its shadow test).
    pub knowledge: KnowledgeReport,
    /// The player switched the knowledge memory off.
    pub knowledge_off: bool,
    /// How strong they are in games, on each scale they have games on.
    pub strength: Vec<Strength>,
    /// How strong a bot to suggest.
    pub suggested_bot: i32,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PathUnit {
    pub unit: Unit,
    pub skill_name: String,
    pub step: u32,
    pub stars: u32,
    pub complete: bool,
    pub recommended: bool,
    pub rating: f64,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PackInfo {
    pub path: String,
    pub kind: String,
    pub count: u32,
    pub source: String,
    pub built_at: String,
}

/// A theme the player can train, with how many puzzles the packs hold.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ThemeChoice {
    pub key: String,
    pub name: String,
    pub about: String,
    pub puzzles: u32,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum Level {
    New,
    Casual,
    Club,
    Strong,
}

impl Level {
    fn rating(self) -> f64 {
        match self {
            Level::New => 900.0,
            Level::Casual => 1300.0,
            Level::Club => 1700.0,
            Level::Strong => 2100.0,
        }
    }
}

// ---------------------------------------------------------------- coach --

pub struct Coach {
    store: Store,
    core: Option<Pack>,
    full: Option<Pack>,
    memory: Memory,
    rng: Rng,
    seen: HashSet<String>,
    /// Drills served and not yet recorded, and the mode each was served in.
    pending: HashMap<String, Drill>,
    modes: HashMap<String, String>,
    /// The player's habits, until a new game changes them.
    habits: Option<mistakes::habit::Habits>,
    /// What a plan is measured by, until then too.
    past: Option<Arc<program::Past>>,
    /// The position of the habit step just served, for the question on it.
    last_puzzle: Option<Puzzle>,
    /// Practice puzzles for one habit, those most like the player's own
    /// mistakes first, once the coach brain has compared them for a session.
    near: Option<deja_vu::Near>,
}

fn group_name(g: SkillGroup) -> &'static str {
    match g {
        SkillGroup::Tactics => "tactics",
        SkillGroup::Endgames => "endgames",
        SkillGroup::Play => "play",
    }
}

fn block_title(b: &Block) -> String {
    let skill = b.skill.as_deref().and_then(skills::skill).map(|s| s.name);
    match b.kind {
        BlockKind::Placement => "Find your level".into(),
        BlockKind::Warmup => "Warm-up".into(),
        BlockKind::Review => "Review".into(),
        BlockKind::OwnMistakes => "From your games".into(),
        BlockKind::Lesson => {
            format!("Lesson: {}", b.skill.as_deref().and_then(lessons::unit).map_or("", |u| u.title.as_str()))
        }
        BlockKind::Focus => format!("Focus: {}", skill.unwrap_or("practice")),
        BlockKind::Mix => "Mixed practice".into(),
        BlockKind::Endgame => match b.item.as_deref().and_then(crate::endgames::get) {
            Some(e) => format!("Endgame · {}", e.title),
            None => "Endgame".into(),
        },
        BlockKind::Playout => "Play it out".into(),
        BlockKind::Opening => "Your openings".into(),
        BlockKind::Game => "A game".into(),
        BlockKind::Check => "The closing check".into(),
        BlockKind::Habit => {
            use mistakes::habit::{HabitKind, parse_key};
            match b.habit.as_deref().and_then(parse_key) {
                Some((HabitKind::Missed, m)) => format!("Fix a habit: {}", m.noun),
                Some((k, m)) => format!("Fix a habit: {}", mistakes::uncapital(m.label(k))),
                None => "Fix a habit".into(),
            }
        }
    }
}

/// Skills a moment counts for, from what was missed and what was allowed.
fn moment_skills(m: &Moment, missed: &[&str], allowed: &[&str], base_ms: Option<i64>) -> Vec<&'static str> {
    fn push(out: &mut Vec<&'static str>, s: &'static str) {
        if !out.contains(&s) {
            out.push(s);
        }
    }
    let mut out: Vec<&'static str> = Vec::new();
    for s in skills::skills_for_themes(missed.iter().copied()) {
        if s.group == SkillGroup::Tactics {
            push(&mut out, s.id);
        }
    }
    if m.kind == "found" {
        return out;
    }
    // Allowing a tactic, or simply losing a lot, is a failed blunder check.
    let tactical_reply = allowed.iter().any(|t| themes::text(t).is_some());
    if tactical_reply || m.ep_loss >= 0.2 {
        push(&mut out, "blunder_check");
    }
    match m.phase.as_str() {
        "opening" => push(&mut out, "opening"),
        "endgame" => {
            if let Some(e) = missed.iter().chain(allowed).find_map(|t| skills::endgame_skill(t)) {
                push(&mut out, e);
            }
        }
        _ => {}
    }
    if m.ep_before >= 0.8 {
        push(&mut out, "conversion");
    }
    let low_clock = match (m.clock_ms, base_ms) {
        (Some(c), Some(b)) if b > 0 => c < 30_000 || c * 10 < b,
        (Some(c), None) => c < 30_000,
        _ => false,
    };
    if low_clock {
        push(&mut out, "time");
    }
    if out.is_empty() && m.phase == "middlegame" {
        push(&mut out, "strategy");
    }
    out
}

impl Coach {
    pub fn open(db: &Path, seed: u64) -> Result<Self> {
        Self::with_store(Store::open(db)?, seed)
    }

    /// Writes a copy of everything the coach knows to `to`.
    pub fn snapshot(&self, to: &Path) -> Result<crate::backup::SnapshotInfo> {
        self.store.snapshot(to)
    }

    pub fn in_memory(seed: u64) -> Result<Self> {
        Self::with_store(Store::open_in_memory()?, seed)
    }

    fn with_store(store: Store, seed: u64) -> Result<Self> {
        let params: Vec<f32> = store.get_json("fsrs_params")?.unwrap_or_default();
        let retention: f32 = store.get_json("retention")?.unwrap_or(memory::DEFAULT_RETENTION);
        let memory = Memory::new(&params, retention).or_else(|_| Memory::new(&[], retention))?;
        Ok(Self {
            store,
            core: None,
            full: None,
            memory,
            rng: Rng::new(seed),
            seen: HashSet::new(),
            pending: HashMap::new(),
            modes: HashMap::new(),
            habits: None,
            past: None,
            last_puzzle: None,
            near: None,
        })
    }

    /// Opens the puzzle packs that exist (either may be missing).
    pub fn set_packs(&mut self, core: Option<&Path>, full: Option<&Path>) -> Result<()> {
        let open = |p: Option<&Path>| -> Result<Option<Pack>> {
            match p {
                Some(p) if p.exists() => Ok(Some(Pack::open(p)?)),
                _ => Ok(None),
            }
        };
        self.core = open(core)?;
        self.full = open(full)?;
        Ok(())
    }

    pub fn packs(&self) -> Vec<PackInfo> {
        [&self.core, &self.full]
            .into_iter()
            .flatten()
            .map(|p| PackInfo {
                path: p.path().to_string_lossy().into_owned(),
                kind: p.meta("kind").unwrap_or("").into(),
                count: u32::try_from(p.count()).unwrap_or(u32::MAX),
                source: p.meta("source").unwrap_or("").into(),
                built_at: p.meta("built_at").unwrap_or("").into(),
            })
            .collect()
    }

    pub fn has_puzzles(&self) -> bool {
        self.core.is_some() || self.full.is_some()
    }

    /// Teaching themes with puzzles in the largest open pack, in hint order.
    pub fn train_themes(&self) -> Vec<ThemeChoice> {
        let Some(pack) = self.full.as_ref().or(self.core.as_ref()) else { return Vec::new() };
        let counts = pack.theme_counts();
        themes::TEXTS
            .iter()
            .filter_map(|t| {
                let n = counts.get(t.key).copied().unwrap_or(0);
                (n > 0).then(|| ThemeChoice {
                    key: t.key.into(),
                    name: t.name.into(),
                    about: t.about.into(),
                    puzzles: u32::try_from(n).unwrap_or(u32::MAX),
                })
            })
            .collect()
    }

    pub fn store(&self) -> &Store {
        &self.store
    }

    // ------------------------------------------------------ settings --

    pub fn goal_xp(&self) -> Result<i64> {
        Ok(self.store.get_json("goal_xp")?.unwrap_or(habits::DEFAULT_GOAL_XP))
    }

    pub fn set_goal_xp(&self, xp: i64) -> Result<()> {
        self.store.set_json("goal_xp", &xp.clamp(10, 500))
    }

    pub fn budget_min(&self) -> Result<u32> {
        Ok(self.store.get_json("budget_min")?.unwrap_or(10))
    }

    pub fn set_budget_min(&self, m: u32) -> Result<()> {
        self.store.set_json("budget_min", &m.clamp(3, 60))
    }

    pub fn profile(&self, key: &str) -> Result<Option<String>> {
        self.store.get(&format!("app.{key}"))
    }

    pub fn set_profile(&self, key: &str, value: &str) -> Result<()> {
        self.store.set(&format!("app.{key}"), value)
    }

    /// Seeds the ratings from a self-assessment (before placement).
    pub fn set_level(&self, level: Level, clock: Clock) -> Result<()> {
        let mut o = self.overall(clock)?;
        if o.n > 0 {
            return Ok(());
        }
        o.glicko = Glicko::new(level.rating(), 300.0);
        self.store.save_skill(&o, clock.local_day())
    }

    pub fn placement_done(&self) -> Result<bool> {
        Ok(self.store.get_json("placement_done")?.unwrap_or(false))
    }

    fn overall(&self, clock: Clock) -> Result<SkillRow> {
        Ok(self
            .store
            .skills()?
            .remove(OVERALL)
            .unwrap_or_else(|| SkillRow::new(OVERALL, Glicko::default(), clock.now_ms)))
    }

    fn refresh_seen(&mut self, clock: Clock) -> Result<()> {
        if self.seen.is_empty() {
            self.seen = self.store.attempted_since(clock.now_ms - SEEN_DAYS * DAY_MS)?;
        }
        Ok(())
    }

    pub fn pack_paths(dir: &Path) -> (PathBuf, PathBuf) {
        (dir.join("puzzles_core.sqlite"), dir.join("puzzles_full.sqlite"))
    }
}
