//! Puzzle themes, using Lichess's theme keys (camelCase, as in the puzzle
//! database). Each theme has a stable bit in a 128-bit set; packs store the
//! set as two 64-bit columns. Themes the catalogue does not know (Lichess
//! adds some now and then) get bits from [`FIRST_DYNAMIC_BIT`] up, recorded
//! in the pack's `themes` table.

/// Known themes, in bit order. Never reorder: packs store these bits.
pub const KNOWN: &[&str] = &[
    // 0–15: mates
    "mate",
    "mateIn1",
    "mateIn2",
    "mateIn3",
    "mateIn4",
    "mateIn5",
    "smotheredMate",
    "backRankMate",
    "anastasiaMate",
    "arabianMate",
    "bodenMate",
    "doubleBishopMate",
    "dovetailMate",
    "hookMate",
    "killBoxMate",
    "vukovicMate",
    // 16–42: tactics and motifs
    "fork",
    "pin",
    "skewer",
    "discoveredAttack",
    "doubleCheck",
    "xRayAttack",
    "hangingPiece",
    "trappedPiece",
    "sacrifice",
    "deflection",
    "attraction",
    "interference",
    "clearance",
    "capturingDefender",
    "intermezzo",
    "quietMove",
    "defensiveMove",
    "zugzwang",
    "exposedKing",
    "kingsideAttack",
    "queensideAttack",
    "attackingF2F7",
    "advancedPawn",
    "promotion",
    "underPromotion",
    "enPassant",
    "castling",
    // 43–48: endgames
    "pawnEndgame",
    "rookEndgame",
    "bishopEndgame",
    "knightEndgame",
    "queenEndgame",
    "queenRookEndgame",
    // 49–51: phase
    "opening",
    "middlegame",
    "endgame",
    // 52–55: length
    "oneMove",
    "short",
    "long",
    "veryLong",
    // 56–58: goal
    "advantage",
    "crushing",
    "equality",
    // 59–61: origin
    "master",
    "masterVsMaster",
    "superGM",
    // 62–71: later additions
    "discoveredCheck",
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

pub const FIRST_DYNAMIC_BIT: u32 = 96;
pub const MAX_BITS: u32 = 128;

/// Themes that describe a phase, length, result or origin rather than an
/// idea to learn. They are not used to stratify packs or to map skills.
pub const NON_TEACHING: &[&str] = &[
    "opening",
    "middlegame",
    "endgame",
    "oneMove",
    "short",
    "long",
    "veryLong",
    "advantage",
    "crushing",
    "equality",
    "master",
    "masterVsMaster",
    "superGM",
];

pub fn known_bit(key: &str) -> Option<u32> {
    KNOWN.iter().position(|k| *k == key).map(|i| i as u32)
}

pub fn is_teaching(key: &str) -> bool {
    !NON_TEACHING.contains(&key)
}

/// How a theme is shown to the player: a name, one line on what it is,
/// and the first-level hint ("the idea") for a puzzle with this theme.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ThemeText {
    pub key: &'static str,
    pub name: &'static str,
    pub about: &'static str,
    pub hint: &'static str,
}

const fn t(key: &'static str, name: &'static str, about: &'static str, hint: &'static str) -> ThemeText {
    ThemeText { key, name, about, hint }
}

