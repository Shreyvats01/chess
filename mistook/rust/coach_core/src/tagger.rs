//! Tactical themes of a line, in Lichess's theme keys.
//!
//! Input: a position with the solver to move and the line that follows
//! (solver, opponent, solver, …). Used to tag mistakes in the player's own
//! games (the best line they missed, the punishing line they allowed) so they
//! count as evidence for the right skills, and checked against Lichess's own
//! tags by `coach-tools eval-tagger`.
//!
//! Written from Lichess's published theme definitions. Each detector asks
//! for the idea *and* its pay-off in the line (a capture, check or mate that
//! follows), which keeps false positives down.

use shakmaty::{Bitboard, Board, Chess, Color, Move, Position, Role, Square, attacks, uci::UciMove};

use crate::{
    Result,
    chess::{self, material_diff, piece_value, relative_rank, see, undefended},
    lichess::LichessPuzzle,
};

/// A line with every position along it: `pos[i]` is before `moves[i]`.
struct Line<'a> {
    us: Color,
    pos: Vec<Chess>,
    moves: Vec<Move>,
    previous: Option<(&'a Chess, Move)>,
}

impl Line<'_> {
    fn them(&self) -> Color {
        self.us.other()
    }

    fn solver(&self) -> impl Iterator<Item = usize> + '_ {
        (0..self.moves.len()).step_by(2)
    }

    fn after(&self, i: usize) -> &Chess {
        &self.pos[i + 1]
    }

    fn last(&self) -> &Chess {
        self.pos.last().expect("start position")
    }

    fn solver_moves(&self) -> usize {
        self.moves.len().div_ceil(2)
    }

    fn ends_in_mate(&self) -> bool {
        self.last().is_checkmate()
    }

    /// Solver moves after `i` that capture on `sq`.
    fn later_capture_on(&self, i: usize, sq: Square) -> bool {
        self.solver().filter(|&j| j > i).any(|j| self.moves[j].is_capture() && self.moves[j].to() == sq)
    }
}

fn value(role: Role) -> i32 {
    piece_value(role)
}

fn is_slider(role: Role) -> bool {
    matches!(role, Role::Bishop | Role::Rook | Role::Queen)
}

/// What `side` can win by capturing on `sq` (0 if nothing).
fn threat(board: &Board, sq: Square, side: Color) -> i32 {
    see(board, sq, side, None).max(0)
}

/// The first piece beyond `q` on the line from the slider on `s` through
/// `q`, if the slider would attack it with `q` removed.
fn beyond(board: &Board, s: Square, q: Square) -> Option<Square> {
    let piece = board.piece_at(s)?;
    let occ = board.occupied();
    let with = attacks::attacks(s, piece, occ);
    if !with.contains(q) {
        return None;
    }
    let without = attacks::attacks(s, piece, occ.without(q));
    let newly = (without & !with) & attacks::ray(s, q) & occ;
    newly.into_iter().min_by_key(|&sq| s.distance(sq))
}

/// Opponent pieces pinned by `us`: (pinned square, slider, square behind).
/// A pin to the king, or to a piece worth more than the pinned one.
fn pins(board: &Board, us: Color) -> Vec<(Square, Square, Square)> {
    let them = us.other();
    let mut out = Vec::new();
    for s in board.by_color(us) & board.sliders() {
        let piece = board.piece_at(s).expect("slider");
        for q in attacks::attacks(s, piece, board.occupied()) & board.by_color(them) & !board.kings() {
            let Some(r) = beyond(board, s, q) else { continue };
            let (Some(qr), Some(rp)) = (board.role_at(q), board.piece_at(r)) else { continue };
            if rp.color == them && (rp.role == Role::King || value(rp.role) > value(qr)) {
                out.push((q, s, r));
            }
        }
    }
    out
}

// ------------------------------------------------------------ motifs ----

fn fork(l: &Line<'_>) -> bool {
    let them = l.them();
    l.solver().any(|i| {
        let m = l.moves[i];
        if m.role() == Role::King || i + 1 >= l.moves.len() {
            return false;
        }
        let b = l.after(i).board();
        let t = m.to();
        if see(b, t, them, None) > 0 {
            return false;
        }
        let targets: Vec<Square> = (b.attacks_from(t) & b.by_color(them))
            .into_iter()
            .filter(|&sq| match b.role_at(sq) {
                Some(Role::King) => true,
                Some(Role::Pawn) | None => false,
                Some(r) => value(r) > value(m.role()) || undefended(b, sq),
            })
            .collect();
        if targets.len() < 2 {
            return false;
        }
        let pays = l.moves.get(i + 2).is_some_and(|n| n.is_capture() && targets.contains(&n.to()));
        let mates = targets.iter().any(|&sq| b.role_at(sq) == Some(Role::King)) && l.ends_in_mate();
        pays || mates
    })
}

