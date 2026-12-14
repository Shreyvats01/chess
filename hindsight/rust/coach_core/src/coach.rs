//! The coach: the one object the app talks to. It owns coach.sqlite, the
//! puzzle packs and the scheduler, and ties the model, planner, memory and
//! habits together. Every call takes a [`Clock`], so behaviour over days is
//! testable.

use std::{
    collections::{HashMap, HashSet},
    path::{Path, PathBuf},
};

use serde::{Deserialize, Serialize};
use shakmaty::Position;

use crate::{
    Error, Result, chess,
    glicko::Glicko,
    habits::{self, Streak},
    lessons::{self, Unit},
    memory::{self, CardMemory, Grade, LoggedReview, Memory},
    model::{self, MOMENT_RD, MomentFeatures, PUZZLE_RD},
    pack::{Pack, Puzzle, PuzzleFilter},
    planner::{self, Block, BlockKind, Plan},
    skills::{self, OVERALL, SkillDef, SkillGroup},
    store::{AttemptRow, CardKind, CardRow, DailyRow, EventRow, GameRow, LessonRow, SkillRow, Store},
    tagger, themes,
    util::{Clock, DAY_MS, Rng},
};

/// Puzzles attempted this recently are not served again.
const SEEN_DAYS: i64 = 90;
/// A solve faster than this, with no hints, counts as quick.
const QUICK_MS: u64 = 20_000;
/// Smallest loss (expected points) that makes a game moment a card.
const CARD_MIN_LOSS: f64 = 0.1;
/// Best and second best this far apart: the move is an only move.
const ONLY_MOVE_GAP: f64 = 0.15;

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

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum DrillKind {
    Puzzle,
    /// A card: a failed puzzle or a position from the player's game.
    Card,
    /// A lesson's concept card.
    Concept,
    /// A worked example: shown with the solution available.
    Example,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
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
    pub skill: Option<String>,
    pub skill_name: Option<String>,
    /// First-level hint: the idea.
    pub idea: String,
    pub why: String,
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
    /// "mistake", or "found" for a critical move the player got right.
    pub kind: String,
    /// The review's one-line explanation.
    pub note: String,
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
    pub moments: Vec<Moment>,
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

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Today {
    pub coach_line: String,
    pub streak: Streak,
    pub freezes: u32,
    pub xp_today: i64,
    pub goal_xp: i64,
    pub goal_met: bool,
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
        BlockKind::Lesson => format!("Lesson: {}", b.skill.as_deref().and_then(lessons::unit).map_or("", |u| u.title.as_str())),
        BlockKind::Focus => format!("Focus: {}", skill.unwrap_or("practice")),
        BlockKind::Mix => "Mixed practice".into(),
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
    if m.kind != "mistake" {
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

    // ------------------------------------------------------- puzzles --

    fn query(&mut self, filter: &PuzzleFilter, exclude: &HashSet<String>) -> Result<Option<Puzzle>> {
        for pack in [&self.full, &self.core].into_iter().flatten() {
            if let Some(p) = pack.sample(filter, 1, exclude, &mut self.rng)?.pop() {
                return Ok(Some(p));
            }
        }
        Ok(None)
    }

    /// A puzzle near `rating` for `skill` (or any theme), widening the
    /// window until something is found.
    fn find_puzzle(&mut self, rating: f64, skill: Option<&SkillDef>, theme: Option<&str>, extra_exclude: &[String]) -> Result<Option<Puzzle>> {
        let mut exclude = self.seen.clone();
        exclude.extend(extra_exclude.iter().cloned());
        let base = |lo: f64, hi: f64| {
            let mut f = PuzzleFilter::rating(lo as i32, hi as i32);
            if let Some(s) = skill {
                f.any = s.drill_any.iter().map(|t| t.to_string()).collect();
                f.all = s.drill_all.iter().map(|t| t.to_string()).collect();
            }
            if let Some(t) = theme {
                f.any = vec![t.to_string()];
            }
            f
        };
        for width in [60.0, 150.0, 300.0, 600.0, 3000.0] {
            if let Some(p) = self.query(&base(rating - width, rating + width), &exclude)? {
                return Ok(Some(p));
            }
        }
        // Everything near was seen: allow repeats rather than nothing.
        for width in [150.0, 3000.0] {
            let f = base(rating - width, rating + width);
            if let Some(p) = self.query(&f, &extra_exclude.iter().cloned().collect())? {
                return Ok(Some(p));
            }
        }
        Ok(None)
    }

    fn skill_rating(&self, skill: Option<&SkillDef>, clock: Clock) -> Result<Glicko> {
        let rows = self.store.skills()?;
        let overall = rows.get(OVERALL).map(|r| r.glicko).unwrap_or_default();
        Ok(match skill {
            Some(s) => model::skill_or_new(&rows, s.id, &overall, clock.now_ms).glicko,
            None => overall,
        })
    }

    fn puzzle_drill(&self, p: Puzzle, skill: Option<&SkillDef>, why: String, rated: bool) -> Drill {
        Drill {
            id: p.id.clone(),
            kind: DrillKind::Puzzle,
            idea: themes::idea_hint(&p.themes).to_string(),
            puzzle: Some(p),
            card_id: None,
            accepted: Vec::new(),
            note: None,
            unit: None,
            skill: skill.map(|s| s.id.to_string()),
            skill_name: skill.map(|s| s.name.to_string()),
            why,
            session: None,
            block: None,
            rated,
            step: 0,
            steps: 0,
        }
    }

    fn card_drill(&self, c: &CardRow, why: String) -> Drill {
        let skill = c.skill.as_deref().and_then(skills::skill);
        Drill {
            id: format!("card:{}", c.id),
            kind: DrillKind::Card,
            idea: themes::idea_hint(&c.themes).to_string(),
            puzzle: Some(Puzzle {
                id: c.reference.clone(),
                fen: c.fen.clone(),
                moves: c.moves.clone(),
                rating: c.rating,
                rd: MOMENT_RD as i32,
                popularity: 0,
                plays: 0,
                themes: c.themes.clone(),
                opening: None,
            }),
            card_id: Some(c.id),
            accepted: c.accepted.clone(),
            note: (!c.note.is_empty()).then(|| c.note.clone()),
            unit: None,
            skill: skill.map(|s| s.id.to_string()),
            skill_name: skill.map(|s| s.name.to_string()),
            why,
            session: None,
            block: None,
            rated: true,
            step: 0,
            steps: 0,
        }
    }

    /// The next puzzle for a training mode outside the daily session.
    pub fn next(&mut self, mode: &TrainMode, clock: Clock) -> Result<Option<Drill>> {
        self.refresh_seen(clock)?;
        let drill = match mode {
            TrainMode::Review => {
                let due = self.store.due_cards(clock.now_ms, 1)?;
                let card = match due.into_iter().next() {
                    Some(c) => Some(c),
                    None => self.store.new_mistake_cards(1)?.into_iter().next(),
                };
                card.map(|c| self.card_drill(&c, "Due for review.".into()))
            }
            TrainMode::Rush(i) => {
                let rating = 600.0 + 90.0 * f64::from(*i);
                let p = self.find_puzzle(rating, None, None, &[])?;
                p.map(|p| self.puzzle_drill(p, None, format!("Puzzle {} of the run.", i + 1), false))
            }
            TrainMode::Adaptive => {
                let g = self.skill_rating(None, clock)?;
                let p = self.find_puzzle(planner::pitch(&g, planner::TARGET, 0.0), None, None, &[])?;
                p.map(|p| self.puzzle_drill(p, None, "At your level.".into(), true))
            }
            TrainMode::Skill(id) => {
                let def = skills::skill(id).ok_or_else(|| Error::NotFound(id.clone()))?;
                let g = self.skill_rating(Some(def), clock)?;
                let p = self.find_puzzle(planner::pitch(&g, planner::TARGET, 0.0), Some(def), None, &[])?;
                p.map(|p| self.puzzle_drill(p, Some(def), format!("{}: at your level.", def.name), true))
            }
            TrainMode::Theme(key) => {
                let def = skills::SKILLS.iter().find(|s| s.evidence.contains(&key.as_str()));
                let g = self.skill_rating(def, clock)?;
                let name = themes::text(key).map_or(key.as_str(), |t| t.name);
                let p = self.find_puzzle(planner::pitch(&g, planner::TARGET, 0.0), None, Some(key), &[])?;
                p.map(|p| self.puzzle_drill(p, def, format!("{name}: at your level."), true))
            }
        };
        Ok(drill.map(|mut d| {
            d.rated = d.rated && !matches!(mode, TrainMode::Rush(_));
            self.pending.insert(d.id.clone(), d.clone());
            self.modes.insert(d.id.clone(), mode.tag().to_string());
            d
        }))
    }

    /// Records the result of a drill served by [`Coach::next`] or
    /// [`Coach::session_next`].
    pub fn record(&mut self, drill_id: &str, result: DrillResult, clock: Clock) -> Result<Feedback> {
        let drill = self.pending.remove(drill_id).ok_or_else(|| Error::NotFound(drill_id.to_string()))?;
        let mode = self.modes.remove(drill_id).unwrap_or_else(|| "session".into());
        self.store.begin()?;
        match self.record_inner(&drill, result, &mode, clock) {
            Ok(fb) => {
                self.store.commit()?;
                Ok(fb)
            }
            Err(e) => {
                self.store.rollback();
                Err(e)
            }
        }
    }

    fn record_inner(&mut self, drill: &Drill, result: DrillResult, mode: &str, clock: Clock) -> Result<Feedback> {
        let mut fb = self.apply_result(drill, result, mode, clock)?;
        if let Some(sid) = drill.session {
            self.advance_session(sid, drill, result, clock, &mut fb)?;
        }
        Ok(fb)
    }

    fn apply_result(&mut self, d: &Drill, r: DrillResult, mode: &str, clock: Clock) -> Result<Feedback> {
        let now = clock.now_ms;
        let day = clock.local_day();
        let mut fb = Feedback::default();
        let mut daily = self.store.daily(day)?;
        let was_met = daily.goal_met;
        daily.ms += i64::from(r.ms.min(10 * 60_000));

        match d.kind {
            DrillKind::Concept => {
                fb.xp = habits::XP_LESSON_STEP;
                if let Some(s) = &d.skill {
                    self.lesson_step(s, lessons::STEP_CONCEPT, 0, now)?;
                }
            }
            DrillKind::Example => {
                fb.xp = 5;
            }
            DrillKind::Card => {
                let id = d.card_id.expect("card drill");
                let mut card = self.store.card(id)?.ok_or_else(|| Error::NotFound(format!("card {id}")))?;
                let target = 30_000 + 15_000 * (card.moves.len() as u64 / 2).saturating_sub(1);
                let grade = Grade::for_attempt(r.success, r.hints, u64::from(r.ms), target);
                let state = card.memory.zip(card.last_ms);
                let s = self.memory.review(state, grade, now)?;
                if grade == Grade::Again && card.reps > 0 {
                    card.lapses += 1;
                }
                card.memory = Some(s.memory);
                card.due_ms = s.due_ms;
                card.last_ms = Some(now);
                card.reps += 1;
                self.store.update_card_schedule(&card)?;
                self.store.log_review(id, now, grade as u32, u64::from(r.ms))?;
                fb.next_review_days = Some(s.interval_days);
                fb.xp = habits::xp_for_review(grade);
                daily.reviews += 1;
                if let Some(def) = card.skill.as_deref().and_then(skills::skill) {
                    let score = model::puzzle_score(r.success, r.hints);
                    let rd = if card.kind == CardKind::Mistake { MOMENT_RD } else { PUZZLE_RD };
                    fb.skills = self.update_skills(&[def.id], f64::from(card.rating), rd, score, clock)?;
                }
            }
            DrillKind::Puzzle => {
                let p = d.puzzle.as_ref().expect("puzzle drill");
                self.seen.insert(p.id.clone());
                let mut overall = self.overall(clock)?;
                let before = overall.glicko.rating;
                let score = model::puzzle_score(r.success, r.hints);
                if d.rated {
                    model::apply(&mut overall, f64::from(p.rating), f64::from(p.rd.max(45)), score, now);
                    self.store.save_skill(&overall, day)?;
                    let mut ids: Vec<&str> = skills::skills_for_themes(p.themes.iter().map(String::as_str))
                        .iter()
                        .map(|s| s.id)
                        .collect();
                    if let Some(s) = d.skill.as_deref().and_then(skills::skill)
                        && !ids.contains(&s.id) {
                            ids.push(s.id);
                        }
                    fb.skills = self.update_skills(&ids, f64::from(p.rating), f64::from(p.rd.max(45)), score, clock)?;
                    fb.rating_before = Some(before);
                    fb.rating_after = Some(overall.glicko.rating);
                }
                self.store.add_attempt(&AttemptRow {
                    pid: p.id.clone(),
                    at_ms: now,
                    day,
                    rating: p.rating,
                    themes: p.themes.clone(),
                    success: r.success,
                    ms: u64::from(r.ms),
                    hints: r.hints,
                    mode: mode.to_string(),
                    before,
                    after: overall.glicko.rating,
                })?;
                daily.puzzles += 1;
                if r.success {
                    daily.solved += 1;
                }
                fb.xp = habits::xp_for_puzzle(r.success, r.hints);
                if !r.success || r.hints >= 3 {
                    fb.next_review_days = self.add_failed_puzzle_card(p, d.skill.as_deref(), clock)?;
                }
            }
        }

        daily.xp += fb.xp;
        let goal = self.goal_xp()?;
        if !was_met && daily.xp >= goal {
            daily.goal_met = true;
            fb.goal_met_now = true;
        }
        self.store.save_daily(&daily)?;
        if fb.goal_met_now {
            let s = self.streak(clock)?;
            if s.current > 0 && s.current % habits::FREEZE_EVERY == 0 {
                let f: u32 = self.store.get_json("freezes")?.unwrap_or(0);
                self.store.set_json("freezes", &(f + 1).min(habits::MAX_FREEZES))?;
            }
        }
        fb.streak = self.streak(clock)?;
        Ok(fb)
    }

    fn update_skills(&mut self, ids: &[&str], rating: f64, rd: f64, score: f64, clock: Clock) -> Result<Vec<SkillChange>> {
        let rows = self.store.skills()?;
        let overall = rows.get(OVERALL).map(|r| r.glicko).unwrap_or_default();
        let mut out = Vec::new();
        for id in ids {
            let mut row = model::skill_or_new(&rows, id, &overall, clock.now_ms);
            let before = row.glicko.rating;
            model::apply(&mut row, rating, rd, score, clock.now_ms);
            self.store.save_skill(&row, clock.local_day())?;
            out.push(SkillChange {
                skill: id.to_string(),
                name: skills::skill(id).map_or(*id, |s| s.name).to_string(),
                before,
                after: row.glicko.rating,
            });
        }
        Ok(out)
    }

    /// Keeps a failed puzzle for spaced review. Returns the days until it
    /// comes back, or None when it was already kept.
    fn add_failed_puzzle_card(&mut self, p: &Puzzle, skill: Option<&str>, clock: Clock) -> Result<Option<f32>> {
        let skill = skill
            .map(str::to_string)
            .or_else(|| skills::skills_for_themes(p.themes.iter().map(String::as_str)).first().map(|s| s.id.to_string()));
        let first = self.memory.review(None, Grade::Again, clock.now_ms)?;
        let tomorrow = (clock.local_day() + 1) * DAY_MS - i64::from(clock.utc_offset_min) * 60_000 + 4 * 3_600_000;
        let card = CardRow {
            id: 0,
            kind: CardKind::Puzzle,
            reference: format!("puzzle:{}", p.id),
            fen: p.fen.clone(),
            moves: p.moves.clone(),
            accepted: Vec::new(),
            themes: p.themes.clone(),
            skill,
            rating: p.rating,
            note: String::new(),
            game: None,
            memory: None,
            due_ms: first.due_ms.max(tomorrow),
            last_ms: None,
            reps: 0,
            lapses: 0,
            created_ms: clock.now_ms,
        };
        let (id, fresh) = self.store.add_card(&card)?;
        if fresh {
            let mut c = card;
            c.id = id;
            c.memory = Some(first.memory);
            c.last_ms = Some(clock.now_ms);
            c.reps = 1;
            self.store.update_card_schedule(&c)?;
            self.store.log_review(id, clock.now_ms, Grade::Again as u32, 0)?;
            #[allow(clippy::cast_possible_truncation, clippy::cast_precision_loss)]
            return Ok(Some((c.due_ms - clock.now_ms) as f32 / DAY_MS as f32));
        }
        Ok(None)
    }

    fn lesson_step(&self, skill: &str, step: u32, stars: u32, now: i64) -> Result<()> {
        let mut all = self.store.lessons()?;
        let row = all.remove(skill).unwrap_or_default();
        if step > row.step || stars > row.stars {
            self.store.save_lesson(
                skill,
                &LessonRow { step: row.step.max(step), stars: row.stars.max(stars), updated_ms: now },
            )?;
        }
        Ok(())
    }

    // ------------------------------------------------------ sessions --

    fn plan_inputs_and_plan(&mut self, budget: u32, clock: Clock) -> Result<Plan> {
        let skills = self.store.skills()?;
        let overall = skills.get(OVERALL).map(|r| r.glicko).unwrap_or_default();
        let lessons = self.store.lessons()?;
        let arms = self.store.arms()?;
        let inputs = planner::Inputs {
            budget_min: budget,
            now_ms: clock.now_ms,
            overall,
            skills: &skills,
            due_cards: self.store.count_due(clock.now_ms)?,
            new_mistakes: self.store.new_mistake_cards(50)?.len() as u32,
            lessons: &lessons,
            arms: &arms,
            has_puzzles: self.has_puzzles(),
            placement_done: self.placement_done()?,
            games: self.store.games(10_000)?.len() as u32,
        };
        Ok(planner::plan(&inputs, &mut self.rng))
    }

    /// Starts a new session for today with `budget_min` minutes.
    pub fn start_session(&mut self, budget_min: Option<u32>, clock: Clock) -> Result<SessionView> {
        let budget = match budget_min {
            Some(b) => {
                self.set_budget_min(b)?;
                b
            }
            None => self.budget_min()?,
        };
        let plan = self.plan_inputs_and_plan(budget, clock)?;
        let id = self.store.add_session(clock.local_day(), clock.now_ms, &serde_json::to_string(&plan)?, "daily")?;
        Ok(self.session_view(id, &plan, false))
    }

    /// A lesson from the skill path, run as its own short session: the
    /// concept, two worked examples, then practice. Drive it with
    /// [`Coach::session_next`].
    pub fn start_lesson(&mut self, skill: &str, clock: Clock) -> Result<SessionView> {
        let def = skills::skill(skill).ok_or_else(|| Error::NotFound(skill.into()))?;
        let rating = self.skill_rating(Some(def), clock)?.rating;
        let plan = planner::lesson_plan(def.id, rating, clock.now_ms).ok_or_else(|| Error::NotFound(skill.into()))?;
        let id = self.store.add_session(clock.local_day(), clock.now_ms, &serde_json::to_string(&plan)?, "lesson")?;
        Ok(self.session_view(id, &plan, false))
    }

    fn load_plan(&self, id: i64) -> Result<(Plan, bool)> {
        let (_, json, done, _) = self.store.session(id)?.ok_or_else(|| Error::NotFound(format!("session {id}")))?;
        Ok((serde_json::from_str(&json)?, done))
    }

    fn session_view(&self, id: i64, plan: &Plan, done: bool) -> SessionView {
        SessionView {
            id,
            budget_min: plan.budget_min,
            blocks: plan
                .blocks
                .iter()
                .map(|b| BlockView {
                    kind: b.kind,
                    title: block_title(b),
                    why: b.why.clone(),
                    skill_name: b.skill.as_deref().and_then(skills::skill).map(|s| s.name.to_string()),
                    count: b.count,
                    done: b.done,
                    solved: b.solved,
                })
                .collect(),
            done,
            xp: plan.xp,
            step: plan.done(),
            steps: plan.total(),
        }
    }

    pub fn session(&self, id: i64) -> Result<SessionView> {
        let (plan, done) = self.load_plan(id)?;
        Ok(self.session_view(id, &plan, done))
    }

    /// The next drill of a session, or None when it is finished.
    pub fn session_next(&mut self, id: i64, clock: Clock) -> Result<Option<Drill>> {
        self.refresh_seen(clock)?;
        let (mut plan, done) = self.load_plan(id)?;
        if done {
            return Ok(None);
        }
        loop {
            let Some(bi) = plan.current() else {
                self.finish_session(id, &mut plan, clock)?;
                return Ok(None);
            };
            match self.drill_for_block(&mut plan, bi, clock)? {
                Some(mut d) => {
                    d.session = Some(id);
                    d.block = Some(plan.blocks[bi].kind);
                    d.why = plan.blocks[bi].why.clone();
                    d.step = plan.done() + 1;
                    d.steps = plan.total();
                    plan.served.push(d.id.clone());
                    self.store.save_session(id, &serde_json::to_string(&plan)?, false, plan.xp)?;
                    self.pending.insert(d.id.clone(), d.clone());
                    return Ok(Some(d));
                }
                None => {
                    // Nothing left for this block (no cards, no puzzles): skip it.
                    let b = &mut plan.blocks[bi];
                    b.count = b.done;
                }
            }
        }
    }

    fn drill_for_block(&mut self, plan: &mut Plan, bi: usize, clock: Clock) -> Result<Option<Drill>> {
        let block = plan.blocks[bi].clone();
        let served = plan.served.clone();
        let skill = block.skill.as_deref().and_then(skills::skill);
        match block.kind {
            BlockKind::Review => {
                let cards = self.store.due_cards(clock.now_ms, 50)?;
                Ok(cards
                    .iter()
                    .find(|c| !served.contains(&format!("card:{}", c.id)))
                    .map(|c| self.card_drill(c, String::new())))
            }
            BlockKind::OwnMistakes => {
                let cards = self.store.new_mistake_cards(50)?;
                Ok(cards
                    .iter()
                    .find(|c| !served.contains(&format!("card:{}", c.id)))
                    .map(|c| self.card_drill(c, String::new())))
            }
            BlockKind::Lesson => {
                let def = skill.expect("lesson skill");
                let unit = lessons::unit(def.id).expect("unit").clone();
                if block.done == 0 {
                    return Ok(Some(Drill {
                        id: format!("concept:{}", def.id),
                        kind: DrillKind::Concept,
                        puzzle: None,
                        card_id: None,
                        accepted: Vec::new(),
                        note: None,
                        unit: Some(unit),
                        skill: Some(def.id.to_string()),
                        skill_name: Some(def.name.to_string()),
                        idea: String::new(),
                        why: String::new(),
                        session: None,
                        block: None,
                        rated: false,
                        step: 0,
                        steps: 0,
                    }));
                }
                let g = self.skill_rating(Some(def), clock)?;
                if block.done <= lessons::EXAMPLES {
                    let r = planner::pitch(&g, 0.85, plan.offset);
                    let mut f = PuzzleFilter::rating((r - 400.0) as i32, (r + 100.0) as i32);
                    f.any = def.drill_any.iter().map(|t| t.to_string()).collect();
                    f.all = def.drill_all.iter().map(|t| t.to_string()).collect();
                    let mut examples = Vec::new();
                    for pack in [&self.core, &self.full].into_iter().flatten() {
                        examples = pack.examples(&f, 10)?;
                        if !examples.is_empty() {
                            break;
                        }
                    }
                    if let Some(p) = examples.into_iter().find(|p| !served.contains(&p.id)) {
                        let mut d = self.puzzle_drill(p, Some(def), String::new(), false);
                        d.kind = DrillKind::Example;
                        d.unit = Some(unit);
                        return Ok(Some(d));
                    }
                }
                let r = planner::pitch(&g, block.target, plan.offset);
                Ok(self.find_puzzle(r, Some(def), None, &served)?.map(|p| {
                    let mut d = self.puzzle_drill(p, Some(def), String::new(), true);
                    d.unit = Some(unit);
                    d
                }))
            }
            BlockKind::Placement => {
                const SPREAD: [&str; 10] = [
                    "forks", "mates", "loose_pieces", "pins", "back_rank", "discovered", "defenders", "pawns",
                    "king_attack", "calculation",
                ];
                let def = skills::skill(SPREAD[block.done as usize % SPREAD.len()]);
                let g = self.skill_rating(None, clock)?;
                let r = planner::pitch(&g, block.target, 0.0);
                Ok(self.find_puzzle(r, def, None, &served)?.map(|p| self.puzzle_drill(p, def, String::new(), true)))
            }
            BlockKind::Warmup => {
                let g = self.skill_rating(None, clock)?;
                let r = planner::pitch(&g, block.target, 0.0);
                Ok(self.find_puzzle(r, None, None, &served)?.map(|p| self.puzzle_drill(p, None, String::new(), true)))
            }
            BlockKind::Focus => {
                let g = self.skill_rating(skill, clock)?;
                let r = planner::pitch(&g, block.target, plan.offset);
                Ok(self.find_puzzle(r, skill, None, &served)?.map(|p| self.puzzle_drill(p, skill, String::new(), true)))
            }
            BlockKind::Mix => {
                let pick = if block.mix.is_empty() {
                    None
                } else {
                    skills::skill(&block.mix[block.done as usize % block.mix.len()])
                };
                let g = self.skill_rating(pick, clock)?;
                let r = planner::pitch(&g, block.target, plan.offset);
                Ok(self.find_puzzle(r, pick, None, &served)?.map(|p| self.puzzle_drill(p, pick, String::new(), true)))
            }
        }
    }

    fn advance_session(&mut self, id: i64, d: &Drill, r: DrillResult, clock: Clock, fb: &mut Feedback) -> Result<()> {
        let (mut plan, done) = self.load_plan(id)?;
        if done {
            return Ok(());
        }
        let Some(bi) = plan.blocks.iter().position(|b| Some(b.kind) == d.block && !b.finished()) else {
            return Ok(());
        };
        let rated = matches!(d.kind, DrillKind::Puzzle | DrillKind::Card);
        {
            let b = &mut plan.blocks[bi];
            b.done += 1;
            b.ms += i64::from(r.ms);
            if r.success && rated {
                b.solved += 1;
            }
        }
        if rated && d.rated {
            plan.adapt(r.success, r.success && r.hints == 0 && u64::from(r.ms) < QUICK_MS);
        }
        plan.xp += fb.xp;
        let b = plan.blocks[bi].clone();
        if b.kind == BlockKind::Lesson
            && let Some(skill) = &b.skill {
                let examples_done = b.done > lessons::EXAMPLES;
                let practice_done = b.done >= b.count;
                let practice_solved = b.solved;
                if practice_done {
                    self.lesson_step(skill, lessons::STEP_PRACTICE, practice_solved.min(3), clock.now_ms)?;
                    fb.xp += habits::XP_LESSON_STEP;
                } else if examples_done {
                    self.lesson_step(skill, lessons::STEP_EXAMPLES, 0, clock.now_ms)?;
                }
            }
        if b.kind == BlockKind::Placement && b.finished() {
            self.store.set_json("placement_done", &true)?;
        }
        if plan.is_finished() {
            self.finish_session(id, &mut plan, clock)?;
            fb.session_done = true;
            fb.xp += habits::XP_SESSION_DONE;
            let mut daily = self.store.daily(clock.local_day())?;
            daily.xp += habits::XP_SESSION_DONE;
            if !daily.goal_met && daily.xp >= self.goal_xp()? {
                daily.goal_met = true;
                fb.goal_met_now = true;
            }
            self.store.save_daily(&daily)?;
            fb.streak = self.streak(clock)?;
        } else {
            self.store.save_session(id, &serde_json::to_string(&plan)?, false, plan.xp)?;
        }
        fb.session_xp = plan.xp;
        Ok(())
    }

    fn finish_session(&mut self, id: i64, plan: &mut Plan, clock: Clock) -> Result<()> {
        // Bandit reward: rating gained per minute in the focus blocks.
        if let (Some(focus), Some(activity)) = (plan.focus.clone(), plan.activity.clone()) {
            let rows = self.store.skills()?;
            let blocks: Vec<&Block> = plan
                .blocks
                .iter()
                .filter(|b| matches!(b.kind, BlockKind::Focus | BlockKind::Lesson) && b.skill.as_deref() == Some(focus.as_str()))
                .collect();
            let before = blocks.iter().find_map(|b| b.rating_before);
            let minutes = blocks.iter().map(|b| b.ms).sum::<i64>() as f64 / 60_000.0;
            if let (Some(before), Some(row)) = (before, rows.get(&focus))
                && minutes > 0.5 {
                    let reward = ((row.glicko.rating - before) / minutes / 10.0).clamp(-3.0, 3.0);
                    let mut arms = self.store.arms()?;
                    let arm = arms.entry(activity.clone()).or_default();
                    arm.add(reward);
                    self.store.save_arm(&activity, arm)?;
                }
        }
        plan.xp += habits::XP_SESSION_DONE;
        self.store.save_session(id, &serde_json::to_string(plan)?, true, plan.xp)?;
        let _ = clock;
        Ok(())
    }

    // --------------------------------------------------------- games --

    /// Learns from a reviewed game: tags each moment, updates the skills
    /// and their costs, and turns mistakes into cards.
    pub fn ingest_game(&mut self, g: &GameDigest, clock: Clock) -> Result<IngestReport> {
        let mut report = IngestReport { already_known: self.store.has_game(&g.id)?, ..IngestReport::default() };
        if report.already_known {
            return Ok(report);
        }
        let rows = self.store.skills()?;
        let overall = rows.get(OVERALL).map(|r| r.glicko).unwrap_or_default();
        let player = overall.rating;
        let mut losses: HashMap<&'static str, f64> = HashMap::new();
        let mut touched: HashMap<&'static str, (SkillRow, f64)> = HashMap::new();
        let mut events = Vec::new();
        let mut cards = Vec::new();

        for m in &g.moments {
            let Ok(start) = chess::parse_fen(&m.fen) else { continue };
            let prev = match (&m.prev_fen, &m.prev_move) {
                (Some(f), Some(mv)) => chess::parse_fen(f).ok().map(|p| (p, mv.clone())),
                _ => None,
            };
            let best_line: Vec<String> = m.best_line.iter().take(6).cloned().collect();
            let missed = tagger::tag(&start, &best_line, prev.as_ref().map(|(p, mv)| (p, mv.as_str()))).unwrap_or_default();
            let allowed = chess::legal_move(&start, &m.played)
                .ok()
                .map(|mv| {
                    let mut after = start.clone();
                    after.play_unchecked(mv);
                    let punish: Vec<String> = m.punish_line.iter().take(6).cloned().collect();
                    tagger::tag(&after, &punish, Some((&start, m.played.as_str()))).unwrap_or_default()
                })
                .unwrap_or_default();
            let ids = moment_skills(m, &missed, &allowed, g.base_ms);
            let forcing = chess::legal_move(&start, &m.best).is_ok_and(|mv| {
                let mut after = start.clone();
                after.play_unchecked(mv);
                mv.is_capture() || after.is_check()
            });
            let features = MomentFeatures {
                forcing,
                depth: best_line.len().div_ceil(2) as u32,
                only_move_gap: m.only_move_gap,
            };
            let difficulty = model::moment_difficulty(player, &features);
            let score = if m.kind == "found" { 1.0 } else { 0.0 };
            for id in &ids {
                let entry = touched
                    .entry(id)
                    .or_insert_with(|| {
                        let row = model::skill_or_new(&rows, id, &overall, clock.now_ms);
                        let before = row.glicko.rating;
                        (row, before)
                    });
                model::apply(&mut entry.0, difficulty, MOMENT_RD, score, clock.now_ms);
                if m.kind == "mistake" {
                    *losses.entry(id).or_default() += m.ep_loss / ids.len() as f64;
                }
            }
            if m.kind == "mistake" {
                report.mistakes += 1;
            } else {
                report.found += 1;
            }
            let theme_list: Vec<String> = missed.iter().map(|t| t.to_string()).collect();
            events.push(EventRow {
                game: g.id.clone(),
                ply: m.ply,
                kind: m.kind.clone(),
                fen: m.fen.clone(),
                played: m.played.clone(),
                best: m.best.clone(),
                ep_loss: m.ep_loss,
                class: m.class.clone(),
                phase: m.phase.clone(),
                motif: m.motif.clone(),
                themes: theme_list.clone(),
                skills: ids.iter().map(|s| s.to_string()).collect(),
                clock_ms: m.clock_ms,
                at_ms: clock.now_ms,
            });
            if m.kind == "mistake" && m.ep_loss >= CARD_MIN_LOSS
                && let (Some(pf), Some(pm)) = (&m.prev_fen, &m.prev_move) {
                    let solver = if m.only_move_gap >= ONLY_MOVE_GAP && forcing { 3 } else { 1 };
                    let take = best_line.len().min(2 * solver - 1);
                    let take = if take.is_multiple_of(2) { take - 1 } else { take };
                    let mut moves = vec![pm.clone()];
                    moves.extend(best_line.iter().take(take.max(1)).cloned());
                    if best_line.is_empty() {
                        moves.push(m.best.clone());
                    }
                    let mut card_themes = theme_list.clone();
                    if let Some(skill_theme) = ids.first().and_then(|s| skills::skill(s)).and_then(|s| s.drill_any.first())
                        && card_themes.is_empty() {
                            card_themes.push(skill_theme.to_string());
                        }
                    cards.push(CardRow {
                        id: 0,
                        kind: CardKind::Mistake,
                        reference: format!("game:{}:{}", g.id, m.ply),
                        fen: pf.clone(),
                        moves,
                        accepted: m.accepted.clone(),
                        themes: card_themes,
                        skill: ids.first().map(|s| s.to_string()),
                        rating: difficulty.round() as i32,
                        note: m.note.clone(),
                        game: Some(g.id.clone()),
                        memory: None,
                        due_ms: clock.now_ms,
                        last_ms: None,
                        reps: 0,
                        lapses: 0,
                        created_ms: clock.now_ms,
                    });
                }
        }

        let day = clock.local_day();
        let game_row = GameRow {
            id: g.id.clone(),
            site: g.site.clone(),
            played_ms: g.played_ms,
            added_ms: clock.now_ms,
            side: g.side.clone(),
            result: g.result,
            accuracy: g.accuracy,
            opponent: g.opponent.clone(),
            opponent_rating: g.opponent_rating,
            opening: g.opening.clone(),
            time_control: g.time_control.clone(),
            plies: g.plies,
            mistakes: g.moments.iter().filter(|m| m.kind == "mistake" && m.class != "blunder").count() as u32,
            blunders: g.moments.iter().filter(|m| m.kind == "mistake" && m.class == "blunder").count() as u32,
            ep_lost: g.moments.iter().filter(|m| m.kind == "mistake").map(|m| m.ep_loss).sum(),
            accuracy_by_phase: [g.accuracy_opening, g.accuracy_middlegame, g.accuracy_endgame],
        };
        self.store.tx(|s| {
            s.add_game(&game_row)?;
            for e in &events {
                s.add_event(e)?;
            }
            for c in &cards {
                if s.add_card(c)?.1 {
                    report.cards_created += 1;
                }
            }
            // Impact: every skill gets this game's loss (most get zero).
            let mut all = s.skills()?;
            for def in skills::SKILLS {
                let mut row = match touched.get(def.id) {
                    Some((r, _)) => r.clone(),
                    None => match all.remove(def.id) {
                        Some(r) => r,
                        None => continue, // no evidence yet: nothing to average
                    },
                };
                model::update_impact(&mut row, losses.get(def.id).copied().unwrap_or(0.0));
                s.save_skill(&row, day)?;
            }
            Ok(())
        })?;
        let mut changes: Vec<SkillChange> = touched
            .iter()
            .map(|(id, (row, before))| SkillChange {
                skill: id.to_string(),
                name: skills::skill(id).map_or(*id, |s| s.name).to_string(),
                before: *before,
                after: row.glicko.rating,
            })
            .collect();
        changes.sort_by(|a, b| a.skill.cmp(&b.skill));
        report.skills = changes;
        let mut costs: Vec<Cost> = losses
            .into_iter()
            .filter(|(_, l)| *l > 0.0)
            .map(|(id, l)| Cost { skill: id.to_string(), name: skills::skill(id).map_or(id, |s| s.name).to_string(), points: l })
            .collect();
        costs.sort_by(|a, b| b.points.total_cmp(&a.points));
        report.costs = costs;

        let mut daily = self.store.daily(day)?;
        daily.xp += habits::XP_GAME_LEARNED;
        report.xp = habits::XP_GAME_LEARNED;
        if !daily.goal_met && daily.xp >= self.goal_xp()? {
            daily.goal_met = true;
        }
        self.store.save_daily(&daily)?;
        Ok(report)
    }

    /// Cards made from a game (for "Learn from this game").
    pub fn game_drills(&mut self, game: &str) -> Result<Vec<Drill>> {
        let cards = self.store.cards_for_game(game)?;
        let drills: Vec<Drill> = cards.iter().map(|c| self.card_drill(c, "From this game.".into())).collect();
        for d in &drills {
            self.pending.insert(d.id.clone(), d.clone());
        }
        Ok(drills)
    }

    // ------------------------------------------------------- habits --

    fn settle_days(&self, clock: Clock) -> Result<()> {
        let today = clock.local_day();
        let Some(last) = self.store.get_json::<i64>("settled_day")? else {
            return self.store.set_json("settled_day", &(today - 1));
        };
        if last >= today - 1 {
            return Ok(());
        }
        let days = self.store.daily_range(last - 400, today)?;
        let freezes: u32 = self.store.get_json("freezes")?.unwrap_or(0);
        let (frozen, left) = habits::settle(&days, last, today, freezes);
        for d in frozen {
            let mut row = self.store.daily(d)?;
            row.freeze_used = true;
            self.store.save_daily(&row)?;
        }
        self.store.set_json("freezes", &left)?;
        self.store.set_json("settled_day", &(today - 1))?;
        Ok(())
    }

    pub fn streak(&self, clock: Clock) -> Result<Streak> {
        let today = clock.local_day();
        Ok(habits::streak(&self.store.daily_range(today - 1000, today)?, today))
    }

    fn weekly(&self, clock: Clock) -> Result<Weekly> {
        let today = clock.local_day();
        let days: Vec<DailyRow> = self.store.daily_range(today - 6, today)?;
        let mut w = Weekly {
            xp: days.iter().map(|d| d.xp).sum(),
            active_days: days.iter().filter(|d| d.xp > 0).count() as u32,
            puzzles: days.iter().map(|d| d.puzzles).sum(),
            solved: days.iter().map(|d| d.solved).sum(),
            reviews: days.iter().map(|d| d.reviews).sum(),
            minutes: days.iter().map(|d| d.ms).sum::<i64>() as f64 / 60_000.0,
            ..Weekly::default()
        };
        let now = self.store.skills()?;
        let then = self.store.skills_as_of(today - 7)?;
        if let (Some(n), Some(t)) = (now.get(OVERALL), then.get(OVERALL)) {
            w.rating_change = n.glicko.rating - t.0;
        }
        w.most_improved = skills::SKILLS
            .iter()
            .filter_map(|s| {
                let n = now.get(s.id)?;
                let before = then.get(s.id).map_or(n.glicko.rating, |t| t.0);
                Some(SkillChange { skill: s.id.into(), name: s.name.into(), before, after: n.glicko.rating })
            })
            .filter(|c| c.after - c.before >= 10.0)
            .max_by(|a, b| (a.after - a.before).total_cmp(&(b.after - b.before)));
        Ok(w)
    }

    fn coach_line(&self, t: &Today, costs: &[Cost], clock: Clock) -> Result<String> {
        if !t.has_puzzles && t.games == 0 {
            return Ok("Analyse a game or get the puzzle library to start training.".into());
        }
        if t.has_puzzles && !t.placement_done {
            return Ok("Welcome! Start with ten puzzles so I can find your level.".into());
        }
        if t.goal_met {
            return Ok("Goal done for today. Anything more is a bonus.".into());
        }
        if let Some(c) = costs.first().filter(|c| c.points >= 0.02) {
            return Ok(format!("{} cost you the most lately: about {:.2} points a game. Let's work on it.", c.name, c.points));
        }
        if t.streak.current > 0 {
            let left = (t.goal_xp - t.xp_today).max(0);
            return Ok(format!("Keep your {}-day streak going: {left} XP to go today.", t.streak.current));
        }
        if t.due_cards > 0 {
            return Ok(format!("{} positions are ready for review.", t.due_cards));
        }
        let _ = clock;
        Ok("A few minutes a day adds up. Let's train.".into())
    }

    /// Everything the Today tab shows.
    pub fn today(&mut self, clock: Clock) -> Result<Today> {
        self.settle_days(clock)?;
        let day = clock.local_day();
        let daily = self.store.daily(day)?;
        let skills_rows = self.store.skills()?;
        let overall = skills_rows.get(OVERALL).map(|r| r.glicko).unwrap_or_default();
        let session = match self.store.session_for_day(day)? {
            Some(id) => Some(self.session(id)?),
            None => None,
        };
        let mut t = Today {
            coach_line: String::new(),
            streak: self.streak(clock)?,
            freezes: self.store.get_json("freezes")?.unwrap_or(0),
            xp_today: daily.xp,
            goal_xp: self.goal_xp()?,
            goal_met: daily.goal_met,
            due_cards: self.store.count_due(clock.now_ms)?,
            new_mistakes: self.store.new_mistake_cards(100)?.len() as u32,
            budget_min: self.budget_min()?,
            session,
            has_puzzles: self.has_puzzles(),
            placement_done: self.placement_done()?,
            games: self.store.games(100_000)?.len() as u32,
            rating: overall.rating,
            rating_rd: overall.rd,
            weekly: self.weekly(clock)?,
        };
        let costs = self.costs()?;
        t.coach_line = self.coach_line(&t, &costs, clock)?;
        Ok(t)
    }

    fn costs(&self) -> Result<Vec<Cost>> {
        let rows = self.store.skills()?;
        let mut costs: Vec<Cost> = skills::SKILLS
            .iter()
            .filter_map(|s| rows.get(s.id).filter(|r| r.impact_games >= 3).map(|r| (s, r)))
            .map(|(s, r)| Cost { skill: s.id.into(), name: s.name.into(), points: r.impact })
            .filter(|c| c.points > 0.005)
            .collect();
        costs.sort_by(|a, b| b.points.total_cmp(&a.points));
        Ok(costs)
    }

    // ----------------------------------------------------- progress --

    pub fn progress(&self, clock: Clock) -> Result<Progress> {
        let today = clock.local_day();
        let rows = self.store.skills()?;
        let overall = rows.get(OVERALL).map(|r| r.glicko).unwrap_or_default();
        let then = self.store.skills_as_of(today - 30)?;
        let lessons = self.store.lessons()?;
        let mut skills_view: Vec<SkillView> = skills::SKILLS
            .iter()
            .map(|s| {
                let row = model::skill_or_new(&rows, s.id, &overall, clock.now_ms);
                SkillView {
                    id: s.id.into(),
                    name: s.name.into(),
                    blurb: s.blurb.into(),
                    group: group_name(s.group).into(),
                    rating: row.glicko.rating,
                    rd: row.glicko.rd,
                    provisional: row.glicko.rd > 110.0 || row.n < 5,
                    evidence: row.n,
                    points_per_game: row.impact,
                    games: row.impact_games,
                    priority: model::priority(&row, &overall),
                    change_30d: then.get(s.id).map_or(0.0, |t| row.glicko.rating - t.0),
                    lesson_step: lessons.get(s.id).map_or(0, |l| l.step),
                }
            })
            .collect();
        skills_view.sort_by(|a, b| b.priority.total_cmp(&a.priority));

        let games = self.store.games(500)?;
        let n = games.len() as f64;
        let mut summary = GamesSummary { games: games.len() as u32, ..GamesSummary::default() };
        if !games.is_empty() {
            let acc: Vec<f64> = games.iter().filter_map(|g| g.accuracy).collect();
            summary.accuracy = (!acc.is_empty()).then(|| acc.iter().sum::<f64>() / acc.len() as f64);
            summary.recent_accuracy = games.iter().take(20).filter_map(|g| g.accuracy).collect::<Vec<_>>().into_iter().rev().collect();
            summary.mistakes_per_game = games.iter().map(|g| f64::from(g.mistakes)).sum::<f64>() / n;
            summary.blunders_per_game = games.iter().map(|g| f64::from(g.blunders)).sum::<f64>() / n;
            summary.accuracy_by_phase = (0..3)
                .map(|i| {
                    let v: Vec<f64> = games.iter().filter_map(|g| g.accuracy_by_phase[i]).collect();
                    (!v.is_empty()).then(|| v.iter().sum::<f64>() / v.len() as f64)
                })
                .collect();
            let events = self.store.events(None)?;
            let mistakes: Vec<&EventRow> = events.iter().filter(|e| e.kind == "mistake").collect();
            let total: f64 = mistakes.iter().map(|e| e.ep_loss).sum();
            let tt: Vec<&&EventRow> = mistakes.iter().filter(|e| e.skills.iter().any(|s| s == "time")).collect();
            summary.time_trouble_mistakes = tt.len() as u32;
            summary.time_trouble_share = if total > 0.0 { tt.iter().map(|e| e.ep_loss).sum::<f64>() / total } else { 0.0 };
        }

        let mut by_opening: HashMap<String, (u32, f64, Vec<f64>)> = HashMap::new();
        for g in &games {
            let (Some(o), Some(r)) = (&g.opening, g.result) else { continue };
            let family = o.split(':').next().unwrap_or(o).trim().to_string();
            let e = by_opening.entry(family).or_default();
            e.0 += 1;
            e.1 += r;
            if let Some(a) = g.accuracy {
                e.2.push(a);
            }
        }
        let mut openings: Vec<OpeningView> = by_opening
            .into_iter()
            .map(|(name, (games, score, acc))| OpeningView {
                name,
                games,
                score: score / f64::from(games),
                accuracy: (!acc.is_empty()).then(|| acc.iter().sum::<f64>() / acc.len() as f64),
            })
            .collect();
        openings.sort_by(|a, b| b.games.cmp(&a.games).then(a.name.cmp(&b.name)));

        let recent = self.store.attempts_since(clock.now_ms - 30 * DAY_MS)?;
        Ok(Progress {
            rating: overall.rating,
            rating_rd: overall.rd,
            rating_history: self.store.skill_history(OVERALL, today - 180)?.into_iter().map(|(d, r, _, _)| (d, r)).collect(),
            skills: skills_view,
            costs: self.costs()?,
            games: summary,
            openings,
            puzzles: u32::try_from(self.store.attempt_count()?).unwrap_or(u32::MAX),
            puzzles_30d: recent.len() as u32,
            puzzles_solved_30d: recent.iter().filter(|a| a.success).count() as u32,
            cards: self.store.count_cards()?,
            due_cards: self.store.count_due(clock.now_ms)?,
            reviews: u32::try_from(self.store.review_count()?).unwrap_or(u32::MAX),
        })
    }

    /// The skill path, most useful unit first.
    pub fn path(&self, clock: Clock) -> Result<Vec<PathUnit>> {
        let rows = self.store.skills()?;
        let overall = rows.get(OVERALL).map(|r| r.glicko).unwrap_or_default();
        let lessons_rows = self.store.lessons()?;
        let ranked = model::ranked(&rows, &overall, clock.now_ms);
        let has_games = rows.values().any(|r| r.impact_games > 0);
        let mut out: Vec<(f64, PathUnit)> = lessons::units()
            .iter()
            .map(|u| {
                let def = skills::skill(&u.skill).expect("unit skill");
                let l = lessons_rows.get(&u.skill).copied().unwrap_or_default();
                let prio = ranked.iter().find(|(d, _, _)| d.id == def.id).map_or(0.0, |(_, _, p)| *p);
                let row = model::skill_or_new(&rows, def.id, &overall, clock.now_ms);
                let key = if has_games { prio / f64::from(u.tier).sqrt() } else { 1.0 / f64::from(u.tier) + prio };
                (
                    key,
                    PathUnit {
                        unit: u.clone(),
                        skill_name: def.name.into(),
                        step: l.step,
                        stars: l.stars,
                        complete: lessons::is_complete(l.step),
                        recommended: false,
                        rating: row.glicko.rating,
                    },
                )
            })
            .collect();
        out.sort_by(|a, b| a.1.complete.cmp(&b.1.complete).then(b.0.total_cmp(&a.0)));
        let mut units: Vec<PathUnit> = out.into_iter().map(|(_, u)| u).collect();
        if let Some(first) = units.iter_mut().find(|u| !u.complete) {
            first.recommended = true;
        }
        Ok(units)
    }

    /// A lesson outside a session: the concept, then examples and practice
    /// through [`TrainMode::Skill`].
    pub fn lesson_concept(&mut self, skill: &str) -> Result<Drill> {
        let def = skills::skill(skill).ok_or_else(|| Error::NotFound(skill.into()))?;
        let unit = lessons::unit(skill).ok_or_else(|| Error::NotFound(skill.into()))?.clone();
        let d = Drill {
            id: format!("concept:{skill}"),
            kind: DrillKind::Concept,
            puzzle: None,
            card_id: None,
            accepted: Vec::new(),
            note: None,
            unit: Some(unit),
            skill: Some(def.id.into()),
            skill_name: Some(def.name.into()),
            idea: String::new(),
            why: def.blurb.into(),
            session: None,
            block: None,
            rated: false,
            step: 0,
            steps: 0,
        };
        self.pending.insert(d.id.clone(), d.clone());
        Ok(d)
    }

    // ------------------------------------------------------- memory --

    /// Fits FSRS to this player's reviews when there are enough new ones.
    /// Returns whether new parameters were adopted.
    pub fn maybe_optimise(&mut self) -> Result<bool> {
        let count = self.store.review_count()?;
        let last: u64 = self.store.get_json("fsrs_reviews_at_fit")?.unwrap_or(0);
        if (count as usize) < memory::MIN_REVIEWS_TO_OPTIMISE || count < last + 200 {
            return Ok(false);
        }
        let log: Vec<LoggedReview> = self
            .store
            .review_log()?
            .into_iter()
            .filter_map(|(card, at_ms, g)| Grade::from_u32(g).map(|grade| LoggedReview { card, at_ms, grade }))
            .collect();
        let params = memory::optimise(&log)?;
        let retention: f32 = self.store.get_json("retention")?.unwrap_or(memory::DEFAULT_RETENTION);
        self.memory = Memory::new(&params, retention)?;
        self.store.set_json("fsrs_params", &params)?;
        self.store.set_json("fsrs_reviews_at_fit", &count)?;
        Ok(true)
    }

    /// The card's memory and when it was last seen, for tests and tools.
    pub fn card(&self, id: i64) -> Result<Option<CardRow>> {
        self.store.card(id)
    }

    #[doc(hidden)]
    pub fn card_memory(&self, id: i64) -> Result<Option<(CardMemory, i64)>> {
        Ok(self.store.card(id)?.and_then(|c| c.memory.zip(c.last_ms)))
    }

    pub fn pack_paths(dir: &Path) -> (PathBuf, PathBuf) {
        (dir.join("puzzles_core.sqlite"), dir.join("puzzles_full.sqlite"))
    }
}
