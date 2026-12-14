//! Exact tablebases for the basic endings, built by retrograde analysis the
//! first time they are needed:
//!
//! - king and queen, and king and rook, against a lone king;
//! - king and pawn against king, with promotion looked up in the first two.
//!
//! Each table holds, for every legal position, the distance to mate in
//! plies with best play by both sides, or a draw. A table is 512 KiB and
//! takes a fraction of a second to build.
//!
//! Inside a table the stronger side is always White. Positions where Black
//! has the extra piece are mirrored top to bottom on the way in, and moves
//! are mirrored back on the way out.

use std::sync::OnceLock;

use shakmaty::{Chess, Color, Position, Role};

use crate::{Error, Result, chess};

/// An ending a table covers.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, serde::Serialize, serde::Deserialize)]
pub enum Ending {
    Kqk,
    Krk,
    Kpk,
}

/// A result from the side to move's point of view.
#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub enum Outcome {
    Win,
    Draw,
    Loss,
}

/// What a table says about one position.
#[derive(Debug, Clone, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct Probe {
    pub ending: Ending,
    /// For the side to move.
    pub outcome: Outcome,
    /// Plies until mate with best play, when the game is won or lost.
    pub plies: Option<u32>,
    /// Every legal move, best first: what it leads to for the side that
    /// plays it.
    pub moves: Vec<ProbeMove>,
}

#[derive(Debug, Clone, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct ProbeMove {
    /// Standard UCI.
    pub uci: String,
    /// For the side that plays the move.
    pub outcome: Outcome,
    /// Plies until mate after the move, counting the move itself.
    pub plies: Option<u32>,
}

impl Probe {
    /// The moves that keep the best result: the quickest mate when winning,
    /// any drawing move when drawn, the longest resistance when losing.
    pub fn best_moves(&self) -> Vec<&ProbeMove> {
        let Some(first) = self.moves.first() else { return Vec::new() };
        self.moves.iter().filter(|m| m.outcome == first.outcome && m.plies == first.plies).collect()
    }
}

// ---------------------------------------------------------------- probing

/// Probes `fen`. `None` when the position is not one of the tables'
/// endings; an error for a malformed FEN.
pub fn probe(fen: &str) -> Result<Option<Probe>> {
    let pos = chess::parse_fen(fen)?;
    probe_position(&pos)
}

pub fn probe_position(pos: &Chess) -> Result<Option<Probe>> {
    let Some((ending, value)) = lookup(pos)? else { return Ok(None) };
    let (outcome, plies) = value;
    let mut moves = Vec::new();
    for m in pos.legal_moves() {
        let next = pos.clone().play(m).map_err(|e| Error::Position(e.to_string()))?;
        let (o, p) = match after_move(&next)? {
            // The opponent's result, turned round for the mover.
            Some((o, p)) => (flip(o), p.map(|p| p + 1)),
            None => (Outcome::Draw, None),
        };
        moves.push(ProbeMove { uci: chess::uci_of(m), outcome: o, plies: p });
    }
    moves.sort_by(|a, b| rank(a.outcome, a.plies).cmp(&rank(b.outcome, b.plies)).then_with(|| a.uci.cmp(&b.uci)));
    Ok(Some(Probe { ending, outcome, plies, moves }))
}

/// Best first: quick wins, then draws, then long losses.
fn rank(outcome: Outcome, plies: Option<u32>) -> (u8, i64) {
    let p = i64::from(plies.unwrap_or(0));
    match outcome {
        Outcome::Win => (0, p),
        Outcome::Draw => (1, 0),
        Outcome::Loss => (2, -p),
    }
}

fn flip(o: Outcome) -> Outcome {
    match o {
        Outcome::Win => Outcome::Loss,
        Outcome::Loss => Outcome::Win,
        Outcome::Draw => Outcome::Draw,
    }
}

/// A result and its plies to mate, from the side to move.
type Value = (Outcome, Option<u32>);