fn pin(l: &Line<'_>) -> bool {
    l.solver().any(|i| {
        let p = l.after(i);
        let b = p.board();
        let moved_to = l.moves[i].to();
        pins(b, l.us).into_iter().any(|(q, s, r)| {
            let absolute = b.role_at(r) == Some(Role::King);
            // The pinned piece cannot get away from an attack and is taken.
            // A pawn seldom could: taking it with something behind it is
            // no pin.
            let escape = b.role_at(q) != Some(Role::Pawn)
                && threat(b, q, l.us) > 0
                && l.solver().filter(|&j| j > i).any(|j| {
                    l.moves[j].is_capture() && l.moves[j].to() == q && l.pos[j].board().role_at(q) == b.role_at(q)
                });
            // The pinned piece cannot take the piece that just moved, which
            // is not the one that pins it: along the line it may move.
            let attack = absolute
                && moved_to != s
                && b.attacks_from(q).contains(moved_to)
                && b.role_at(moved_to)
                    .is_some_and(|mr| value(mr) > value(b.role_at(q).unwrap_or(Role::King)) || undefended(b, moved_to))
                && i + 1 < l.moves.len();
            escape || attack
        })
    })
}

fn skewer(l: &Line<'_>) -> bool {
    let them = l.them();
    l.solver().any(|i| {
        let m = l.moves[i];
        if !is_slider(m.role()) {
            return false;
        }
        let Some(next) = l.moves.get(i + 2) else { return false };
        let b = l.after(i).board();
        let s = m.to();
        (b.attacks_from(s) & b.by_color(them)).into_iter().any(|q| {
            let Some(qr) = b.role_at(q) else { return false };
            if qr != Role::King && value(qr) < 5 {
                return false;
            }
            let Some(r) = beyond(b, s, q) else { return false };
            let Some(rp) = b.piece_at(r) else { return false };
            rp.color == them
                && rp.role != Role::Pawn
                && (qr == Role::King || value(rp.role) < value(qr))
                && next.is_capture()
                && next.to() == r
                && next.from() == Some(s)
        })
    })
}

/// (discovered attack, discovered check)
fn discovered(l: &Line<'_>) -> (bool, bool) {
    let them = l.them();
    let mut attack = false;
    let mut check = false;
    for i in l.solver() {
        let m = l.moves[i];
        let Some(f) = m.from() else { continue };
        if m.is_castle() {
            continue;
        }
        let b0 = l.pos[i].board();
        let b1 = l.after(i).board();
        for s in b1.by_color(l.us) & b1.sliders() {
            if s == m.to() {
                continue;
            }
            for t in b1.attacks_from(s) & b1.by_color(them) {
                if !attacks::between(s, t).contains(f) || b0.attacks_from(s).contains(t) {
                    continue;
                }
                if b1.role_at(t) == Some(Role::King) {
                    check = true;
                    if i + 1 < l.moves.len() {
                        attack = true;
                    }
                } else if b1.role_at(t) != Some(Role::Pawn) && l.later_capture_on(i, t) {
                    attack = true;
                }
            }
        }
    }
    (attack, check)
}

fn double_check(l: &Line<'_>) -> bool {
    l.solver().any(|i| l.after(i).checkers().count() >= 2)
}

fn hanging_piece(l: &Line<'_>) -> bool {
    let Some(&m) = l.moves.first() else { return false };
    let Some(victim) = m.capture() else { return false };
    if victim == Role::Pawn || l.solver_moves() > 2 {
        return false;
    }
    if let Some((_, prev)) = &l.previous
        && prev.is_capture()
        && prev.to() == m.to()
    {
        return false; // a recapture: a trade, not a free piece
    }
    see(l.pos[0].board(), m.to(), l.us, m.from()) >= value(victim)
}

