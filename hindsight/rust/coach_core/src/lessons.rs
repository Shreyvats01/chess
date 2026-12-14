//! The skill path: one short unit per skill (a concept card, worked
//! examples from the puzzle pack, practice), ordered by what the player
//! needs. The text is original, in `data/lessons.json`.

use std::sync::OnceLock;

use serde::{Deserialize, Serialize};

/// Steps of a unit, in order. A unit is complete after practice.
pub const STEP_CONCEPT: u32 = 1;
pub const STEP_EXAMPLES: u32 = 2;
pub const STEP_PRACTICE: u32 = 3;
pub const EXAMPLES: u32 = 2;
pub const PRACTICE: u32 = 3;

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Unit {
    pub skill: String,
    /// 1 (first things) to 4 (later); orders the path for new players.
    pub tier: u32,
    pub title: String,
    pub summary: String,
    pub concept: Vec<String>,
    pub checklist: Vec<String>,
}

#[derive(Deserialize)]
struct Catalogue {
    units: Vec<Unit>,
}

pub fn units() -> &'static [Unit] {
    static UNITS: OnceLock<Vec<Unit>> = OnceLock::new();
    UNITS.get_or_init(|| {
        let c: Catalogue = serde_json::from_str(include_str!("../data/lessons.json")).expect("lessons.json");
        c.units
    })
}

pub fn unit(skill: &str) -> Option<&'static Unit> {
    units().iter().find(|u| u.skill == skill)
}

/// Whether a step count means the unit is finished.
pub fn is_complete(step: u32) -> bool {
    step >= STEP_PRACTICE
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::skills;

    #[test]
    fn every_skill_has_one_unit() {
        let all = units();
        assert_eq!(all.len(), skills::SKILLS.len());
        for s in skills::SKILLS {
            let u = unit(s.id).unwrap_or_else(|| panic!("no unit for {}", s.id));
            assert!((1..=4).contains(&u.tier));
            assert!(!u.concept.is_empty() && !u.checklist.is_empty());
        }
    }
}