/// The value of a position reached by a move, for its side to move: a mate
/// or stalemate, a table position, or a bare-kings (or minor piece) draw.
fn after_move(pos: &Chess) -> Result<Option<Value>> {
    if pos.is_checkmate() {
        return Ok(Some((Outcome::Loss, Some(0))));
    }
    if pos.is_stalemate() || pos.is_insufficient_material() {
        return Ok(Some((Outcome::Draw, None)));
    }
    Ok(lookup(pos)?.map(|(_, v)| v))
}

/// The table and value for `pos`, from its side to move.
fn lookup(pos: &Chess) -> Result<Option<(Ending, Value)>> {
    let board = pos.board();
    if board.occupied().count() != 3 {
        return Ok(None);
    }
    let mut piece = None;
    for (sq, p) in board.clone() {
        if p.role != Role::King {
            piece = Some((sq, p));
        }
    }
    let Some((sq, p)) = piece else { return Ok(None) };
    let ending = match p.role {
        Role::Queen => Ending::Kqk,
        Role::Rook => Ending::Krk,
        Role::Pawn => Ending::Kpk,
        _ => return Ok(None),
    };
    let strong = p.color;
    let mirror = |s: shakmaty::Square| -> usize {
        let i = s as usize;
        if strong == Color::White { i } else { i ^ 56 }
    };
    let (Some(wk), Some(bk)) = (board.king_of(strong), board.king_of(!strong)) else {
        return Ok(None);
    };
    let stm = if pos.turn() == strong { WHITE } else { BLACK };
    let v = table(ending).get(stm, mirror(wk), mirror(sq), mirror(bk));
    let value = match v {
        ILLEGAL => return Err(Error::Position(format!("{} is not a legal {ending:?} position", chess::fen_of(pos)))),
        DRAW | UNKNOWN => (Outcome::Draw, None),
        d => (if stm == WHITE { Outcome::Win } else { Outcome::Loss }, Some(u32::from(d))),
    };
    Ok(Some((ending, value)))
}

// ---------------------------------------------------------------- tables

const WHITE: usize = 0;
const BLACK: usize = 1;
const SIZE: usize = 2 * 64 * 64 * 64;
const UNKNOWN: u8 = 253;
const DRAW: u8 = 254;
const ILLEGAL: u8 = 255;

/// One ending's values: plies to mate (0 to 252), or a draw.
pub struct Table {
    ending: Ending,
    values: Vec<u8>,
}

impl Table {
    fn get(&self, stm: usize, wk: usize, wx: usize, bk: usize) -> u8 {
        self.values[index(stm, wk, wx, bk)]
    }

    pub fn ending(&self) -> Ending {
        self.ending
    }

    /// The longest win in plies, with the stronger side to move.
    pub fn longest_win(&self) -> u32 {
        (0..64 * 64 * 64)
            .map(|i| self.values[i])
            .filter(|&v| v < UNKNOWN)
            .map(u32::from)
            .max()
            .unwrap_or(0)
    }

    /// Positions with the stronger side to move: (won, drawn).
    pub fn counts(&self) -> (u32, u32) {
        let mut won = 0;
        let mut drawn = 0;
        for &v in &self.values[..64 * 64 * 64] {
            match v {
                ILLEGAL => {}
                DRAW | UNKNOWN => drawn += 1,
                _ => won += 1,
            }
        }
        (won, drawn)
    }
}

/// The table for `ending`, built on first use.
pub fn table(ending: Ending) -> &'static Table {
    static KQK: OnceLock<Table> = OnceLock::new();
    static KRK: OnceLock<Table> = OnceLock::new();
    static KPK: OnceLock<Table> = OnceLock::new();
    match ending {
        Ending::Kqk => KQK.get_or_init(|| build(Ending::Kqk)),
        Ending::Krk => KRK.get_or_init(|| build(Ending::Krk)),
        Ending::Kpk => KPK.get_or_init(|| build(Ending::Kpk)),
    }
}