fn trapped_piece(l: &Line<'_>) -> bool {
    let them = l.them();
    l.solver().any(|i| {
        let Some(p) = l.pos.get(i + 1).filter(|_| i + 1 < l.moves.len()) else { return false };
        if p.is_check() {
            return false;
        }
        let b = p.board();
        let before = l.pos[i].board();
        (b.by_color(them) & !b.pawns() & !b.kings()).into_iter().any(|sq| {
            let role = b.role_at(sq).expect("piece");
            if threat(b, sq, l.us) == 0 {
                return false;
            }
            if before.role_at(sq) == Some(role) && before.color_at(sq) == Some(them) && threat(before, sq, l.us) > 0 {
                return false; // already attacked: hanging, not trapped
            }
            let legal = p.legal_moves();
            let own: Vec<&Move> = legal.iter().filter(|mv| mv.from() == Some(sq)).collect();
            let pseudo = b.attacks_from(sq) & !b.by_color(them);
            if own.is_empty() && !pseudo.is_empty() {
                return false; // pinned, not trapped
            }
            let escapes = own.iter().any(|mv| {
                let mut after = p.clone();
                after.play_unchecked(**mv);
                let lost = see(after.board(), mv.to(), l.us, None).max(0);
                lost - mv.capture().map_or(0, value) <= 0
            });
            !escapes && l.solver().filter(|&j| j > i).any(|j| l.moves[j].capture() == Some(role))
        })
    })
}

fn sacrifice(l: &Line<'_>) -> bool {
    let d0 = material_diff(l.pos[0].board(), l.us);
    let mut promoted = false;
    for (k, m) in l.moves.iter().enumerate() {
        if k % 2 == 0 && m.is_promotion() {
            promoted = true;
        }
        if k % 2 == 1 && !promoted && material_diff(l.pos[k + 1].board(), l.us) <= d0 - 2 {
            return true;
        }
    }
    false
}

/// A solver move that neither checks, captures, promotes nor creates a
/// direct threat, before the end of the line.
fn quiet_move(l: &Line<'_>) -> bool {
    let them = l.them();
    let last = l.moves.len().saturating_sub(1);
    l.solver().filter(|&i| i < last).any(|i| {
        let m = l.moves[i];
        if m.is_capture() || m.is_promotion() || m.role() == Role::King || l.pos[i].is_check() || l.after(i).is_check()
        {
            return false;
        }
        let b0 = l.pos[i].board();
        let b1 = l.after(i).board();
        // Nor does it attack anything, or push a pawn far.
        if (b1.attacks_from(m.to()) & b1.by_color(them)).any()
            || (m.role() == Role::Pawn && relative_rank(m.to(), l.us) >= 5)
        {
            return false;
        }
        let new_threat = (b1.by_color(them) & !b1.kings())
            .into_iter()
            .any(|sq| threat(b1, sq, l.us) > 0 && threat(b0, sq, l.us) == 0);
        !new_threat
    })
}

fn capturing_defender(l: &Line<'_>) -> bool {
    let them = l.them();
    l.solver().any(|i| {
        let m = l.moves[i];
        let (Some(_), Some(next)) = (m.capture(), l.moves.get(i + 2)) else { return false };
        if !next.is_capture() {
            return false;
        }
        let b0 = l.pos[i].board();
        let d = m.to();
        let x = next.to();
        if x == d || b0.color_at(x) != Some(them) || b0.role_at(x) == Some(Role::Pawn) {
            return false;
        }
        let still_there = l.pos[i + 2].board().role_at(x) == b0.role_at(x);
        let defended_by_d = b0.attacks_from(d).contains(x);
        let attacked = !(b0.attacks_to(x, l.us, b0.occupied()) & b0.by_color(l.us)).is_empty();
        still_there && defended_by_d && attacked
    })
}

fn attacking_f2f7(l: &Line<'_>) -> bool {
    let target = if l.us == Color::White { Square::F7 } else { Square::F2 };
    l.solver().take(2).any(|i| {
        let m = l.moves[i];
        let b = l.pos[i].board();
        m.to() == target
            && m.capture() == Some(Role::Pawn)
            && b.king_of(l.them())
                .is_some_and(|k| relative_rank(k, l.them()) == 0 && (3..=6).contains(&u32::from(k.file())))
    })
}

fn attraction(l: &Line<'_>) -> bool {
    l.solver().any(|i| {
        let (Some(reply), Some(_)) = (l.moves.get(i + 1), l.moves.get(i + 2)) else { return false };
        let t = l.moves[i].to();
        if !reply.is_capture() || reply.to() != t || !matches!(reply.role(), Role::King | Role::Queen | Role::Rook) {
            return false;
        }
        let p = &l.pos[i + 3];
        if reply.role() == Role::King {
            p.is_check()
        } else {
            let b = p.board();
            b.role_at(t) == Some(reply.role())
                && !(b.attacks_to(t, l.us, b.occupied()) & b.by_color(l.us)).is_empty()
                && l.later_capture_on(i + 2, t)
        }
    })
}

