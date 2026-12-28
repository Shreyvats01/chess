//! coach.sqlite: everything the coach knows about the player. Owned by the
//! Rust core; the app never writes it directly. Migrations follow
//! `PRAGMA user_version`.

use std::{
    collections::{HashMap, HashSet},
    path::Path,
};

use rusqlite::{Connection, OptionalExtension, Row, params};
use serde::{Deserialize, Serialize, de::DeserializeOwned};

use crate::{
    Result, backup::SnapshotInfo, badges::StepRow, glicko::Glicko, memory::CardMemory, mistakes::Reading, recall::Code,
    strength::RatedGame,
};

const MIGRATIONS: &[&str] = &[
    // 1: the first schema.
    "
    CREATE TABLE profile(key TEXT PRIMARY KEY, value TEXT NOT NULL);
    CREATE TABLE skill(
        id TEXT PRIMARY KEY, rating REAL NOT NULL, rd REAL NOT NULL, vol REAL NOT NULL,
        n INTEGER NOT NULL, impact REAL NOT NULL, impact_games INTEGER NOT NULL,
        updated_ms INTEGER NOT NULL);
    CREATE TABLE skill_history(
        skill TEXT NOT NULL, day INTEGER NOT NULL, rating REAL NOT NULL, rd REAL NOT NULL,
        impact REAL NOT NULL, PRIMARY KEY(skill, day)) WITHOUT ROWID;
    CREATE TABLE puzzle_attempt(
        id INTEGER PRIMARY KEY, pid TEXT NOT NULL, at_ms INTEGER NOT NULL, day INTEGER NOT NULL,
        rating INTEGER NOT NULL, themes TEXT NOT NULL, success INTEGER NOT NULL, ms INTEGER NOT NULL,
        hints INTEGER NOT NULL, mode TEXT NOT NULL, before REAL NOT NULL, after REAL NOT NULL);
    CREATE INDEX puzzle_attempt_at ON puzzle_attempt(at_ms);
    CREATE TABLE game(
        id TEXT PRIMARY KEY, site TEXT NOT NULL, played_ms INTEGER, added_ms INTEGER NOT NULL,
        side TEXT NOT NULL, result REAL, accuracy REAL, opponent TEXT, opponent_rating INTEGER,
        opening TEXT, time_control TEXT, plies INTEGER NOT NULL, mistakes INTEGER NOT NULL,
        blunders INTEGER NOT NULL, ep_lost REAL NOT NULL, accuracy_by_phase TEXT NOT NULL);
    CREATE TABLE game_event(
        id INTEGER PRIMARY KEY, game TEXT NOT NULL, ply INTEGER NOT NULL, kind TEXT NOT NULL,
        fen TEXT NOT NULL, played TEXT NOT NULL, best TEXT NOT NULL, ep_loss REAL NOT NULL,
        class TEXT NOT NULL, phase TEXT NOT NULL, motif TEXT, themes TEXT NOT NULL,
        skills TEXT NOT NULL, clock_ms INTEGER, at_ms INTEGER NOT NULL);
    CREATE INDEX game_event_game ON game_event(game);
    CREATE TABLE card(
        id INTEGER PRIMARY KEY, kind TEXT NOT NULL, ref TEXT NOT NULL UNIQUE, fen TEXT NOT NULL,
        moves TEXT NOT NULL, accepted TEXT NOT NULL, themes TEXT NOT NULL, skill TEXT,
        rating INTEGER NOT NULL, note TEXT NOT NULL, game TEXT,
        stability REAL, difficulty REAL, stability_fast REAL,
        due_ms INTEGER NOT NULL, last_ms INTEGER, reps INTEGER NOT NULL, lapses INTEGER NOT NULL,
        created_ms INTEGER NOT NULL, suspended INTEGER NOT NULL DEFAULT 0);
    CREATE INDEX card_due ON card(suspended, due_ms);
    CREATE TABLE review_log(
        id INTEGER PRIMARY KEY, card INTEGER NOT NULL, at_ms INTEGER NOT NULL, grade INTEGER NOT NULL,
        ms INTEGER NOT NULL);
    CREATE TABLE session(
        id INTEGER PRIMARY KEY, day INTEGER NOT NULL, created_ms INTEGER NOT NULL,
        plan TEXT NOT NULL, done INTEGER NOT NULL, xp INTEGER NOT NULL);
    CREATE INDEX session_day ON session(day);
    CREATE TABLE daily(
        day INTEGER PRIMARY KEY, xp INTEGER NOT NULL, ms INTEGER NOT NULL, puzzles INTEGER NOT NULL,
        solved INTEGER NOT NULL, reviews INTEGER NOT NULL, goal_met INTEGER NOT NULL,
        freeze_used INTEGER NOT NULL);
    CREATE TABLE bandit_arm(
        activity TEXT PRIMARY KEY, n REAL NOT NULL, mean REAL NOT NULL, m2 REAL NOT NULL);
    CREATE TABLE lesson_progress(
        unit TEXT PRIMARY KEY, step INTEGER NOT NULL, stars INTEGER NOT NULL, updated_ms INTEGER NOT NULL);
    ",
    // 2: lessons opened from the path run as their own sessions.
    "ALTER TABLE session ADD COLUMN kind TEXT NOT NULL DEFAULT 'daily';",
    // 3: the opening repertoire, from the first moves of the player's games.
    "
    CREATE TABLE repertoire(
        side TEXT NOT NULL, fen TEXT NOT NULL, uci TEXT NOT NULL, san TEXT NOT NULL,
        mine INTEGER NOT NULL, games INTEGER NOT NULL, loss_sum REAL NOT NULL, book INTEGER NOT NULL,
        best TEXT, accepted TEXT NOT NULL, last_ms INTEGER NOT NULL,
        PRIMARY KEY(side, fen, uci)) WITHOUT ROWID;
    CREATE TABLE repertoire_game(game TEXT PRIMARY KEY, side TEXT NOT NULL, at_ms INTEGER NOT NULL);
    ",
    // 4: every judged move of the player's games: the facts later models
    // learn from, kept apart from anything derived.
    "
    CREATE TABLE move_fact(
        game TEXT NOT NULL, ply INTEGER NOT NULL, fen TEXT NOT NULL, played TEXT NOT NULL, best TEXT,
        ep_before REAL NOT NULL, ep_loss REAL NOT NULL, class TEXT NOT NULL, phase TEXT NOT NULL,
        clock_ms INTEGER, base_ms INTEGER, at_ms INTEGER NOT NULL,
        PRIMARY KEY(game, ply)) WITHOUT ROWID;
    CREATE INDEX move_fact_at ON move_fact(at_ms);
    ",
    // 5: what the Mind derived from each recorded move, per model: the move's
    // log-probability at each fingerprint anchor (little-endian f32s) and
    // which anchors had it as their first choice. Derived, so it can always
    // be recomputed from move_fact.
    "
    CREATE TABLE mind_score(
        model TEXT NOT NULL, game TEXT NOT NULL, ply INTEGER NOT NULL, ll BLOB NOT NULL, hits INTEGER NOT NULL,
        PRIMARY KEY(model, game, ply)) WITHOUT ROWID;
    ",
    // 6: the mistake memory. Each game's moments with the engine's lines
    // (the facts), what each turned on (chance to at_once: a reading that
    // can be made again), and how many moves of each phase the game had.
    // A move the blunder check stopped shares its ply with the one played.
    "
    CREATE TABLE moment_game(
        id INTEGER PRIMARY KEY, game TEXT NOT NULL UNIQUE, at_ms INTEGER NOT NULL, base_ms INTEGER,
        think_ms INTEGER, opening INTEGER NOT NULL, middlegame INTEGER NOT NULL, endgame INTEGER NOT NULL);
    CREATE INDEX moment_game_at ON moment_game(at_ms);
    CREATE TABLE moment(
        game TEXT NOT NULL, ply INTEGER NOT NULL, kind TEXT NOT NULL, fen TEXT NOT NULL,
        prev_fen TEXT, prev_move TEXT, played TEXT NOT NULL, best TEXT NOT NULL,
        best_line TEXT NOT NULL, punish_line TEXT NOT NULL,
        ep_before REAL NOT NULL, ep_loss REAL NOT NULL, gap REAL NOT NULL, phase TEXT NOT NULL,
        clock_ms INTEGER, think_ms INTEGER,
        chance TEXT, chance_piece TEXT, allowed TEXT, allowed_piece TEXT, at_once INTEGER NOT NULL,
        PRIMARY KEY(game, ply, kind, played)) WITHOUT ROWID;
    ",
    // 7: what the coach brain says about each moment's position: how many
    // players of a rating find the move, and for mistakes, its code
    // (recall.rs). Derived, so it can always be read again.
    "
    CREATE TABLE moment_mind(
        game TEXT NOT NULL, ply INTEGER NOT NULL, model TEXT NOT NULL, elo INTEGER NOT NULL,
        p_best REAL, code BLOB, PRIMARY KEY(game, ply));
    ",
    // 8: badges, daily quests and the month, and what they need to know
    // that was not kept before: whether a game was against a bot, played
    // without help, ever won or lost, and reviewed; whether a review was
    // due; and days of rest. Bot games from before never said whether there
    // was help, so they count for nothing. A puzzle now also keeps the
    // rating it was chosen by, which for a weak skill is below the overall one.
    "
    CREATE TABLE game_extra(
        game TEXT PRIMARY KEY, mode TEXT NOT NULL, unaided INTEGER, own_moves INTEGER NOT NULL,
        best_ep REAL, worst_ep REAL, counts INTEGER NOT NULL, reviewed_ms INTEGER) WITHOUT ROWID;
    INSERT INTO game_extra
        SELECT id, mode, NULL, own,
            (SELECT MAX(ep_before) FROM move_fact WHERE game = id), (SELECT MIN(ep_before) FROM move_fact WHERE game = id),
            mode = 'own' AND own >= 20, NULL
        FROM (SELECT id, (plies + (side = 'white')) / 2 AS own,
            CASE WHEN site = 'pgn' AND opponent_rating IS NOT NULL AND opponent LIKE '% ' || opponent_rating
                THEN 'bot' ELSE 'own' END AS mode FROM game);
    CREATE TABLE badge_step(
        badge TEXT NOT NULL, step INTEGER NOT NULL, at_ms INTEGER NOT NULL, value INTEGER NOT NULL,
        proof TEXT NOT NULL, seen INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(badge, step)) WITHOUT ROWID;
    CREATE TABLE quest(
        day INTEGER NOT NULL, slot INTEGER NOT NULL, kind TEXT NOT NULL, params TEXT NOT NULL,
        target INTEGER NOT NULL, progress INTEGER NOT NULL, done_ms INTEGER, PRIMARY KEY(day, slot)) WITHOUT ROWID;
    CREATE TABLE month_badge(
        month INTEGER PRIMARY KEY, target INTEGER NOT NULL, points INTEGER NOT NULL, earned_ms INTEGER);
    CREATE TABLE record(id TEXT PRIMARY KEY, value REAL NOT NULL, ref TEXT, at_ms INTEGER NOT NULL) WITHOUT ROWID;
    ALTER TABLE daily ADD COLUMN rest INTEGER NOT NULL DEFAULT 0;
    ALTER TABLE review_log ADD COLUMN due INTEGER;
    ALTER TABLE puzzle_attempt ADD COLUMN level REAL;
    ",
    // 9: playing strength: how strong a bot really plays, and the player's
    // own rating at the site of a game.
    "
    ALTER TABLE game_extra ADD COLUMN bot_strength INTEGER;
    ALTER TABLE game_extra ADD COLUMN own_rating INTEGER;
    ",
    // 10: the plan maker (see `program`): the player's plans, their weeks as
    // each began, and what was changed on the way and why.
    "
    CREATE TABLE program(
        id INTEGER PRIMARY KEY, created_ms INTEGER NOT NULL, start_day INTEGER NOT NULL, weeks INTEGER NOT NULL,
        status TEXT NOT NULL, intake TEXT NOT NULL, goals TEXT NOT NULL, baseline TEXT NOT NULL, state TEXT NOT NULL,
        end_day INTEGER);
    CREATE TABLE program_week(
        program INTEGER NOT NULL, week INTEGER NOT NULL, purpose TEXT NOT NULL, first_day INTEGER NOT NULL,
        days INTEGER NOT NULL, tasks TEXT NOT NULL, done TEXT, trained INTEGER NOT NULL DEFAULT 0,
        kept INTEGER NOT NULL DEFAULT 0, feel TEXT, closed_ms INTEGER, PRIMARY KEY(program, week)) WITHOUT ROWID;
    CREATE TABLE program_change(
        id INTEGER PRIMARY KEY, program INTEGER NOT NULL, at_ms INTEGER NOT NULL, reason TEXT NOT NULL, detail TEXT NOT NULL);
    ",
    // 11: the moves that cost most, to find where a game turned
    // (`turning_points`) without reading every move. The condition is the
    // query's, word for word: SQLite uses the index only then.
    "
    CREATE INDEX move_fact_turn ON move_fact(game, ply) WHERE ep_loss >= 0.15;
    ",
    // 12: why an opening move of the player's cost points: what kind of
    // mistake it was, the engine's line after it, and a game to see it in.
    "
    ALTER TABLE repertoire ADD COLUMN kind TEXT;
    ALTER TABLE repertoire ADD COLUMN reply TEXT NOT NULL DEFAULT '[]';
    ALTER TABLE repertoire ADD COLUMN game TEXT;
    ALTER TABLE repertoire ADD COLUMN ply INTEGER;
    ",
    // 13: a finished session keeps the day, not only the goal, and is kept
    // with the day. XP that came from games learned in the background, which
    // no longer earn any: levels leave it out (see `Coach::settle_passive`).
    // And the sealed moves, one a day at most.
    "
    ALTER TABLE daily ADD COLUMN session_done INTEGER NOT NULL DEFAULT 0;
    ALTER TABLE daily ADD COLUMN passive INTEGER NOT NULL DEFAULT 0;
    INSERT OR IGNORE INTO daily(day, xp, ms, puzzles, solved, reviews, goal_met, freeze_used)
        SELECT DISTINCT day, 0, 0, 0, 0, 0, 0, 0 FROM session WHERE kind = 'daily' AND done = 1;
    UPDATE daily SET session_done = 1 WHERE day IN (SELECT day FROM session WHERE kind = 'daily' AND done = 1);
    CREATE TABLE sealed(
        day INTEGER PRIMARY KEY, kind TEXT, ref TEXT, opened_ms INTEGER, found INTEGER);
    ",
];

/// The brain's readings are made again once the player's rating is this
/// far from the one they were made at.
const READING_ELO: u32 = 150;

fn to_json<T: Serialize>(v: &T) -> String {
    serde_json::to_string(v).expect("serialisable")
}