fn index(stm: usize, wk: usize, wx: usize, bk: usize) -> usize {
    ((stm * 64 + wk) * 64 + wx) * 64 + bk
}

fn unindex(i: usize) -> (usize, usize, usize, usize) {
    (i >> 18, (i >> 12) & 63, (i >> 6) & 63, i & 63)
}

const fn king_attacks() -> [u64; 64] {
    let mut out = [0u64; 64];
    let mut sq = 0;
    while sq < 64 {
        let (f, r) = ((sq % 8) as i32, (sq / 8) as i32);
        let mut bb = 0u64;
        let mut df = -1;
        while df <= 1 {
            let mut dr = -1;
            while dr <= 1 {
                let (nf, nr) = (f + df, r + dr);
                if (df != 0 || dr != 0) && nf >= 0 && nf < 8 && nr >= 0 && nr < 8 {
                    bb |= 1u64 << (nr * 8 + nf);
                }
                dr += 1;
            }
            df += 1;
        }
        out[sq] = bb;
        sq += 1;
    }
    out
}

const KING: [u64; 64] = king_attacks();
const ROOK_DIRS: [(i32, i32); 4] = [(1, 0), (-1, 0), (0, 1), (0, -1)];
const QUEEN_DIRS: [(i32, i32); 8] = [(1, 0), (-1, 0), (0, 1), (0, -1), (1, 1), (1, -1), (-1, 1), (-1, -1)];

fn bit(sq: usize) -> u64 {
    1u64 << sq
}

/// Squares a slider on `sq` reaches, stopping at (and including) the first
/// occupied square in each direction.
fn slide(sq: usize, occupied: u64, dirs: &[(i32, i32)]) -> u64 {
    let (f, r) = ((sq % 8) as i32, (sq / 8) as i32);
    let mut out = 0;
    for &(df, dr) in dirs {
        let (mut nf, mut nr) = (f + df, r + dr);
        while (0..8).contains(&nf) && (0..8).contains(&nr) {
            let s = (nr * 8 + nf) as usize;
            out |= bit(s);
            if occupied & bit(s) != 0 {
                break;
            }
            nf += df;
            nr += dr;
        }
    }
    out
}

struct Rules {
    ending: Ending,
}

