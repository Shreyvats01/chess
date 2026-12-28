//! Hindsight's coach: everything that learns about the player and decides
//! what they should practise. Pure Rust, no Flutter; the app reaches it
//! through `coach_api` (flutter_rust_bridge) and the offline tools through
//! `coach_tools`.
//!
//! - [`pack`]: puzzle packs (SQLite), built by [`builder`] from the Lichess
//!   puzzle database ([`lichess`]).
//! - [`tagger`]: tactical themes of a position and its solution line.
//! - [`glicko`], [`model`]: per-skill ratings and the points each weakness costs.
//! - [`memory`]: spaced repetition (FSRS).
//! - [`habits`]: XP, daily goal and streaks.
//! - [`mistakes`]: repeated mistakes, and the ideas they turn on.
//! - [`planner`]: the daily session.
//! - [`program`]: a plan of some weeks, with goals.
//! - [`coach`]: the facade the app talks to, over [`store`] (coach.sqlite).
//! - [`backup`]: a copy of that database, and checking one.

pub mod backup;
pub mod badges;
pub mod builder;
pub mod chess;
pub mod coach;
pub mod endgames;
pub mod error;
pub mod glicko;
pub mod habits;
pub mod knowledge;
pub mod lessons;
pub mod levels;
pub mod lichess;
pub mod memory;
pub mod mistakes;
pub mod model;
pub mod pack;
pub mod planner;
pub mod program;
pub mod recall;
pub mod skills;
pub mod store;
pub mod strength;
pub mod synth;
pub mod tablebase;
pub mod tagger;
pub mod themes;
pub mod util;

pub use error::{Error, Result};
