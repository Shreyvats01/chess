//! Chess helpers over shakmaty: FEN/UCI parsing, compact packing for puzzle
//! packs, SAN lines, material and static exchange evaluation.

use shakmaty::{
    Bitboard, Board, CastlingMode, Chess, Color, EnPassantMode, FromSetup, Move, Position, Role,
    Square,
    fen::Fen,
    packed::{PackedSetup, PackedUciMove},
    san::SanPlus,
    uci::UciMove,
};

use crate::{Error, Result};

pub fn parse_fen(fen: &str) -> Result<Chess> {
    let parsed: Fen = fen.trim().parse().map_err(|e| Error::Position(format!("{fen}: {e}")))?;
    parsed
        .into_position(CastlingMode::Standard)
        .map_err(|e| Error::Position(format!("{fen}: {e}")))
}

pub fn fen_of(pos: &Chess) -> String {
    Fen::from_position(pos, EnPassantMode::Legal).to_string()
}

pub fn parse_uci(uci: &str) -> Result<UciMove> {
    uci.trim().parse::<UciMove>().map_err(|_| Error::Move(uci.to_string()))
}

/// The legal move `uci` in `pos`. Castling may be written king-two-squares
/// (e1g1) or king-takes-rook (e1h1).
pub fn legal_move(pos: &Chess, uci: &str) -> Result<Move> {
    parse_uci(uci)?.to_move(pos).map_err(|_| Error::Move(format!("{uci} in {}", fen_of(pos))))
}

/// UCI in standard notation (castling as e1g1).
pub fn uci_of(m: Move) -> String {
    m.to_uci(CastlingMode::Standard).to_string()
}

/// Plays `ucis` from `start`. Returns every position, `start` first, and the
/// moves played; fails on the first illegal move.
pub fn play_line(start: &Chess, ucis: &[String]) -> Result<(Vec<Chess>, Vec<Move>)> {
    let mut positions = Vec::with_capacity(ucis.len() + 1);
    let mut moves = Vec::with_capacity(ucis.len());
    positions.push(start.clone());
    for u in ucis {
        let pos = positions.last().expect("non-empty");
        let m = legal_move(pos, u)?;
        let next = pos.clone().play(m).map_err(|_| Error::Move(u.clone()))?;
        moves.push(m);
        positions.push(next);
    }
    Ok((positions, moves))
}

/// SAN of each move of `ucis` from `start` ("Nxe5", "Qh7#").
pub fn san_line(start: &Chess, ucis: &[String]) -> Result<Vec<String>> {
    let mut pos = start.clone();
    let mut out = Vec::with_capacity(ucis.len());
    for u in ucis {
        let m = legal_move(&pos, u)?;
        out.push(SanPlus::from_move_and_play_unchecked(&mut pos, m).to_string());
    }
    Ok(out)
}

/// Position packed with Lichess's stable binary encoding (≤ 24 bytes, plus
/// move counters when they are not the defaults).
pub fn pack_position(pos: &Chess) -> Result<Vec<u8>> {
    let setup = pos.to_setup(EnPassantMode::Legal);
    let packed = PackedSetup::pack_standard(&setup).map_err(|e| Error::Position(e.to_string()))?;
    Ok(packed.as_bytes().to_vec())
}

pub fn unpack_position(bytes: &[u8]) -> Result<Chess> {
    let packed = PackedSetup::try_from_bytes(bytes).map_err(|e| Error::Position(e.to_string()))?;
    let setup = packed.unpack_standard().map_err(|e| Error::Position(e.to_string()))?;
    Chess::from_setup(setup, CastlingMode::Standard).map_err(|e| Error::Position(e.to_string()))
}

/// Moves packed at two bytes each.
pub fn pack_moves(ucis: &[UciMove]) -> Vec<u8> {
    let mut out = Vec::with_capacity(ucis.len() * PackedUciMove::BYTES);
    for &m in ucis {
        out.extend_from_slice(&PackedUciMove::pack(m).to_bytes());
    }
    out
}

pub fn unpack_moves(bytes: &[u8]) -> Vec<String> {
    bytes
        .chunks_exact(PackedUciMove::BYTES)
        .map(|c| {
            let arr: [u8; PackedUciMove::BYTES] = c.try_into().expect("chunk size");
            PackedUciMove::from_bytes(arr).unpack().to_string()
        })
        .collect()
}

/// Material value in pawns; the king is large so exchanges never trade it.
pub const fn piece_value(role: Role) -> i32 {
    match role {
        Role::Pawn => 1,
        Role::Knight | Role::Bishop => 3,
        Role::Rook => 5,
        Role::Queen => 9,
        Role::King => 100,
    }
}

/// Material of `color` in pawns (kings excluded).
pub fn material(board: &Board, color: Color) -> i32 {
    let mine = board.by_color(color);
    [Role::Pawn, Role::Knight, Role::Bishop, Role::Rook, Role::Queen]
        .into_iter()
        .map(|r| (board.by_role(r) & mine).count() as i32 * piece_value(r))
        .sum()
}