fn from_json<T: DeserializeOwned + Default>(s: &str) -> T {
    serde_json::from_str(s).unwrap_or_default()
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SkillRow {
    pub id: String,
    pub glicko: Glicko,
    /// Pieces of evidence (puzzles and game moments).
    pub n: u32,
    /// Expected points lost per game in this skill (moving average).
    pub impact: f64,
    pub impact_games: u32,
    pub updated_ms: i64,
}

impl SkillRow {
    pub fn new(id: &str, glicko: Glicko, now_ms: i64) -> Self {
        Self { id: id.to_string(), glicko, n: 0, impact: 0.0, impact_games: 0, updated_ms: now_ms }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct AttemptRow {
    pub pid: String,
    pub at_ms: i64,
    pub day: i64,
    pub rating: i32,
    pub themes: Vec<String>,
    pub success: bool,
    pub ms: u64,
    pub hints: u32,
    pub mode: String,
    pub before: f64,
    pub after: f64,
    /// The player's rating the puzzle was chosen by: the skill's, or the
    /// overall one. None for attempts from before this was kept.
    pub level: Option<f64>,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct GameRow {
    pub id: String,
    pub site: String,
    pub played_ms: Option<i64>,
    pub added_ms: i64,
    pub side: String,
    /// 1, 0.5 or 0 for the player; None when unfinished.
    pub result: Option<f64>,
    pub accuracy: Option<f64>,
    pub opponent: Option<String>,
    pub opponent_rating: Option<i32>,
    pub opening: Option<String>,
    pub time_control: Option<String>,
    pub plies: u32,
    pub mistakes: u32,
    pub blunders: u32,
    pub ep_lost: f64,
    /// Accuracy in the opening, middlegame and endgame (None if not reached).
    pub accuracy_by_phase: [Option<f64>; 3],
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct EventRow {
    pub game: String,
    pub ply: u32,
    /// "mistake", "found" (a critical move the player got right) or "caught"
    /// (a mistake the blunder check stopped).
    pub kind: String,
    pub fen: String,
    pub played: String,
    pub best: String,
    pub ep_loss: f64,
    pub class: String,
    pub phase: String,
    pub motif: Option<String>,
    pub themes: Vec<String>,
    pub skills: Vec<String>,
    pub clock_ms: Option<i64>,
    pub at_ms: i64,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub enum CardKind {
    /// A position from the player's own game.
    #[default]
    Mistake,
    /// A puzzle they failed.
    Puzzle,
    /// An endgame drill ("endgame:<id>"), scheduled like the others but
    /// served from the Endgames list rather than in reviews.
    Endgame,
    /// An opening move that keeps costing points
    /// ("opening:<side>:<position>").
    Opening,
    /// A habit from the mistake memory ("habit:missed:fork"): each review
    /// draws a different position.
    Habit,
    /// A position from a game of the player's, to play on from
    /// ("playout:<game>:<ply>").
    Playout,
}

impl CardKind {
    fn as_str(self) -> &'static str {
        match self {
            CardKind::Mistake => "mistake",
            CardKind::Puzzle => "puzzle",
            CardKind::Endgame => "endgame",
            CardKind::Opening => "opening",
            CardKind::Habit => "habit",
            CardKind::Playout => "playout",
        }
    }

    fn parse(s: &str) -> CardKind {
        match s {
            "mistake" => CardKind::Mistake,
            "endgame" => CardKind::Endgame,
            "opening" => CardKind::Opening,
            "habit" => CardKind::Habit,
            "playout" => CardKind::Playout,
            _ => CardKind::Puzzle,
        }
    }
}

/// What a learned game was, for counting it fairly.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct GameExtra {
    pub game: String,
    /// When the coach learned it.
    pub at_ms: i64,
    /// "own", or "bot" for one played in the app.
    pub mode: String,
    /// Played without any help. None when that was not kept.
    pub unaided: Option<bool>,
    /// Moves the player made.
    pub own_moves: u32,
    /// The most and the least the player could expect to score, on their
    /// own moves. None when the moves were not kept.
    pub best_ep: Option<f64>,
    pub worst_ep: Option<f64>,
    /// Long enough, and against a fair opponent. Decided when it was
    /// learned, so that growing stronger never takes a game away.
    pub counts: bool,
    pub reviewed_ms: Option<i64>,
    /// From the game itself.
    pub result: Option<f64>,
    pub blunders: u32,
    pub opponent_rating: Option<i32>,
    pub accuracy: Option<f64>,
    /// How strong the bot plays, on the bots' own scale. Not always what it
    /// is called: a "Human 2000" makes the moves of people of 2000, one at a
    /// time, and plays below them.
    pub bot_strength: Option<i32>,
    /// The player's rating at the site, in this game.
    pub own_rating: Option<i32>,
}

impl GameExtra {
    /// What the bot is worth: its strength, or its name's rating when that
    /// was not kept.
    pub fn bot_level(&self) -> Option<i32> {
        self.bot_strength.or(self.opponent_rating)
    }

    pub fn beat_bot(&self) -> bool {
        self.mode == "bot" && self.unaided == Some(true) && self.result == Some(1.0)
    }
}

/// A quest of one day (see `coach::quests`).
#[derive(Debug, Clone, PartialEq)]
pub struct QuestRow {
    pub day: i64,
    pub slot: u32,
    pub kind: String,
    /// What it is about, for its kind.
    pub key: String,
    pub target: u32,
    pub progress: u32,
    pub done_ms: Option<i64>,
}

/// The badge of a month, counted in months since year 0.
#[derive(Debug, Clone, PartialEq)]
pub struct MonthRow {
    pub month: i64,
    pub target: u32,
    pub points: u32,
    pub earned_ms: Option<i64>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct RecordRow {
    pub id: String,
    pub value: f64,
    pub game: Option<String>,
    pub at_ms: i64,
}

/// Something rare in a game. The ply is 0 when it is the whole game.
#[derive(Debug, Clone, PartialEq)]
pub struct FindRow {
    pub id: String,
    pub game: String,
    pub ply: u32,
    pub at_ms: i64,
}

/// A move that may be a find (see [`Store::find_candidates`]).
#[derive(Debug, Clone, PartialEq)]
pub struct FindCandidate {
    pub game: String,
    pub ply: u32,
    pub fen: String,
    pub played: String,
    pub best: Option<String>,
    pub ep_loss: f64,
    pub class: String,
    /// The last move of a game the player won.
    pub last: bool,
}

/// See [`Store::attempt_marks`].
#[derive(Debug, Clone, PartialEq)]
pub struct AttemptMark {
    pub pid: String,
    pub at_ms: i64,
    /// At the first try, without a hint.
    pub solved: bool,
    pub rating: i32,
    /// The player's rating it was chosen by (see [`AttemptRow::level`]).
    pub level: f64,
    pub mode: String,
}

/// See [`Store::reviews`].
#[derive(Debug, Clone, PartialEq)]
pub struct ReviewMark {
    pub card: i64,
    pub at_ms: i64,
    pub grade: u32,
    /// None for reviews from before this was kept.
    pub due: Option<bool>,
    pub kind: CardKind,
    pub created_ms: i64,
}

/// See [`Store::waiting`].
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct Waiting {
    pub due: u32,
    pub since_ms: Option<i64>,
    pub last_ms: Option<i64>,
}

/// One move of a game's opening, as the repertoire stores it.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct RepertoireEntry {
    /// The position before the move, without the move counters.
    pub fen: String,
    pub uci: String,
    pub san: String,
    pub mine: bool,
    /// Expected points lost (0 for the opponent's moves).
    pub loss: f64,
    pub book: bool,
    pub best: Option<String>,
    pub accepted: Vec<String>,
    /// For a costly move of the player's: what kind of mistake it was, and
    /// the engine's line after it.
    pub kind: Option<String>,
    pub reply: Vec<String>,
    /// Where in its game it was played.
    pub ply: u32,
}

/// A move of the repertoire with its totals over the player's games.
#[derive(Debug, Clone, PartialEq)]
pub struct RepertoireRow {
    pub fen: String,
    pub uci: String,
    pub san: String,
    pub mine: bool,
    pub games: u32,
    pub loss_sum: f64,
    pub book: bool,
    pub best: Option<String>,
    pub accepted: Vec<String>,
    pub last_ms: i64,
    pub kind: Option<String>,
    pub reply: Vec<String>,
    /// The latest game it was played in, and where. None for moves recorded
    /// before that was kept.
    pub game: Option<String>,
    pub ply: Option<u32>,
}

/// How one game's opening went for the player.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct OpeningGameRow {
    pub id: String,
    /// When it was played, or learned when that is not known.
    pub at_ms: i64,
    pub opening: String,
    pub opponent: Option<String>,
    pub result: f64,
    pub accuracy: Option<f64>,
    pub bot: bool,
    /// How strong the bot was, on the bots' own scale.
    pub bot_level: Option<i32>,
    /// Both players' ratings on the same scale, when the game had them.
    pub ratings: Option<(i32, i32)>,
}

/// The parts of a move fact the slip analysis reads.
#[derive(Debug, Clone, PartialEq)]
pub struct FactRow {
    pub ep_before: f64,
    pub ep_loss: f64,
    pub class: String,
    pub phase: String,
    pub clock_ms: Option<i64>,
    pub base_ms: Option<i64>,
}

/// Where a game turned: the player's own move, and the game it was in.
#[derive(Debug, Clone, PartialEq)]
pub struct TurnRow {
    pub game: String,
    pub ply: u32,
    /// The position before the move.
    pub fen: String,
    pub played: String,
    pub best: Option<String>,
    pub ep_before: f64,
}

/// A recorded move as the Mind reads it.
#[derive(Debug, Clone, PartialEq)]
pub struct MindSample {
    pub game: String,
    pub ply: u32,
    pub fen: String,
    pub played: String,
    pub phase: String,
    pub low_clock: bool,
    /// Expected points the move lost.
    pub loss: f32,
    /// Log-probabilities per anchor and first-choice bits, once scored.
    pub scores: Option<(Vec<f32>, u32)>,
}

/// A game as the mistake memory keeps it.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct MomentGameRow {
    pub game: String,
    /// When it was played (or added, when unknown).
    pub at_ms: i64,
    pub base_ms: Option<i64>,
    /// The player's usual thinking time per move in this game.
    pub think_ms: Option<i64>,
    /// The player's judged moves in the opening, middlegame and endgame.
    pub moves: [u32; 3],
}

/// A moment as the mistake memory keeps it: a mistake, a critical move
/// found, or a mistake the blunder check caught.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct MomentRow {
    pub game: String,
    pub ply: u32,
    pub kind: String,
    pub fen: String,
    pub prev_fen: Option<String>,
    pub prev_move: Option<String>,
    pub played: String,
    pub best: String,
    pub best_line: Vec<String>,
    pub punish_line: Vec<String>,
    pub ep_before: f64,
    pub ep_loss: f64,
    /// Expected points between the best and second-best moves.
    pub gap: f64,
    pub phase: String,
    pub clock_ms: Option<i64>,
    pub think_ms: Option<i64>,
    pub reading: Reading,
    /// The share of players at the player's level who find the best move,
    /// once the coach brain has read the position.
    pub p_best: Option<f64>,
}

/// A moment's position, for the coach brain to read.
#[derive(Debug, Clone, PartialEq)]
pub struct UnreadMoment {
    pub game: String,
    pub ply: u32,
    pub fen: String,
    pub best: String,
    /// Something went wrong here, so its code is kept.
    pub mistake: bool,
}

/// What the coach brain said about a moment.
#[derive(Debug, Clone, PartialEq)]
pub struct MindReading {
    pub game: String,
    pub ply: u32,
    pub p_best: Option<f64>,
    pub code: Option<Code>,
}

/// A mistake with its position's code.
#[derive(Debug, Clone, PartialEq)]
pub struct CodedMistake {
    pub game: String,
    pub ply: u32,
    pub at_ms: i64,
    pub fen: String,
    pub played: String,
    pub best: String,
    pub opponent: Option<String>,
    pub code: Code,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct CardRow {
    pub id: i64,
    pub kind: CardKind,
    /// Unique source: "game:<id>:<ply>", "puzzle:<pid>", "endgame:<id>" or
    /// "opening:<side>:<position>".
    pub reference: String,
    /// Puzzle format: the position before `moves[0]`, the opponent's move.
    pub fen: String,
    pub moves: Vec<String>,
    /// Other first moves that also count as solving it.
    pub accepted: Vec<String>,
    pub themes: Vec<String>,
    pub skill: Option<String>,
    pub rating: i32,
    /// What happened, in the coach's words.
    pub note: String,
    pub game: Option<String>,
    pub memory: Option<CardMemory>,
    pub due_ms: i64,
    pub last_ms: Option<i64>,
    pub reps: u32,
    pub lapses: u32,
    pub created_ms: i64,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct DailyRow {
    pub day: i64,
    pub xp: i64,
    /// Time spent training.
    pub ms: i64,
    pub puzzles: u32,
    pub solved: u32,
    pub reviews: u32,
    pub goal_met: bool,
    pub freeze_used: bool,
    /// A day off in the player's plan: it neither adds to the streak nor
    /// breaks it.
    #[serde(default)]
    pub rest: bool,
    /// The day's session was finished.
    #[serde(default)]
    pub session_done: bool,
    /// The part of `xp` that came from games learned in the background, from
    /// before those stopped earning.
    #[serde(default)]
    pub passive: i64,
}

impl DailyRow {
    /// Whether the day counts as one of training: its session was finished,
    /// or its goal met.
    pub fn trained(&self) -> bool {
        self.goal_met || self.session_done
    }

    /// XP the player worked for.
    pub fn earned(&self) -> i64 {
        (self.xp - self.passive).max(0)
    }
}

/// An envelope with a sealed move. What is in it is decided when it is
/// opened.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SealedRow {
    pub day: i64,
    /// "classic" or "own".
    pub kind: Option<String>,
    /// The famous move's name, or the game and ply of the player's.
    pub key: Option<String>,
    pub opened_ms: Option<i64>,
    pub found: Option<bool>,
}

/// A plan of some weeks (see `program`). What it holds beyond this is the
/// coach's, as JSON.
#[derive(Debug, Clone, PartialEq)]
pub struct ProgramRow {
    pub id: i64,
    pub created_ms: i64,
    pub start_day: i64,
    pub weeks: u32,
    /// "active", "paused", "finished" or "dropped".
    pub status: String,
    pub intake: String,
    pub goals: String,
    pub baseline: String,
    pub state: String,
    pub end_day: Option<i64>,
}

/// One week of a plan, from the day it began.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct ProgramWeekRow {
    pub program: i64,
    /// The first is 1.
    pub week: u32,
    pub purpose: String,
    pub first_day: i64,
    /// Its training days, Monday the lowest bit.
    pub days: u32,
    pub tasks: String,
    /// How far each task came, once the week is closed.
    pub done: Option<String>,
    pub trained: u32,
    pub kept: bool,
    /// What the player said of it.
    pub feel: Option<String>,
    pub closed_ms: Option<i64>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ProgramChangeRow {
    pub at_ms: i64,
    pub reason: String,
    pub detail: String,
}

/// A learned game, as a plan counts it.
#[derive(Debug, Clone, PartialEq)]
pub struct GameFact {
    pub game: String,
    /// When it was played, or learned when that is not known.
    pub at_ms: i64,
    pub bot: bool,
    pub unaided: Option<bool>,
    pub own_moves: u32,
    pub result: Option<f64>,
    pub best_ep: Option<f64>,
    pub worst_ep: Option<f64>,
    pub reviewed_ms: Option<i64>,
    /// It had a clock.
    pub timed: bool,
    pub endgame_moves: u32,
}

/// Running mean and variance of an activity's reward (Welford).
#[derive(Debug, Clone, Copy, Default, PartialEq, Serialize, Deserialize)]
pub struct ArmRow {
    pub n: f64,
    pub mean: f64,
    pub m2: f64,
}

impl ArmRow {
    pub fn add(&mut self, x: f64) {
        self.n += 1.0;
        let d = x - self.mean;
        self.mean += d / self.n;
        self.m2 += d * (x - self.mean);
    }

    pub fn variance(&self) -> f64 {
        if self.n > 1.0 { self.m2 / (self.n - 1.0) } else { 1.0 }
    }
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct LessonRow {
    pub step: u32,
    pub stars: u32,
    pub updated_ms: i64,
}

pub struct Store {
    conn: Connection,
}

fn card_from_row(r: &Row<'_>) -> rusqlite::Result<CardRow> {
    let stability: Option<f64> = r.get("stability")?;
    let difficulty: Option<f64> = r.get("difficulty")?;
    let stability_fast: Option<f64> = r.get("stability_fast")?;
    let memory = match (stability, difficulty) {
        (Some(s), Some(d)) => Some(CardMemory {
            stability: s as f32,
            difficulty: d as f32,
            stability_fast: stability_fast.unwrap_or(s) as f32,
        }),
        _ => None,
    };
    Ok(CardRow {
        id: r.get("id")?,
        kind: CardKind::parse(&r.get::<_, String>("kind")?),
        reference: r.get("ref")?,
        fen: r.get("fen")?,
        moves: from_json(&r.get::<_, String>("moves")?),
        accepted: from_json(&r.get::<_, String>("accepted")?),
        themes: from_json(&r.get::<_, String>("themes")?),
        skill: r.get("skill")?,
        rating: r.get("rating")?,
        note: r.get("note")?,
        game: r.get("game")?,
        memory,
        due_ms: r.get("due_ms")?,
        last_ms: r.get("last_ms")?,
        reps: r.get("reps")?,
        lapses: r.get("lapses")?,
        created_ms: r.get("created_ms")?,
    })
}

fn attempt_from_row(r: &Row<'_>) -> rusqlite::Result<AttemptRow> {
    Ok(AttemptRow {
        pid: r.get("pid")?,
        at_ms: r.get("at_ms")?,
        day: r.get("day")?,
        rating: r.get("rating")?,
        themes: from_json(&r.get::<_, String>("themes")?),
        success: r.get("success")?,
        ms: r.get::<_, i64>("ms")? as u64,
        hints: r.get("hints")?,
        mode: r.get("mode")?,
        before: r.get("before")?,
        after: r.get("after")?,
        level: r.get("level")?,
    })
}

fn daily_from_row(r: &Row<'_>) -> rusqlite::Result<DailyRow> {
    Ok(DailyRow {
        day: r.get("day")?,
        xp: r.get("xp")?,
        ms: r.get("ms")?,
        puzzles: r.get("puzzles")?,
        solved: r.get("solved")?,
        reviews: r.get("reviews")?,
        goal_met: r.get("goal_met")?,
        freeze_used: r.get("freeze_used")?,
        rest: r.get("rest")?,
        session_done: r.get("session_done")?,
        passive: r.get("passive")?,
    })
}

const GAME_COLUMNS: &str = "id, site, played_ms, added_ms, side, result, accuracy, opponent, opponent_rating, opening, \
     time_control, plies, mistakes, blunders, ep_lost, accuracy_by_phase";

fn game_from_row(r: &Row<'_>) -> rusqlite::Result<GameRow> {
    Ok(GameRow {
        id: r.get(0)?,
        site: r.get(1)?,
        played_ms: r.get(2)?,
        added_ms: r.get(3)?,
        side: r.get(4)?,
        result: r.get(5)?,
        accuracy: r.get(6)?,
        opponent: r.get(7)?,
        opponent_rating: r.get(8)?,
        opening: r.get(9)?,
        time_control: r.get(10)?,
        plies: r.get(11)?,
        mistakes: r.get(12)?,
        blunders: r.get(13)?,
        ep_lost: r.get(14)?,
        accuracy_by_phase: from_json(&r.get::<_, String>(15)?),
    })
}

const CARD_COLUMNS: &str = "id, kind, ref, fen, moves, accepted, themes, skill, rating, note, game, stability, \
     difficulty, stability_fast, due_ms, last_ms, reps, lapses, created_ms";

impl Store {
    pub fn open(path: &Path) -> Result<Self> {
        if let Some(parent) = path.parent() {
            std::fs::create_dir_all(parent)?;
        }
        Self::init(Connection::open(path)?)
    }

    pub fn open_in_memory() -> Result<Self> {
        Self::init(Connection::open_in_memory()?)
    }

    fn init(conn: Connection) -> Result<Self> {
        conn.execute_batch("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA foreign_keys=ON;")?;
        let version = conn.query_row("PRAGMA user_version", [], |r| r.get::<_, i64>(0))? as usize;
        for (i, sql) in MIGRATIONS.iter().enumerate().skip(version) {
            let tx = conn.unchecked_transaction()?;
            tx.execute_batch(sql)?;
            tx.execute_batch(&format!("PRAGMA user_version = {}", i + 1))?;
            tx.commit()?;
        }
        Ok(Self { conn })
    }

    /// The newest version of the database this code knows.
    pub const VERSION: u32 = MIGRATIONS.len() as u32;

    /// Writes a complete copy to `to`, replacing any file there. The copy is
    /// of one moment, whatever is still in the write-ahead log.
    pub fn snapshot(&self, to: &Path) -> Result<SnapshotInfo> {
        if to.exists() {
            std::fs::remove_file(to)?;
        }
        let path = to.to_str().ok_or_else(|| crate::Error::Other(format!("cannot write to {}", to.display())))?;
        self.conn.execute("VACUUM INTO ?1", [path])?;
        crate::backup::info(&self.conn)
    }

    /// Closes the database with everything in its main file: no write-ahead
    /// log is left beside it.
    pub(crate) fn close_as_one_file(self) -> Result<SnapshotInfo> {
        let info = crate::backup::info(&self.conn)?;
        self.conn.query_row("PRAGMA journal_mode=DELETE", [], |_| Ok(()))?;
        self.conn.close().map_err(|(_, e)| e)?;
        Ok(info)
    }

    /// A database as version `version` left it.
    #[cfg(test)]
    pub(crate) fn create_at_version(path: &Path, version: u32) -> Result<Connection> {
        let conn = Connection::open(path)?;
        for (i, sql) in MIGRATIONS.iter().take(version as usize).enumerate() {
            conn.execute_batch(sql)?;
            conn.execute_batch(&format!("PRAGMA user_version = {}", i + 1))?;
        }
        Ok(conn)
    }

    /// Explicit transactions, for callers that need `&mut` access to other
    /// state while writing (the coach's `record`).
    pub fn begin(&self) -> Result<()> {
        self.conn.execute_batch("BEGIN")?;
        Ok(())
    }

    pub fn commit(&self) -> Result<()> {
        self.conn.execute_batch("COMMIT")?;
        Ok(())
    }

    pub fn rollback(&self) {
        let _ = self.conn.execute_batch("ROLLBACK");
    }

    /// Runs `f` in a transaction.
    pub fn tx<T>(&self, f: impl FnOnce(&Store) -> Result<T>) -> Result<T> {
        let tx = self.conn.unchecked_transaction()?;
        let out = f(self)?;
        tx.commit()?;
        Ok(out)
    }

    // ------------------------------------------------------- profile ---

    pub fn get(&self, key: &str) -> Result<Option<String>> {
        Ok(self.conn.query_row("SELECT value FROM profile WHERE key = ?1", [key], |r| r.get(0)).optional()?)
    }

    pub fn set(&self, key: &str, value: &str) -> Result<()> {
        self.conn.execute(
            "INSERT INTO profile(key, value) VALUES(?1, ?2) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
            params![key, value],
        )?;
        Ok(())
    }

    pub fn get_json<T: DeserializeOwned>(&self, key: &str) -> Result<Option<T>> {
        Ok(self.get(key)?.and_then(|s| serde_json::from_str(&s).ok()))
    }

    pub fn set_json<T: Serialize>(&self, key: &str, value: &T) -> Result<()> {
        self.set(key, &to_json(value))
    }

    // -------------------------------------------------------- skills ---

    pub fn skills(&self) -> Result<HashMap<String, SkillRow>> {
        let mut s =
            self.conn.prepare_cached("SELECT id, rating, rd, vol, n, impact, impact_games, updated_ms FROM skill")?;
        let rows = s.query_map([], |r| {
            Ok(SkillRow {
                id: r.get(0)?,
                glicko: Glicko { rating: r.get(1)?, rd: r.get(2)?, volatility: r.get(3)? },
                n: r.get(4)?,
                impact: r.get(5)?,
                impact_games: r.get(6)?,
                updated_ms: r.get(7)?,
            })
        })?;
        let mut out = HashMap::new();
        for row in rows {
            let row = row?;
            out.insert(row.id.clone(), row);
        }
        Ok(out)
    }

    /// Saves a skill and its snapshot for `day`.
    pub fn save_skill(&self, s: &SkillRow, day: i64) -> Result<()> {
        self.conn
            .prepare_cached(
                "INSERT INTO skill(id, rating, rd, vol, n, impact, impact_games, updated_ms)
                 VALUES(?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)
                 ON CONFLICT(id) DO UPDATE SET rating = excluded.rating, rd = excluded.rd,
                   vol = excluded.vol, n = excluded.n, impact = excluded.impact,
                   impact_games = excluded.impact_games, updated_ms = excluded.updated_ms",
            )?
            .execute(params![
                s.id,
                s.glicko.rating,
                s.glicko.rd,
                s.glicko.volatility,
                s.n,
                s.impact,
                s.impact_games,
                s.updated_ms
            ])?;
        self.conn
            .prepare_cached(
                "INSERT INTO skill_history(skill, day, rating, rd, impact) VALUES(?1, ?2, ?3, ?4, ?5)
                 ON CONFLICT(skill, day) DO UPDATE SET rating = excluded.rating, rd = excluded.rd,
                   impact = excluded.impact",
            )?
            .execute(params![s.id, day, s.glicko.rating, s.glicko.rd, s.impact])?;
        Ok(())
    }

    /// (day, rating, rd, impact) for `skill` since `from_day`.
    pub fn skill_history(&self, skill: &str, from_day: i64) -> Result<Vec<(i64, f64, f64, f64)>> {
        let mut s = self.conn.prepare_cached(
            "SELECT day, rating, rd, impact FROM skill_history WHERE skill = ?1 AND day >= ?2 ORDER BY day",
        )?;
        let rows = s.query_map(params![skill, from_day], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// The latest snapshot of every skill on or before `day`.
    pub fn skills_as_of(&self, day: i64) -> Result<HashMap<String, (f64, f64)>> {
        let mut s = self.conn.prepare_cached(
            "SELECT h.skill, h.rating, h.rd FROM skill_history h
             JOIN (SELECT skill, MAX(day) AS d FROM skill_history WHERE day <= ?1 GROUP BY skill) m
               ON h.skill = m.skill AND h.day = m.d",
        )?;
        let rows = s.query_map([day], |r| Ok((r.get::<_, String>(0)?, (r.get(1)?, r.get(2)?))))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    // ------------------------------------------------------ attempts ---

    pub fn add_attempt(&self, a: &AttemptRow) -> Result<()> {
        self.conn
            .prepare_cached(
                "INSERT INTO puzzle_attempt(pid, at_ms, day, rating, themes, success, ms, hints, mode, before, after, level)
                 VALUES(?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12)",
            )?
            .execute(params![
                a.pid,
                a.at_ms,
                a.day,
                a.rating,
                to_json(&a.themes),
                a.success,
                a.ms as i64,
                a.hints,
                a.mode,
                a.before,
                a.after,
                a.level
            ])?;
        Ok(())
    }

    pub fn attempts_since(&self, from_ms: i64) -> Result<Vec<AttemptRow>> {
        let mut s = self.conn.prepare_cached("SELECT * FROM puzzle_attempt WHERE at_ms >= ?1 ORDER BY at_ms")?;
        let rows = s.query_map([from_ms], attempt_from_row)?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    pub fn attempts_on(&self, day: i64) -> Result<Vec<AttemptRow>> {
        let mut s = self.conn.prepare_cached("SELECT * FROM puzzle_attempt WHERE day = ?1 ORDER BY at_ms, id")?;
        let rows = s.query_map([day], attempt_from_row)?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// The first attempt at a puzzle.
    pub fn first_attempt(&self, pid: &str) -> Result<Option<AttemptRow>> {
        let mut s =
            self.conn.prepare_cached("SELECT * FROM puzzle_attempt WHERE pid = ?1 ORDER BY at_ms, id LIMIT 1")?;
        Ok(s.query_row([pid], attempt_from_row).optional()?)
    }

    pub fn attempted_since(&self, from_ms: i64) -> Result<HashSet<String>> {
        let mut s = self.conn.prepare_cached("SELECT DISTINCT pid FROM puzzle_attempt WHERE at_ms >= ?1")?;
        let rows = s.query_map([from_ms], |r| r.get(0))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// Every attempt without its details, oldest first.
    pub fn attempt_marks(&self) -> Result<Vec<AttemptMark>> {
        let mut s = self.conn.prepare_cached(
            "SELECT pid, at_ms, success AND hints = 0, rating, COALESCE(level, before), mode FROM puzzle_attempt ORDER BY at_ms, id",
        )?;
        let rows = s.query_map([], |r| {
            Ok(AttemptMark {
                pid: r.get(0)?,
                at_ms: r.get(1)?,
                solved: r.get(2)?,
                rating: r.get(3)?,
                level: r.get(4)?,
                mode: r.get(5)?,
            })
        })?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    pub fn attempt_count(&self) -> Result<u64> {
        Ok(self.conn.query_row("SELECT COUNT(*) FROM puzzle_attempt", [], |r| r.get::<_, i64>(0))? as u64)
    }

    /// Best Rush score (puzzles solved in one run).
    pub fn best_of(&self, key: &str) -> Result<i64> {
        Ok(self.get(key)?.and_then(|v| v.parse().ok()).unwrap_or(0))
    }

    // --------------------------------------------------------- games ---

    pub fn has_game(&self, id: &str) -> Result<bool> {
        Ok(self.conn.query_row("SELECT 1 FROM game WHERE id = ?1", [id], |_| Ok(())).optional()?.is_some())
    }

    /// When a learned game was learned, in milliseconds.
    pub fn game_added(&self, id: &str) -> Result<Option<i64>> {
        Ok(self.conn.query_row("SELECT added_ms FROM game WHERE id = ?1", [id], |r| r.get(0)).optional()?)
    }

    pub fn add_game(&self, g: &GameRow) -> Result<()> {
        self.conn.execute(
            "INSERT OR REPLACE INTO game(id, site, played_ms, added_ms, side, result, accuracy, opponent,
               opponent_rating, opening, time_control, plies, mistakes, blunders, ep_lost, accuracy_by_phase)
             VALUES(?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16)",
            params![
                g.id,
                g.site,
                g.played_ms,
                g.added_ms,
                g.side,
                g.result,
                g.accuracy,
                g.opponent,
                g.opponent_rating,
                g.opening,
                g.time_control,
                g.plies,
                g.mistakes,
                g.blunders,
                g.ep_lost,
                to_json(&g.accuracy_by_phase)
            ],
        )?;
        self.conn.execute("DELETE FROM game_event WHERE game = ?1", [&g.id])?;
        Ok(())
    }

    /// Games, most recent first (by when they were played, else added).
    pub fn games(&self, limit: usize) -> Result<Vec<GameRow>> {
        let mut s = self.conn.prepare_cached(&format!(
            "SELECT {GAME_COLUMNS} FROM game ORDER BY COALESCE(played_ms, added_ms) DESC LIMIT ?1"
        ))?;
        let rows = s.query_map([limit as i64], game_from_row)?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    pub fn game(&self, id: &str) -> Result<Option<GameRow>> {
        let mut s = self.conn.prepare_cached(&format!("SELECT {GAME_COLUMNS} FROM game WHERE id = ?1"))?;
        Ok(s.query_row([id], game_from_row).optional()?)
    }

    /// Keeps what a game was, once. A review of it that is already marked
    /// stays.
    pub fn add_game_extra(&self, g: &GameExtra) -> Result<()> {
        self.conn.execute(
            "INSERT OR IGNORE INTO game_extra(game, mode, unaided, own_moves, best_ep, worst_ep, counts, bot_strength, own_rating)
             VALUES(?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)",
            params![g.game, g.mode, g.unaided, g.own_moves, g.best_ep, g.worst_ep, g.counts, g.bot_strength, g.own_rating],
        )?;
        Ok(())
    }

    /// What every learned game was, in the order the coach learned them.
    pub fn game_extras(&self) -> Result<Vec<GameExtra>> {
        let mut s = self.conn.prepare_cached(
            "SELECT x.game, g.added_ms, x.mode, x.unaided, x.own_moves, x.best_ep, x.worst_ep, x.counts, x.reviewed_ms,
               g.result, g.blunders, g.opponent_rating, g.accuracy, x.bot_strength, x.own_rating
             FROM game_extra x JOIN game g ON g.id = x.game ORDER BY g.added_ms, g.id",
        )?;
        let rows = s.query_map([], |r| {
            Ok(GameExtra {
                game: r.get(0)?,
                at_ms: r.get(1)?,
                mode: r.get(2)?,
                unaided: r.get(3)?,
                own_moves: r.get(4)?,
                best_ep: r.get(5)?,
                worst_ep: r.get(6)?,
                counts: r.get(7)?,
                reviewed_ms: r.get(8)?,
                result: r.get(9)?,
                blunders: r.get(10)?,
                opponent_rating: r.get(11)?,
                accuracy: r.get(12)?,
                bot_strength: r.get(13)?,
                own_rating: r.get(14)?,
            })
        })?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// The strongest bot the player beat without help.
    pub fn best_bot_beaten(&self) -> Result<Option<i32>> {
        Ok(self.conn.query_row(
            "SELECT MAX(COALESCE(x.bot_strength, g.opponent_rating)) FROM game_extra x JOIN game g ON g.id = x.game
             WHERE x.mode = 'bot' AND x.unaided = 1 AND g.result = 1",
            [],
            |r| r.get(0),
        )?)
    }

    /// Every game that says something about the player's strength: the
    /// player's own, and those against bots without help.
    pub fn rated_games(&self) -> Result<Vec<RatedGame>> {
        let mut s = self.conn.prepare_cached(
            "SELECT COALESCE(g.played_ms, g.added_ms), g.site, g.time_control, x.mode = 'bot', g.result, x.bot_strength, x.own_rating
             FROM game_extra x JOIN game g ON g.id = x.game WHERE x.mode = 'own' OR x.unaided = 1",
        )?;
        let rows = s.query_map([], |r| {
            Ok(RatedGame {
                at_ms: r.get(0)?,
                site: r.get(1)?,
                time_control: r.get(2)?,
                bot: r.get(3)?,
                result: r.get(4)?,
                opponent: r.get(5)?,
                own: r.get(6)?,
            })
        })?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// Fills in the player's rating of a game learned before it was kept.
    pub fn set_own_rating(&self, game: &str, rating: i32) -> Result<()> {
        self.conn.execute(
            "UPDATE game_extra SET own_rating = ?2 WHERE game = ?1 AND own_rating IS NULL",
            params![game, rating],
        )?;
        Ok(())
    }

    /// Marks a game as reviewed to the end. False when it already was, or
    /// the coach does not know it.
    pub fn mark_reviewed(&self, game: &str, at_ms: i64) -> Result<bool> {
        let n = self.conn.execute(
            "UPDATE game_extra SET reviewed_ms = ?2 WHERE game = ?1 AND reviewed_ms IS NULL",
            params![game, at_ms],
        )?;
        Ok(n > 0)
    }

    /// Moves the player made in a game. None when it is not known.
    pub fn game_extra_moves(&self, game: &str) -> Result<Option<u32>> {
        Ok(self.conn.query_row("SELECT own_moves FROM game_extra WHERE game = ?1", [game], |r| r.get(0)).optional()?)
    }

    pub fn reviewed_ms(&self, game: &str) -> Result<Option<i64>> {
        let row = self
            .conn
            .query_row("SELECT reviewed_ms FROM game_extra WHERE game = ?1", [game], |r| r.get(0))
            .optional()?;
        Ok(row.flatten())
    }

    /// The player's latest game since `from_ms` that they have not reviewed,
    /// if it was long enough.
    pub fn unreviewed_game(&self, from_ms: i64, own_moves: u32) -> Result<Option<String>> {
        Ok(self
            .conn
            .query_row(
                "SELECT g.id FROM game g JOIN game_extra x ON x.game = g.id
                 WHERE x.reviewed_ms IS NULL AND x.own_moves >= ?2 AND COALESCE(g.played_ms, g.added_ms) >= ?1
                 ORDER BY COALESCE(g.played_ms, g.added_ms) DESC, g.added_ms DESC LIMIT 1",
                params![from_ms, own_moves],
                |r| r.get(0),
            )
            .optional()?)
    }

    // -------------------------------------------- quests and the month ---

    pub fn quests(&self, day: i64) -> Result<Vec<QuestRow>> {
        self.quests_where("day = ?1", day)
    }

    /// Quests since `day` that are not done.
    pub fn open_quests(&self, day: i64) -> Result<Vec<QuestRow>> {
        self.quests_where("day >= ?1 AND done_ms IS NULL", day)
    }

    fn quests_where(&self, cond: &str, day: i64) -> Result<Vec<QuestRow>> {
        let mut s = self.conn.prepare_cached(&format!(
            "SELECT day, slot, kind, params, target, progress, done_ms FROM quest WHERE {cond} ORDER BY day, slot"
        ))?;
        let rows = s.query_map([day], |r| {
            Ok(QuestRow {
                day: r.get(0)?,
                slot: r.get(1)?,
                kind: r.get(2)?,
                key: r.get(3)?,
                target: r.get(4)?,
                progress: r.get(5)?,
                done_ms: r.get(6)?,
            })
        })?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    pub fn save_quest(&self, q: &QuestRow) -> Result<()> {
        self.conn
            .prepare_cached("INSERT OR REPLACE INTO quest(day, slot, kind, params, target, progress, done_ms) VALUES(?1, ?2, ?3, ?4, ?5, ?6, ?7)")?
            .execute(params![q.day, q.slot, q.kind, q.key, q.target, q.progress, q.done_ms])?;
        Ok(())
    }

    /// Keeps an envelope for a day, once.
    pub fn seal(&self, day: i64) -> Result<()> {
        self.conn.prepare_cached("INSERT OR IGNORE INTO sealed(day) VALUES(?1)")?.execute([day])?;
        Ok(())
    }

    /// Every envelope, the oldest first.
    pub fn sealed(&self) -> Result<Vec<SealedRow>> {
        let mut s = self.conn.prepare_cached("SELECT day, kind, ref, opened_ms, found FROM sealed ORDER BY day")?;
        let rows = s.query_map([], |r| {
            Ok(SealedRow { day: r.get(0)?, kind: r.get(1)?, key: r.get(2)?, opened_ms: r.get(3)?, found: r.get(4)? })
        })?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    pub fn save_sealed(&self, e: &SealedRow) -> Result<()> {
        self.conn.execute(
            "INSERT OR REPLACE INTO sealed(day, kind, ref, opened_ms, found) VALUES(?1, ?2, ?3, ?4, ?5)",
            params![e.day, e.kind, e.key, e.opened_ms, e.found],
        )?;
        Ok(())
    }

    /// The last day each kind of quest was given.
    pub fn last_quest_days(&self) -> Result<HashMap<String, i64>> {
        let mut s = self.conn.prepare_cached("SELECT kind, MAX(day) FROM quest GROUP BY kind")?;
        let rows = s.query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    pub fn quests_done(&self, first: i64, last: i64) -> Result<u32> {
        let n = self.conn.query_row(
            "SELECT COUNT(*) FROM quest WHERE day BETWEEN ?1 AND ?2 AND done_ms IS NOT NULL",
            params![first, last],
            |r| r.get(0),
        )?;
        Ok(n)
    }

    pub fn month_badge(&self, month: i64) -> Result<Option<MonthRow>> {
        Ok(self.month_badges()?.into_iter().find(|m| m.month == month))
    }

    pub fn month_badges(&self) -> Result<Vec<MonthRow>> {
        let mut s =
            self.conn.prepare_cached("SELECT month, target, points, earned_ms FROM month_badge ORDER BY month")?;
        let rows = s.query_map([], |r| {
            Ok(MonthRow { month: r.get(0)?, target: r.get(1)?, points: r.get(2)?, earned_ms: r.get(3)? })
        })?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    pub fn save_month_badge(&self, m: &MonthRow) -> Result<()> {
        self.conn.execute(
            "INSERT OR REPLACE INTO month_badge(month, target, points, earned_ms) VALUES(?1, ?2, ?3, ?4)",
            params![m.month, m.target, m.points, m.earned_ms],
        )?;
        Ok(())
    }

    /// Cards of a kind that were due and solved in a stretch of time.
    pub fn solved_when_due(&self, kind: CardKind, span: std::ops::Range<i64>) -> Result<u32> {
        let n = self.conn.query_row(
            "SELECT COUNT(DISTINCT l.card) FROM review_log l JOIN card c ON c.id = l.card
             WHERE c.kind = ?1 AND l.at_ms >= ?2 AND l.at_ms < ?3 AND l.grade > 1 AND l.due = 1",
            params![kind.as_str(), span.start, span.end],
            |r| r.get(0),
        )?;
        Ok(n)
    }

    /// Whether a card was solved in a stretch of time, due or not.
    pub fn played_well(&self, reference: &str, span: std::ops::Range<i64>) -> Result<bool> {
        let n: u32 = self.conn.query_row(
            "SELECT COUNT(*) FROM review_log l JOIN card c ON c.id = l.card
             WHERE c.ref = ?1 AND l.at_ms >= ?2 AND l.at_ms < ?3 AND l.grade > 1",
            params![reference, span.start, span.end],
            |r| r.get(0),
        )?;
        Ok(n > 0)
    }

    // ---------------------------------------------- records and finds ---

    /// Records and finds share a table: a find is the first of its kind,
    /// under "find.<id>".
    pub fn record_rows(&self) -> Result<Vec<RecordRow>> {
        let mut s = self.conn.prepare_cached("SELECT id, value, ref, at_ms FROM record WHERE id NOT LIKE 'find.%'")?;
        let rows =
            s.query_map([], |r| Ok(RecordRow { id: r.get(0)?, value: r.get(1)?, game: r.get(2)?, at_ms: r.get(3)? }))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    pub fn save_record(&self, r: &RecordRow) -> Result<()> {
        self.conn.execute(
            "INSERT OR REPLACE INTO record(id, value, ref, at_ms) VALUES(?1, ?2, ?3, ?4)",
            params![r.id, r.value, r.game, r.at_ms],
        )?;
        Ok(())
    }

    pub fn finds(&self) -> Result<Vec<FindRow>> {
        let mut s = self
            .conn
            .prepare_cached("SELECT substr(id, 6), value, ref, at_ms FROM record WHERE id LIKE 'find.%' ORDER BY id")?;
        let rows = s.query_map([], |r| {
            Ok(FindRow {
                id: r.get(0)?,
                ply: r.get::<_, f64>(1)? as u32,
                game: r.get::<_, Option<String>>(2)?.unwrap_or_default(),
                at_ms: r.get(3)?,
            })
        })?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    pub fn add_find(&self, f: &FindRow) -> Result<()> {
        self.conn.execute(
            "INSERT OR IGNORE INTO record(id, value, ref, at_ms) VALUES('find.' || ?1, ?2, ?3, ?4)",
            params![f.id, f.ply, f.game, f.at_ms],
        )?;
        Ok(())
    }

    /// Moves that may be a find, in the player's own games and those played
    /// without help that the coach learned since `from_ms`: promotions,
    /// brilliant moves, and the last move of each win.
    pub fn find_candidates(&self, from_ms: i64) -> Result<Vec<FindCandidate>> {
        let mut s = self.conn.prepare_cached(
            "SELECT f.game, f.ply, f.fen, f.played, f.best, f.ep_loss, f.class, f.ply >= g.plies - 1 AND g.result = 1
             FROM game g JOIN game_extra x ON x.game = g.id JOIN move_fact f ON f.game = g.id
             WHERE g.added_ms >= ?1 AND (x.mode = 'own' OR x.unaided = 1)
               AND ((f.ply >= g.plies - 1 AND g.result = 1) OR length(f.played) = 5 OR f.class = 'brilliant')
             ORDER BY COALESCE(g.played_ms, g.added_ms), f.ply",
        )?;
        let rows = s.query_map([from_ms], |r| {
            Ok(FindCandidate {
                game: r.get(0)?,
                ply: r.get(1)?,
                fen: r.get(2)?,
                played: r.get(3)?,
                best: r.get(4)?,
                ep_loss: r.get(5)?,
                class: r.get(6)?,
                last: r.get::<_, Option<bool>>(7)?.unwrap_or(false),
            })
        })?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    // -------------------------------------------------------- badges ---

    /// Adds an earned step. False if the player already had it.
    pub fn add_step(&self, s: &StepRow) -> Result<bool> {
        let n = self
            .conn
            .prepare_cached("INSERT OR IGNORE INTO badge_step(badge, step, at_ms, value, proof, seen) VALUES(?1, ?2, ?3, ?4, ?5, ?6)")?
            .execute(params![s.badge, s.step, s.at_ms, s.value, to_json(&s.proof), s.seen])?;
        Ok(n > 0)
    }

    /// Every step the player earned.
    pub fn steps(&self) -> Result<Vec<StepRow>> {
        let mut s = self
            .conn
            .prepare_cached("SELECT badge, step, at_ms, value, proof, seen FROM badge_step ORDER BY badge, step")?;
        let rows = s.query_map([], |r| {
            Ok(StepRow {
                badge: r.get(0)?,
                step: r.get(1)?,
                at_ms: r.get(2)?,
                value: r.get(3)?,
                proof: from_json(r.get_ref(4)?.as_str()?),
                seen: r.get(5)?,
            })
        })?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// Marks every step as shown to the player.
    pub fn see_steps(&self) -> Result<()> {
        self.conn.execute("UPDATE badge_step SET seen = 1 WHERE seen = 0", [])?;
        Ok(())
    }

    /// The stars of each endgame drill, and when it was last played.
    pub fn endgame_stars(&self) -> Result<Vec<(i64, String, u32)>> {
        let mut s = self.conn.prepare_cached(
            "SELECT COALESCE(c.last_ms, 0), substr(c.ref, 9), CAST(p.value AS INTEGER)
             FROM card c JOIN profile p ON p.key = 'app.endgame.stars.' || substr(c.ref, 9)
             WHERE c.kind = 'endgame' AND CAST(p.value AS INTEGER) > 0 ORDER BY 1, 2",
        )?;
        let rows = s.query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    pub fn add_event(&self, e: &EventRow) -> Result<()> {
        self.conn
            .prepare_cached(
                "INSERT INTO game_event(game, ply, kind, fen, played, best, ep_loss, class, phase, motif, themes,
                   skills, clock_ms, at_ms)
                 VALUES(?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14)",
            )?
            .execute(params![
                e.game,
                e.ply,
                e.kind,
                e.fen,
                e.played,
                e.best,
                e.ep_loss,
                e.class,
                e.phase,
                e.motif,
                to_json(&e.themes),
                to_json(&e.skills),
                e.clock_ms,
                e.at_ms
            ])?;
        Ok(())
    }

    pub fn events(&self, game: Option<&str>) -> Result<Vec<EventRow>> {
        let mut s = self.conn.prepare_cached(
            "SELECT game, ply, kind, fen, played, best, ep_loss, class, phase, motif, themes, skills, clock_ms, at_ms
             FROM game_event WHERE (?1 IS NULL OR game = ?1) ORDER BY at_ms, ply",
        )?;
        let rows = s.query_map([game], |r| {
            Ok(EventRow {
                game: r.get(0)?,
                ply: r.get(1)?,
                kind: r.get(2)?,
                fen: r.get(3)?,
                played: r.get(4)?,
                best: r.get(5)?,
                ep_loss: r.get(6)?,
                class: r.get(7)?,
                phase: r.get(8)?,
                motif: r.get(9)?,
                themes: from_json(&r.get::<_, String>(10)?),
                skills: from_json(&r.get::<_, String>(11)?),
                clock_ms: r.get(12)?,
                at_ms: r.get(13)?,
            })
        })?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    // ---------------------------------------------------- repertoire ---

    /// Records a game's opening moves once. False if the game was already
    /// in the repertoire.
    pub fn add_repertoire(&self, game: &str, side: &str, plies: &[RepertoireEntry], now_ms: i64) -> Result<bool> {
        let added = self.conn.execute(
            "INSERT OR IGNORE INTO repertoire_game(game, side, at_ms) VALUES(?1, ?2, ?3)",
            params![game, side, now_ms],
        )?;
        if added == 0 {
            return Ok(false);
        }
        let mut s = self.conn.prepare_cached(
            "INSERT INTO repertoire(side, fen, uci, san, mine, games, loss_sum, book, best, accepted, last_ms, kind, reply, game, ply)
             VALUES(?1, ?2, ?3, ?4, ?5, 1, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14)
             ON CONFLICT(side, fen, uci) DO UPDATE SET
               games = games + 1, loss_sum = loss_sum + excluded.loss_sum, book = max(book, excluded.book),
               best = coalesce(excluded.best, best),
               accepted = CASE WHEN excluded.accepted = '[]' THEN accepted ELSE excluded.accepted END,
               last_ms = excluded.last_ms, kind = coalesce(excluded.kind, kind),
               reply = CASE WHEN excluded.reply = '[]' THEN reply ELSE excluded.reply END,
               game = excluded.game, ply = excluded.ply",
        )?;
        for e in plies {
            s.execute(params![
                side,
                e.fen,
                e.uci,
                e.san,
                e.mine,
                e.loss,
                e.book,
                e.best,
                to_json(&e.accepted),
                now_ms,
                e.kind,
                to_json(&e.reply),
                game,
                e.ply
            ])?;
        }
        Ok(true)
    }

    /// Adds what is known now about the moves of a game that was already in
    /// the repertoire: what kind of mistake each was, and what followed.
    /// Nothing is counted twice, and what is there stays.
    pub fn explain_repertoire(&self, game: &str, side: &str, plies: &[RepertoireEntry]) -> Result<()> {
        let mut s = self.conn.prepare_cached(
            "UPDATE repertoire SET kind = coalesce(kind, ?4), reply = CASE WHEN reply = '[]' THEN ?5 ELSE reply END,
               game = coalesce(game, ?6), ply = coalesce(ply, ?7)
             WHERE side = ?1 AND fen = ?2 AND uci = ?3",
        )?;
        for e in plies.iter().filter(|e| e.mine) {
            s.execute(params![side, e.fen, e.uci, e.kind, to_json(&e.reply), game, e.ply])?;
        }
        Ok(())
    }

    /// Records a game's moves once, then keeps at most the newest `keep`
    /// facts, dropping whole games (or days) at a time. False if the game
    /// was already recorded.
    pub fn add_facts(
        &self,
        game: &str,
        base_ms: Option<i64>,
        facts: &[crate::coach::MoveFact],
        at_ms: i64,
        keep: usize,
    ) -> Result<bool> {
        let known: bool =
            self.conn.query_row("SELECT EXISTS(SELECT 1 FROM move_fact WHERE game = ?1)", [game], |r| r.get(0))?;
        if known || facts.is_empty() {
            return Ok(false);
        }
        let mut s = self.conn.prepare_cached(
            "INSERT OR IGNORE INTO move_fact(game, ply, fen, played, best, ep_before, ep_loss, class, phase, clock_ms, base_ms, at_ms)
             VALUES(?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12)",
        )?;
        for f in facts {
            s.execute(params![
                game,
                f.ply,
                f.fen,
                f.played,
                f.best,
                f.ep_before,
                f.ep_loss,
                f.class,
                f.phase,
                f.clock_ms,
                base_ms,
                at_ms
            ])?;
        }
        let trimmed = self.conn.execute(
            "DELETE FROM move_fact WHERE at_ms <= (SELECT at_ms FROM move_fact ORDER BY at_ms DESC LIMIT 1 OFFSET ?1)",
            [keep as i64],
        )?;
        if trimmed > 0 {
            self.conn.execute(
                "DELETE FROM mind_score WHERE NOT EXISTS
                 (SELECT 1 FROM move_fact f WHERE f.game = mind_score.game AND f.ply = mind_score.ply)",
                [],
            )?;
        }
        Ok(true)
    }

    /// The newest `limit` recorded moves, with `model`'s scores where it has them.
    pub fn mind_samples(&self, model: &str, limit: usize) -> Result<Vec<MindSample>> {
        let mut s = self.conn.prepare_cached(
            "SELECT f.game, f.ply, f.fen, f.played, f.phase, f.clock_ms, f.base_ms, m.ll, m.hits, f.ep_loss
             FROM move_fact f LEFT JOIN mind_score m ON m.model = ?1 AND m.game = f.game AND m.ply = f.ply
             ORDER BY f.at_ms DESC, f.game, f.ply LIMIT ?2",
        )?;
        let rows = s.query_map(params![model, limit as i64], |r| {
            let ll: Option<Vec<u8>> = r.get(7)?;
            let hits: Option<i64> = r.get(8)?;
            Ok(MindSample {
                game: r.get(0)?,
                ply: r.get(1)?,
                fen: r.get(2)?,
                played: r.get(3)?,
                phase: r.get(4)?,
                low_clock: crate::coach::low_clock(r.get(5)?, r.get(6)?).unwrap_or(false),
                loss: r.get::<_, f64>(9)? as f32,
                scores: ll.zip(hits).map(|(ll, hits)| {
                    (ll.as_chunks::<4>().0.iter().map(|b| f32::from_le_bytes(*b)).collect(), hits as u32)
                }),
            })
        })?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// Stores `model`'s scores of recorded moves.
    pub fn add_mind_scores(&self, model: &str, rows: &[(String, u32, Vec<f32>, u32)]) -> Result<()> {
        let mut s = self.conn.prepare_cached(
            "INSERT OR REPLACE INTO mind_score(model, game, ply, ll, hits) VALUES(?1, ?2, ?3, ?4, ?5)",
        )?;
        for (game, ply, ll, hits) in rows {
            let blob: Vec<u8> = ll.iter().flat_map(|x| x.to_le_bytes()).collect();
            s.execute(params![model, game, ply, blob, hits])?;
        }
        Ok(())
    }

    // ------------------------------------------------------- moments ---

    /// Records a game's moments once, then keeps at most the newest `keep`,
    /// dropping whole games. False if the game was already recorded.
    pub fn add_moments(&self, g: &MomentGameRow, rows: &[MomentRow], keep: usize) -> Result<bool> {
        let added = self.conn.execute(
            "INSERT OR IGNORE INTO moment_game(game, at_ms, base_ms, think_ms, opening, middlegame, endgame)
             VALUES(?1, ?2, ?3, ?4, ?5, ?6, ?7)",
            params![g.game, g.at_ms, g.base_ms, g.think_ms, g.moves[0], g.moves[1], g.moves[2]],
        )?;
        if added == 0 {
            return Ok(false);
        }
        let mut s = self.conn.prepare_cached(
            "INSERT OR IGNORE INTO moment(game, ply, kind, fen, prev_fen, prev_move, played, best, best_line,
               punish_line, ep_before, ep_loss, gap, phase, clock_ms, think_ms, chance, chance_piece, allowed,
               allowed_piece, at_once)
             VALUES(?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16, ?17, ?18, ?19, ?20, ?21)",
        )?;
        for m in rows {
            s.execute(params![
                m.game,
                m.ply,
                m.kind,
                m.fen,
                m.prev_fen,
                m.prev_move,
                m.played,
                m.best,
                m.best_line.join(" "),
                m.punish_line.join(" "),
                m.ep_before,
                m.ep_loss,
                m.gap,
                m.phase,
                m.clock_ms,
                m.think_ms,
                m.reading.chance,
                m.reading.chance_piece,
                m.reading.allowed,
                m.reading.allowed_piece,
                m.reading.at_once
            ])?;
        }
        let total: i64 = self.conn.query_row("SELECT COUNT(*) FROM moment", [], |r| r.get(0))?;
        if total as usize > keep {
            // The oldest games whose newer games already hold `keep` moments.
            self.conn.execute(
                "DELETE FROM moment_game WHERE id IN (
                   SELECT id FROM (
                     SELECT g.id, SUM(n.k) OVER (ORDER BY g.at_ms DESC, g.id DESC) - n.k AS newer
                     FROM moment_game g JOIN
                       (SELECT mg.id, COUNT(m.game) AS k FROM moment_game mg LEFT JOIN moment m ON m.game = mg.game
                        GROUP BY mg.id) n ON n.id = g.id)
                   WHERE newer >= ?1)",
                [keep as i64],
            )?;
            self.conn.execute("DELETE FROM moment WHERE game NOT IN (SELECT game FROM moment_game)", [])?;
            self.conn.execute("DELETE FROM moment_mind WHERE game NOT IN (SELECT game FROM moment_game)", [])?;
        }
        Ok(true)
    }

    /// Forgets every moment.
    pub fn clear_moments(&self) -> Result<()> {
        self.conn.execute_batch("DELETE FROM moment; DELETE FROM moment_game; DELETE FROM moment_mind;")?;
        Ok(())
    }

    /// Every recorded game, in the order they were played.
    pub fn moment_games(&self) -> Result<Vec<MomentGameRow>> {
        let mut s = self.conn.prepare_cached(
            "SELECT game, at_ms, base_ms, think_ms, opening, middlegame, endgame FROM moment_game ORDER BY at_ms, id",
        )?;
        let rows = s.query_map([], |r| {
            Ok(MomentGameRow {
                game: r.get(0)?,
                at_ms: r.get(1)?,
                base_ms: r.get(2)?,
                think_ms: r.get(3)?,
                moves: [r.get(4)?, r.get(5)?, r.get(6)?],
            })
        })?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// Every recorded moment, in the order they happened (one game's, or
    /// all).
    pub fn moments(&self, game: Option<&str>) -> Result<Vec<MomentRow>> {
        let line = |s: String| s.split_whitespace().map(String::from).collect::<Vec<_>>();
        let mut s = self.conn.prepare_cached(
            "SELECT m.game, m.ply, m.kind, m.fen, m.prev_fen, m.prev_move, m.played, m.best, m.best_line, m.punish_line,
               m.ep_before, m.ep_loss, m.gap, m.phase, m.clock_ms, m.think_ms, m.chance, m.chance_piece, m.allowed,
               m.allowed_piece, m.at_once, r.p_best
             FROM moment m JOIN moment_game g ON g.game = m.game
               LEFT JOIN moment_mind r ON r.game = m.game AND r.ply = m.ply
             WHERE (?1 IS NULL OR m.game = ?1) ORDER BY g.at_ms, g.id, m.ply, m.kind, m.played",
        )?;
        let rows = s.query_map([game], |r| {
            Ok(MomentRow {
                game: r.get(0)?,
                ply: r.get(1)?,
                kind: r.get(2)?,
                fen: r.get(3)?,
                prev_fen: r.get(4)?,
                prev_move: r.get(5)?,
                played: r.get(6)?,
                best: r.get(7)?,
                best_line: line(r.get(8)?),
                punish_line: line(r.get(9)?),
                ep_before: r.get(10)?,
                ep_loss: r.get(11)?,
                gap: r.get(12)?,
                phase: r.get(13)?,
                clock_ms: r.get(14)?,
                think_ms: r.get(15)?,
                reading: Reading {
                    chance: r.get(16)?,
                    chance_piece: r.get(17)?,
                    allowed: r.get(18)?,
                    allowed_piece: r.get(19)?,
                    at_once: r.get(20)?,
                },
                p_best: r.get(21)?,
            })
        })?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// The latest moments that `model` has not read, or read at a rating
    /// far from `elo`, among the newest `keep`.
    pub fn unread_moments(&self, model: &str, elo: u32, limit: usize, keep: usize) -> Result<Vec<UnreadMoment>> {
        // One row a position: a move taken back leaves two there. Of those,
        // SQLite gives the columns of the one with the largest rank.
        let mut s = self.conn.prepare_cached(
            "SELECT p.game, p.ply, p.fen, p.best, p.rank FROM (
               SELECT m.game, m.ply, m.fen, m.best, g.at_ms, g.id,
                 MAX(CASE m.kind WHEN 'mistake' THEN 2 WHEN 'caught' THEN 1 ELSE 0 END) AS rank
               FROM moment m JOIN moment_game g ON g.game = m.game
               GROUP BY g.id, m.ply ORDER BY g.at_ms DESC, g.id DESC, m.ply LIMIT ?4) p
             LEFT JOIN moment_mind r ON r.game = p.game AND r.ply = p.ply
             WHERE r.game IS NULL OR r.model <> ?1 OR ABS(r.elo - ?2) > ?5
             ORDER BY p.at_ms DESC, p.id DESC, p.ply LIMIT ?3",
        )?;
        let rows = s.query_map(params![model, elo, limit as i64, keep as i64, READING_ELO], |r| {
            Ok(UnreadMoment {
                game: r.get(0)?,
                ply: r.get(1)?,
                fen: r.get(2)?,
                best: r.get(3)?,
                mistake: r.get::<_, i64>(4)? > 0,
            })
        })?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// Records what `model` said at rating `elo`, then keeps the codes of
    /// the newest `keep` mistakes.
    pub fn add_mind_readings(&self, model: &str, elo: u32, rows: &[MindReading], keep: usize) -> Result<()> {
        let mut s = self.conn.prepare_cached(
            "INSERT OR REPLACE INTO moment_mind(game, ply, model, elo, p_best, code)
             SELECT ?1, ?2, ?3, ?4, ?5, ?6 WHERE EXISTS (SELECT 1 FROM moment WHERE game = ?1 AND ply = ?2)",
        )?;
        for r in rows {
            s.execute(params![r.game, r.ply, model, elo, r.p_best, r.code.as_ref().map(Code::to_bytes)])?;
        }
        let codes: i64 = self.conn.query_row("SELECT COUNT(code) FROM moment_mind", [], |r| r.get(0))?;
        if codes as usize > keep {
            self.conn.execute(
                "UPDATE moment_mind SET code = NULL WHERE rowid IN (
                   SELECT r.rowid FROM moment_mind r JOIN moment_game g ON g.game = r.game
                   WHERE r.code IS NOT NULL ORDER BY g.at_ms DESC, g.id DESC, r.ply DESC LIMIT -1 OFFSET ?1)",
                [keep as i64],
            )?;
        }
        Ok(())
    }

    /// The code `model` gave a moment.
    pub fn moment_code(&self, model: Option<&str>, game: &str, ply: u32) -> Result<Option<(String, Code)>> {
        let row: Option<(String, Vec<u8>)> = self
            .conn
            .prepare_cached("SELECT model, code FROM moment_mind WHERE game = ?1 AND ply = ?2 AND code IS NOT NULL AND (?3 IS NULL OR model = ?3)")?
            .query_row(params![game, ply, model], |r| Ok((r.get(0)?, r.get(1)?)))
            .optional()?;
        Ok(row.and_then(|(m, b)| Some((m, Code::from_bytes(&b)?))))
    }

    /// Whether any mistake has a code and was a chance missed at `motif`.
    pub fn has_coded_mistake(&self, motif: &str) -> Result<bool> {
        Ok(self
            .conn
            .prepare_cached(
                "SELECT 1 FROM moment m JOIN moment_mind r ON r.game = m.game AND r.ply = m.ply
                 WHERE m.kind <> 'found' AND m.chance = ?1 AND r.code IS NOT NULL LIMIT 1",
            )?
            .exists([motif])?)
    }

    /// The mistakes `model` has coded that turned on `motif`: a chance
    /// missed, or something allowed.
    pub fn coded_mistakes(&self, model: &str, motif: &str, allowed: bool) -> Result<Vec<CodedMistake>> {
        let mut s = self.conn.prepare_cached(
            "SELECT m.game, m.ply, g.at_ms, m.fen, m.played, m.best, o.opponent, r.code
             FROM moment m JOIN moment_game g ON g.game = m.game
               JOIN moment_mind r ON r.game = m.game AND r.ply = m.ply
               LEFT JOIN game o ON o.id = m.game
             WHERE m.kind <> 'found' AND r.model = ?1 AND r.code IS NOT NULL
               AND CASE ?3 WHEN 0 THEN m.chance ELSE m.allowed END = ?2
             ORDER BY g.at_ms, g.id, m.ply",
        )?;
        let rows = s.query_map(params![model, motif, allowed], |r| {
            let Some(code) = Code::from_bytes(&r.get::<_, Vec<u8>>(7)?) else { return Ok(None) };
            Ok(Some(CodedMistake {
                game: r.get(0)?,
                ply: r.get(1)?,
                at_ms: r.get(2)?,
                fen: r.get(3)?,
                played: r.get(4)?,
                best: r.get(5)?,
                opponent: r.get(6)?,
                code,
            }))
        })?;
        Ok(rows.filter_map(rusqlite::Result::transpose).collect::<rusqlite::Result<_>>()?)
    }

    /// Replaces what a moment was read as (the facts stay).
    pub fn save_reading(&self, m: &MomentRow) -> Result<()> {
        self.conn
            .prepare_cached(
                "UPDATE moment SET chance = ?5, chance_piece = ?6, allowed = ?7, allowed_piece = ?8, at_once = ?9
                 WHERE game = ?1 AND ply = ?2 AND kind = ?3 AND played = ?4",
            )?
            .execute(params![
                m.game,
                m.ply,
                m.kind,
                m.played,
                m.reading.chance,
                m.reading.chance_piece,
                m.reading.allowed,
                m.reading.allowed_piece,
                m.reading.at_once
            ])?;
        Ok(())
    }

    /// Every move fact, newest first.
    pub fn facts(&self) -> Result<Vec<FactRow>> {
        let mut s = self.conn.prepare_cached(
            "SELECT ep_before, ep_loss, class, phase, clock_ms, base_ms FROM move_fact ORDER BY at_ms DESC, game, ply",
        )?;
        let rows = s.query_map([], |r| {
            Ok(FactRow {
                ep_before: r.get(0)?,
                ep_loss: r.get(1)?,
                class: r.get(2)?,
                phase: r.get(3)?,
                clock_ms: r.get(4)?,
                base_ms: r.get(5)?,
            })
        })?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// Every move recorded for `side` ("white" or "black").
    pub fn repertoire(&self, side: &str) -> Result<Vec<RepertoireRow>> {
        let mut s = self.conn.prepare_cached(
            "SELECT fen, uci, san, mine, games, loss_sum, book, best, accepted, last_ms, kind, reply, game, ply FROM repertoire
             WHERE side = ?1 ORDER BY fen, games DESC, uci",
        )?;
        let rows = s.query_map([side], |r| {
            Ok(RepertoireRow {
                fen: r.get(0)?,
                uci: r.get(1)?,
                san: r.get(2)?,
                mine: r.get(3)?,
                games: r.get(4)?,
                loss_sum: r.get(5)?,
                book: r.get(6)?,
                best: r.get(7)?,
                accepted: from_json(&r.get::<_, String>(8)?),
                last_ms: r.get(9)?,
                kind: r.get(10)?,
                reply: from_json(&r.get::<_, String>(11)?),
                game: r.get(12)?,
                ply: r.get(13)?,
            })
        })?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// The finished games as `side` whose opening has a name, the latest
    /// first.
    pub fn opening_games(&self, side: &str) -> Result<Vec<OpeningGameRow>> {
        let mut s = self.conn.prepare_cached(
            "SELECT g.id, COALESCE(g.played_ms, g.added_ms) AS at, g.opening, g.opponent, g.result, g.accuracy,
                    COALESCE(x.mode = 'bot', 0), x.own_rating, g.opponent_rating, x.bot_strength
             FROM game g LEFT JOIN game_extra x ON x.game = g.id
             WHERE g.side = ?1 AND g.opening IS NOT NULL AND g.result IS NOT NULL ORDER BY at DESC, g.id",
        )?;
        let rows = s.query_map([side], |r| {
            let bot: bool = r.get(6)?;
            let (own, opponent): (Option<i32>, Option<i32>) = (r.get(7)?, r.get(8)?);
            Ok(OpeningGameRow {
                id: r.get(0)?,
                at_ms: r.get(1)?,
                opening: r.get(2)?,
                opponent: r.get(3)?,
                result: r.get(4)?,
                accuracy: r.get(5)?,
                bot,
                bot_level: r.get(9)?,
                // A bot's level is not on any site's scale.
                ratings: if bot { None } else { own.zip(opponent) },
            })
        })?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// What `side` could expect to score when each game left its opening,
    /// and what their moves had cost by then, by game. Games whose moves
    /// are no longer kept are left out.
    pub fn after_openings(&self, side: &str) -> Result<HashMap<String, (f64, f64)>> {
        let mut s = self.conn.prepare_cached(
            "SELECT f.game, f.ep_before, f.ep_loss, f.phase = 'opening'
             FROM move_fact f JOIN game g ON g.id = f.game WHERE g.side = ?1 ORDER BY f.game, f.ply",
        )?;
        let mut rows = s.query([side])?;
        // (expected now, lost so far, still in the opening)
        let mut out: HashMap<String, (f64, f64, bool)> = HashMap::new();
        while let Some(r) = rows.next()? {
            let (before, loss, opening): (f64, f64, bool) = (r.get(1)?, r.get(2)?, r.get(3)?);
            let e = out.entry(r.get(0)?).or_insert((before, 0.0, true));
            if !e.2 {
                continue;
            }
            if opening {
                // It may have been the last move of the opening.
                *e = ((before - loss).clamp(0.0, 1.0), e.1 + loss, true);
            } else {
                *e = (before, e.1, false);
            }
        }
        Ok(out.into_iter().map(|(game, (ep, lost, _))| (game, (ep, lost))).collect())
    }

    // --------------------------------------------------------- cards ---

    /// Adds a card unless one with the same reference exists. Returns its id.
    pub fn add_card(&self, c: &CardRow) -> Result<(i64, bool)> {
        if let Some(id) =
            self.conn.query_row("SELECT id FROM card WHERE ref = ?1", [&c.reference], |r| r.get(0)).optional()?
        {
            return Ok((id, false));
        }
        self.conn.execute(
            "INSERT INTO card(kind, ref, fen, moves, accepted, themes, skill, rating, note, game, due_ms, reps,
               lapses, created_ms)
             VALUES(?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, 0, 0, ?12)",
            params![
                c.kind.as_str(),
                c.reference,
                c.fen,
                to_json(&c.moves),
                to_json(&c.accepted),
                to_json(&c.themes),
                c.skill,
                c.rating,
                c.note,
                c.game,
                c.due_ms,
                c.created_ms
            ],
        )?;
        Ok((self.conn.last_insert_rowid(), true))
    }

    /// Makes a card due now (a mistake repeated in a game), unless it is
    /// already due. Returns whether it changed.
    pub fn bring_due(&self, reference: &str, now_ms: i64) -> Result<bool> {
        let n = self
            .conn
            .execute("UPDATE card SET due_ms = ?2 WHERE ref = ?1 AND due_ms > ?2", params![reference, now_ms])?;
        Ok(n > 0)
    }

    pub fn card_by_ref(&self, reference: &str) -> Result<Option<CardRow>> {
        let mut s = self.conn.prepare_cached(&format!("SELECT {CARD_COLUMNS} FROM card WHERE ref = ?1"))?;
        Ok(s.query_row([reference], card_from_row).optional()?)
    }

    pub fn card(&self, id: i64) -> Result<Option<CardRow>> {
        Ok(self
            .conn
            .query_row(&format!("SELECT {CARD_COLUMNS} FROM card WHERE id = ?1"), [id], card_from_row)
            .optional()?)
    }

    /// Cards due by `now_ms`, most overdue first. New cards (never
    /// reviewed) are due from creation.
    pub fn due_cards(&self, now_ms: i64, limit: usize) -> Result<Vec<CardRow>> {
        let mut s = self.conn.prepare_cached(&format!(
            "SELECT {CARD_COLUMNS} FROM card WHERE suspended = 0 AND kind NOT IN ('endgame', 'playout') AND due_ms <= ?1
             ORDER BY due_ms LIMIT ?2"
        ))?;
        let rows = s.query_map(params![now_ms, limit as i64], card_from_row)?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    pub fn count_due(&self, now_ms: i64) -> Result<u32> {
        Ok(self.conn.query_row(
            "SELECT COUNT(*) FROM card WHERE suspended = 0 AND kind NOT IN ('endgame', 'playout') AND due_ms <= ?1",
            [now_ms],
            |r| r.get(0),
        )?)
    }

    /// What waits of one kind of card: how many are due, since when, and when
    /// the kind was last practised. An endgame or a play-out that was only
    /// looked at does not count.
    pub fn waiting(&self, kind: CardKind, now_ms: i64) -> Result<Waiting> {
        Ok(self.conn.query_row(
            "SELECT COALESCE(SUM(due), 0), MIN(CASE WHEN due THEN due_ms END), MAX(last_ms)
             FROM (SELECT *, suspended = 0 AND due_ms <= ?2 AND (kind NOT IN ('endgame', 'playout') OR reps > 0) AS due FROM card WHERE kind = ?1)",
            params![kind.as_str(), now_ms],
            |r| Ok(Waiting { due: r.get(0)?, since_ms: r.get(1)?, last_ms: r.get(2)? }),
        )?)
    }

    /// Due cards of one kind, most overdue first.
    pub fn due_of(&self, kind: CardKind, now_ms: i64, limit: usize) -> Result<Vec<CardRow>> {
        let mut s = self.conn.prepare_cached(&format!(
            "SELECT {CARD_COLUMNS} FROM card WHERE suspended = 0 AND kind = ?1 AND due_ms <= ?2 AND (kind NOT IN ('endgame', 'playout') OR reps > 0)
             ORDER BY due_ms LIMIT ?3"
        ))?;
        let rows = s.query_map(params![kind.as_str(), now_ms, limit as i64], card_from_row)?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// Every card of one kind that is in use, the latest first.
    pub fn cards_of(&self, kind: CardKind) -> Result<Vec<CardRow>> {
        let mut s = self.conn.prepare_cached(&format!(
            "SELECT {CARD_COLUMNS} FROM card WHERE suspended = 0 AND kind = ?1 ORDER BY id DESC"
        ))?;
        let rows = s.query_map([kind.as_str()], card_from_row)?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// How the last review of each card of one kind went.
    pub fn last_grades(&self, kind: CardKind) -> Result<HashMap<i64, u32>> {
        // SQLite takes the grade from the row with the greatest id.
        let mut s = self.conn.prepare_cached(
            "SELECT l.card, l.grade, MAX(l.id) FROM review_log l JOIN card c ON c.id = l.card WHERE c.kind = ?1 GROUP BY l.card",
        )?;
        let rows = s.query_map([kind.as_str()], |r| Ok((r.get(0)?, r.get(1)?)))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// Own moves that cost between `lo` and `hi` expected points in positions
    /// that were not decided, the latest first, with the best move beside
    /// them. Moves without a stored position or a better move are left out.
    pub fn check_moves(&self, lo: f64, hi: f64, limit: usize) -> Result<Vec<crate::coach::CheckView>> {
        let mut s = self.conn.prepare_cached(
            "SELECT f.fen, f.played, f.best, f.ep_loss, f.game, g.opponent
             FROM move_fact f LEFT JOIN game g ON g.id = f.game
             WHERE f.ep_loss >= ?1 AND f.ep_loss <= ?2 AND f.ep_before BETWEEN 0.2 AND 0.95
               AND f.fen <> '' AND f.best IS NOT NULL AND (f.ep_loss < 0.1 OR f.best <> f.played)
             ORDER BY f.at_ms DESC, f.game, f.ply LIMIT ?3",
        )?;
        let rows = s.query_map(params![lo, hi, limit as i64], |r| {
            Ok(crate::coach::CheckView {
                fen: r.get(0)?,
                first: r.get(1)?,
                best: r.get(2)?,
                loss: r.get(3)?,
                game: r.get(4)?,
                opponent: r.get(5)?,
                ..Default::default()
            })
        })?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// Where the player's games turned, the latest game first: per game the
    /// last own move that gave a win away (from `won` or more, in a game
    /// that was not won), or else the last that lost a game that was still
    /// open (from `open` or more to less than `held`) for good: no later
    /// move found it open again.
    pub fn turning_points(&self, won: f64, open: f64, held: f64) -> Result<Vec<TurnRow>> {
        let mut s = self.conn.prepare_cached(
            "SELECT f.game, f.ply, f.fen, f.played, f.best, f.ep_before
             FROM move_fact f INDEXED BY move_fact_turn CROSS JOIN game g ON g.id = f.game
             WHERE f.ep_loss >= 0.15
               AND ((f.ep_before >= ?1 AND g.result < 1) OR
                    (f.ep_before >= ?2 AND f.ep_before - f.ep_loss < ?3 AND g.result = 0 AND NOT EXISTS(
                        SELECT 1 FROM move_fact l WHERE l.game = f.game AND l.ply > f.ply AND l.ep_before >= ?2)))
             ORDER BY COALESCE(g.played_ms, g.added_ms) DESC, f.game, f.ep_before >= ?1 DESC, f.ply DESC",
        )?;
        let rows = s.query_map(params![won, open, held], |r| {
            Ok(TurnRow {
                game: r.get(0)?,
                ply: r.get(1)?,
                fen: r.get(2)?,
                played: r.get(3)?,
                best: r.get(4)?,
                ep_before: r.get(5)?,
            })
        })?;
        let mut out: Vec<TurnRow> = Vec::new();
        for row in rows {
            let row = row?;
            if out.last().is_none_or(|t| t.game != row.game) {
                out.push(row);
            }
        }
        Ok(out)
    }

    /// When the player's latest known game was played.
    pub fn last_game_ms(&self) -> Result<Option<i64>> {
        Ok(self.conn.query_row("SELECT MAX(COALESCE(played_ms, added_ms)) FROM game", [], |r| r.get(0))?)
    }

    pub fn count_cards(&self) -> Result<u32> {
        Ok(self.conn.query_row("SELECT COUNT(*) FROM card WHERE suspended = 0", [], |r| r.get(0))?)
    }

    /// Cards from games, never reviewed yet, newest first.
    pub fn new_mistake_cards(&self, limit: usize) -> Result<Vec<CardRow>> {
        let mut s = self.conn.prepare_cached(&format!(
            "SELECT {CARD_COLUMNS} FROM card WHERE suspended = 0 AND kind = 'mistake' AND reps = 0
             ORDER BY created_ms DESC LIMIT ?1"
        ))?;
        let rows = s.query_map([limit as i64], card_from_row)?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    pub fn cards_for_game(&self, game: &str) -> Result<Vec<CardRow>> {
        let mut s =
            self.conn.prepare_cached(&format!("SELECT {CARD_COLUMNS} FROM card WHERE game = ?1 ORDER BY id"))?;
        let rows = s.query_map([game], card_from_row)?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    pub fn update_card_schedule(&self, c: &CardRow) -> Result<()> {
        let m = c.memory;
        self.conn
            .prepare_cached(
                "UPDATE card SET stability = ?2, difficulty = ?3, stability_fast = ?4, due_ms = ?5, last_ms = ?6,
                   reps = ?7, lapses = ?8 WHERE id = ?1",
            )?
            .execute(params![
                c.id,
                m.map(|m| f64::from(m.stability)),
                m.map(|m| f64::from(m.difficulty)),
                m.map(|m| f64::from(m.stability_fast)),
                c.due_ms,
                c.last_ms,
                c.reps,
                c.lapses
            ])?;
        Ok(())
    }

    /// The card for `reference`, unless it was suspended.
    pub fn active_card(&self, reference: &str) -> Result<Option<CardRow>> {
        let mut s =
            self.conn.prepare_cached(&format!("SELECT {CARD_COLUMNS} FROM card WHERE ref = ?1 AND suspended = 0"))?;
        Ok(s.query_row([reference], card_from_row).optional()?)
    }

    /// Takes every habit card out of review, or puts them back.
    pub fn suspend_habits(&self, off: bool) -> Result<()> {
        self.conn.execute("UPDATE card SET suspended = ?1 WHERE kind = 'habit'", [off])?;
        Ok(())
    }

    /// Deletes a card and its review history.
    pub fn remove_card(&self, reference: &str) -> Result<()> {
        self.conn.execute("DELETE FROM review_log WHERE card IN (SELECT id FROM card WHERE ref = ?1)", [reference])?;
        self.conn.execute("DELETE FROM card WHERE ref = ?1", [reference])?;
        Ok(())
    }

    /// A mistake card for the same position and answer, from another game.
    pub fn same_mistake(&self, position: &str, best: &str) -> Result<Option<String>> {
        let mut s = self.conn.prepare_cached(
            "SELECT c.ref FROM card c JOIN moment m ON c.ref = 'game:' || m.game || ':' || m.ply
             WHERE c.kind = 'mistake' AND c.suspended = 0 AND m.best = ?2 AND substr(m.fen, 1, length(?1)) = ?1 LIMIT 1",
        )?;
        Ok(s.query_row([position, best], |r| r.get(0)).optional()?)
    }

    pub fn suspend_card(&self, id: i64) -> Result<()> {
        self.conn.execute("UPDATE card SET suspended = 1 WHERE id = ?1", [id])?;
        Ok(())
    }

    /// `due`: the card had come due, rather than being practised early.
    pub fn log_review(&self, card: i64, at_ms: i64, grade: u32, ms: u64, due: bool) -> Result<()> {
        self.conn
            .prepare_cached("INSERT INTO review_log(card, at_ms, grade, ms, due) VALUES(?1, ?2, ?3, ?4, ?5)")?
            .execute(params![card, at_ms, grade, ms as i64, due])?;
        Ok(())
    }

    /// Every logged review of a card that still exists, oldest first.
    pub fn reviews(&self) -> Result<Vec<ReviewMark>> {
        let mut s = self.conn.prepare_cached(
            "SELECT l.card, l.at_ms, l.grade, l.due, c.kind, c.created_ms
             FROM review_log l JOIN card c ON c.id = l.card ORDER BY l.at_ms, l.id",
        )?;
        let rows = s.query_map([], |r| {
            Ok(ReviewMark {
                card: r.get(0)?,
                at_ms: r.get(1)?,
                grade: r.get(2)?,
                due: r.get(3)?,
                kind: CardKind::parse(r.get_ref(4)?.as_str()?),
                created_ms: r.get(5)?,
            })
        })?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// (card, at_ms, grade) for every logged review.
    pub fn review_log(&self) -> Result<Vec<(i64, i64, u32)>> {
        let mut s = self.conn.prepare_cached("SELECT card, at_ms, grade FROM review_log ORDER BY at_ms")?;
        let rows = s.query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    pub fn review_count(&self) -> Result<u64> {
        Ok(self.conn.query_row("SELECT COUNT(*) FROM review_log", [], |r| r.get::<_, i64>(0))? as u64)
    }

    // --------------------------------------------------------- daily ---

    pub fn daily(&self, day: i64) -> Result<DailyRow> {
        Ok(self
            .conn
            .query_row("SELECT * FROM daily WHERE day = ?1", [day], daily_from_row)
            .optional()?
            .unwrap_or(DailyRow { day, ..DailyRow::default() }))
    }

    pub fn save_daily(&self, d: &DailyRow) -> Result<()> {
        self.conn
            .prepare_cached(
                "INSERT OR REPLACE INTO daily(day, xp, ms, puzzles, solved, reviews, goal_met, freeze_used, rest, session_done, passive)
                 VALUES(?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)",
            )?
            .execute(params![
                d.day, d.xp, d.ms, d.puzzles, d.solved, d.reviews, d.goal_met, d.freeze_used, d.rest, d.session_done, d.passive
            ])?;
        Ok(())
    }

    /// All the XP the player worked for.
    pub fn xp_earned(&self) -> Result<i64> {
        Ok(self.conn.query_row("SELECT COALESCE(SUM(MAX(xp - passive, 0)), 0) FROM daily", [], |r| r.get(0))?)
    }

    /// When each game from elsewhere was learned.
    pub fn own_games_added(&self) -> Result<Vec<i64>> {
        let mut s = self
            .conn
            .prepare_cached("SELECT g.added_ms FROM game g JOIN game_extra x ON x.game = g.id WHERE x.mode = 'own'")?;
        let rows = s.query_map([], |r| r.get(0))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// Days in [from, to], ascending; days without activity are absent.
    pub fn daily_range(&self, from: i64, to: i64) -> Result<Vec<DailyRow>> {
        let mut s = self.conn.prepare_cached("SELECT * FROM daily WHERE day BETWEEN ?1 AND ?2 ORDER BY day")?;
        let rows = s.query_map(params![from, to], daily_from_row)?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// Days with a finished session or the goal met (see
    /// [`DailyRow::trained`]).
    pub fn days_trained(&self, first: i64, last: i64) -> Result<u32> {
        Ok(self.conn.query_row(
            "SELECT COUNT(*) FROM daily WHERE (goal_met = 1 OR session_done = 1) AND day BETWEEN ?1 AND ?2",
            params![first, last],
            |r| r.get(0),
        )?)
    }

    /// The last day before `day` that was trained on.
    pub fn last_trained(&self, day: i64) -> Result<Option<i64>> {
        Ok(self.conn.query_row(
            "SELECT MAX(day) FROM daily WHERE (goal_met = 1 OR session_done = 1) AND day < ?1",
            [day],
            |r| r.get(0),
        )?)
    }

    /// The first day with any XP.
    pub fn first_day(&self) -> Result<Option<i64>> {
        Ok(self.conn.query_row("SELECT MIN(day) FROM daily WHERE xp > 0", [], |r| r.get(0))?)
    }

    pub fn days_met(&self) -> Result<u32> {
        Ok(self.conn.query_row("SELECT COUNT(*) FROM daily WHERE goal_met = 1", [], |r| r.get(0))?)
    }

    // ---------------------------------------------------- the program ---

    /// Every plan, the latest first.
    pub fn programs(&self) -> Result<Vec<ProgramRow>> {
        let mut s = self.conn.prepare_cached(
            "SELECT id, created_ms, start_day, weeks, status, intake, goals, baseline, state, end_day FROM program ORDER BY id DESC",
        )?;
        let rows = s.query_map([], |r| {
            Ok(ProgramRow {
                id: r.get(0)?,
                created_ms: r.get(1)?,
                start_day: r.get(2)?,
                weeks: r.get(3)?,
                status: r.get(4)?,
                intake: r.get(5)?,
                goals: r.get(6)?,
                baseline: r.get(7)?,
                state: r.get(8)?,
                end_day: r.get(9)?,
            })
        })?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// Adds a plan, or keeps what changed about one. `id` 0 is a new one.
    pub fn save_program(&self, p: &ProgramRow) -> Result<i64> {
        let id = (p.id != 0).then_some(p.id);
        self.conn.execute(
            "INSERT OR REPLACE INTO program(id, created_ms, start_day, weeks, status, intake, goals, baseline, state, end_day)
             VALUES(?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)",
            params![id, p.created_ms, p.start_day, p.weeks, p.status, p.intake, p.goals, p.baseline, p.state, p.end_day],
        )?;
        Ok(id.unwrap_or_else(|| self.conn.last_insert_rowid()))
    }

    /// The weeks of a plan that have begun, in order.
    pub fn program_weeks(&self, program: i64) -> Result<Vec<ProgramWeekRow>> {
        self.weeks_where("program = ?1", program)
    }

    /// Every week of any plan that was kept, in the order they closed.
    pub fn kept_weeks(&self) -> Result<Vec<ProgramWeekRow>> {
        let mut all = self.weeks_where("kept = ?1", 1)?;
        all.sort_by_key(|w| (w.closed_ms, w.program, w.week));
        Ok(all)
    }

    fn weeks_where(&self, cond: &str, x: i64) -> Result<Vec<ProgramWeekRow>> {
        let mut s = self.conn.prepare_cached(&format!(
            "SELECT program, week, purpose, first_day, days, tasks, done, trained, kept, feel, closed_ms
             FROM program_week WHERE {cond} ORDER BY program, week"
        ))?;
        let rows = s.query_map([x], |r| {
            Ok(ProgramWeekRow {
                program: r.get(0)?,
                week: r.get(1)?,
                purpose: r.get(2)?,
                first_day: r.get(3)?,
                days: r.get(4)?,
                tasks: r.get(5)?,
                done: r.get(6)?,
                trained: r.get(7)?,
                kept: r.get(8)?,
                feel: r.get(9)?,
                closed_ms: r.get(10)?,
            })
        })?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    pub fn save_program_week(&self, w: &ProgramWeekRow) -> Result<()> {
        self.conn
            .prepare_cached(
                "INSERT OR REPLACE INTO program_week(program, week, purpose, first_day, days, tasks, done, trained, kept, feel, closed_ms)
                 VALUES(?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)",
            )?
            .execute(params![
                w.program, w.week, w.purpose, w.first_day, w.days, w.tasks, w.done, w.trained, w.kept, w.feel, w.closed_ms
            ])?;
        Ok(())
    }

    /// What was changed about a plan, the latest first.
    pub fn program_changes(&self, program: i64) -> Result<Vec<ProgramChangeRow>> {
        let mut s = self
            .conn
            .prepare_cached("SELECT at_ms, reason, detail FROM program_change WHERE program = ?1 ORDER BY id DESC")?;
        let rows = s.query_map([program], |r| {
            Ok(ProgramChangeRow { at_ms: r.get(0)?, reason: r.get(1)?, detail: r.get(2)? })
        })?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    pub fn add_program_change(&self, program: i64, c: &ProgramChangeRow) -> Result<()> {
        self.conn.execute(
            "INSERT INTO program_change(program, at_ms, reason, detail) VALUES(?1, ?2, ?3, ?4)",
            params![program, c.at_ms, c.reason, c.detail],
        )?;
        Ok(())
    }

    /// Every learned game as a plan counts it, in the order they were played.
    pub fn game_facts(&self) -> Result<Vec<GameFact>> {
        let mut s = self.conn.prepare_cached(
            "SELECT g.id, COALESCE(g.played_ms, g.added_ms) AS at, x.mode = 'bot', x.unaided, x.own_moves, g.result,
               x.best_ep, x.worst_ep, x.reviewed_ms, m.base_ms IS NOT NULL, COALESCE(m.endgame, 0)
             FROM game g JOIN game_extra x ON x.game = g.id LEFT JOIN moment_game m ON m.game = g.id ORDER BY at, g.id",
        )?;
        let rows = s.query_map([], |r| {
            Ok(GameFact {
                game: r.get(0)?,
                at_ms: r.get(1)?,
                bot: r.get(2)?,
                unaided: r.get(3)?,
                own_moves: r.get(4)?,
                result: r.get(5)?,
                best_ep: r.get(6)?,
                worst_ep: r.get(7)?,
                reviewed_ms: r.get(8)?,
                timed: r.get(9)?,
                endgame_moves: r.get(10)?,
            })
        })?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// Puzzles tried from one day to another, oldest first.
    pub fn attempts_between(&self, first: i64, last: i64) -> Result<Vec<AttemptRow>> {
        let mut s =
            self.conn.prepare_cached("SELECT * FROM puzzle_attempt WHERE day BETWEEN ?1 AND ?2 ORDER BY at_ms")?;
        let rows = s.query_map([first, last], attempt_from_row)?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// Reviews in a stretch of time: the kind of card, and its skill.
    pub fn reviews_between(&self, span: std::ops::Range<i64>) -> Result<Vec<(CardKind, Option<String>)>> {
        let mut s = self.conn.prepare_cached(
            "SELECT c.kind, c.skill FROM review_log l JOIN card c ON c.id = l.card WHERE l.at_ms >= ?1 AND l.at_ms < ?2",
        )?;
        let rows =
            s.query_map([span.start, span.end], |r| Ok((CardKind::parse(&r.get::<_, String>(0)?), r.get(1)?)))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    // ------------------------------------------------------ sessions ---

    /// `kind` is "daily" for the day's plan, "lesson" for a lesson opened
    /// from the path.
    pub fn add_session(&self, day: i64, created_ms: i64, plan: &str, kind: &str) -> Result<i64> {
        self.conn.execute(
            "INSERT INTO session(day, created_ms, plan, done, xp, kind) VALUES(?1, ?2, ?3, 0, 0, ?4)",
            params![day, created_ms, plan, kind],
        )?;
        Ok(self.conn.last_insert_rowid())
    }

    /// (day, plan, done, xp)
    pub fn session(&self, id: i64) -> Result<Option<(i64, String, bool, i64)>> {
        Ok(self
            .conn
            .query_row("SELECT day, plan, done, xp FROM session WHERE id = ?1", [id], |r| {
                Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?))
            })
            .optional()?)
    }

    pub fn save_session(&self, id: i64, plan: &str, done: bool, xp: i64) -> Result<()> {
        self.conn
            .execute("UPDATE session SET plan = ?2, done = ?3, xp = ?4 WHERE id = ?1", params![id, plan, done, xp])?;
        Ok(())
    }

    /// The day a session is the plan of. None for a lesson from the path.
    pub fn plan_day(&self, id: i64) -> Result<Option<i64>> {
        Ok(self
            .conn
            .query_row("SELECT day FROM session WHERE id = ?1 AND kind = 'daily'", [id], |r| r.get(0))
            .optional()?)
    }

    /// Whether a daily session of this day was finished.
    pub fn session_done(&self, day: i64) -> Result<bool> {
        let n: u32 = self.conn.query_row(
            "SELECT COUNT(*) FROM session WHERE day = ?1 AND kind = 'daily' AND done = 1",
            [day],
            |r| r.get(0),
        )?;
        Ok(n > 0)
    }

    /// The latest daily session started on `day`.
    pub fn session_for_day(&self, day: i64) -> Result<Option<i64>> {
        Ok(self
            .conn
            .query_row(
                "SELECT id FROM session WHERE day = ?1 AND kind = 'daily' ORDER BY id DESC LIMIT 1",
                [day],
                |r| r.get(0),
            )
            .optional()?)
    }

    // ---------------------------------------------------------- arms ---

    pub fn arms(&self) -> Result<HashMap<String, ArmRow>> {
        let mut s = self.conn.prepare_cached("SELECT activity, n, mean, m2 FROM bandit_arm")?;
        let rows =
            s.query_map([], |r| Ok((r.get::<_, String>(0)?, ArmRow { n: r.get(1)?, mean: r.get(2)?, m2: r.get(3)? })))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    pub fn save_arm(&self, activity: &str, a: &ArmRow) -> Result<()> {
        self.conn.execute(
            "INSERT OR REPLACE INTO bandit_arm(activity, n, mean, m2) VALUES(?1, ?2, ?3, ?4)",
            params![activity, a.n, a.mean, a.m2],
        )?;
        Ok(())
    }

    // ------------------------------------------------------- lessons ---

    pub fn lessons(&self) -> Result<HashMap<String, LessonRow>> {
        let mut s = self.conn.prepare_cached("SELECT unit, step, stars, updated_ms FROM lesson_progress")?;
        let rows = s.query_map([], |r| {
            Ok((r.get::<_, String>(0)?, LessonRow { step: r.get(1)?, stars: r.get(2)?, updated_ms: r.get(3)? }))
        })?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    pub fn save_lesson(&self, unit: &str, l: &LessonRow) -> Result<()> {
        self.conn.execute(
            "INSERT OR REPLACE INTO lesson_progress(unit, step, stars, updated_ms) VALUES(?1, ?2, ?3, ?4)",
            params![unit, l.step, l.stars, l.updated_ms],
        )?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn upgrades_from_every_earlier_version() {
        for from in 1..MIGRATIONS.len() {
            // A database left at version `from`, with some data in it.
            let conn = Connection::open_in_memory().unwrap();
            for (i, sql) in MIGRATIONS.iter().take(from).enumerate() {
                conn.execute_batch(sql).unwrap();
                conn.execute_batch(&format!("PRAGMA user_version = {}", i + 1)).unwrap();
            }
            conn.execute("INSERT INTO profile(key, value) VALUES('goal', '30')", []).unwrap();
            let s = Store::init(conn).unwrap();
            let version: i64 = s.conn.query_row("PRAGMA user_version", [], |r| r.get(0)).unwrap();
            assert_eq!(version as usize, MIGRATIONS.len(), "from {from}");
            assert_eq!(s.get("goal").unwrap().as_deref(), Some("30"), "from {from}");
            let entry = RepertoireEntry {
                fen: "k7/8/8/8/8/8/8/K7 w - -".into(),
                uci: "a1a2".into(),
                san: "Ka2".into(),
                mine: true,
                ..RepertoireEntry::default()
            };
            assert!(s.add_repertoire("g", "white", &[entry], 1).unwrap(), "from {from}");
            assert_eq!(s.repertoire("white").unwrap().len(), 1, "from {from}");
            s.add_mind_scores("m", &[("g".into(), 1, vec![-1.0; 9], 3)]).unwrap();
            let g = MomentGameRow { game: "g".into(), at_ms: 5, moves: [1, 2, 3], ..MomentGameRow::default() };
            assert!(s.add_moments(&g, &[], 10).unwrap(), "from {from}");
            assert_eq!(s.moment_games().unwrap(), vec![g], "from {from}");
            assert!(s.unread_moments("m", 1500, 5, 5).unwrap().is_empty(), "from {from}");
        }
    }

    #[test]
    fn the_brain_reads_each_moment_once() {
        let s = Store::open_in_memory().unwrap();
        for (id, at_ms) in [("old", 100), ("new", 200)] {
            let g = MomentGameRow { game: id.into(), at_ms, ..MomentGameRow::default() };
            let row = |ply, kind: &str, best: &str| MomentRow {
                game: id.into(),
                ply,
                kind: kind.into(),
                best: best.into(),
                reading: Reading { chance: Some("fork".into()), ..Reading::default() },
                ..MomentRow::default()
            };
            // A move taken back at ply 3, then a mistake in its place.
            s.add_moments(&g, &[row(1, "found", "a"), row(3, "caught", "b"), row(3, "mistake", "c")], 100).unwrap();
        }
        let todo = s.unread_moments("m", 1500, 10, 100).unwrap();
        let brief: Vec<_> = todo.iter().map(|u| (u.game.as_str(), u.ply, u.best.as_str(), u.mistake)).collect();
        assert_eq!(
            brief,
            [("new", 1, "a", false), ("new", 3, "c", true), ("old", 1, "a", false), ("old", 3, "c", true)]
        );
        assert_eq!(s.unread_moments("m", 1500, 1, 100).unwrap().len(), 1);
        assert_eq!(s.unread_moments("m", 1500, 10, 2).unwrap().len(), 2, "only the newest are worth reading");

        let read = |u: &UnreadMoment, v: f32| MindReading {
            game: u.game.clone(),
            ply: u.ply,
            p_best: Some(0.5),
            code: u.mistake.then(|| Code::fold(&[v, 1.0, 2.0])),
        };
        let mut rows: Vec<MindReading> = todo.iter().enumerate().map(|(i, u)| read(u, i as f32)).collect();
        rows.push(MindReading { game: "gone".into(), ply: 1, p_best: Some(0.1), code: None });
        s.add_mind_readings("m", 1500, &rows, 100).unwrap();
        assert!(s.unread_moments("m", 1600, 10, 100).unwrap().is_empty());
        assert_eq!(s.unread_moments("m", 1700, 10, 100).unwrap().len(), 4, "another rating");
        assert_eq!(s.unread_moments("n", 1500, 10, 100).unwrap().len(), 4, "another model");
        assert!(s.moments(None).unwrap().iter().all(|m| m.p_best == Some(0.5)));
        // Both rows of ply 3 share its code.
        let coded = s.coded_mistakes("m", "fork", false).unwrap();
        assert_eq!(
            coded.iter().map(|c| (c.game.as_str(), c.ply)).collect::<Vec<_>>(),
            [("old", 3), ("old", 3), ("new", 3), ("new", 3)]
        );
        assert_eq!(coded[3].code, Code::fold(&[1.0, 1.0, 2.0]));
        assert!(
            s.coded_mistakes("m", "fork", true).unwrap().is_empty()
                && s.coded_mistakes("n", "fork", false).unwrap().is_empty()
        );
        assert_eq!(s.moment_code(Some("m"), "old", 3).unwrap().map(|(m, _)| m).as_deref(), Some("m"));
        assert!(s.moment_code(None, "old", 1).unwrap().is_none(), "nothing went wrong there");

        // The oldest codes go first; what was read otherwise stays.
        s.add_mind_readings("m", 1500, &[], 1).unwrap();
        assert!(s.moment_code(None, "old", 3).unwrap().is_none() && s.moment_code(None, "new", 3).unwrap().is_some());
        assert!(s.unread_moments("m", 1500, 10, 100).unwrap().is_empty());
        s.clear_moments().unwrap();
        assert_eq!(s.conn.query_row("SELECT COUNT(*) FROM moment_mind", [], |r| r.get::<_, i64>(0)).unwrap(), 0);
    }

    #[test]
    fn moments_keep_the_newest_whole_games() {
        let s = Store::open_in_memory().unwrap();
        let game = |id: &str, at_ms| MomentGameRow {
            game: id.into(),
            at_ms,
            think_ms: Some(4_000),
            ..MomentGameRow::default()
        };
        let rows = |id: &str, n: u32| -> Vec<MomentRow> {
            (0..n)
                .map(|i| MomentRow {
                    game: id.into(),
                    ply: 2 * i + 1,
                    kind: "mistake".into(),
                    played: "a1a2".into(),
                    best: "a1b1".into(),
                    best_line: vec!["a1b1".into(), "h8h7".into()],
                    reading: Reading { chance: Some("fork".into()), at_once: true, ..Reading::default() },
                    ..MomentRow::default()
                })
                .collect()
        };
        assert!(s.add_moments(&game("b", 200), &rows("b", 4), 10).unwrap());
        assert!(!s.add_moments(&game("b", 200), &rows("b", 4), 10).unwrap(), "each game once");
        // Added later, but played earlier: it comes first.
        assert!(s.add_moments(&game("a", 100), &rows("a", 4), 10).unwrap());
        let all = s.moments(None).unwrap();
        assert_eq!(all.iter().map(|m| m.game.as_str()).collect::<Vec<_>>(), ["a", "a", "a", "a", "b", "b", "b", "b"]);
        assert_eq!(all[..4], rows("a", 4)[..]);
        // Past the limit, the oldest whole games go.
        assert!(s.add_moments(&game("c", 300), &rows("c", 7), 10).unwrap());
        assert_eq!(s.moment_games().unwrap().iter().map(|g| g.game.clone()).collect::<Vec<_>>(), ["b", "c"]);
        assert_eq!((s.moments(None).unwrap().len(), s.moments(Some("a")).unwrap().len()), (11, 0));
        // A new reading replaces the old one and leaves the facts.
        let mut m = s.moments(Some("c")).unwrap().remove(0);
        m.reading = Reading { allowed: Some("pin".into()), ..Reading::default() };
        s.save_reading(&m).unwrap();
        assert_eq!(s.moments(Some("c")).unwrap()[0], m);
    }

    #[test]
    fn games_from_before_badges_are_told_apart() {
        let conn = Connection::open_in_memory().unwrap();
        for (i, sql) in MIGRATIONS.iter().take(7).enumerate() {
            conn.execute_batch(sql).unwrap();
            conn.execute_batch(&format!("PRAGMA user_version = {}", i + 1)).unwrap();
        }
        let game = |id: &str, site: &str, opponent: &str, side: &str, plies: u32| {
            conn.execute(
                "INSERT INTO game VALUES(?1, ?2, NULL, 5, ?3, 1, 90, ?4, 1500, NULL, NULL, ?5, 0, 0, 0, '[]')",
                params![id, site, side, opponent, plies],
            )
            .unwrap();
        };
        game("lichess", "lichess", "Coach bot 1500", "white", 39);
        game("bot", "pgn", "Coach bot 1500", "white", 60);
        game("club", "pgn", "Anna", "black", 39);
        for (ply, ep) in [(11, 0.4), (13, 0.85), (15, 0.7)] {
            conn.execute(
                "INSERT INTO move_fact VALUES('lichess', ?1, '', '', NULL, ?2, 0, 'good', 'opening', NULL, NULL, 5)",
                params![ply, ep],
            )
            .unwrap();
        }
        conn.execute("INSERT INTO card VALUES(1, 'mistake', 'r', '', '', '[]', '[]', NULL, 1500, '', NULL, 1, 1, 1, 9, 5, 1, 0, 5, 0)", []).unwrap();
        conn.execute("INSERT INTO review_log(card, at_ms, grade, ms) VALUES(1, 5, 3, 1000)", []).unwrap();
        let s = Store::init(conn).unwrap();
        let all: HashMap<String, GameExtra> =
            s.game_extras().unwrap().into_iter().map(|g| (g.game.clone(), g)).collect();
        let l = &all["lichess"];
        assert_eq!(
            (l.mode.as_str(), l.own_moves, l.counts, l.best_ep, l.worst_ep),
            ("own", 20, true, Some(0.85), Some(0.4))
        );
        assert_eq!((all["bot"].mode.as_str(), all["bot"].unaided, all["bot"].counts), ("bot", None, false));
        assert_eq!(
            (all["club"].mode.as_str(), all["club"].own_moves, all["club"].counts, all["club"].best_ep),
            ("own", 19, false, None)
        );
        assert_eq!(s.reviews().unwrap()[0].due, None);
    }

    #[test]
    fn days_with_a_finished_session_are_kept_after_the_upgrade() {
        let conn = Connection::open_in_memory().unwrap();
        for (i, sql) in MIGRATIONS.iter().take(12).enumerate() {
            conn.execute_batch(sql).unwrap();
            conn.execute_batch(&format!("PRAGMA user_version = {}", i + 1)).unwrap();
        }
        conn.execute_batch(
            "INSERT INTO daily(day, xp, ms, puzzles, solved, reviews, goal_met, freeze_used, rest)
                VALUES(10, 60, 0, 6, 6, 0, 1, 0, 0), (11, 30, 0, 3, 3, 0, 0, 0, 0), (12, 30, 0, 3, 3, 0, 0, 0, 1);
             INSERT INTO session(day, created_ms, plan, done, xp, kind)
                VALUES(11, 0, '{}', 1, 30, 'daily'), (12, 0, '{}', 1, 30, 'lesson'), (13, 0, '{}', 1, 0, 'daily'),
                      (14, 0, '{}', 0, 0, 'daily');",
        )
        .unwrap();
        let s = Store::init(conn).unwrap();
        let days: Vec<(i64, i64, bool)> =
            s.daily_range(0, 99).unwrap().iter().map(|d| (d.day, d.xp, d.trained())).collect();
        assert_eq!(days, [(10, 60, true), (11, 30, true), (12, 30, false), (13, 0, true)]);
        assert!(s.daily(12).unwrap().rest);
        assert_eq!((s.days_trained(0, 99).unwrap(), s.last_trained(13).unwrap()), (3, Some(11)));
        assert!(s.sealed().unwrap().is_empty());
        let mut d = s.daily(11).unwrap();
        d.passive = 15;
        s.save_daily(&d).unwrap();
        assert_eq!((s.daily(11).unwrap(), s.xp_earned().unwrap()), (d, 60 + 15 + 30));
    }

    #[test]
    fn migrates_and_round_trips() {
        let dir = std::env::temp_dir().join(format!("coach-store-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let path = dir.join("coach.sqlite");
        {
            let s = Store::open(&path).unwrap();
            s.set("goal", "50").unwrap();
            let mut sk = SkillRow::new("forks", Glicko::new(1400.0, 200.0), 5);
            sk.impact = 0.12;
            s.save_skill(&sk, 100).unwrap();
            sk.glicko.rating = 1450.0;
            s.save_skill(&sk, 101).unwrap();
        }
        let s = Store::open(&path).unwrap();
        assert_eq!(s.get("goal").unwrap().as_deref(), Some("50"));
        let skills = s.skills().unwrap();
        assert_eq!(skills["forks"].glicko.rating, 1450.0);
        assert_eq!(s.skill_history("forks", 0).unwrap().len(), 2);
        assert_eq!(s.skills_as_of(100).unwrap()["forks"].0, 1400.0);

        let card = CardRow {
            id: 0,
            kind: CardKind::Mistake,
            reference: "game:g1:21".into(),
            fen: "8/8/8/8/8/8/8/K6k w - - 0 1".into(),
            moves: vec!["a1a2".into(), "h1h2".into()],
            accepted: vec![],
            themes: vec!["fork".into()],
            skill: Some("forks".into()),
            rating: 1500,
            note: "You missed a fork.".into(),
            game: Some("g1".into()),
            memory: None,
            due_ms: 10,
            last_ms: None,
            reps: 0,
            lapses: 0,
            created_ms: 10,
        };
        let (id, fresh) = s.add_card(&card).unwrap();
        assert!(fresh);
        assert_eq!(s.add_card(&card).unwrap(), (id, false));
        assert_eq!(s.count_due(9).unwrap(), 0);
        assert_eq!(s.due_cards(10, 5).unwrap()[0].moves, card.moves);
        let mut c = s.card(id).unwrap().unwrap();
        c.memory = Some(CardMemory { stability: 3.0, difficulty: 5.0, stability_fast: 2.0 });
        c.due_ms = 1000;
        c.reps = 1;
        s.update_card_schedule(&c).unwrap();
        assert_eq!(s.card(id).unwrap().unwrap().memory, c.memory);
        assert!(s.new_mistake_cards(5).unwrap().is_empty());

        let mut d = s.daily(7).unwrap();
        d.xp += 30;
        s.save_daily(&d).unwrap();
        assert_eq!(s.daily(7).unwrap().xp, 30);
        assert_eq!(s.daily_range(0, 10).unwrap().len(), 1);
    }
}
