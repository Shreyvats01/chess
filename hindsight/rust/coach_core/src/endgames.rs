//! Endgame drills: authored positions to play out against a perfect
//! defender. The basic endings are judged exactly by the tablebases; the
//! rest by the engine in the app, against a move limit.

use std::sync::OnceLock;

use serde::{Deserialize, Serialize};

/// What the player must do.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum EndgameGoal {
    /// Mate, or promote safely in king and pawn endings.
    Win,
    /// Hold for a number of moves without letting the win through.
    Draw,
}

/// Who decides whether a move keeps the result.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum EndgameJudge {
    Tablebase,
    Engine,
}

/// One drill in the catalogue (`data/endgames.json`).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct EndgameDef {
    pub id: String,
    /// "Basic mates", "King and pawn", "Rook endings", "Minor pieces".
    pub group: String,
    pub title: String,
    pub goal: EndgameGoal,
    /// The player is the side to move.
    pub fen: String,
    pub judge: EndgameJudge,
    /// Engine wins: the moves a clean win takes (three stars).
    #[serde(default)]
    pub par: Option<u32>,
    /// Wins: the most moves allowed.
    #[serde(default)]
    pub limit: Option<u32>,
    /// Draws: the moves to hold.
    #[serde(default)]
    pub hold: Option<u32>,
    /// The coach skill it trains.
    pub skill: String,
    /// How hard it is, on the puzzle scale.
    pub rating: i32,
    /// The idea, shown as the first hint.
    pub idea: String,
    pub about: String,
}

const CATALOGUE: &str = include_str!("../data/endgames.json");

/// Every drill, in catalogue order. The file is checked by the tests below,
/// so a broken one can only come from a bad build: it then reads as empty.
pub fn catalogue() -> &'static [EndgameDef] {
    static DEFS: OnceLock<Vec<EndgameDef>> = OnceLock::new();
    DEFS.get_or_init(|| serde_json::from_str(CATALOGUE).unwrap_or_default())
}

pub fn get(id: &str) -> Option<&'static EndgameDef> {
    catalogue().iter().find(|d| d.id == id)
}

#[cfg(test)]
mod tests {
    use std::collections::HashSet;

    use super::*;
    use crate::{
        chess, skills,
        tablebase::{self, Outcome},
    };

    #[test]
    fn the_catalogue_is_sound() {
        let defs: Vec<EndgameDef> = serde_json::from_str(CATALOGUE).expect("endgames.json parses");
        assert!(defs.len() >= 10);
        assert_eq!(catalogue().len(), defs.len());
        let mut ids = HashSet::new();
        for d in &defs {
            assert!(ids.insert(d.id.as_str()), "duplicate id {}", d.id);
            chess::parse_fen(&d.fen).unwrap_or_else(|e| panic!("{}: {e}", d.id));
            assert!(skills::skill(&d.skill).is_some(), "{}: unknown skill {}", d.id, d.skill);
            assert!(!d.idea.is_empty() && !d.about.is_empty() && !d.title.is_empty(), "{}", d.id);
            assert!((400..=3000).contains(&d.rating), "{}", d.id);
            match d.goal {
                EndgameGoal::Win => assert!(d.limit.is_some(), "{}: a win needs a move limit", d.id),
                EndgameGoal::Draw => assert!(d.hold.is_some(), "{}: a draw needs moves to hold", d.id),
            }
            if d.judge == EndgameJudge::Engine && d.goal == EndgameGoal::Win {
                assert!(d.par.is_some_and(|p| p <= d.limit.unwrap_or(0)), "{}: par within the limit", d.id);
            }
        }
    }

    #[test]
    fn tablebase_drills_have_the_stated_result() {
        for d in catalogue().iter().filter(|d| d.judge == EndgameJudge::Tablebase) {
            let p = tablebase::probe(&d.fen).unwrap().unwrap_or_else(|| panic!("{} is not a table position", d.id));
            let want = match d.goal {
                EndgameGoal::Win => Outcome::Win,
                EndgameGoal::Draw => Outcome::Draw,
            };
            assert_eq!(p.outcome, want, "{}", d.id);
            if d.goal == EndgameGoal::Win {
                // The limit leaves room over the perfect line.
                let moves = p.plies.unwrap_or(0).div_ceil(2);
                assert!(d.limit.unwrap_or(0) >= moves + 5, "{}: limit {:?} for a mate in {moves}", d.id, d.limit);
            }
        }
    }
}