impl Rules {
    fn dirs(&self) -> &'static [(i32, i32)] {
        match self.ending {
            Ending::Kqk => &QUEEN_DIRS,
            _ => &ROOK_DIRS,
        }
    }

    /// Squares White's piece attacks, with `occupied` blocking sliders.
    fn piece_attacks(&self, wx: usize, occupied: u64) -> u64 {
        match self.ending {
            Ending::Kpk => {
                let f = wx % 8;
                let mut a = 0;
                if wx < 56 {
                    if f > 0 {
                        a |= bit(wx + 7);
                    }
                    if f < 7 {
                        a |= bit(wx + 9);
                    }
                }
                a
            }
            _ => slide(wx, occupied, self.dirs()),
        }
    }

    /// Whether Black's king on `sq` would be attacked, with Black's king
    /// itself off the board (so it cannot hide behind its own square).
    fn attacked(&self, sq: usize, wk: usize, wx: usize) -> bool {
        KING[wk] & bit(sq) != 0 || self.piece_attacks(wx, bit(wk) | bit(wx)) & bit(sq) != 0
    }

    fn legal(&self, stm: usize, wk: usize, wx: usize, bk: usize) -> bool {
        if wk == bk || wk == wx || wx == bk || KING[wk] & bit(bk) != 0 {
            return false;
        }
        if self.ending == Ending::Kpk && !(8..56).contains(&wx) {
            return false;
        }
        // With White to move, Black cannot be in check.
        !(stm == WHITE && self.attacked(bk, wk, wx))
    }

    /// Black's moves from a legal position with Black to move: the
    /// positions reached, and whether Black can take White's piece.
    fn black_moves(&self, wk: usize, wx: usize, bk: usize, out: &mut Vec<usize>) -> bool {
        out.clear();
        let mut capture = false;
        let mut targets = KING[bk] & !KING[wk] & !bit(wk);
        while targets != 0 {
            let t = targets.trailing_zeros() as usize;
            targets &= targets - 1;
            if t == wx {
                // Only the king can defend White's piece.
                if KING[wk] & bit(wx) == 0 {
                    capture = true;
                }
                continue;
            }
            if !self.attacked(t, wk, wx) {
                out.push(index(WHITE, wk, wx, t));
            }
        }
        capture
    }

    /// White's moves that stay in the table, and the promotions (KPK) as
    /// target squares.
    fn white_moves(&self, wk: usize, wx: usize, bk: usize, out: &mut Vec<usize>, promotions: &mut Vec<usize>) {
        out.clear();
        promotions.clear();
        let mut kt = KING[wk] & !KING[bk] & !bit(wx) & !bit(bk);
        while kt != 0 {
            let t = kt.trailing_zeros() as usize;
            kt &= kt - 1;
            out.push(index(BLACK, t, wx, bk));
        }
        let occupied = bit(wk) | bit(bk);
        match self.ending {
            Ending::Kpk => {
                let one = wx + 8;
                if occupied & bit(one) == 0 {
                    if one >= 56 {
                        promotions.push(one);
                    } else {
                        out.push(index(BLACK, wk, one, bk));
                        let two = wx + 16;
                        if wx / 8 == 1 && occupied & bit(two) == 0 {
                            out.push(index(BLACK, wk, two, bk));
                        }
                    }
                }
            }
            _ => {
                let mut st = slide(wx, occupied, self.dirs()) & !occupied;
                while st != 0 {
                    let t = st.trailing_zeros() as usize;
                    st &= st - 1;
                    out.push(index(BLACK, wk, t, bk));
                }
            }
        }
    }

    /// Positions with White to move from which a White move reaches the
    /// position (Black to move) `wk, wx, bk`.
    fn white_unmoves(&self, wk: usize, wx: usize, bk: usize, out: &mut Vec<usize>) {
        out.clear();
        let mut kf = KING[wk] & !bit(wx) & !bit(bk) & !KING[bk];
        while kf != 0 {
            let f = kf.trailing_zeros() as usize;
            kf &= kf - 1;
            if self.legal(WHITE, f, wx, bk) {
                out.push(index(WHITE, f, wx, bk));
            }
        }
        let occupied = bit(wk) | bit(bk);
        match self.ending {
            Ending::Kpk => {
                if wx >= 16 && occupied & bit(wx - 8) == 0 {
                    let f = wx - 8;
                    if self.legal(WHITE, wk, f, bk) {
                        out.push(index(WHITE, wk, f, bk));
                    }
                    if wx / 8 == 3 && occupied & bit(wx - 16) == 0 && self.legal(WHITE, wk, wx - 16, bk) {
                        out.push(index(WHITE, wk, wx - 16, bk));
                    }
                }
            }
            _ => {
                let mut sf = slide(wx, occupied, self.dirs()) & !occupied;
                while sf != 0 {
                    let f = sf.trailing_zeros() as usize;
                    sf &= sf - 1;
                    if self.legal(WHITE, wk, f, bk) {
                        out.push(index(WHITE, wk, f, bk));
                    }
                }
            }
        }
    }

    /// Positions with Black to move from which a Black king move reaches
    /// the position (White to move) `wk, wx, bk`.
    fn black_unmoves(&self, wk: usize, wx: usize, bk: usize, out: &mut Vec<usize>) {
        out.clear();
        let mut kf = KING[bk] & !KING[wk] & !bit(wk) & !bit(wx);
        while kf != 0 {
            let f = kf.trailing_zeros() as usize;
            kf &= kf - 1;
            if self.legal(BLACK, wk, wx, f) {
                out.push(index(BLACK, wk, wx, f));
            }
        }
    }
}

