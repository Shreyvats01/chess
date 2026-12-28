//! Levels: what all the XP so far adds up to, told as a pawn's walk.
//!
//! A pawn starts on its second rank, takes two squares with its first step
//! and one with each after it, and is a queen on the eighth. Then the pawn on
//! the next file sets off. Eight queens are a board, and a new board begins.
//! A level is one step, so there is always one near, and a promotion every
//! five. Nothing is ever taken back, and a level pays nothing: it says how
//! much was trained, while the ratings say how well.

use serde::{Deserialize, Serialize};

/// Ranks a pawn stops on before it is a queen.
const RANKS: [u32; STEPS as usize] = [2, 4, 5, 6, 7];
/// Steps from the second rank to the eighth.
pub const STEPS: u32 = 5;
const FILES: u32 = 8;

/// XP for the first step, what each step asks for more than the one before
/// it, and what they all ask for from then on. The first few come within a
/// session, so that a new player sees what a level is; later ones are the
/// same size, because a goal that keeps moving away stops pulling. The
/// numbers are from `coach-tools simulate-badges`.
const FIRST: i64 = 30;
const MORE: i64 = 20;
const MOST: i64 = 250;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct XpLevel {
    /// 1 before the first step.
    pub level: u32,
    /// XP since this level was reached, and what the next takes in all.
    pub xp: i64,
    pub need: i64,
    /// Where the pawn stands: 0 for the a-file, and its rank.
    pub file: u32,
    pub rank: u32,
    /// Files of this board that have a queen, and boards that are full.
    pub queens: u32,
    pub boards: u32,
}

/// XP from `level` to the one after it.
fn step(level: u32) -> i64 {
    (FIRST + MORE * i64::from(level.max(1) - 1)).min(MOST)
}

/// Whether reaching `level` made a queen.
pub fn promotes(level: u32) -> bool {
    level > 1 && (level - 1).is_multiple_of(STEPS)
}

/// The level that `total` XP make.
pub fn level(total: i64) -> XpLevel {
    let mut left = total.max(0);
    let mut level = 1;
    while left >= step(level) {
        // All that follow are alike, so a long history takes no long loop.
        if step(level) == MOST {
            level += (left / MOST).min(i64::from(u32::MAX / 2)) as u32;
            left %= MOST;
            break;
        }
        left -= step(level);
        level += 1;
    }
    let done = level - 1;
    let files = done / STEPS;
    XpLevel {
        level,
        xp: left,
        need: step(level),
        file: files % FILES,
        rank: RANKS[(done % STEPS) as usize],
        queens: files % FILES,
        boards: files / FILES,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn at(n: u32) -> XpLevel {
        level((1..n).map(step).sum())
    }

    #[test]
    fn a_pawn_walks_up_its_file_and_the_next_one_sets_off() {
        let walk: Vec<(u32, u32, u32)> = (1..=7).map(at).map(|l| (l.file, l.rank, l.queens)).collect();
        assert_eq!(walk, [(0, 2, 0), (0, 4, 0), (0, 5, 0), (0, 6, 0), (0, 7, 0), (1, 2, 1), (1, 4, 1)]);
        assert_eq!((1..=16).filter(|l| promotes(*l)).collect::<Vec<_>>(), [6, 11, 16]);
        let full = at(1 + STEPS * FILES);
        assert_eq!((full.level, full.boards, full.queens, full.file, full.rank), (41, 1, 0, 0, 2));
    }

    #[test]
    fn every_xp_counts_once() {
        let mut last = level(0);
        assert_eq!((last.level, last.xp, last.need), (1, 0, FIRST));
        for total in 1..20_000 {
            let l = level(total);
            if l.level == last.level {
                assert_eq!((l.xp, l.need), (last.xp + 1, last.need), "{total}");
            } else {
                assert_eq!((l.level, l.xp, last.xp + 1), (last.level + 1, 0, last.need), "{total}");
                assert!(l.need >= last.need && l.need <= MOST);
            }
            last = l;
        }
        assert_eq!(level(-5), level(0));
        assert!(level(i64::MAX).level > 1_000_000, "no overflow");
    }
}