/// Teaching themes in hint priority order: when a puzzle has several, the
/// first one listed here gives the idea hint.
pub const TEXTS: &[ThemeText] = &[
    t("mateIn1", "Mate in 1", "Checkmate in one move.", "There is a checkmate in one."),
    t("mateIn2", "Mate in 2", "Checkmate in two moves.", "Look for a forced checkmate."),
    t("mateIn3", "Mate in 3", "Checkmate in three moves.", "Look for a forced checkmate: start with a check."),
    t("mateIn4", "Mate in 4", "Checkmate in four moves.", "Look for a forced checkmate: start with a check."),
    t("mateIn5", "Mate in 5+", "A long forced checkmate.", "Look for a forced checkmate: start with a check."),
    t(
        "smotheredMate",
        "Smothered mate",
        "A knight mates a king hemmed in by its own pieces.",
        "Their king has no room. Can a knight reach it?",
    ),
    t(
        "backRankMate",
        "Back-rank mate",
        "Mate on the home rank, the king trapped behind its own pawns.",
        "Their king is stuck on its back rank.",
    ),
    t(
        "anastasiaMate",
        "Anastasia's mate",
        "Knight and rook or queen trap the king on the edge.",
        "Their king is on the edge: cut it off.",
    ),
    t(
        "arabianMate",
        "Arabian mate",
        "Knight and rook mate a king in the corner.",
        "Their king is in the corner: rook and knight.",
    ),
    t(
        "hookMate",
        "Hook mate",
        "Rook, knight and pawn work together to mate.",
        "Rook, knight and pawn can trap the king.",
    ),
    t("bodenMate", "Boden's mate", "Two bishops on crossing diagonals mate.", "Two bishops can trap the king."),
    t(
        "doubleBishopMate",
        "Double bishop mate",
        "Two bishops on neighbouring diagonals mate.",
        "Two bishops can trap the king.",
    ),
    t(
        "dovetailMate",
        "Dovetail mate",
        "A queen next to the king mates; its own pieces block the escape.",
        "Put your queen right next to their king, defended.",
    ),
    t("mate", "Checkmate", "The puzzle ends in checkmate.", "Look for a forced checkmate."),
    t(
        "doubleCheck",
        "Double check",
        "Two pieces give check at once: only the king can move.",
        "Give check with two pieces at once.",
    ),
    t(
        "discoveredCheck",
        "Discovered check",
        "Moving one piece reveals a check from another.",
        "Move a piece out of the way to give check.",
    ),
    t(
        "discoveredAttack",
        "Discovered attack",
        "Moving one piece reveals an attack by another.",
        "Move a piece out of the way to reveal an attack.",
    ),
    t("fork", "Fork", "One piece attacks two at once.", "Look for a move that attacks two things at once."),
    t(
        "skewer",
        "Skewer",
        "A valuable piece is attacked and must move, exposing the one behind.",
        "Attack a valuable piece with something behind it on the line.",
    ),
    t(
        "pin",
        "Pin",
        "A piece cannot move without exposing a more valuable one behind it.",
        "One of their pieces is pinned. Use it.",
    ),
    t(
        "xRayAttack",
        "X-ray",
        "A piece attacks or defends through another piece.",
        "Look through the pieces on the line.",
    ),
    t(
        "hangingPiece",
        "Hanging piece",
        "A piece that is undefended or not defended enough.",
        "Something is undefended. Take it.",
    ),
    t("trappedPiece", "Trapped piece", "A piece with no safe square left.", "One of their pieces has nowhere to go."),
    t(
        "capturingDefender",
        "Capture the defender",
        "Take the piece that guards something important.",
        "Which piece holds their position together?",
    ),
    t(
        "deflection",
        "Deflection",
        "Force a piece away from a square it must guard.",
        "Distract the piece that is guarding something.",
    ),
    t(
        "attraction",
        "Attraction",
        "Lure a piece onto a square where it can be attacked.",
        "Force their king or queen onto a bad square.",
    ),
    t(
        "interference",
        "Interference",
        "Put a piece between two enemy pieces that defend each other.",
        "Block the line between two of their pieces.",
    ),
    t(
        "clearance",
        "Clearance",
        "Clear a square or line for another piece, often with tempo.",
        "Get one of your pieces out of the way first.",
    ),
    t(
        "intermezzo",
        "In-between move",
        "A stronger move played before the expected recapture.",
        "Before you recapture, is there something stronger?",
    ),
    t("sacrifice", "Sacrifice", "Give up material to get more back.", "Be willing to give something up."),
    t(
        "quietMove",
        "Quiet move",
        "A move without check or capture that sets up an unstoppable threat.",
        "The best move is quiet: no check, no capture.",
    ),
    t(
        "defensiveMove",
        "Defensive move",
        "The precise move that holds the position.",
        "First, what is your opponent threatening?",
    ),
    t(
        "zugzwang",
        "Zugzwang",
        "Every move the opponent has makes their position worse.",
        "Make a move that leaves them only bad moves.",
    ),
    t("exposedKing", "Exposed king", "A king with few defenders around it.", "Their king is exposed. Go after it."),
    t("kingsideAttack", "Kingside attack", "An attack on a king castled short.", "Attack the king on the kingside."),
    t("queensideAttack", "Queenside attack", "An attack on a king castled long.", "Attack the king on the queenside."),
    t(
        "attackingF2F7",
        "Attacking f2/f7",
        "An attack on the pawn next to the uncastled king.",
        "The pawn next to their king is weak.",
    ),
    t(
        "advancedPawn",
        "Advanced pawn",
        "A pawn deep in the opponent's half, close to promoting.",
        "Your pawn is close to promoting.",
    ),
    t("promotion", "Promotion", "A pawn reaches the last rank.", "Can a pawn promote?"),
    t(
        "underPromotion",
        "Underpromotion",
        "Promote to a knight, bishop or rook instead of a queen.",
        "Promote, but think about which piece.",
    ),
    t(
        "enPassant",
        "En passant",
        "The special pawn capture right after a two-square advance.",
        "Remember the en passant capture.",
    ),
    t("castling", "Castling", "Castling is part of the solution.", "Castling may be the answer."),
    t("pawnEndgame", "Pawn endgame", "Only kings and pawns.", "Count the moves: kings and pawns race."),
    t("rookEndgame", "Rook endgame", "Rooks and pawns.", "Activate your rook."),
    t("bishopEndgame", "Bishop endgame", "Bishops and pawns.", "Think about which colour your bishop controls."),
    t("knightEndgame", "Knight endgame", "Knights and pawns.", "Knights are slow: count the jumps."),
    t("queenEndgame", "Queen endgame", "Queens and pawns.", "Watch for checks, yours and theirs."),
    t("queenRookEndgame", "Queen and rook endgame", "Queens, rooks and pawns.", "Watch for checks and the back rank."),
];

