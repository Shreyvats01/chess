//! Puzzle themes, using Lichess's theme keys (camelCase, as in the puzzle
//! database). Each theme has a stable bit in a 128-bit set; packs store the
//! set as two 64-bit columns. Themes the catalogue does not know (Lichess
//! adds some now and then) get bits from [`FIRST_DYNAMIC_BIT`] up, recorded
//! in the pack's `themes` table.

/// Known themes, in bit order. Never reorder: packs store these bits.
pub const KNOWN: &[&str] = &[
    // 0–15: mates
    "mate", "mateIn1", "mateIn2", "mateIn3", "mateIn4", "mateIn5", "smotheredMate", "backRankMate",
    "anastasiaMate", "arabianMate", "bodenMate", "doubleBishopMate", "dovetailMate", "hookMate",
    "killBoxMate", "vukovicMate",
    // 16–42: tactics and motifs
    "fork", "pin", "skewer", "discoveredAttack", "doubleCheck", "xRayAttack", "hangingPiece",
    "trappedPiece", "sacrifice", "deflection", "attraction", "interference", "clearance",
    "capturingDefender", "intermezzo", "quietMove", "defensiveMove", "zugzwang", "exposedKing",
    "kingsideAttack", "queensideAttack", "attackingF2F7", "advancedPawn", "promotion",
    "underPromotion", "enPassant", "castling",
    // 43–48: endgames
    "pawnEndgame", "rookEndgame", "bishopEndgame", "knightEndgame", "queenEndgame", "queenRookEndgame",
    // 49–51: phase
    "opening", "middlegame", "endgame",
    // 52–55: length
    "oneMove", "short", "long", "veryLong",
    // 56–58: goal
    "advantage", "crushing", "equality",
    // 59–61: origin
    "master", "masterVsMaster", "superGM",
    // 62–71: later additions
    "discoveredCheck", "triangleMate", "balestraMate", "blindSwineMate", "cornerMate",
    "epauletteMate", "morphysMate", "operaMate", "pillsburysMate", "swallowstailMate",
];

pub const FIRST_DYNAMIC_BIT: u32 = 96;
pub const MAX_BITS: u32 = 128;

/// Themes that describe a phase, length, result or origin rather than an
/// idea to learn. They are not used to stratify packs or to map skills.
pub const NON_TEACHING: &[&str] = &[
    "opening", "middlegame", "endgame", "oneMove", "short", "long", "veryLong", "advantage",
    "crushing", "equality", "master", "masterVsMaster", "superGM",
];

pub fn known_bit(key: &str) -> Option<u32> {
    KNOWN.iter().position(|k| *k == key).map(|i| i as u32)
}

pub fn is_teaching(key: &str) -> bool {
    !NON_TEACHING.contains(&key)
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
    fn sets_round_trip_through_sqlite_halves() {
        let s = ThemeSet::EMPTY.with_bit(0).with_bit(63).with_bit(64).with_bit(127);
        let (lo, hi) = s.split();
        assert_eq!(ThemeSet::join(lo, hi), s);
        assert_eq!(s.bits().collect::<Vec<_>>(), vec![0, 63, 64, 127]);
        assert!(s.contains_all(ThemeSet::EMPTY.with_bit(64)));
    }
}