fn deflection(l: &Line<'_>) -> bool {
    l.solver().any(|i| {
        let m = l.moves[i];
        let (Some(reply), Some(next)) = (l.moves.get(i + 1), l.moves.get(i + 2)) else { return false };
        if !(m.is_capture() || l.after(i).is_check()) || reply.role() == Role::King {
            return false;
        }
        let Some(from) = reply.from() else { return false };
        let x = next.to();
        if x == m.to() || x == reply.to() {
            return false;
        }
        let before = l.after(i).board();
        let after = l.pos[i + 2].board();
        let pays = next.is_capture() || l.pos[i + 3].is_checkmate();
        pays && before.attacks_from(from).contains(x) && !after.attacks_from(reply.to()).contains(x)
    })
}

fn interference(l: &Line<'_>) -> bool {
    let them = l.them();
    l.solver().any(|i| {
        let m = l.moves[i];
        let Some(next) = l.moves.get(i + 2) else { return false };
        if !next.is_capture() {
            return false;
        }
        let b0 = l.pos[i].board();
        let b1 = l.after(i).board();
        let t = m.to();
        let x = next.to();
        (b0.by_color(them) & b0.sliders()).into_iter().any(|s| {
            s != t
                && b0.color_at(x) == Some(them)
                && attacks::between(s, x).contains(t)
                && b0.attacks_from(s).contains(x)
                && !b1.attacks_from(s).contains(x)
        })
    })
}

fn clearance(l: &Line<'_>) -> bool {
    l.solver().any(|i| {
        let m = l.moves[i];
        let (Some(f), Some(next)) = (m.from(), l.moves.get(i + 2)) else { return false };
        if m.is_castle() || next.from() == Some(m.to()) {
            return false;
        }
        let Some(nf) = next.from() else { return false };
        // Through the vacated square to an empty one (taking a piece on the
        // opened line is a discovered attack instead), or onto it.
        let through = is_slider(next.role())
            && attacks::between(nf, next.to()).contains(f)
            && l.after(i).board().piece_at(next.to()).is_none();
        let onto = next.to() == f;
        let pays = l.pos[i + 3].is_check() || (onto && next.is_capture());
        (through || onto) && pays
    })
}

fn intermezzo(l: &Line<'_>) -> bool {
    let Some((_, prev)) = &l.previous else { return false };
    if !prev.is_capture() || l.moves.len() < 3 {
        return false;
    }
    let c = prev.to();
    let first = l.moves[0];
    let could_recapture = l.pos[0].legal_moves().iter().any(|m| m.to() == c && m.is_capture());
    let forcing = l.after(0).is_check() || {
        let b0 = l.pos[0].board();
        let b1 = l.after(0).board();
        (b1.by_color(l.them())).into_iter().any(|sq| threat(b1, sq, l.us) > threat(b0, sq, l.us).max(2))
    };
    could_recapture && first.to() != c && forcing && l.later_capture_on(0, c)
}

fn x_ray(l: &Line<'_>) -> bool {
    l.solver().any(|i| {
        let (Some(a), Some(b), Some(c)) = (l.moves.get(i), l.moves.get(i + 1), l.moves.get(i + 2)) else {
            return false;
        };
        let t = a.to();
        let (Some(r), Some(s)) = (b.from(), c.from()) else { return false };
        a.is_capture()
            && b.is_capture()
            && c.is_capture()
            && b.to() == t
            && c.to() == t
            && is_slider(c.role())
            && attacks::between(s, t).contains(r)
    })
}

fn checks(l: &Line<'_>) -> usize {
    l.solver().filter(|&i| l.after(i).is_check()).count()
}

fn non_pawn_material(b: &Board) -> i32 {
    [Role::Knight, Role::Bishop, Role::Rook, Role::Queen]
        .into_iter()
        .map(|r| b.by_role(r).count() as i32 * value(r))
        .sum()
}

pub fn is_endgame(b: &Board) -> bool {
    non_pawn_material(b) <= 13
}