/// `color`'s material minus the opponent's.
pub fn material_diff(board: &Board, color: Color) -> i32 {
    material(board, color) - material(board, color.other())
}

fn least_valuable(board: &Board, attackers: Bitboard) -> Option<Square> {
    attackers.into_iter().min_by_key(|&sq| board.role_at(sq).map_or(1000, piece_value))
}

/// Static exchange evaluation: what `side` gains by capturing on `target`
/// (first with `from`, or the least valuable attacker) and then exchanging
/// optimally. 0 when it cannot capture. X-rays are included; pins after the
/// first capture are ignored. Mirrors `see()` in review_core's tactics.dart.
pub fn see(board: &Board, target: Square, side: Color, from: Option<Square>) -> i32 {
    let Some(victim) = board.piece_at(target) else { return 0 };
    if victim.color == side {
        return 0;
    }
    let mut occupied = board.occupied();
    let attackers = |occ: Bitboard, c: Color| board.attacks_to(target, c, occ) & occ;
    let Some(first) = from.or_else(|| least_valuable(board, attackers(occupied, side))) else {
        return 0;
    };
    let mut gain = [0i32; 40];
    let mut d = 0;
    gain[0] = piece_value(victim.role);
    let mut attacker_sq = first;
    let mut attacker_value = board.role_at(attacker_sq).map_or(0, piece_value);
    let mut stm = side;
    while d < 38 {
        d += 1;
        gain[d] = attacker_value - gain[d - 1];
        occupied.discard(attacker_sq);
        stm = stm.other();
        let Some(next) = least_valuable(board, attackers(occupied, stm)) else { break };
        attacker_sq = next;
        attacker_value = board.role_at(next).map_or(0, piece_value);
    }
    while d > 1 {
        d -= 1;
        gain[d - 1] = -(-gain[d - 1]).max(gain[d]);
    }
    gain[0]
}

/// True when `square`'s occupant has no defender of its own colour.
pub fn undefended(board: &Board, square: Square) -> bool {
    match board.piece_at(square) {
        Some(p) => (board.attacks_to(square, p.color, board.occupied()) & board.by_color(p.color)).is_empty(),
        None => false,
    }
}

/// Rank counted from `color`'s side (0 = its back rank).
pub fn relative_rank(square: Square, color: Color) -> u32 {
    let r = u32::from(square.rank());
    if color == Color::White { r } else { 7 - r }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn packs_and_unpacks_positions_and_moves() {
        let fens = [
            "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1",
            "r1bqkb1r/pppp1ppp/2n2n2/4p2Q/2B1P3/8/PPPP1PPP/RNB1K1NR w KQkq - 4 4",
            "8/8/8/3pP3/8/8/8/k6K w - d6 0 50",
            "6k1/5ppp/8/8/8/8/5PPP/3R2K1 w - - 12 40",
        ];
        for fen in fens {
            let pos = parse_fen(fen).unwrap();
            let bytes = pack_position(&pos).unwrap();
            assert!(bytes.len() <= 32, "{fen}: {} bytes", bytes.len());
            assert_eq!(fen_of(&unpack_position(&bytes).unwrap()), fen_of(&pos));
        }
        let ucis: Vec<UciMove> = ["e2e4", "e7e8q", "e1g1"].iter().map(|u| parse_uci(u).unwrap()).collect();
        assert_eq!(unpack_moves(&pack_moves(&ucis)), vec!["e2e4", "e7e8q", "e1g1"]);
    }

    #[test]
    fn plays_lines_and_writes_san() {
        let start = Chess::default();
        let line: Vec<String> = ["e2e4", "e7e5", "d1h5", "b8c6", "f1c4", "g8f6", "h5f7"]
            .iter()
            .map(|s| s.to_string())
            .collect();
        let (positions, _) = play_line(&start, &line).unwrap();
        assert!(positions.last().unwrap().is_checkmate());
        let san = san_line(&start, &line).unwrap();
        assert_eq!(san.last().unwrap(), "Qxf7#");
        assert!(play_line(&start, &["e2e5".to_string()]).is_err());
    }

    #[test]
    fn castling_accepts_both_notations() {
        let pos = parse_fen("r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1").unwrap();
        let a = legal_move(&pos, "e1g1").unwrap();
        let b = legal_move(&pos, "e1h1").unwrap();
        assert_eq!(a, b);
        assert_eq!(uci_of(a), "e1g1");
    }

    #[test]
    fn see_matches_simple_exchanges() {
        // Rook takes a pawn defended by a pawn: loses the exchange.
        let pos = parse_fen("4k3/8/2p5/3p4/8/8/8/3RK3 w - - 0 1").unwrap();
        assert_eq!(see(pos.board(), Square::D5, Color::White, None), 1 - 5);
        // Undefended knight: wins three.
        let pos = parse_fen("4k3/8/8/3n4/8/8/8/3RK3 w - - 0 1").unwrap();
        assert_eq!(see(pos.board(), Square::D5, Color::White, None), 3);
        assert!(undefended(pos.board(), Square::D5));
        assert_eq!(material_diff(pos.board(), Color::White), 2);
    }
}
