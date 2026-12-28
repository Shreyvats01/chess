//! The coaching skills: what the coach measures and trains. Each groups
//! puzzle themes (evidence from puzzles, and what to drill) and receives
//! evidence from the player's own games.

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SkillGroup {
    Tactics,
    Endgames,
    /// Learned mostly from your games: opening, conversion, time, safety.
    Play,
}

#[derive(Debug, Clone, Copy)]
pub struct SkillDef {
    pub id: &'static str,
    pub name: &'static str,
    /// One short line, in the coach's voice.
    pub blurb: &'static str,
    pub group: SkillGroup,
    /// Solving a puzzle with any of these themes is evidence for the skill.
    pub evidence: &'static [&'static str],
    /// Puzzles that train the skill: any of `drill_any`, all of `drill_all`.
    pub drill_any: &'static [&'static str],
    pub drill_all: &'static [&'static str],
}

impl SkillDef {
    pub fn has_drills(&self) -> bool {
        !self.drill_any.is_empty() || !self.drill_all.is_empty()
    }

    /// Whether a puzzle with `themes` trains the skill: it shows the idea,
    /// or it is of the kind the skill is drilled with.
    pub fn trained_by(&self, themes: &[String]) -> bool {
        let has = |t: &&str| themes.iter().any(|x| x == t);
        self.evidence.iter().any(has)
            || (self.has_drills()
                && (self.drill_any.is_empty() || self.drill_any.iter().any(has))
                && self.drill_all.iter().all(has))
    }
}

const MATES: &[&str] = &[
    "mateIn1",
    "mateIn2",
    "smotheredMate",
    "anastasiaMate",
    "arabianMate",
    "bodenMate",
    "doubleBishopMate",
    "dovetailMate",
    "hookMate",
    "killBoxMate",
    "vukovicMate",
    "triangleMate",
    "balestraMate",
    "blindSwineMate",
    "cornerMate",
    "epauletteMate",
    "morphysMate",
    "operaMate",
    "pillsburysMate",
    "swallowstailMate",
];

pub const SKILLS: &[SkillDef] = &[
    SkillDef {
        id: "forks",
        name: "Forks",
        blurb: "One piece, two targets.",
        group: SkillGroup::Tactics,
        evidence: &["fork"],
        drill_any: &["fork"],
        drill_all: &[],
    },
    SkillDef {
        id: "pins",
        name: "Pins and skewers",
        blurb: "Pieces stuck on a line.",
        group: SkillGroup::Tactics,
        evidence: &["pin", "skewer", "xRayAttack"],
        drill_any: &["pin", "skewer", "xRayAttack"],
        drill_all: &[],
    },
    SkillDef {
        id: "discovered",
        name: "Discovered attacks",
        blurb: "Move one piece, unleash another.",
        group: SkillGroup::Tactics,
        evidence: &["discoveredAttack", "doubleCheck", "discoveredCheck"],
        drill_any: &["discoveredAttack", "doubleCheck", "discoveredCheck"],
        drill_all: &[],
    },
    SkillDef {
        id: "defenders",
        name: "Removing the defender",
        blurb: "Capture, deflect or lure the guard away.",
        group: SkillGroup::Tactics,
        evidence: &["capturingDefender", "deflection", "attraction", "interference", "clearance"],
        drill_any: &["capturingDefender", "deflection", "attraction", "interference", "clearance"],
        drill_all: &[],
    },
    SkillDef {
        id: "loose_pieces",
        name: "Loose pieces",
        blurb: "Spot what is hanging or trapped.",
        group: SkillGroup::Tactics,
        evidence: &["hangingPiece", "trappedPiece"],
        drill_any: &["hangingPiece", "trappedPiece"],
        drill_all: &[],
    },
    SkillDef {
        id: "mates",
        name: "Checkmate patterns",
        blurb: "Know the nets by heart.",
        group: SkillGroup::Tactics,
        evidence: MATES,
        drill_any: MATES,
        drill_all: &[],
    },
    SkillDef {
        id: "back_rank",
        name: "Back rank",
        blurb: "A king boxed in by its own pawns.",
        group: SkillGroup::Tactics,
        evidence: &["backRankMate"],
        drill_any: &["backRankMate"],
        drill_all: &[],
    },
    SkillDef {
        id: "king_attack",
        name: "Attacking the king",
        blurb: "Open lines, bring pieces, sacrifice.",
        group: SkillGroup::Tactics,
        evidence: &["exposedKing", "kingsideAttack", "queensideAttack", "attackingF2F7", "sacrifice"],
        drill_any: &["exposedKing", "kingsideAttack", "queensideAttack", "attackingF2F7", "sacrifice"],
        drill_all: &[],
    },
    SkillDef {
        id: "calculation",
        name: "Calculation",
        blurb: "See the whole line before you move.",
        group: SkillGroup::Tactics,
        evidence: &["long", "veryLong", "mateIn3", "mateIn4", "mateIn5"],
        drill_any: &["long", "veryLong", "mateIn3", "mateIn4", "mateIn5"],
        drill_all: &[],
    },
    SkillDef {
        id: "quiet_moves",
        name: "Quiet moves",
        blurb: "The strongest move is not always a check.",
        group: SkillGroup::Tactics,
        evidence: &["quietMove", "intermezzo", "zugzwang"],
        drill_any: &["quietMove", "intermezzo", "zugzwang"],
        drill_all: &[],
    },
    SkillDef {
        id: "defence",
        name: "Defence",
        blurb: "Find the move that holds.",
        group: SkillGroup::Tactics,
        evidence: &["defensiveMove", "equality"],
        drill_any: &["defensiveMove", "equality"],
        drill_all: &[],
    },
    SkillDef {
        id: "pawns",
        name: "Passed pawns",
        blurb: "Push, promote, stop the runner.",
        group: SkillGroup::Tactics,
        evidence: &["advancedPawn", "promotion", "underPromotion", "enPassant"],
        drill_any: &["advancedPawn", "promotion", "underPromotion"],
        drill_all: &[],
    },
    SkillDef {
        id: "pawn_endgames",
        name: "Pawn endgames",
        blurb: "Opposition, key squares, counting.",
        group: SkillGroup::Endgames,
        evidence: &["pawnEndgame"],
        drill_any: &["pawnEndgame"],
        drill_all: &[],
    },
    SkillDef {
        id: "rook_endgames",
        name: "Rook endgames",
        blurb: "The endings you will reach most.",
        group: SkillGroup::Endgames,
        evidence: &["rookEndgame", "queenRookEndgame"],
        drill_any: &["rookEndgame", "queenRookEndgame"],
        drill_all: &[],
    },
    SkillDef {
        id: "minor_endgames",
        name: "Minor-piece endgames",
        blurb: "Bishops and knights with few pawns.",
        group: SkillGroup::Endgames,
        evidence: &["bishopEndgame", "knightEndgame"],
        drill_any: &["bishopEndgame", "knightEndgame"],
        drill_all: &[],
    },
    SkillDef {
        id: "queen_endgames",
        name: "Queen endgames",
        blurb: "Checks, shelter and the passed pawn.",
        group: SkillGroup::Endgames,
        evidence: &["queenEndgame"],
        drill_any: &["queenEndgame"],
        drill_all: &[],
    },
    SkillDef {
        id: "blunder_check",
        name: "Blunder check",
        blurb: "Before you move: what does the opponent want?",
        group: SkillGroup::Play,
        evidence: &[],
        drill_any: &["defensiveMove"],
        drill_all: &[],
    },
    SkillDef {
        id: "opening",
        name: "Opening",
        blurb: "Develop, castle, avoid early traps.",
        group: SkillGroup::Play,
        evidence: &[],
        drill_any: &[],
        drill_all: &["opening"],
    },
    SkillDef {
        id: "strategy",
        name: "Middlegame plans",
        blurb: "Improve your worst piece; play where you are strong.",
        group: SkillGroup::Play,
        evidence: &[],
        drill_any: &["quietMove"],
        drill_all: &["middlegame"],
    },
    SkillDef {
        id: "conversion",
        name: "Converting a win",
        blurb: "Ahead? Trade down, stay safe, finish.",
        group: SkillGroup::Play,
        evidence: &[],
        drill_any: &[],
        drill_all: &["endgame", "crushing"],
    },
    SkillDef {
        id: "time",
        name: "Time management",
        blurb: "Spend time where the game is decided.",
        group: SkillGroup::Play,
        evidence: &[],
        drill_any: &["oneMove", "short"],
        drill_all: &[],
    },
];

