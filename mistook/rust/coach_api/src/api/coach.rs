//! The coach, one per app. Every call that depends on the day takes a
//! [`Clock`] from the device, so streaks and schedules follow local time.
//!
//! The types are coach_core's own; the `#[frb(mirror)]` blocks below only
//! tell flutter_rust_bridge their fields, so keep them in step. Two are
//! renamed for Dart: `Unit` (taken by the bridge) and `Feedback` (Flutter's).

use std::{
    path::Path,
    sync::{
        atomic::{AtomicBool, AtomicU64, Ordering},
        Mutex, MutexGuard,
    },
};

use anyhow::{anyhow, Result};
pub use coach_core::{
    backup::SnapshotInfo,
    badges::{Piece, Proof, Rank},
    coach::{
        Album, BadgeNews, BadgeStep, BadgeView, BlockView, CheckRecord, CheckView, Coach, Cost, Drill, DrillKind,
        DrillResult, EndgameView, Envelope, Feedback as DrillFeedback, Feel, Find, GameDigest, GamesSummary, GoalView,
        IngestReport, Level, LevelNews, Lookalike, Moment, Moments, MonthView, MoveFact, OpeningGame, OpeningPly,
        OpeningRecord, OpeningVariation, OpeningVerdict, OpeningView, PackInfo, PastPlan, PathUnit, PlanChange,
        PlanNote, PlanOptions, PlanPreview, PlanReport, PlanStatus, PlanView, PlayoutGoal, PlayoutView, Progress,
        ProofItem, Quest, QuestKind, Question, Quests, Race, Record, Reminder, Repair, RepertoireMove, ReportLine,
        SealedKind, SealedMove, SessionView, SkillChange, SkillView, SlipPattern, SlipReport, TaskView, ThemeChoice,
        Today, TrainMode, WantView, WeekCheck, WeekView, Weekly,
    },
    endgames::{EndgameGoal, EndgameJudge},
    habits::{DayMark, Streak},
    knowledge::KnowledgeReport,
    lessons::Unit as LessonUnit,
    levels::XpLevel,
    mistakes::habit::{
        Cause, CauseCount, GameHabit, Habit, HabitCheck, HabitKind, HabitMoment, HabitStatus, HabitTaken, Habits,
    },
    pack::Puzzle,
    planner::BlockKind,
    program::{Intake, Purpose, TaskKind, Verdict, Want},
    strength::Strength,
    tablebase::{Ending, Outcome as TbOutcome, Probe as TbProbe, ProbeMove as TbMove},
    util::Clock,
};
use flutter_rust_bridge::frb;

static COACH: Mutex<Option<Coach>> = Mutex::new(None);
/// Bumped whenever the coach is opened or closed, so a background job
/// started for one coach is never applied to another.
pub(crate) static GENERATION: AtomicU64 = AtomicU64::new(0);
/// Set while an FSRS fit runs; at most one runs at a time.
static OPTIMISING: AtomicBool = AtomicBool::new(false);

fn lock() -> MutexGuard<'static, Option<Coach>> {
    // A panic inside a call leaves the coach usable: its state is in SQLite.
    COACH.lock().unwrap_or_else(|e| e.into_inner())
}

pub(crate) fn with<T>(f: impl FnOnce(&mut Coach) -> coach_core::Result<T>) -> Result<T> {
    let mut guard = lock();
    let coach = guard.as_mut().ok_or_else(|| anyhow!("The coach is not open"))?;
    Ok(f(coach)?)
}

/// Logging only. The bridge's own default also turns on `RUST_BACKTRACE`,
/// and the library that runs the coach brain uses errors for "not known yet"
/// as it loads: each would then take a stack trace, and on Linux, where
/// Flutter and the system each bring part of the unwinder, the first one
/// ends the app.
#[frb(init)]
pub fn init_app() {
    let level = if cfg!(debug_assertions) { log::LevelFilter::Debug } else { log::LevelFilter::Warn };
    flutter_rust_bridge::setup_log_to_console(level);
}

/// Opens (or creates) coach.sqlite and the puzzle packs that exist.
/// Calling it again reopens everything.
pub fn open_coach(db_path: String, core_pack: Option<String>, full_pack: Option<String>, seed: i64) -> Result<()> {
    let mut coach = Coach::open(Path::new(&db_path), seed as u64)?;
    coach.set_packs(core_pack.as_deref().map(Path::new), full_pack.as_deref().map(Path::new))?;
    let mut guard = lock();
    GENERATION.fetch_add(1, Ordering::SeqCst);
    *guard = Some(coach);
    Ok(())
}

/// Closes the coach (for tests and before replacing a pack file).
pub fn close_coach() {
    let mut guard = lock();
    GENERATION.fetch_add(1, Ordering::SeqCst);
    *guard = None;
}

/// Writes a copy of everything the coach knows to `to`, for a backup.
pub fn snapshot_coach(to: String) -> Result<SnapshotInfo> {
    with(|c| c.snapshot(Path::new(&to)))
}

/// Checks that the file at `path` is a coach's memory this version can use
/// and brings it up to date. Does not touch the open coach.
pub fn check_snapshot(path: String) -> Result<SnapshotInfo> {
    Ok(coach_core::backup::check_snapshot(Path::new(&path))?)
}

/// Refits FSRS on its own thread when enough new reviews have come in. The
/// fit takes seconds on a phone, so the coach is locked only to take the
/// snapshot and to adopt the result, never while fitting.
fn optimise_in_background() {
    if OPTIMISING.swap(true, Ordering::SeqCst) {
        return;
    }
    let job = {
        let guard = lock();
        let generation = GENERATION.load(Ordering::SeqCst);
        guard.as_ref().map(|c| (c.optimise_job(), generation))
    };
    let (job, generation) = match job {
        Some((Ok(Some(job)), generation)) => (job, generation),
        Some((Err(e), _)) => {
            log::warn!("FSRS: could not read the review log: {e}");
            OPTIMISING.store(false, Ordering::SeqCst);
            return;
        }
        _ => {
            OPTIMISING.store(false, Ordering::SeqCst);
            return;
        }
    };
    let spawned = std::thread::Builder::new().name("fsrs-fit".into()).spawn(move || {
        match job.fit() {
            Ok(fitted) => {
                let mut guard = lock();
                // The coach was reopened or closed while fitting: drop it.
                if GENERATION.load(Ordering::SeqCst) == generation {
                    if let Some(Err(e)) = guard.as_mut().map(|c| c.adopt_params(fitted)) {
                        log::warn!("FSRS: could not save the fitted parameters: {e}");
                    }
                }
            }
            Err(e) => log::info!("FSRS: kept the current parameters: {e}"),
        }
        OPTIMISING.store(false, Ordering::SeqCst);
    });
    if let Err(e) = spawned {
        log::warn!("FSRS: could not start the fit: {e}");
        OPTIMISING.store(false, Ordering::SeqCst);
    }
}