/// Attacks on a king, as Lichess tells them apart. A side attack is a
/// castled king in a full middlegame, with the solver's checks and captures
/// landing around its corner. An exposed king has no pawn in front of it or
/// beside it, and is chased.
fn king_attack(l: &Line<'_>, tags: &mut Vec<&'static str>) {
    let b = l.pos[0].board();
    let them = l.them();
    let Some(k) = b.king_of(them) else { return };
    let checks_at = |i: usize| l.after(i).is_check();
    let rank = relative_rank(k, them);

    let middle: Vec<usize> = l.solver().skip(1).collect();
    let chased = middle.split_last().is_some_and(|(_, between)| between.iter().any(|&i| checks_at(i)));
    if rank <= 2 && chased {
        let forward = if them == Color::White { 8 } else { -8 };
        let bare = [-1, 1, forward - 1, forward, forward + 1]
            .into_iter()
            .filter_map(|d| k.offset(d).filter(|sq| sq.file().distance(k.file()) <= 1))
            .all(|sq| b.piece_at(sq) != Some(them.pawn()));
        if bare {
            tags.push("exposedKing");
        }
    }

    if rank != 0 {
        return;
    }
    let back = u32::from(k.rank()) * 8;
    let (tag, corner, pieces) = match u32::from(k.file()) {
        6 | 7 => ("kingsideAttack", back + 7, 20),
        0..=2 => ("queensideAttack", back, 18),
        _ => return,
    };
    if b.occupied().count() < pieces || checks(l) == 0 {
        return;
    }
    let corner = Square::new(corner);
    let score: i32 = l
        .solver()
        .map(|i| {
            let m = l.moves[i];
            let far = corner.distance(m.to());
            i32::from(checks_at(i)) + if m.is_capture() && far <= 3 { 1 } else { -i32::from(far >= 5) }
        })
        .sum();
    if score >= 2 {
        tags.push(tag);
    }
}

fn neighbours(k: Square) -> Bitboard {
    attacks::king_attacks(k)
}

fn mate_patterns(l: &Line<'_>, tags: &mut Vec<&'static str>) {
    let p = l.last();
    let b = p.board();
    let them = l.them();
    let Some(k) = b.king_of(them) else { return };
    let checkers = p.checkers();
    let Some(c) = checkers.first() else { return };
    let Some(cr) = b.role_at(c) else { return };
    let own = b.by_color(them);
    let around = neighbours(k);
    let kf = u32::from(k.file());
    let kr = relative_rank(k, them);
    let defended_by =
        |sq: Square, role: Role| (b.attacks_to(sq, l.us, b.occupied()) & b.by_color(l.us) & b.by_role(role)).any();

    if cr == Role::Knight && (around & !own).is_empty() {
        tags.push("smotheredMate");
    }

    if kr == 0 && matches!(cr, Role::Rook | Role::Queen) && c.rank() == k.rank() {
        let dir = if them == Color::White { 8 } else { -8 };
        let front: Vec<Square> = [-1, 0, 1]
            .into_iter()
            .filter_map(|df| k.offset(dir + df).filter(|sq| sq.file().distance(k.file()) <= 1))
            .collect();
        // Its own pieces shut it in on every side. With one of the squares
        // merely covered by us, it is another kind of mate.
        if front.iter().all(|&sq| own.contains(sq)) {
            tags.push("backRankMate");
        }
    }

    let edge_file = kf == 0 || kf == 7;
    if edge_file && matches!(cr, Role::Rook | Role::Queen) && c.file() == k.file() {
        let inward = if kf == 0 { 1 } else { -1 };
        let beside = k.offset(inward);
        let knight_helps =
            (b.by_color(l.us) & b.knights()).into_iter().any(|n| (attacks::knight_attacks(n) & around).any());
        if beside.is_some_and(|sq| own.contains(sq)) && knight_helps {
            tags.push("anastasiaMate");
        }
    }

    let corner = matches!(k, Square::A1 | Square::H1 | Square::A8 | Square::H8);
    if cr == Role::Rook
        && c.distance(k) == 1
        && (c.file() == k.file() || c.rank() == k.rank())
        && defended_by(c, Role::Knight)
    {
        if corner {
            tags.push("arabianMate");
        } else {
            let knight_defended_by_pawn = (b.by_color(l.us) & b.knights())
                .into_iter()
                .any(|n| attacks::knight_attacks(n).contains(c) && defended_by(n, Role::Pawn));
            if knight_defended_by_pawn {
                tags.push("hookMate");
            }
        }
    }

    if cr == Role::Bishop {
        let diag = |a: Square, z: Square| {
            let df = i32::from(z.file() as u8) - i32::from(a.file() as u8);
            let dr = i32::from(z.rank() as u8) - i32::from(a.rank() as u8);
            df.signum() == dr.signum()
        };
        let check_diag = diag(c, k);
        for other in b.by_color(l.us) & b.bishops() {
            if other == c {
                continue;
            }
            let covered = b.attacks_from(other) & around & !own;
            if let Some(sq) = covered.first() {
                if diag(other, sq) == check_diag {
                    tags.push("doubleBishopMate");
                } else {
                    tags.push("bodenMate");
                }
                break;
            }
        }
    }

    if cr == Role::Queen && c.distance(k) == 1 && c.file() != k.file() && c.rank() != k.rank() {
        let dx = i32::from(c.file() as u8) - i32::from(k.file() as u8);
        let dy = i32::from(c.rank() as u8) - i32::from(k.rank() as u8);
        let behind = [k.offset(-dx), k.offset(-8 * dy)];
        let file_ok = |o: Option<Square>, along_file: bool| {
            o.is_some_and(|sq| if along_file { sq.rank() == k.rank() } else { sq.file() == k.file() })
        };
        if file_ok(behind[0], true) && file_ok(behind[1], false) && behind.iter().flatten().all(|&sq| own.contains(sq))
        {
            tags.push("dovetailMate");
        }
    }
}