/// Retrograde analysis: mates first, then outward one ply at a time, so a
/// position is reached first by its shortest win, and a lost position is
/// settled by its longest defence.
fn build(ending: Ending) -> Table {
    let rules = Rules { ending };
    let mut values = vec![ILLEGAL; SIZE];
    // Black-to-move positions: moves not yet known to lose; u8::MAX when
    // Black has a way out (taking the piece).
    let mut remaining = vec![0u8; SIZE];
    let mut buckets: Vec<Vec<u32>> = vec![Vec::new(); usize::from(UNKNOWN)];
    let mut moves = Vec::with_capacity(32);
    let mut promotions = Vec::with_capacity(1);

    for i in 0..SIZE {
        let (stm, wk, wx, bk) = unindex(i);
        if !rules.legal(stm, wk, wx, bk) {
            continue;
        }
        values[i] = UNKNOWN;
        if stm == BLACK {
            let capture = rules.black_moves(wk, wx, bk, &mut moves);
            if capture {
                remaining[i] = u8::MAX;
            } else if moves.is_empty() {
                if rules.attacked(bk, wk, wx) {
                    values[i] = 0;
                    buckets[0].push(i as u32);
                } else {
                    values[i] = DRAW;
                }
            } else {
                remaining[i] = moves.len() as u8;
            }
        } else if ending == Ending::Kpk {
            rules.white_moves(wk, wx, bk, &mut moves, &mut promotions);
            // A promotion wins in one more ply than the queen (or rook)
            // ending it reaches, if that ending is won.
            let best = promotions
                .iter()
                .flat_map(|&to| [table(Ending::Kqk).get(BLACK, wk, to, bk), table(Ending::Krk).get(BLACK, wk, to, bk)])
                .filter(|&v| v < UNKNOWN)
                .min();
            if let Some(d) = best {
                buckets[usize::from(d) + 1].push(i as u32);
            }
        }
    }

    let mut preds = Vec::with_capacity(32);
    // A promotion win can be queued twice at one depth (from the promotion
    // and from a mate found backwards); expanding it twice would count a
    // Black escape as closed twice.
    let mut expanded = vec![false; SIZE];
    for depth in 0..buckets.len() {
        let mut k = 0;
        while k < buckets[depth].len() {
            let i = buckets[depth][k] as usize;
            k += 1;
            if values[i] == UNKNOWN {
                values[i] = depth as u8; // a promotion win, reached in order
            }
            if usize::from(values[i]) != depth || expanded[i] {
                continue; // settled sooner by another route, or done
            }
            expanded[i] = true;
            let (stm, wk, wx, bk) = unindex(i);
            let next = depth + 1;
            if next >= buckets.len() {
                continue;
            }
            if stm == BLACK {
                // Black is mated in `depth`: every White move into it wins.
                rules.white_unmoves(wk, wx, bk, &mut preds);
                for &q in &preds {
                    if values[q] == UNKNOWN {
                        values[q] = next as u8;
                        buckets[next].push(q as u32);
                    }
                }
            } else {
                // White wins in `depth`: Black loses once no move escapes.
                rules.black_unmoves(wk, wx, bk, &mut preds);
                for &q in &preds {
                    if values[q] != UNKNOWN || remaining[q] == u8::MAX {
                        continue;
                    }
                    remaining[q] -= 1;
                    if remaining[q] == 0 {
                        values[q] = next as u8;
                        buckets[next].push(q as u32);
                    }
                }
            }
        }
    }
    for v in &mut values {
        if *v == UNKNOWN {
            *v = DRAW;
        }
    }
    Table { ending, values }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn p(fen: &str) -> Probe {
        probe(fen).unwrap().unwrap_or_else(|| panic!("{fen} is not a table position"))
    }

    #[test]
    fn longest_mates_are_the_known_ones() {
        // King and queen mate in at most 10 moves, king and rook in 16.
        assert_eq!(table(Ending::Kqk).longest_win(), 19);
        assert_eq!(table(Ending::Krk).longest_win(), 31);
    }

    #[test]
    fn mates_stalemates_and_captures() {
        let mated = p("8/8/8/8/8/8/1Q6/k1K5 b - - 0 1");
        assert_eq!((mated.outcome, mated.plies), (Outcome::Loss, Some(0)));
        assert!(mated.moves.is_empty());

        let mate_in_one = p("6k1/8/6K1/8/8/8/8/Q7 w - - 0 1");
        assert_eq!((mate_in_one.outcome, mate_in_one.plies), (Outcome::Win, Some(1)));
        let mates: Vec<&str> = mate_in_one.best_moves().iter().map(|m| m.uci.as_str()).collect();
        assert_eq!(mates, ["a1a8", "a1g7"]);

        // The queen is loose: Black takes it.
        let loose = p("8/8/8/8/8/8/1Q6/k5K1 b - - 0 1");
        assert_eq!(loose.outcome, Outcome::Draw);
        assert_eq!(loose.best_moves()[0].uci, "a1b2");

        // The rook can be taken at once.
        assert_eq!(p("8/8/8/8/8/8/1R6/k5K1 b - - 0 1").outcome, Outcome::Draw);
    }

    #[test]
    fn king_and_pawn_textbook_verdicts() {
        // King on the sixth in front of its pawn wins, whoever moves.
        assert_eq!(p("4k3/8/4K3/4P3/8/8/8/8 w - - 0 1").outcome, Outcome::Win);
        assert_eq!(p("4k3/8/4K3/4P3/8/8/8/8 b - - 0 1").outcome, Outcome::Loss);
        // Pawn on the seventh, defending king in front: Black to move is
        // stalemated; White to move wins with 1.Kd6 Kf7 2.Kd7.
        assert_eq!(p("4k3/4P3/4K3/8/8/8/8/8 b - - 0 1").outcome, Outcome::Draw);
        let w = p("4k3/4P3/4K3/8/8/8/8/8 w - - 0 1");
        assert_eq!(w.outcome, Outcome::Win);
        let wins: Vec<&str> = w.moves.iter().filter(|m| m.outcome == Outcome::Win).map(|m| m.uci.as_str()).collect();
        assert_eq!(wins, ["e6d6", "e6f6"], "the two king moves win, the quicker first");
        // A loose pawn next to the defending king is lost.
        assert_eq!(p("8/8/8/8/8/8/3kP3/7K b - - 0 1").outcome, Outcome::Draw);
        // The rook pawn with the defending king in the corner is a draw.
        assert_eq!(p("k7/8/8/8/8/8/P7/K7 w - - 0 1").outcome, Outcome::Draw);
        // A pawn about to promote, far from the defending king.
        let promote = p("8/4P3/8/4K3/8/8/8/k7 w - - 0 1");
        assert_eq!(promote.outcome, Outcome::Win);
        assert!(promote.best_moves().iter().any(|m| m.uci == "e7e8q"));
    }

    #[test]
    fn black_with_the_extra_piece_is_mirrored() {
        let white = p("4k3/8/4K3/4P3/8/8/8/8 w - - 0 1");
        let black = p("8/8/8/8/4p3/4k3/8/4K3 b - - 0 1");
        assert_eq!((white.outcome, white.plies), (black.outcome, black.plies));
        let mirrored: Vec<String> = white
            .best_moves()
            .iter()
            .map(|m| {
                let b = m.uci.as_bytes();
                let rank = |c: u8| (b'1' + b'8' - c) as char;
                format!("{}{}{}{}", b[0] as char, rank(b[1]), b[2] as char, rank(b[3]))
            })
            .collect();
        let best: Vec<String> = black.best_moves().iter().map(|m| m.uci.clone()).collect();
        assert_eq!(best, mirrored);
        let mated = p("K1k5/1q6/8/8/8/8/8/8 w - - 0 1");
        assert_eq!((mated.outcome, mated.plies), (Outcome::Loss, Some(0)));
    }

    #[test]
    fn values_agree_with_the_moves() {
        // Every move's value is consistent with the position's: the best
        // move gives the position's result.
        for fen in [
            "8/8/8/4k3/8/8/8/4K2Q w - - 0 1",
            "8/8/8/4k3/8/8/8/R3K3 w - - 0 1",
            "8/8/3k4/8/8/8/8/K6R b - - 0 1",
            "8/8/8/8/8/2k5/4P3/4K3 w - - 0 1",
        ] {
            let pr = p(fen);
            let best = pr.best_moves()[0];
            assert_eq!(best.outcome, pr.outcome, "{fen}");
            assert_eq!(best.plies, pr.plies, "{fen}");
        }
    }

    #[test]
    fn a_pawn_push_that_lets_the_king_in_front_is_a_draw() {
        // 1.e7? Kf7 and the pawn falls; 1.Ke5 wins.
        let pr = p("8/6k1/4P3/5K2/8/8/8/8 w - - 0 1");
        assert_eq!(pr.outcome, Outcome::Win);
        let push = pr.moves.iter().find(|m| m.uci == "e6e7").unwrap();
        assert_eq!(push.outcome, Outcome::Draw);
        assert_eq!(p("8/4Pk2/8/5K2/8/8/8/8 w - - 0 1").outcome, Outcome::Draw);
        assert_eq!(p("8/4P1k1/8/5K2/8/8/8/8 b - - 0 1").outcome, Outcome::Draw);
    }

    /// The FEN of a table position, White having the extra piece.
    fn fen_at(ending: Ending, i: usize) -> String {
        let (stm, wk, wx, bk) = unindex(i);
        let piece = match ending {
            Ending::Kqk => 'Q',
            Ending::Krk => 'R',
            Ending::Kpk => 'P',
        };
        let mut rows = Vec::new();
        for rank in (0..8).rev() {
            let mut row = String::new();
            let mut empty = 0;
            for file in 0..8 {
                let sq = rank * 8 + file;
                let c = if sq == wk {
                    Some('K')
                } else if sq == wx {
                    Some(piece)
                } else if sq == bk {
                    Some('k')
                } else {
                    None
                };
                match c {
                    Some(c) => {
                        if empty > 0 {
                            row.push_str(&empty.to_string());
                            empty = 0;
                        }
                        row.push(c);
                    }
                    None => empty += 1,
                }
            }
            if empty > 0 {
                row.push_str(&empty.to_string());
            }
            rows.push(row);
        }
        format!("{} {} - - 0 1", rows.join("/"), if stm == WHITE { 'w' } else { 'b' })
    }

    #[test]
    fn every_value_is_the_minimax_of_its_moves() {
        // A spread of positions from each table, both sides to move: the
        // stored value equals the best of the values its moves reach.
        for ending in [Ending::Kqk, Ending::Krk, Ending::Kpk] {
            let t = table(ending);
            let mut checked = 0;
            for i in (0..SIZE).step_by(61) {
                if t.values[i] == ILLEGAL {
                    continue;
                }
                let fen = fen_at(ending, i);
                let pr = p(&fen);
                checked += 1;
                match pr.moves.first() {
                    None => assert!(matches!(pr.outcome, Outcome::Loss | Outcome::Draw), "{fen}"),
                    Some(best) => {
                        assert_eq!(best.outcome, pr.outcome, "{fen}");
                        assert_eq!(best.plies, pr.plies, "{fen}");
                    }
                }
            }
            assert!(checked > 2_000, "{ending:?}: only {checked} positions");
        }
    }

    #[test]
    fn other_material_is_not_covered() {
        assert!(probe("8/8/8/4k3/8/8/8/4K2N w - - 0 1").unwrap().is_none());
        assert!(probe(chess::fen_of(&Chess::default()).as_str()).unwrap().is_none());
    }
}
