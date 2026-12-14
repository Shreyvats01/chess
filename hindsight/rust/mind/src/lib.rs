//! The Mind: a frozen Maia-3 network (Monroe et al., ICLR 2026) that predicts
//! the move a person of a given rating plays, and the small personal models
//! built on top of it. Nothing here learns the network itself: it stays as
//! published, and what is personal sits on top.
//!
//! - [`encode`]: a position as the network's 64 square tokens, and moves as
//!   its 4,352 policy indices.
//! - [`maia`]: the runtime (tract) and the [`HumanModel`] trait the rest of
//!   the coach depends on, so tests can use a fake.
//! - [`tiers`]: the two published model files and how a file is recognised.
//! - [`fingerprint`]: the rating at which the network best explains your
//!   moves, per phase of the game and under time pressure.
//! - [`personal`]: your style residual and slip model on top of the network,
//!   each used only once it beats the network on your newest games.

#![cfg_attr(not(test), deny(clippy::unwrap_used, clippy::expect_used, clippy::panic))]

pub mod encode;
pub mod error;
pub mod fingerprint;
pub mod maia;
pub mod personal;
pub mod tiers;

pub use error::{MindError, Result};
pub use maia::{HumanModel, Maia, Prediction, Query, Wdl};
pub use tiers::{TIERS, Tier};
