//! The personal models in use, kept in the coach's profile. Outside `api`,
//! so the bridge does not expose them: Dart sees only their reports.

use anyhow::Result;
use mind::personal::{Slips, Style};
use serde::{Deserialize, Serialize};

use crate::api::coach::with;

/// Profile key of the personal models in use (only those that passed their
/// held-out test).
pub(crate) const PERSONAL_KEY: &str = "mind.personal";

/// The personal models in use, for one network.
#[derive(Default, Serialize, Deserialize)]
pub(crate) struct Personal {
    pub model: String,
    pub style: Option<Style>,
    pub slips: Option<Slips>,
}

/// The personal models in use for `model`; none for another network's.
pub(crate) fn saved_personal(model: &str) -> Result<Personal> {
    let p: Option<Personal> = with(|c| c.profile(PERSONAL_KEY))?.and_then(|j| serde_json::from_str(&j).ok());
    Ok(p.filter(|p| p.model == model).unwrap_or_default())
}