pub fn set_packs(core_pack: Option<String>, full_pack: Option<String>) -> Result<()> {
    with(|c| c.set_packs(core_pack.as_deref().map(Path::new), full_pack.as_deref().map(Path::new)))
}

pub fn packs() -> Result<Vec<PackInfo>> {
    with(|c| Ok(c.packs()))
}

pub fn train_themes() -> Result<Vec<ThemeChoice>> {
    with(|c| Ok(c.train_themes()))
}

// ------------------------------------------------------------ settings --

pub fn goal_xp() -> Result<i64> {
    with(|c| c.goal_xp())
}

pub fn set_goal_xp(xp: i64) -> Result<()> {
    with(|c| c.set_goal_xp(xp))
}

pub fn budget_min() -> Result<u32> {
    with(|c| c.budget_min())
}

pub fn set_budget_min(minutes: u32) -> Result<()> {
    with(|c| c.set_budget_min(minutes))
}

/// App settings kept with the coach (usernames, onboarding state, …).
pub fn profile_value(key: String) -> Result<Option<String>> {
    with(|c| c.profile(&key))
}

pub fn set_profile_value(key: String, value: String) -> Result<()> {
    with(|c| c.set_profile(&key, &value))
}

pub fn set_level(level: Level, clock: Clock) -> Result<()> {
    with(|c| c.set_level(level, clock))
}

/// Lets the knowledge memory pitch puzzles once it has passed its test (it
/// keeps learning either way).
pub fn set_knowledge_enabled(enabled: bool) -> Result<()> {
    with(|c| c.set_knowledge_enabled(enabled))
}

/// Forgets what the knowledge memory learned, and its test record.
pub fn reset_knowledge() -> Result<()> {
    with(|c| c.reset_knowledge())
}

/// The player's repeated mistakes, the most costly first.
pub fn habits() -> Result<Habits> {
    with(|c| c.habits())
}

/// What one learned game did to the player's habits.
pub fn game_habits(game: String) -> Result<Vec<GameHabit>> {
    with(|c| c.game_habits(&game))
}

/// For a mistake in a learned game: the player's earlier mistakes with the
/// same idea that look most like it (one for a chance missed, one for
/// something allowed). Empty until the coach brain has read the game.
pub fn lookalikes(game: String, ply: u32) -> Result<Vec<Lookalike>> {
    with(|c| c.lookalikes(&game, ply))
}

/// Whether a position in a game holds a chance of a kind the player has
/// missed before: its key, for [`super::mind::mind_deja_vu`]. `prev_fen`
/// and `prev_move` are the opponent's last move; `best_line` is the
/// engine's line, and `gap` what the second-best move gives up.
pub fn known_chance(
    fen: String,
    prev_fen: Option<String>,
    prev_move: Option<String>,
    best_line: Vec<String>,
    ep_before: f64,
    gap: f64,
) -> Result<Option<String>> {
    with(|c| c.known_chance(&fen, prev_fen.as_deref().zip(prev_move.as_deref()), &best_line, ep_before, gap))
}

/// Starts a short session on one habit; continue with [`session_next`].
pub fn start_habit(key: String, clock: Clock) -> Result<SessionView> {
    with(|c| c.start_habit(&key, clock))
}

/// Drops a habit and its past mistakes; new ones can bring it back.
pub fn forget_habit(key: String, clock: Clock) -> Result<()> {
    with(|c| c.forget_habit(&key, clock))
}

/// Whether habits are trained in the daily session and by review.
pub fn habits_enabled() -> Result<bool> {
    with(|c| c.habits_enabled())
}

pub fn set_habits_enabled(enabled: bool) -> Result<()> {
    with(|c| c.set_habits_enabled(enabled))
}

/// Forgets every recorded moment and habit.
pub fn reset_habits() -> Result<()> {
    with(|c| c.reset_habits())
}

pub fn placement_done() -> Result<bool> {
    with(|c| c.placement_done())
}

// ------------------------------------------------------------ training --

/// How to pick the next puzzle outside a session.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TrainKind {
    /// At your level, any theme.
    Adaptive,
    /// One theme; pass its key.
    Theme,
    /// One skill; pass its id.
    Skill,
    /// Puzzle Rush: pass how many were solved so far in the run.
    Rush,
    /// Failed puzzles and mistakes, due ones first.
    Review,
}

fn mode(kind: TrainKind, key: Option<String>, rush_index: u32) -> Result<TrainMode> {
    Ok(match kind {
        TrainKind::Adaptive => TrainMode::Adaptive,
        TrainKind::Theme => TrainMode::Theme(key.ok_or_else(|| anyhow!("Which theme?"))?),
        TrainKind::Skill => TrainMode::Skill(key.ok_or_else(|| anyhow!("Which skill?"))?),
        TrainKind::Rush => TrainMode::Rush(rush_index),
        TrainKind::Review => TrainMode::Review,
    })
}

/// The next drill in a mode, or none when there is nothing to serve (no
/// pack, or nothing due in review).
pub fn next_drill(kind: TrainKind, key: Option<String>, rush_index: u32, clock: Clock) -> Result<Option<Drill>> {
    let m = mode(kind, key, rush_index)?;
    with(|c| c.next(&m, clock))
}

/// Records the outcome of a drill served by [`next_drill`],
/// [`session_next`], [`game_drills`] or [`lesson_concept`].
pub fn record_drill(drill_id: String, result: DrillResult, clock: Clock) -> Result<DrillFeedback> {
    let feedback = with(|c| c.record(&drill_id, result, clock))?;
    optimise_in_background();
    Ok(feedback)
}

/// Today's session: the open one, or a new plan for `budget_min` minutes.
pub fn start_session(budget_min: Option<u32>, clock: Clock) -> Result<SessionView> {
    with(|c| c.start_session(budget_min, clock))
}

