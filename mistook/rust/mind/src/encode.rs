//! Maia-3's view of a position and of a move.
//!
//! The network reads 64 square tokens, a1 to h8, each with 12 planes: the side
//! to move's pawn, knight, bishop, rook, queen and king, then the opponent's.
//! When Black is to move the board is mirrored rank by rank, so the side to
//! move always plays up the board. A move is `from * 64 + to` in that frame;
//! a promotion is `4096 + from_file * 32 + to_file * 4 + piece`, with the
//! pieces in the order queen, rook, bishop, knight. Castling is the king's
//! two-square move.
//!
//! None of this is documented with the published files. It was established by
//! experiment on our fixture games (docs/coach-architecture.md, "The Mind"):
//! mirroring ranks explains Black's moves better than any other symmetry
//! (paired t = 3.15 on the 23M model), and the knight slot is the one that
//! rises in knight-fork promotions.

use shakmaty::{CastlingMode, Chess, Color, Move, Position, Role, uci::UciMove};

pub const SQUARES: usize = 64;
pub const PLANES: usize = 12;
/// Floats per position in the `tokens` input.
pub const TOKENS: usize = SQUARES * PLANES;
/// Length of the policy output.
pub const MOVES: usize = 4352;
const PROMOTIONS: usize = 4096;

fn mirror(turn: Color) -> usize {
    if turn == Color::Black { 56 } else { 0 }
}

fn plane(role: Role) -> usize {
    match role {
        Role::Pawn => 0,
        Role::Knight => 1,
        Role::Bishop => 2,
        Role::Rook => 3,
        Role::Queen => 4,
        Role::King => 5,
    }
}

/// Writes the position's tokens into `out` (length [`TOKENS`]).
pub fn tokens(pos: &Chess, out: &mut [f32]) {
    out.fill(0.0);
    let turn = pos.turn();
    let flip = mirror(turn);
    for (sq, piece) in pos.board() {
        let side = if piece.color == turn { 0 } else { 6 };
        out[(sq as usize ^ flip) * PLANES + side + plane(piece.role)] = 1.0;
    }
}

/// The policy index of a move by `turn`, or `None` for a move the network
/// has no slot for (drops, null moves, promotions off the last rank).
pub fn move_index(turn: Color, m: Move) -> Option<usize> {
    let UciMove::Normal { from, to, promotion } = m.to_uci(CastlingMode::Standard) else {
        return None;
    };
    let flip = mirror(turn);
    let (from, to) = (from as usize ^ flip, to as usize ^ flip);
    match promotion {
        None => Some(from * 64 + to),
        Some(role) => {
            let piece = match role {
                Role::Queen => 0,
                Role::Rook => 1,
                Role::Bishop => 2,
                Role::Knight => 3,
                Role::Pawn | Role::King => return None,
            };
            if !(48..56).contains(&from) || !(56..64).contains(&to) {
                return None;
            }
            Some(PROMOTIONS + (from - 48) * 32 + (to - 56) * 4 + piece)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use shakmaty::fen::Fen;

    fn pos(fen: &str) -> Chess {
        fen.parse::<Fen>().unwrap().into_position(CastlingMode::Standard).unwrap()
    }

    fn uci(p: &Chess, s: &str) -> Move {
        s.parse::<UciMove>().unwrap().to_move(p).unwrap()
    }

    #[test]
    fn the_side_to_move_is_always_first_and_playing_up() {
        let mut x = vec![0.0; TOKENS];
        let white = pos("rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1");
        tokens(&white, &mut x);
        assert_eq!(x[4 * PLANES + 5], 1.0, "own king on e1");
        assert_eq!(x[60 * PLANES + 6 + 5], 1.0, "their king on e8");
        let black = pos("rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR b KQkq - 0 1");
        tokens(&black, &mut x);
        assert_eq!(x[4 * PLANES + 5], 1.0, "Black's own king, mirrored to e1");
        assert_eq!(x[(28 ^ 56) * PLANES + 6], 1.0, "White's e4 pawn, mirrored to e5");
        assert_eq!(x.iter().sum::<f32>(), 32.0);
    }

    #[test]
    fn moves_map_to_their_slots() {
        let p = pos("rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1");
        assert_eq!(move_index(Color::White, uci(&p, "e2e4")), Some(12 * 64 + 28));
        let b = pos("rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR b KQkq - 0 1");
        // e7e5 for Black is e2e4 in the mirrored frame.
        assert_eq!(move_index(Color::Black, uci(&b, "e7e5")), Some(12 * 64 + 28));
        let c = pos("r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1");
        assert_eq!(move_index(Color::White, uci(&c, "e1g1")), Some(4 * 64 + 6), "castling is the king's move");
        let q = pos("8/4k1P1/8/8/8/8/8/1K6 w - - 0 1");
        assert_eq!(move_index(Color::White, uci(&q, "g7g8q")), Some(4096 + 6 * 32 + 6 * 4));
        assert_eq!(move_index(Color::White, uci(&q, "g7g8n")), Some(4096 + 6 * 32 + 6 * 4 + 3));
        let bq = pos("1k6/8/8/8/8/8/1p2K3/8 b - - 0 1");
        assert_eq!(move_index(Color::Black, uci(&bq, "b2b1r")), Some(4096 + 32 + 4 + 1));
    }

    #[test]
    fn every_legal_move_has_its_own_slot() {
        for fen in [
            "r3k2r/1P4P1/8/8/8/8/1p4p1/R3K2R w KQkq - 0 1",
            "r3k2r/1P4P1/8/8/8/8/1p4p1/R3K2R b KQkq - 0 1",
            "rnbqkb1r/pppp1ppp/5n2/4p3/2B1P3/5N2/PPPP1PPP/RNBQK2R b KQkq - 3 3",
        ] {
            let p = pos(fen);
            let mut seen: Vec<usize> = p.legal_moves().iter().map(|m| move_index(p.turn(), *m).unwrap()).collect();
            let n = seen.len();
            seen.sort_unstable();
            seen.dedup();
            assert_eq!(seen.len(), n, "{fen}");
            assert!(seen.iter().all(|&i| i < MOVES));
        }
    }
}