/// The overall puzzle rating, stored with the skills.
pub const OVERALL: &str = "overall";

pub fn skill(id: &str) -> Option<&'static SkillDef> {
    SKILLS.iter().find(|s| s.id == id)
}

/// Skills a puzzle with `themes` counts as evidence for.
pub fn skills_for_themes<'a>(themes: impl IntoIterator<Item = &'a str> + Clone) -> Vec<&'static SkillDef> {
    SKILLS.iter().filter(|s| themes.clone().into_iter().any(|t| s.evidence.contains(&t))).collect()
}

/// The skill an endgame position belongs to, from the theme the tagger
/// gives it.
pub fn endgame_skill(theme: &str) -> Option<&'static str> {
    match theme {
        "pawnEndgame" => Some("pawn_endgames"),
        "rookEndgame" | "queenRookEndgame" => Some("rook_endgames"),
        "bishopEndgame" | "knightEndgame" => Some("minor_endgames"),
        "queenEndgame" => Some("queen_endgames"),
        _ => None,
    }
}

/// Every theme a skill refers to is in the catalogue (checked by tests).
pub fn all_referenced_themes() -> impl Iterator<Item = &'static str> {
    SKILLS.iter().flat_map(|s| s.evidence.iter().chain(s.drill_any).chain(s.drill_all).copied())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::themes;

    #[test]
    fn skills_are_unique_and_use_known_themes() {
        let mut ids = std::collections::HashSet::new();
        for s in SKILLS {
            assert!(ids.insert(s.id), "duplicate skill {}", s.id);
            assert_ne!(s.id, OVERALL);
            assert!(s.has_drills(), "{} cannot be drilled", s.id);
        }
        for t in all_referenced_themes() {
            assert!(themes::known_bit(t).is_some(), "unknown theme {t}");
        }
    }

    #[test]
    fn maps_puzzle_themes_to_skills() {
        let ids: Vec<_> = skills_for_themes(["fork", "middlegame", "short"]).iter().map(|s| s.id).collect();
        assert_eq!(ids, vec!["forks"]);
        let ids: Vec<_> = skills_for_themes(["backRankMate", "mateIn2"]).iter().map(|s| s.id).collect();
        assert_eq!(ids, vec!["mates", "back_rank"]);
    }

    #[test]
    fn skills_without_themes_of_their_own_are_trained_by_their_drills() {
        let trained = |id: &str, themes: &[&str]| {
            skill(id).unwrap().trained_by(&themes.iter().map(|t| t.to_string()).collect::<Vec<_>>())
        };
        assert!(trained("forks", &["fork", "short"]) && !trained("forks", &["pin"]));
        assert!(trained("blunder_check", &["defensiveMove"]));
        assert!(trained("conversion", &["endgame", "crushing"]) && !trained("conversion", &["endgame"]));
        assert!(trained("strategy", &["middlegame", "quietMove"]) && !trained("strategy", &["middlegame"]));
    }
}