pub fn session(id: i64) -> Result<SessionView> {
    with(|c| c.session(id))
}

/// The session's next drill, or none when it is complete.
pub fn session_next(id: i64, clock: Clock) -> Result<Option<Drill>> {
    with(|c| c.session_next(id, clock))
}

/// "Not today" for the session's endgame, play-out, openings or game: what
/// is left of that block is dropped, and comes back when its turn does.
pub fn put_off(id: i64, clock: Clock) -> Result<SessionView> {
    with(|c| c.put_off(id, clock))
}

/// A game against the coach has ended after `plies` moves and `ms` of play.
/// It completes the game in today's session. None when it was too short to
/// count.
pub fn game_played(plies: u32, ms: u32, clock: Clock) -> Result<Option<DrillFeedback>> {
    with(|c| c.game_played(plies, ms, clock))
}

/// A lesson from the skill path as its own short session (concept, two
/// examples, practice); drive it with [`session_next`].
pub fn start_lesson(skill: String, clock: Clock) -> Result<SessionView> {
    with(|c| c.start_lesson(&skill, clock))
}

pub fn lesson_concept(skill: String) -> Result<Drill> {
    with(|c| c.lesson_concept(&skill))
}

// --------------------------------------------------------------- games --

/// Learns from a reviewed game: skills, costs and cards from mistakes.
/// Ingesting the same game again changes nothing.
pub fn ingest_game(game: GameDigest, clock: Clock) -> Result<IngestReport> {
    let report = with(|c| c.ingest_game(&game, clock))?;
    optimise_in_background();
    Ok(report)
}

/// The cards made from one game's mistakes, to drill right after a review.
pub fn game_drills(game_id: String) -> Result<Vec<Drill>> {
    with(|c| c.game_drills(&game_id))
}

// ------------------------------------------------------------- openings --

/// Every move of your repertoire as `side` ("white" or "black"), by position.
pub fn opening_tree(side: String) -> Result<Vec<RepertoireMove>> {
    with(|c| c.opening_tree(&side))
}

/// How you do with each opening you play as `side`, the most played first,
/// and whether one keeps losing.
pub fn opening_records(side: String, clock: Clock) -> Result<Vec<OpeningRecord>> {
    with(|c| c.opening_records(&side, clock))
}

/// Makes a card of a move missed in a line the player chose to learn.
pub fn line_missed(side: String, fen: String, previous: String, moves: Vec<String>, clock: Clock) -> Result<()> {
    with(|c| c.line_missed(&side, &fen, &previous, &moves, clock))
}

/// The card for a costly move of yours at `fen`, if there is one; with
/// "white-line" or "black-line" for a move missed in a chosen line.
pub fn opening_drill(side: String, fen: String) -> Result<Option<Drill>> {
    with(|c| c.opening_drill(&side, &fen))
}

/// Adds a game learned before the repertoire and the move record existed:
/// its opening and its moves, each once. Returns the opening cards made.
pub fn backfill_game(game: GameDigest, clock: Clock) -> Result<u32> {
    with(|c| c.backfill_game(&game, clock))
}

// --------------------------------------------------------------- badges --

/// Every badge with its ladder and how far the player is.
pub fn badges() -> Result<Vec<BadgeView>> {
    with(Coach::badges)
}

/// What was earned and has not been seen yet, each badge once. The first
/// time, that is what the history had already earned.
pub fn moments(clock: Clock) -> Result<Moments> {
    with(|c| c.moments(clock))
}

/// The player has seen all that [`moments`] told.
pub fn see_moments(clock: Clock) -> Result<()> {
    with(|c| c.see_moments(clock))
}

/// A game that would count once it is reviewed to the end.
pub fn review_open(game: String) -> Result<bool> {
    with(|c| c.review_open(&game))
}

/// Whether the app shows quests, badges and streaks at all.
pub fn badges_shown() -> Result<bool> {
    with(|c| c.badges_shown())
}

pub fn show_badges(shown: bool) -> Result<()> {
    with(|c| c.show_badges(shown))
}

/// The player's own mistakes that are due, or their opening moves.
pub fn due_drills(openings: bool, clock: Clock) -> Result<Vec<Drill>> {
    with(|c| c.due_drills(openings, clock))
}

// ------------------------------------------------------- the plan maker --

/// What a plan can be for, the coach's own pick first.
pub fn plan_options(clock: Clock) -> Result<PlanOptions> {
    with(|c| c.plan_options(clock))
}

/// The plan these answers make. Nothing is kept.
pub fn preview_plan(intake: Intake, clock: Clock) -> Result<PlanPreview> {
    with(|c| c.preview_plan(&intake, clock))
}

/// Starts a plan. One that was running stops.
pub fn start_plan(intake: Intake, clock: Clock) -> Result<PlanView> {
    with(|c| c.start_plan(&intake, clock))
}

/// The plan that runs, or the last one until its report has been read.
pub fn current_plan(clock: Clock) -> Result<Option<PlanView>> {
    with(|c| c.current_plan(clock))
}

/// Ends the week with how it was. None when there is nothing to look back on.
pub fn check_week(feel: Feel, clock: Clock) -> Result<Option<WeekCheck>> {
    with(|c| c.check_week(feel, clock))
}

/// Training days: Monday is the lowest of seven bits.
pub fn set_plan_days(days: u32, clock: Clock) -> Result<Option<PlanView>> {
    with(|c| c.change_plan(&PlanChange::Days(days), clock))
}

pub fn set_plan_minutes(minutes: u32, clock: Clock) -> Result<Option<PlanView>> {
    with(|c| c.change_plan(&PlanChange::Minutes(minutes), clock))
}

/// What the session follows, and the minute of the day to be reminded at.
pub fn set_plan_time(cue: String, remind_at: Option<u32>, clock: Clock) -> Result<Option<PlanView>> {
    with(|c| c.change_plan(&PlanChange::When(cue, remind_at), clock))
}