fn endgame_kind(b: &Board) -> Option<&'static str> {
    let has = |r: Role| b.by_role(r).any();
    let (n, bi, r, q) = (has(Role::Knight), has(Role::Bishop), has(Role::Rook), has(Role::Queen));
    match (n, bi, r, q) {
        (false, false, false, false) => Some("pawnEndgame"),
        (false, false, true, false) => Some("rookEndgame"),
        (false, true, false, false) => Some("bishopEndgame"),
        (true, false, false, false) => Some("knightEndgame"),
        (false, false, false, true) => Some("queenEndgame"),
        // With a queen each, it is not played like one.
        (false, false, true, true) if b.queens().count() == 1 => Some("queenRookEndgame"),
        _ => None,
    }
}

// --------------------------------------------------------------- api ----

fn tag_line(l: &Line<'_>) -> Vec<&'static str> {
    let mut tags = Vec::new();
    if l.moves.is_empty() {
        return tags;
    }
    if l.ends_in_mate() {
        tags.push("mate");
        tags.push(match l.solver_moves() {
            1 => "mateIn1",
            2 => "mateIn2",
            3 => "mateIn3",
            4 => "mateIn4",
            _ => "mateIn5",
        });
        mate_patterns(l, &mut tags);
    }
    let (disc_attack, disc_check) = discovered(l);
    let checks: [(&'static str, bool); 18] = [
        ("fork", fork(l)),
        ("pin", pin(l)),
        ("skewer", skewer(l)),
        ("discoveredAttack", disc_attack),
        ("discoveredCheck", disc_check),
        ("doubleCheck", double_check(l)),
        ("xRayAttack", x_ray(l)),
        ("hangingPiece", hanging_piece(l)),
        ("trappedPiece", trapped_piece(l)),
        ("sacrifice", sacrifice(l)),
        ("deflection", deflection(l)),
        ("attraction", attraction(l)),
        ("interference", interference(l)),
        ("clearance", clearance(l)),
        ("capturingDefender", capturing_defender(l)),
        ("intermezzo", intermezzo(l)),
        ("quietMove", quiet_move(l)),
        ("attackingF2F7", attacking_f2f7(l)),
    ];
    tags.extend(checks.into_iter().filter(|(_, on)| *on).map(|(t, _)| t));
    king_attack(l, &mut tags);
    for i in l.solver() {
        let m = l.moves[i];
        if let Some(r) = m.promotion() {
            tags.push("promotion");
            if r != Role::Queen {
                tags.push("underPromotion");
            }
        } else if m.role() == Role::Pawn && relative_rank(m.to(), l.us) >= 6 {
            tags.push("advancedPawn");
        }
        if m.is_en_passant() {
            tags.push("enPassant");
        }
        if m.is_castle() {
            tags.push("castling");
        }
    }
    if let Some(kind) = endgame_kind(l.pos[0].board()) {
        tags.push(kind);
    }
    tags.push(match l.solver_moves() {
        1 => "oneMove",
        2 => "short",
        3 => "long",
        _ => "veryLong",
    });
    let mut seen = std::collections::HashSet::new();
    tags.retain(|t| seen.insert(*t));
    tags
}

fn line_from_moves<'a>(start: &Chess, moves: &[Move], previous: Option<(&'a Chess, Move)>) -> Result<Line<'a>> {
    let mut pos = Vec::with_capacity(moves.len() + 1);
    pos.push(start.clone());
    let mut cur = start.clone();
    for &m in moves {
        if !cur.is_legal(m) {
            return Err(crate::Error::Move(format!("{} in {}", chess::uci_of(m), chess::fen_of(&cur))));
        }
        cur.play_unchecked(m);
        pos.push(cur.clone());
    }
    Ok(Line { us: start.turn(), pos, moves: moves.to_vec(), previous })
}

/// Themes of `line` (UCI, solver first) from `start`, where the solver is
/// to move. `previous` is the move that led to `start` and the position
/// before it, when known.
pub fn tag(start: &Chess, line: &[String], previous: Option<(&Chess, &str)>) -> Result<Vec<&'static str>> {
    let mut moves = Vec::with_capacity(line.len());
    let mut cur = start.clone();
    for uci in line {
        let m = chess::legal_move(&cur, uci)?;
        cur.play_unchecked(m);
        moves.push(m);
    }
    let prev = match previous {
        Some((before, uci)) => Some((before, chess::legal_move(before, uci)?)),
        None => None,
    };
    Ok(tag_line(&line_from_moves(start, &moves, prev)?))
}

