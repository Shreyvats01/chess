//! Synthetic puzzle rows in the Lichess CSV format, for tests, benchmarks
//! and planner simulations. Positions come from seeded random playouts, so
//! every row is legal (except the few made invalid on purpose); the themes,
//! ratings and statistics are random. They are not chess puzzles.

use shakmaty::{Chess, Position};

use crate::{chess, lichess::HEADER, themes, util::Rng};

#[derive(Debug, Clone)]
pub struct SynthOptions {
    pub rows: usize,
    pub seed: u64,
    /// Share of rows whose line is broken on purpose.
    pub invalid_share: f64,
}

impl Default for SynthOptions {
    fn default() -> Self {
        Self { rows: 2000, seed: 1, invalid_share: 0.01 }
    }
}

/// Base-62 id, five characters like Lichess's.
fn id_of(n: u64) -> String {
    const DIGITS: &[u8] = b"0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz";
    let mut out = [b'0'; 5];
    let mut v = n;
    for slot in out.iter_mut().rev() {
        *slot = DIGITS[(v % 62) as usize];
        v /= 62;
    }
    String::from_utf8(out.to_vec()).expect("ascii")
}

/// A random legal line from a random reachable position: (start, moves).
fn playout(rng: &mut Rng) -> Option<(Chess, Vec<String>)> {
    let mut pos = Chess::default();
    let warmup = rng.range_i64(4, 60);
    let want = 2 * rng.range_i64(1, 3) as usize;
    let mut start = None;
    let mut line = Vec::new();
    for ply in 0.. {
        let legal = pos.legal_moves();
        if legal.is_empty() {
            return None;
        }
        if ply == warmup {
            start = Some(pos.clone());
        }
        let m = legal[rng.range_i64(0, legal.len() as i64 - 1) as usize];
        if start.is_some() {
            line.push(chess::uci_of(m));
            if line.len() == want {
                break;
            }
        }
        pos.play_unchecked(m);
    }
    start.map(|s| (s, line))
}

const OPENINGS: &[&str] = &[
    "Sicilian_Defense Sicilian_Defense_Najdorf_Variation",
    "Italian_Game Italian_Game_Classical_Variation",
    "French_Defense French_Defense_Advance_Variation",
    "Queens_Gambit_Declined",
    "Caro-Kann_Defense",
];

/// Rows (header first) as CSV lines with trailing newlines.
pub fn rows(opts: &SynthOptions) -> String {
    let mut rng = Rng::new(opts.seed);
    let teaching: Vec<&str> = themes::KNOWN.iter().copied().filter(|t| themes::is_teaching(t)).collect();
    let mut out = String::with_capacity(opts.rows * 160);
    out.push_str(HEADER);
    out.push('\n');
    let mut n = 0u64;
    while (n as usize) < opts.rows {
        let Some((start, mut moves)) = playout(&mut rng) else { continue };
        n += 1;
        if rng.f64() < opts.invalid_share {
            moves.push("a1a1".to_string());
        }
        let rating = (1500.0 + 450.0 * rng.normal()).clamp(400.0, 3000.0) as i32;
        let rd = rng.range_i64(70, 110);
        let popularity = rng.range_i64(55, 100);
        let plays = (rng.f64().powi(3) * 8000.0) as i64 + 20;
        let mut tags: Vec<&str> = Vec::new();
        for _ in 0..rng.range_i64(1, 2) {
            let t = teaching[rng.range_i64(0, teaching.len() as i64 - 1) as usize];
            if !tags.contains(&t) {
                tags.push(t);
            }
        }
        tags.push(match start.board().occupied().count() {
            // Random moves hardly ever reach one, so some are only called it.
            _ if n.is_multiple_of(8) => "endgame",
            0..=12 => "endgame",
            13..=26 => "middlegame",
            _ => "opening",
        });
        tags.push(match moves.len() / 2 {
            1 => "oneMove",
            2 => "short",
            _ => "long",
        });
        // Every real puzzle says how much is won.
        tags.push(["crushing", "advantage"][(n % 2) as usize]);
        let opening = if rng.f64() < 0.4 { OPENINGS[rng.range_i64(0, OPENINGS.len() as i64 - 1) as usize] } else { "" };
        out.push_str(&format!(
            "{},{},{},{rating},{rd},{popularity},{plays},{},https://lichess.org/synthetic{n},{opening}\n",
            id_of(n),
            chess::fen_of(&start),
            moves.join(" "),
            tags.join(" "),
        ));
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::lichess;

    #[test]
    fn rows_parse_and_are_mostly_legal() {
        let csv = rows(&SynthOptions { rows: 300, seed: 9, invalid_share: 0.05 });
        let mut ok = 0;
        let mut bad = 0;
        for line in csv.lines() {
            match lichess::parse_line(line) {
                Ok(Some(_)) => ok += 1,
                Ok(None) => {}
                Err(_) => bad += 1,
            }
        }
        assert_eq!(ok + bad, 300);
        assert!(bad > 0 && bad < 40, "{bad} invalid");
        assert_eq!(
            rows(&SynthOptions { rows: 50, seed: 3, invalid_share: 0.0 }),
            rows(&SynthOptions { rows: 50, seed: 3, invalid_share: 0.0 })
        );
    }
}