pub fn text(key: &str) -> Option<&'static ThemeText> {
    TEXTS.iter().find(|t| t.key == key)
}

/// The idea hint for a puzzle with `themes`.
pub fn idea_hint<S: AsRef<str>>(themes: &[S]) -> &'static str {
    TEXTS
        .iter()
        .find(|t| themes.iter().any(|k| k.as_ref() == t.key))
        .map_or("Look at every check, capture and threat first.", |t| t.hint)
}

/// A set of themes as bits.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Hash)]
pub struct ThemeSet(pub u128);

impl ThemeSet {
    pub const EMPTY: ThemeSet = ThemeSet(0);

    pub fn with_bit(self, bit: u32) -> Self {
        ThemeSet(self.0 | (1u128 << bit))
    }

    pub fn has_bit(self, bit: u32) -> bool {
        self.0 & (1u128 << bit) != 0
    }

    pub fn intersects(self, other: ThemeSet) -> bool {
        self.0 & other.0 != 0
    }

    pub fn contains_all(self, other: ThemeSet) -> bool {
        self.0 & other.0 == other.0
    }

    pub fn is_empty(self) -> bool {
        self.0 == 0
    }

    pub fn bits(self) -> impl Iterator<Item = u32> {
        (0..MAX_BITS).filter(move |&b| self.has_bit(b))
    }

    /// The two signed 64-bit halves stored in SQLite (bit patterns).
    pub fn split(self) -> (i64, i64) {
        (self.0 as u64 as i64, (self.0 >> 64) as u64 as i64)
    }

    pub fn join(lo: i64, hi: i64) -> Self {
        ThemeSet((lo as u64 as u128) | ((hi as u64 as u128) << 64))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn catalogue_is_unique_and_fits_below_dynamic_bits() {
        let mut seen = std::collections::HashSet::new();
        for k in KNOWN {
            assert!(seen.insert(*k), "duplicate theme {k}");
        }
        assert!((KNOWN.len() as u32) < FIRST_DYNAMIC_BIT);
        for k in NON_TEACHING {
            assert!(known_bit(k).is_some(), "{k}");
        }
    }

    #[test]
    fn texts_cover_known_teaching_themes() {
        for t in TEXTS {
            assert!(known_bit(t.key).is_some() && is_teaching(t.key), "{}", t.key);
        }
        assert_eq!(idea_hint(&["middlegame", "fork", "pin"]), text("fork").unwrap().hint);
        assert_eq!(idea_hint(&["mateIn2", "fork"]), text("mateIn2").unwrap().hint);
    }

    #[test]
    fn sets_round_trip_through_sqlite_halves() {
        let s = ThemeSet::EMPTY.with_bit(0).with_bit(63).with_bit(64).with_bit(127);
        let (lo, hi) = s.split();
        assert_eq!(ThemeSet::join(lo, hi), s);
        assert_eq!(s.bits().collect::<Vec<_>>(), vec![0, 63, 64, 127]);
        assert!(s.contains_all(ThemeSet::EMPTY.with_bit(64)));
    }
}