pub enum PlanStep {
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

pub fn move_plan(step: PlanStep, clock: Clock) -> Result<Option<PlanView>> {
    let change = match step {
        PlanStep::Pause => PlanChange::Pause,
        PlanStep::Resume => PlanChange::Resume,
        PlanStep::Stop => PlanChange::Stop,
        PlanStep::TakeOffer => PlanChange::TakeOffer,
        PlanStep::KeepAsIs => PlanChange::KeepAsIs,
        PlanStep::Seen => PlanChange::Seen,
        PlanStep::NoteSeen => PlanChange::NoteSeen,
    };
    with(|c| c.change_plan(&change, clock))
}

/// What a plan came to.
pub fn plan_report(id: i64, clock: Clock) -> Result<PlanReport> {
    with(|c| c.plan_report(id, clock))
}

/// The plans that were finished, the latest first.
pub fn finished_plans() -> Result<Vec<PastPlan>> {
    with(|c| c.finished_plans())
}

/// The reminders the phone should hold from now on, in place of those it
/// has. None when the player wants none, or no plan runs.
pub fn reminders(clock: Clock) -> Result<Vec<Reminder>> {
    with(|c| c.reminders(clock))
}

/// Today's three quests and the month's badge.
pub fn quests(clock: Clock) -> Result<Quests> {
    with(|c| c.quests(clock))
}

/// Swaps one of today's quests for another, once a day.
pub fn swap_quest(slot: u32, clock: Clock) -> Result<Quests> {
    with(|c| c.swap_quest(slot, clock))
}

/// Opens the envelope that has waited longest. None when none waits.
pub fn open_envelope(clock: Clock) -> Result<Option<SealedMove>> {
    with(|c| c.open_envelope(clock))
}

/// The first try at the sealed move of `day`.
pub fn answer_envelope(day: i64, found: bool) -> Result<()> {
    with(|c| c.answer_envelope(day, found))
}

/// The sealed moves that were opened, the newest first.
pub fn album() -> Result<Album> {
    with(|c| c.album())
}

/// The months whose badge was earned, oldest first.
pub fn earned_months() -> Result<Vec<MonthView>> {
    with(|c| c.earned_months())
}

/// The best the player has done.
pub fn records(clock: Clock) -> Result<Vec<Record>> {
    with(|c| c.records(clock))
}

/// Rare things found in the player's games, newest first.
pub fn finds() -> Result<Vec<Find>> {
    with(|c| c.finds())
}

/// The games, puzzles or positions that earned a step.
pub fn badge_proof(id: String, step: u32) -> Result<Vec<ProofItem>> {
    with(|c| c.badge_proof(&id, step))
}

/// The player went through a game's review to the end. None when that was
/// known, or the coach has not learned the game.
pub fn mark_reviewed(game: String, clock: Clock) -> Result<Option<DrillFeedback>> {
    with(|c| c.mark_reviewed(&game, clock))
}

// ------------------------------------------------------------- endgames --

/// The endgame drills with the player's stars and what is due again.
pub fn endgames(clock: Clock) -> Result<Vec<EndgameView>> {
    with(|c| c.endgames(clock))
}

/// Starts endgame `id`. Record it with [`record_drill`], with `hints` set
/// to three minus the stars earned (and `success` false when it failed).
pub fn endgame_drill(id: String, clock: Clock) -> Result<Drill> {
    with(|c| c.endgame_drill(&id, clock))
}

#[frb(mirror(CheckView))]
pub struct _CheckView {
    pub fen: String,
    pub first: String,
    pub second: Option<String>,
    pub safe: bool,
    pub best: Option<String>,
    pub loss: f64,
    pub game: Option<String>,
    pub opponent: Option<String>,
}

#[frb(mirror(CheckRecord))]
pub struct _CheckRecord {
    pub right: u32,
    pub total: u32,
    pub best: u32,
}

/// Up to `n` questions about moves: safe or not, or which of two.
pub fn checks(n: u32, clock: Clock) -> Result<Vec<CheckView>> {
    with(|c| c.checks(n, clock))
}

pub fn check_record() -> Result<CheckRecord> {
    with(|c| c.check_record())
}

/// Tells the coach how a round of them went.
pub fn checks_done(right: u32, total: u32, ms: u32, timed: bool, clock: Clock) -> Result<DrillFeedback> {
    with(|c| c.checks_done(right, total, ms, timed, clock))
}

/// The ids of the strategy lessons that were finished.
pub fn strategy_finished() -> Result<Vec<String>> {
    with(|c| c.strategy_finished())
}

/// Tells the coach that a strategy lesson is finished, and how it went.
pub fn strategy_done(id: String, right: u32, total: u32, ms: u32, clock: Clock) -> Result<DrillFeedback> {
    with(|c| c.strategy_done(&id, right, total, ms, clock))
}

/// Positions from the player's games to play on from: those that are due,
/// then new ones, then the rest.
pub fn playouts(clock: Clock) -> Result<Vec<PlayoutView>> {
    with(|c| c.playouts(clock))
}

/// Starts play-out `id`. Record it with [`record_drill`].
pub fn playout_drill(id: String, clock: Clock) -> Result<Drill> {
    with(|c| c.playout_drill(&id, clock))
}

/// The tablebase verdict for a king and queen, rook or pawn against king
/// position, with every move's value; none for other material. The tables
/// are built on the first call (a fraction of a second).
pub fn tablebase_probe(fen: String) -> Result<Option<TbProbe>> {
    Ok(coach_core::tablebase::probe(&fen)?)
}

// ---------------------------------------------------------------- views --

pub fn today(clock: Clock) -> Result<Today> {
    with(|c| c.today(clock))
}

pub fn progress(clock: Clock) -> Result<Progress> {
    with(|c| c.progress(clock))
}

/// The skill path, most useful unit first.
pub fn path(clock: Clock) -> Result<Vec<PathUnit>> {
    with(|c| c.path(clock))
}

/// Short text for theme keys (chips on a puzzle), in the order given.
#[frb(sync)]
pub fn theme_texts(keys: Vec<String>) -> Vec<ThemeChoice> {
    keys.iter()
        .filter_map(|k| coach_core::themes::text(k))
        .map(|t| ThemeChoice { key: t.key.into(), name: t.name.into(), about: t.about.into(), puzzles: 0 })
        .collect()
}

// -------------------------------------------------------------- mirrors --

#[frb(mirror(Clock))]
pub struct _Clock {
    pub now_ms: i64,
    pub utc_offset_min: i32,
}

#[frb(mirror(Level))]
pub enum _Level {
    New,
    Casual,
    Club,
    Strong,
}

#[frb(mirror(DrillKind))]
pub enum _DrillKind {
    Puzzle,
    Card,
    Concept,
    Example,
    Endgame,
    Moment,
    Question,
    Game,
    Playout,
}

#[frb(mirror(Question))]
pub struct _Question {
    pub prompt: String,
    pub options: Vec<String>,
    pub answer: u32,
    pub explain: String,
}

#[frb(mirror(HabitKind))]
pub enum _HabitKind {
    Missed,
    Allowed,
}

#[frb(mirror(HabitStatus))]
pub enum _HabitStatus {
    New,
    Active,
    Improving,
    Fixed,
    Returned,
}

#[frb(mirror(Cause))]
pub enum _Cause {
    TimeTrouble,
    Rushed,
    Overlooked,
    BlindSpot,
}

#[frb(mirror(Lookalike))]
pub struct _Lookalike {
    pub key: String,
    pub game: String,
    pub ply: u32,
    pub at_ms: i64,
    pub opponent: Option<String>,
    pub fen: String,
    pub played: String,
    pub best: String,
    pub similarity: f64,
}

#[frb(mirror(CauseCount))]
pub struct _CauseCount {
    pub cause: Cause,
    pub count: u32,
}

#[frb(mirror(HabitTaken))]
pub struct _HabitTaken {
    pub game: String,
    pub ply: u32,
    pub streak: u32,
}

#[frb(mirror(HabitMoment))]
pub struct _HabitMoment {
    pub game: String,
    pub ply: u32,
    pub at_ms: i64,
    pub fen: String,
    pub played: String,
    pub best: String,
    pub caught: bool,
    pub cause: Cause,
}

#[frb(mirror(HabitCheck))]
pub struct _HabitCheck {
    pub chances: u32,
    pub loss: f64,
    pub base_loss: f64,
}

#[frb(mirror(Habit))]
pub struct _Habit {
    pub key: String,
    pub kind: HabitKind,
    pub motif: String,
    pub label: String,
    pub detail: String,
    pub summary: String,
    pub advice: String,
    pub noun: String,
    pub skill: String,
    pub status: HabitStatus,
    pub dormant: bool,
    pub rate: f64,
    pub formed_rate: f64,
    pub target: f64,
    pub recent_chances: u32,
    pub recent_misses: u32,
    pub chances: u32,
    pub misses: u32,
    pub peer_rate: Option<f64>,
    pub cost: f64,
    pub active_p: f64,
    pub needed: Option<u32>,
    pub causes: Vec<CauseCount>,
    pub formed_ms: i64,
    pub status_ms: i64,
    pub kept_ms: Option<i64>,
    pub last_ms: i64,
    pub curve: Vec<f64>,
    pub moments: Vec<HabitMoment>,
    pub taken: Vec<HabitTaken>,
}

#[frb(mirror(Habits))]
pub struct _Habits {
    pub habits: Vec<Habit>,
    pub games: u32,
    pub lost_now: Option<f64>,
    pub lost_before: Option<f64>,
    pub window: u32,
    pub check_missed: HabitCheck,
    pub check_allowed: HabitCheck,
}

#[frb(mirror(GameHabit))]
pub struct _GameHabit {
    pub key: String,
    pub kind: HabitKind,
    pub label: String,
    pub noun: String,
    pub chances: u32,
    pub misses: u32,
    pub became: Option<HabitStatus>,
}

#[frb(mirror(EndgameGoal))]
pub enum _EndgameGoal {
    Win,
    Draw,
}

#[frb(mirror(EndgameJudge))]
pub enum _EndgameJudge {
    Tablebase,
    Engine,
}

#[frb(mirror(EndgameView))]
pub struct _EndgameView {
    pub id: String,
    pub group: String,
    pub title: String,
    pub goal: EndgameGoal,
    pub fen: String,
    pub judge: EndgameJudge,
    pub par: Option<u32>,
    pub limit: Option<u32>,
    pub hold: Option<u32>,
    pub skill: String,
    pub skill_name: String,
    pub rating: i32,
    pub idea: String,
    pub about: String,
    pub stars: u32,
    pub attempts: u32,
    pub due: bool,
}

#[frb(mirror(PlayoutGoal))]
pub enum _PlayoutGoal {
    Win,
    Hold,
}

#[frb(mirror(PlayoutView))]
pub struct _PlayoutView {
    pub id: String,
    pub goal: PlayoutGoal,
    pub fen: String,
    pub ply: u32,
    pub played: String,
    pub game: String,
    pub opponent: Option<String>,
    pub at_ms: i64,
    pub keep: f64,
    pub moves: u32,
    pub slip: f64,
    pub skill: String,
    pub skill_name: String,
    pub attempts: u32,
    pub passed: bool,
    pub due: bool,
}

#[frb(mirror(Ending))]
pub enum _Ending {
    Kqk,
    Krk,
    Kpk,
}

#[frb(mirror(TbOutcome))]
pub enum _TbOutcome {
    Win,
    Draw,
    Loss,
}

#[frb(mirror(TbProbe))]
pub struct _TbProbe {
    pub ending: Ending,
    pub outcome: TbOutcome,
    pub plies: Option<u32>,
    pub moves: Vec<TbMove>,
}

#[frb(mirror(TbMove))]
pub struct _TbMove {
    pub uci: String,
    pub outcome: TbOutcome,
    pub plies: Option<u32>,
}

#[frb(mirror(BlockKind))]
pub enum _BlockKind {
    Placement,
    Warmup,
    Review,
    OwnMistakes,
    Lesson,
    Focus,
    Mix,
    Habit,
    Endgame,
    Playout,
    Opening,
    Game,
    Check,
}

#[frb(mirror(Puzzle))]
pub struct _Puzzle {
    pub id: String,
    pub fen: String,
    pub moves: Vec<String>,
    pub rating: i32,
    pub rd: i32,
    pub popularity: i32,
    pub plays: u32,
    pub themes: Vec<String>,
    pub opening: Option<String>,
}

#[frb(mirror(LessonUnit))]
pub struct _LessonUnit {
    pub skill: String,
    pub tier: u32,
    pub title: String,
    pub summary: String,
    pub concept: Vec<String>,
    pub checklist: Vec<String>,
}

#[frb(mirror(Drill))]
pub struct _Drill {
    pub id: String,
    pub kind: DrillKind,
    pub puzzle: Option<Puzzle>,
    pub card_id: Option<i64>,
    pub accepted: Vec<String>,
    pub note: Option<String>,
    pub unit: Option<LessonUnit>,
    pub question: Option<Question>,
    pub skill: Option<String>,
    pub skill_name: Option<String>,
    pub idea: String,
    pub why: String,
    pub base_min: Option<u32>,
    pub session: Option<i64>,
    pub block: Option<BlockKind>,
    pub rated: bool,
    pub step: u32,
    pub steps: u32,
}

#[frb(mirror(DrillResult))]
pub struct _DrillResult {
    pub success: bool,
    pub ms: u32,
    pub hints: u32,
}

#[frb(mirror(SkillChange))]
pub struct _SkillChange {
    pub skill: String,
    pub name: String,
    pub before: f64,
    pub after: f64,
}

#[frb(mirror(SnapshotInfo))]
pub struct _SnapshotInfo {
    pub schema: u32,
    pub games: u32,
    pub puzzles: u32,
    pub days: u32,
}

#[frb(mirror(Streak))]
pub struct _Streak {
    pub current: u32,
    pub best: u32,
    pub today_met: bool,
}

#[frb(mirror(DrillFeedback))]
pub struct _DrillFeedback {
    pub xp: i64,
    pub rating_before: Option<f64>,
    pub rating_after: Option<f64>,
    pub skills: Vec<SkillChange>,
    pub next_review_days: Option<f32>,
    pub retired: bool,
    pub goal_met_now: bool,
    pub streak: Streak,
    pub session_done: bool,
    pub session_xp: i64,
}

#[frb(mirror(Moment))]
pub struct _Moment {
    pub ply: u32,
    pub fen: String,
    pub prev_fen: Option<String>,
    pub prev_move: Option<String>,
    pub played: String,
    pub best: String,
    pub best_line: Vec<String>,
    pub punish_line: Vec<String>,
    pub accepted: Vec<String>,
    pub ep_before: f64,
    pub ep_loss: f64,
    pub only_move_gap: f64,
    pub class: String,
    pub phase: String,
    pub motif: Option<String>,
    pub clock_ms: Option<i64>,
    pub think_ms: Option<i64>,
    pub kind: String,
    pub note: String,
    pub extra: bool,
}

#[frb(mirror(Piece))]
pub enum _Piece {
    Pawn,
    Knight,
    Bishop,
    Rook,
    Queen,
    King,
}

#[frb(mirror(Rank))]
pub struct _Rank {
    pub piece: Piece,
    pub thirds: u32,
    pub crowns: u32,
}

#[frb(mirror(Proof))]
pub enum _Proof {
    Game,
    Puzzle,
    Card,
    Habit,
    Endgame,
    Lesson,
    Day,
    Week,
}

#[frb(mirror(BadgeStep))]
pub struct _BadgeStep {
    pub step: u32,
    pub at_ms: i64,
    pub value: u32,
}

#[frb(mirror(BadgeView))]
pub struct _BadgeView {
    pub id: String,
    pub name: String,
    pub what: String,
    pub rule: String,
    pub value: u32,
    pub step: u32,
    pub rank: Option<Rank>,
    pub next: Option<u32>,
    pub left: u32,
    pub said: String,
    pub to_next: String,
    pub earned: Vec<BadgeStep>,
    pub ladder: Vec<u32>,
}

#[frb(mirror(BadgeNews))]
pub struct _BadgeNews {
    pub id: String,
    pub name: String,
    pub step: u32,
    pub rank: Rank,
    pub new_piece: bool,
    pub value: u32,
    pub said: String,
    pub to_next: String,
}

#[frb(mirror(Moments))]
pub struct _Moments {
    pub first: bool,
    pub news: Vec<BadgeNews>,
    pub months: Vec<MonthView>,
    pub finds: Vec<Find>,
    pub records: Vec<Record>,
    pub level: Option<LevelNews>,
    pub streak: Option<u32>,
}

#[frb(mirror(LevelNews))]
pub struct _LevelNews {
    pub from: u32,
    pub to: XpLevel,
    pub promoted: bool,
}

#[frb(mirror(XpLevel))]
pub struct _XpLevel {
    pub level: u32,
    pub xp: i64,
    pub need: i64,
    pub file: u32,
    pub rank: u32,
    pub queens: u32,
    pub boards: u32,
}

#[frb(mirror(Race))]
pub struct _Race {
    pub xp: i64,
    pub usual: Option<i64>,
    pub best: Option<i64>,
    pub days_left: u32,
}

#[frb(mirror(DayMark))]
pub enum _DayMark {
    Kept,
    Frozen,
    Off,
    Missed,
    Open,
    Blank,
}

#[frb(mirror(Envelope))]
pub struct _Envelope {
    pub done: u32,
    pub need: u32,
    pub waiting: u32,
    pub opened: bool,
}

#[frb(mirror(SealedKind))]
pub enum _SealedKind {
    Classic,
    Own,
}

#[frb(mirror(SealedMove))]
pub struct _SealedMove {
    pub day: i64,
    pub kind: SealedKind,
    pub title: String,
    pub detail: String,
    pub story: String,
    pub fen: String,
    pub last_move: Option<String>,
    pub best: String,
    pub game: Option<String>,
    pub ply: Option<u32>,
    pub found: Option<bool>,
}

#[frb(mirror(Album))]
pub struct _Album {
    pub moves: Vec<SealedMove>,
    pub classics: u32,
    pub total: u32,
}

#[frb(mirror(Find))]
pub struct _Find {
    pub id: String,
    pub title: String,
    pub text: String,
    pub at_ms: i64,
    pub game: String,
    pub ply: u32,
}

#[frb(mirror(Record))]
pub struct _Record {
    pub id: String,
    pub title: String,
    pub value: String,
    pub detail: String,
    pub game: Option<String>,
}

#[frb(mirror(QuestKind))]
pub enum _QuestKind {
    Session,
    Skill,
    Mistakes,
    Review,
    Endgame,
    Playout,
    Opening,
    Lesson,
    Game,
}

#[frb(mirror(Quest))]
pub struct _Quest {
    pub slot: u32,
    pub kind: QuestKind,
    pub key: String,
    pub title: String,
    pub detail: String,
    pub target: u32,
    pub progress: u32,
    pub done: bool,
}

#[frb(mirror(MonthView))]
pub struct _MonthView {
    pub year: i32,
    pub month: u32,
    pub points: u32,
    pub target: u32,
    pub earned: bool,
    pub open: bool,
}

#[frb(mirror(Quests))]
pub struct _Quests {
    pub quests: Vec<Quest>,
    pub can_swap: bool,
    pub month: MonthView,
    pub envelope: Option<Envelope>,
}

#[frb(mirror(Repair))]
pub struct _Repair {
    pub days: u32,
    pub xp_left: i64,
}

#[frb(mirror(ProofItem))]
pub struct _ProofItem {
    pub kind: Proof,
    pub id: String,
    pub title: String,
    pub detail: String,
    pub at_ms: Option<i64>,
    pub fen: Option<String>,
    pub game: Option<String>,
}

#[frb(mirror(GameDigest))]
pub struct _GameDigest {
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
    pub base_ms: Option<i64>,
    pub usual_think_ms: Option<i64>,
    pub moments: Vec<Moment>,
    pub opening_plies: Vec<OpeningPly>,
    pub moves: Vec<MoveFact>,
    pub mode: Option<String>,
    pub unaided: Option<bool>,
    pub bot_strength: Option<i32>,
    pub own_rating: Option<i32>,
}

#[frb(mirror(MoveFact))]
pub struct _MoveFact {
    pub ply: u32,
    pub fen: String,
    pub played: String,
    pub best: Option<String>,
    pub ep_before: f64,
    pub ep_loss: f64,
    pub class: String,
    pub phase: String,
    pub clock_ms: Option<i64>,
}

#[frb(mirror(SlipReport))]
pub struct _SlipReport {
    pub moves: u32,
    pub needed: u32,
    pub mistake_rate: f64,
    pub patterns: Vec<SlipPattern>,
}

#[frb(mirror(SlipPattern))]
pub struct _SlipPattern {
    pub id: String,
    pub label: String,
    pub advice: String,
    pub skill: Option<String>,
    pub moves: u32,
    pub rate: f64,
    pub other_rate: f64,
}

#[frb(mirror(OpeningPly))]
pub struct _OpeningPly {
    pub ply: u32,
    pub fen: String,
    pub uci: String,
    pub san: String,
    pub mine: bool,
    pub book: bool,
    pub ep_loss: Option<f64>,
    pub best: Option<String>,
    pub accepted: Vec<String>,
    pub kind: Option<String>,
    pub reply: Vec<String>,
}

#[frb(mirror(OpeningVerdict))]
pub enum _OpeningVerdict {
    New,
    Fine,
    Good,
    LostInOpening,
    LostLater,
    Losing,
}

#[frb(mirror(OpeningGame))]
pub struct _OpeningGame {
    pub id: String,
    pub name: String,
    pub opponent: Option<String>,
    pub result: f64,
    pub at_ms: i64,
    pub after: Option<f64>,
}

#[frb(mirror(OpeningVariation))]
pub struct _OpeningVariation {
    pub name: String,
    pub games: u32,
    pub points: f64,
}

#[frb(mirror(OpeningRecord))]
pub struct _OpeningRecord {
    pub side: String,
    pub name: String,
    pub games: u32,
    pub wins: u32,
    pub draws: u32,
    pub losses: u32,
    pub accuracy: Option<f64>,
    pub judged: u32,
    pub points: f64,
    pub expected: f64,
    pub after: Option<f64>,
    pub cost: Option<f64>,
    pub verdict: OpeningVerdict,
    pub variations: Vec<OpeningVariation>,
    pub latest: Vec<OpeningGame>,
}

#[frb(mirror(RepertoireMove))]
pub struct _RepertoireMove {
    pub fen: String,
    pub uci: String,
    pub san: String,
    pub mine: bool,
    pub games: u32,
    pub avg_loss: f64,
    pub book: bool,
    pub best: Option<String>,
    pub accepted: Vec<String>,
    pub leak: bool,
    pub last_ms: i64,
    pub kind: Option<String>,
    pub reply: Vec<String>,
    pub game: Option<String>,
    pub ply: Option<u32>,
}

#[frb(mirror(Cost))]
pub struct _Cost {
    pub skill: String,
    pub name: String,
    pub points: f64,
}

#[frb(mirror(IngestReport))]
pub struct _IngestReport {
    pub already_known: bool,
    pub mistakes: u32,
    pub found: u32,
    pub cards_created: u32,
    pub opening_leaks: u32,
    pub costs: Vec<Cost>,
    pub skills: Vec<SkillChange>,
    pub xp: i64,
}

#[frb(mirror(BlockView))]
pub struct _BlockView {
    pub kind: BlockKind,
    pub title: String,
    pub why: String,
    pub skill_name: Option<String>,
    pub count: u32,
    pub done: u32,
    pub solved: u32,
}

#[frb(mirror(SessionView))]
pub struct _SessionView {
    pub id: i64,
    pub budget_min: u32,
    pub blocks: Vec<BlockView>,
    pub done: bool,
    pub xp: i64,
    pub step: u32,
    pub steps: u32,
}

#[frb(mirror(Weekly))]
pub struct _Weekly {
    pub xp: i64,
    pub active_days: u32,
    pub puzzles: u32,
    pub solved: u32,
    pub reviews: u32,
    pub minutes: f64,
    pub rating_change: f64,
    pub most_improved: Option<SkillChange>,
}

#[frb(mirror(Today))]
pub struct _Today {
    pub coach_line: String,
    pub streak: Streak,
    pub repair: Option<Repair>,
    pub days_met: u32,
    pub badges_shown: bool,
    pub freezes: u32,
    pub xp_today: i64,
    pub goal_xp: i64,
    pub goal_met: bool,
    pub trained: bool,
    pub week: Vec<DayMark>,
    pub milestone: u32,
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

#[frb(mirror(SkillView))]
pub struct _SkillView {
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

#[frb(mirror(OpeningView))]
pub struct _OpeningView {
    pub name: String,
    pub games: u32,
    pub score: f64,
    pub accuracy: Option<f64>,
}

#[frb(mirror(GamesSummary))]
pub struct _GamesSummary {
    pub games: u32,
    pub accuracy: Option<f64>,
    pub recent_accuracy: Vec<f64>,
    pub mistakes_per_game: f64,
    pub blunders_per_game: f64,
    pub accuracy_by_phase: Vec<Option<f64>>,
    pub time_trouble_mistakes: u32,
    pub time_trouble_share: f64,
}

#[frb(mirror(Progress))]
pub struct _Progress {
    pub rating: f64,
    pub rating_rd: f64,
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
    pub slips: SlipReport,
    pub knowledge: KnowledgeReport,
    pub knowledge_off: bool,
    pub strength: Vec<Strength>,
    pub suggested_bot: i32,
}

#[frb(mirror(Strength))]
pub struct _Strength {
    pub id: String,
    pub name: String,
    pub rating: f64,
    pub rd: Option<f64>,
    pub games: u32,
    pub needs: u32,
    pub change: Option<f64>,
    pub line: Vec<(i64, f64)>,
}

#[frb(mirror(KnowledgeReport))]
pub struct _KnowledgeReport {
    pub predictions: u32,
    pub needed: u32,
    pub base_loss: f64,
    pub loss: f64,
    pub active: bool,
    pub week_away: f64,
    pub twentieth_today: f64,
}

#[frb(mirror(PathUnit))]
pub struct _PathUnit {
    pub unit: LessonUnit,
    pub skill_name: String,
    pub step: u32,
    pub stars: u32,
    pub complete: bool,
    pub recommended: bool,
    pub rating: f64,
}

#[frb(mirror(Want))]
pub enum _Want {
    WonGames,
    Blunders,
    Tactics,
    Endgames,
    Openings,
    Event,
}

#[frb(mirror(Intake))]
pub struct _Intake {
    pub want: Want,
    pub days: u32,
    pub minutes: u32,
    pub weeks: u32,
    pub event_day: Option<i64>,
    pub cue: String,
    pub remind_at: Option<u32>,
    pub wish: Option<u32>,
}

#[frb(mirror(Purpose))]
pub enum _Purpose {
    Learn,
    Drill,
    Apply,
    Prove,
}

#[frb(mirror(TaskKind))]
pub enum _TaskKind {
    Lesson,
    Goal,
    Mixed,
    Endgames,
    Playouts,
    Games,
    Alone,
    Reviews,
    Check,
}

#[frb(mirror(Verdict))]
pub enum _Verdict {
    Open,
    Likely,
    Clear,
}

#[frb(mirror(Feel))]
pub enum _Feel {
    TooEasy,
    Right,
    TooHard,
}

#[frb(mirror(PlanStatus))]
pub enum _PlanStatus {
    Active,
    Paused,
    Finished,
    Stopped,
}

#[frb(mirror(WantView))]
pub struct _WantView {
    pub want: Want,
    pub title: String,
    pub why: String,
}

#[frb(mirror(PlanOptions))]
pub struct _PlanOptions {
    pub wants: Vec<WantView>,
    pub informed: bool,
    pub minutes: u32,
}

#[frb(mirror(GoalView))]
pub struct _GoalView {
    pub id: String,
    pub title: String,
    pub main: bool,
    pub why: String,
    pub before: String,
    pub since: String,
    pub verdict: Verdict,
    pub over: bool,
}

#[frb(mirror(TaskView))]
pub struct _TaskView {
    pub kind: TaskKind,
    pub title: String,
    pub detail: String,
    pub key: String,
    pub target: u32,
    pub progress: u32,
    pub done: bool,
}

#[frb(mirror(WeekView))]
pub struct _WeekView {
    pub week: u32,
    pub purpose: Purpose,
    pub title: String,
    pub about: String,
    pub first_day: i64,
    pub last_day: i64,
    pub planned: u32,
    pub trained: u32,
    pub tasks: Vec<TaskView>,
    pub begun: bool,
    pub closed: bool,
}

#[frb(mirror(PlanPreview))]
pub struct _PlanPreview {
    pub intake: Intake,
    pub goals: Vec<GoalView>,
    pub weeks: Vec<WeekView>,
    pub instead: Option<WantView>,
    pub check: bool,
    pub wish: String,
}

#[frb(mirror(PlanNote))]
pub struct _PlanNote {
    pub at_ms: i64,
    pub text: String,
}

#[frb(mirror(PastPlan))]
pub struct _PastPlan {
    pub id: i64,
    pub first_day: i64,
    pub last_day: i64,
    pub title: String,
}

#[frb(mirror(PlanView))]
pub struct _PlanView {
    pub id: i64,
    pub status: PlanStatus,
    pub intake: Intake,
    pub goals: Vec<GoalView>,
    pub weeks: Vec<WeekView>,
    pub week: u32,
    pub trains_today: bool,
    pub next_day: Option<i64>,
    pub check_due: bool,
    pub offer: String,
    pub changes: Vec<PlanNote>,
    pub note: String,
    pub focus: String,
    pub news: String,
}

#[frb(mirror(Reminder))]
pub struct _Reminder {
    pub day: i64,
    pub minute: u32,
    pub title: String,
    pub text: String,
}

#[frb(mirror(WeekCheck))]
pub struct _WeekCheck {
    pub week: WeekView,
    pub moved: String,
    pub changes: Vec<String>,
    pub next: Option<WeekView>,
}

#[frb(mirror(ReportLine))]
pub struct _ReportLine {
    pub title: String,
    pub text: String,
    pub verdict: Verdict,
    pub more: Option<u32>,
    pub rating: Option<(f64, f64)>,
}

#[frb(mirror(PlanReport))]
pub struct _PlanReport {
    pub id: i64,
    pub first_day: i64,
    pub last_day: i64,
    pub planned: u32,
    pub trained: u32,
    pub minutes: u32,
    pub puzzles: u32,
    pub games: u32,
    pub reviews: u32,
    pub lessons: u32,
    pub lost: Option<ReportLine>,
    pub goals: Vec<ReportLine>,
    pub check: Option<(u32, u32)>,
    pub next: Option<WantView>,
}

#[frb(mirror(PackInfo))]
pub struct _PackInfo {
    pub path: String,
    pub kind: String,
    pub count: u32,
    pub source: String,
    pub built_at: String,
}

#[frb(mirror(ThemeChoice))]
pub struct _ThemeChoice {
    pub key: String,
    pub name: String,
    pub about: String,
    pub puzzles: u32,
}

#[cfg(test)]
mod tests {
    #[test]
    fn starting_up_leaves_stack_traces_off() {
        let before = std::env::var_os("RUST_BACKTRACE");
        super::init_app();
        assert_eq!(std::env::var_os("RUST_BACKTRACE"), before);
    }
}