/// Themes of a Lichess puzzle, worked out from its moves alone.
pub fn tag_puzzle(p: &LichessPuzzle) -> Result<Vec<&'static str>> {
    let to_move = |pos: &Chess, u: &UciMove| u.to_move(pos).map_err(|_| crate::Error::Move(u.to_string()));
    let setup = to_move(&p.start, &p.moves[0])?;
    let mut start = p.start.clone();
    start.play_unchecked(setup);
    let mut cur = start.clone();
    let mut moves = Vec::with_capacity(p.moves.len() - 1);
    for u in &p.moves[1..] {
        let m = to_move(&cur, u)?;
        cur.play_unchecked(m);
        moves.push(m);
    }
    Ok(tag_line(&line_from_moves(&start, &moves, Some((&p.start, setup)))?))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tags(fen: &str, line: &str) -> Vec<&'static str> {
        let start = chess::parse_fen(fen).unwrap();
        let line: Vec<String> = line.split_whitespace().map(String::from).collect();
        tag(&start, &line, None).unwrap()
    }

    fn has(fen: &str, line: &str, want: &[&str], not: &[&str]) {
        let t = tags(fen, line);
        for w in want {
            assert!(t.contains(w), "{fen} {line}: wanted {w}, got {t:?}");
        }
        for n in not {
            assert!(!t.contains(n), "{fen} {line}: did not want {n}, got {t:?}");
        }
    }

    #[test]
    fn mates() {
        has(
            "6k1/5ppp/8/8/8/8/8/R5K1 w - - 0 1",
            "a1a8",
            &["mate", "mateIn1", "backRankMate", "oneMove"],
            &["smotheredMate"],
        );
        has("6rk/6pp/7N/8/8/8/8/6K1 w - - 0 1", "h6f7", &["mate", "mateIn1", "smotheredMate"], &["backRankMate"]);
    }

    #[test]
    fn forks_and_attraction() {
        has(
            "r3k3/8/8/3N4/8/8/8/4K3 w - - 0 1",
            "d5c7 e8d7 c7a8",
            &["fork", "short"],
            &["pin", "sacrifice", "hangingPiece"],
        );
        has(
            "6k1/8/8/2N1q3/8/8/8/5R1K w - - 0 1",
            "f1f8 g8f8 c5d7 f8e7 d7e5",
            &["attraction", "fork", "sacrifice", "long"],
            &["pin", "skewer"],
        );
    }

    #[test]
    fn pins_skewers_and_discoveries() {
        has("4k3/8/3p4/4n3/8/8/5P2/4RK2 w - - 0 1", "f2f4 e8d7 f4e5", &["pin"], &["fork", "skewer", "quietMove"]);
        has("4q3/8/8/4k3/8/8/8/K6R w - - 0 1", "h1e1 e5d5 e1e8", &["skewer"], &["pin", "fork"]);
        // Pinned to its king, the rook may still take the one that pins it.
        has("3k4/8/8/3r4/8/8/8/4R2K w - - 0 1", "e1d1 d5d1", &[], &["pin"]);
        has(
            "3k3q/8/8/8/3N4/8/8/B5K1 w - - 0 1",
            "d4e6 d8e7 a1h8",
            &["discoveredAttack"],
            &["fork", "doubleCheck", "discoveredCheck", "clearance"],
        );
        has("4k3/8/8/8/4N3/8/8/4R1K1 w - - 0 1", "e4d6", &["doubleCheck", "discoveredCheck"], &[]);
    }

    #[test]
    fn material_motifs() {
        has("4k3/8/8/3q4/8/8/8/3RK3 w - - 0 1", "d1d5", &["hangingPiece", "oneMove"], &["sacrifice"]);
        has(
            "7k/6pp/5n2/7Q/8/3B4/8/4R1K1 w - - 0 1",
            "e1e8 f6e8 h5h7",
            &["deflection", "sacrifice", "mate", "mateIn2"],
            &["attraction", "hangingPiece"],
        );
        has("7k/2n5/8/B2r4/8/8/8/3R2K1 w - - 0 1", "a5c7 h8g8 d1d5", &["capturingDefender"], &["fork"]);
        has("7k/8/8/8/8/8/bPK5/8 w - - 0 1", "b2b3 h8g8 c2b2 g8f8 b2a2", &["trappedPiece"], &["hangingPiece", "fork"]);
    }

    #[test]
    fn lines_and_moves() {
        has(
            "6k1/p4ppp/8/8/4B3/8/8/4R1K1 w - - 0 1",
            "e4c6 a7a6 e1e8",
            &["clearance", "quietMove", "mate", "mateIn2", "backRankMate"],
            &["sacrifice"],
        );
        // The bishop covers h7: a mate on the back rank, not a back-rank mate.
        has("6k1/5pp1/8/8/8/3B4/8/R5K1 w - - 0 1", "a1a8", &["mateIn1"], &["backRankMate"]);
        has("8/5P2/8/8/8/8/k7/4K3 w - - 0 1", "f7f8n", &["promotion", "underPromotion", "pawnEndgame"], &[]);
        has("8/8/4k3/8/3R4/8/4K3/r7 w - - 0 1", "d4d8", &["rookEndgame", "oneMove"], &[]);
        has("8/8/4k3/8/3R4/8/4K3/q7 w - - 0 1", "d4d8", &["queenRookEndgame"], &["rookEndgame"]);
        has("8/3q4/4k3/8/3R4/8/4K3/Q6r w - - 0 1", "d4d7", &[], &["queenRookEndgame"]);
        has("8/8/P6k/8/8/8/6K1/8 w - - 0 1", "a6a7", &["advancedPawn"], &[]);
        has("8/8/7k/P7/8/8/6K1/8 w - - 0 1", "a5a6", &["pawnEndgame"], &["advancedPawn"]);
    }

    #[test]
    fn a_pawn_on_the_line_is_no_pin_and_an_attack_is_not_quiet() {
        // Real puzzles: Qxb7 takes a pawn with the rook behind it, and
        // Rxh2+ one with the king behind it.
        has("rn2kbnr/ppp1qppp/4p3/6N1/8/3P1Q2/PP3PPP/RNB1K2R w KQkq - 2 8", "g5f7 e7f7 f3b7", &[], &["pin"]);
        has(
            "r6k/4qp1p/p7/1p1Pb1r1/4Q3/2P2P2/PP2BP1P/R4R1K b - - 0 24",
            "g5h5 f3f4 h5h2 h1h2 e7h4",
            &["sacrifice"],
            &["pin"],
        );
        // Two rooks on the bishop that shields the king: a pin.
        has("r3k3/p4p1p/bp6/2p5/2p1r3/2P3B1/P2KBPPP/R6R b q - 3 19", "e8c8 d2e1 d8e8 a1c1 e4e2", &["pin"], &[]);
        // Rd8 offers itself, but it attacks the rook.
        has(
            "5rk1/p5pp/2p1N3/1p6/8/P2R4/1PP2q1P/1K1R4 w - - 0 23",
            "d3d8 f8d8 d1d8 g8f7 d8f8 f7e6 f8f2",
            &[],
            &["quietMove"],
        );
    }

    #[test]
    fn attacks_on_the_king() {
        let castled = "r1bq1rk1/pppn1ppp/4p3/3pN2Q/3P4/2NBP3/PPP2PPP/R3K2R w KQ - 0 1";
        has(castled, "h5h7", &["kingsideAttack", "mateIn1"], &["exposedKing", "queensideAttack"]);
        // The same mate with few pieces left is no attack on a castled king.
        has("5rk1/5ppp/8/7Q/8/3B4/8/4K3 w - - 0 1", "h5h7", &["mateIn1"], &["kingsideAttack"]);
        // A king in the open, chased; the same with a pawn beside it.
        let chase = "b2b4 d6d5 b4b5 d5d6 b5b6";
        has("8/8/3k4/8/8/8/1Q6/6K1 w - - 0 1", chase, &["exposedKing"], &["kingsideAttack"]);
        has("8/8/3kp3/8/8/8/1Q6/6K1 w - - 0 1", chase, &[], &["exposedKing"]);
    }

    #[test]
    fn tags_lichess_rows() {
        let row = "00sHx,q3k1nr/1pp1nQpp/3p4/1P2p3/4P3/B1PP1b2/B5PP/5K2 b k - 0 17,e8d7 a2e6 d7d8 f7f8,1760,80,83,72,mate mateIn2 middlegame short,https://lichess.org/yyznGmXs/black#34,Italian_Game Italian_Game_Classical_Variation";
        let p = crate::lichess::parse_line(row).unwrap().unwrap();
        let t = tag_puzzle(&p).unwrap();
        assert!(t.contains(&"mate") && t.contains(&"mateIn2") && t.contains(&"short"), "{t:?}");
    }
}
