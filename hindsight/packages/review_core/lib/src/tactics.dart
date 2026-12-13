import 'dart:math' as math;

import 'package:dartchess/dartchess.dart';

/// Material value in points (king is large so SEE never trades it).
int pieceValue(Role role) => switch (role) {
  Role.pawn => 1,
  Role.knight => 3,
  Role.bishop => 3,
  Role.rook => 5,
  Role.queen => 9,
  Role.king => 100,
};

String roleName(Role role) => switch (role) {
  Role.pawn => 'pawn',
  Role.knight => 'knight',
  Role.bishop => 'bishop',
  Role.rook => 'rook',
  Role.queen => 'queen',
  Role.king => 'king',
};

String sideName(Side side) => side == Side.white ? 'White' : 'Black';

/// Pieces of [side] attacking [target] given [occupied].
SquareSet attackersOf(Board board, Square target, Side side, SquareSet occupied) =>
    board.attacksTo(target, side, occupied: occupied) & occupied;

Square? _leastValuable(Board board, SquareSet attackers) {
  Square? best;
  var bestValue = 1 << 20;
  for (final sq in attackers.squares) {
    final v = pieceValue(board.roleAt(sq)!);
    if (v < bestValue) {
      bestValue = v;
      best = sq;
    }
  }
  return best;
}

/// Static exchange evaluation: the material [side] gains by capturing on
/// [target] first and then exchanging optimally (either side may stop
/// recapturing). The first capture is made with [from] when given, otherwise
/// with the least valuable attacker. Returns 0 when [side] cannot capture.
///
/// Pins are ignored after the first capture; x-rays through captured pieces
/// are included.
int see(Board board, Square target, Side side, {Square? from}) {
  final victim = board.pieceAt(target);
  if (victim == null || victim.color == side) return 0;
  var occupied = board.occupied;
  final first = from ?? _leastValuable(board, attackersOf(board, target, side, occupied));
  if (first == null) return 0;

  final gain = List<int>.filled(40, 0);
  var d = 0;
  gain[0] = pieceValue(victim.role);
  var attackerSq = first;
  var attackerRole = board.roleAt(attackerSq)!;
  var stm = side;
  while (d < 38) {
    d++;
    // Speculative score if the piece that just captured is taken in turn.
    gain[d] = pieceValue(attackerRole) - gain[d - 1];
    occupied = occupied.withoutSquare(attackerSq);
    stm = stm.opposite;
    final next = _leastValuable(board, attackersOf(board, target, stm, occupied));
    if (next == null) break;
    attackerSq = next;
    attackerRole = board.roleAt(next)!;
  }
  while (--d > 0) {
    gain[d - 1] = -math.max(-gain[d - 1], gain[d]);
  }
  return gain[0];
}

/// SEE of a specific capture [from]→[to] by the piece on [from].
int seeCapture(Board board, Square from, Square to) {
  final side = board.sideAt(from);
  if (side == null) return 0;
  return see(board, to, side, from: from);
}

/// The best material gain [attacker] can get by capturing on [square] with a
/// legal first capture (pins respected for that capture). 0 if none wins
/// material. When it is not [attacker]'s turn in [position], the position is
/// evaluated as if it were.
({int gain, Square? from}) bestCaptureGain(Position position, Square square, Side attacker) {
  final pos = position.turn == attacker ? position : _withTurn(position, attacker);
  if (pos == null) return (gain: 0, from: null);
  var best = 0;
  Square? bestFrom;
  final legal = pos.legalMoves;
  for (final entry in legal.entries) {
    if (!entry.value.has(square)) continue;
    // Castling encodes as king-to-own-rook; never a capture.
    if (pos.board.sideAt(square) == attacker) continue;
    final g = see(pos.board, square, attacker, from: entry.key);
    if (g > best) {
      best = g;
      bestFrom = entry.key;
    }
  }
  return (gain: best, from: bestFrom);
}

Position? _withTurn(Position position, Side side) {
  try {
    final parts = position.fen.split(' ');
    parts[1] = side == Side.white ? 'w' : 'b';
    parts[3] = '-';
    return Chess.fromSetup(Setup.parseFen(parts.join(' ')));
  } catch (_) {
    // Setting the other side to move can be illegal (it would be in check
    // with the opponent to move); fall back to board-only SEE.
    return null;
  }
}

/// A piece that can be won by the opponent.
class HangingPiece {
  const HangingPiece(this.square, this.role, this.loss, this.capturer);
  final Square square;
  final Role role;

  /// Material the owner loses (opponent's SEE gain).
  final int loss;

  /// Square of the opponent piece that captures first.
  final Square? capturer;
}

/// Non-king pieces of [owner] (at least [minValue]) that the opponent can win
/// material by capturing in [position], with the largest loss first.
List<HangingPiece> hangingPieces(Position position, Side owner, {int minValue = 3}) {
  final out = <HangingPiece>[];
  final board = position.board;
  for (final sq in board.bySide(owner).squares) {
    final role = board.roleAt(sq)!;
    if (role == Role.king || pieceValue(role) < minValue) continue;
    final r = bestCaptureGain(position, sq, owner.opposite);
    if (r.gain > 0) out.add(HangingPiece(sq, role, r.gain, r.from));
  }
  out.sort((a, b) => b.loss.compareTo(a.loss));
  return out;
}

/// Material balance (White minus Black) in points, kings excluded.
int materialBalance(Board board) {
  var total = 0;
  for (final (_, piece) in board.pieces) {
    if (piece.role == Role.king) continue;
    final v = pieceValue(piece.role);
    total += piece.color == Side.white ? v : -v;
  }
  return total;
}

/// Value captured by [move] in [position] (en passant counts as a pawn).
int capturedValue(Position position, NormalMove move) {
  final target = position.board.pieceAt(move.to);
  if (target != null && target.color != position.turn) {
    return pieceValue(target.role);
  }
  if (position.board.roleAt(move.from) == Role.pawn &&
      move.from.file != move.to.file &&
      target == null) {
    return 1;
  }
  return 0;
}

/// A sacrifice found by [findSacrifice].
class Sacrifice {
  const Sacrifice(this.square, this.role, this.netLoss);
  final Square square;
  final Role role;
  final int netLoss;
}

/// Checks whether [move] gives up material: after it, a knight, bishop, rook
/// or queen of the mover can be taken and SEE shows a net loss of at least
/// [minLoss] points, counting what the move itself captured. Pieces that were
/// already en prise before the move do not count, unless it is the moved
/// piece. Returns the largest such sacrifice.
Sacrifice? findSacrifice(Position before, NormalMove move, Position after, {required int minLoss}) {
  final mover = before.turn;
  final captured = capturedValue(before, move);
  final promoted = move.promotion != null ? pieceValue(move.promotion!) - 1 : 0;
  Sacrifice? best;
  for (final h in hangingPieces(after, mover, minValue: 3)) {
    // Castling is encoded king-to-rook, so move.to is then empty and no
    // piece counts as the moved one.
    if (h.square != move.to) {
      // Skip pieces that were already hanging before the move.
      final r = bestCaptureGain(before, h.square, mover.opposite);
      if (r.gain >= h.loss) continue;
    }
    final net = h.loss - captured - promoted;
    if (net >= minLoss && (best == null || net > best.netLoss)) {
      best = Sacrifice(h.square, h.role, net);
    }
  }
  return best;
}

/// Whether [move] recaptures on the square where the opponent's previous
/// move ([previous]) captured.
bool isRecapture(Position before, NormalMove move, NormalMove? previous, Position? beforePrevious) {
  if (previous == null || beforePrevious == null) return false;
  if (previous.to != move.to) return false;
  return capturedValue(beforePrevious, previous) > 0 && capturedValue(before, move) > 0;
}

/// Opponent pieces attacked by the piece on [square] that make it a fork or
/// double attack: the king plus a piece, or pieces worth more than the
/// attacker (or undefended). Returns the targets, most valuable first.
List<(Square, Role)> forkTargets(Position position, Square square) {
  final board = position.board;
  final piece = board.pieceAt(square);
  if (piece == null) return const [];
  final attacked = attacks(piece, square, board.occupied) & board.bySide(piece.color.opposite);
  final attackerValue = pieceValue(piece.role);
  final targets = <(Square, Role)>[];
  for (final sq in attacked.squares) {
    final role = board.roleAt(sq)!;
    if (role == Role.pawn) continue;
    final value = pieceValue(role);
    final defended = attackersOf(board, sq, piece.color.opposite, board.occupied).isNotEmpty;
    if (role == Role.king || value > attackerValue || (!defended && value >= 3)) {
      targets.add((sq, role));
    }
  }
  targets.sort((a, b) => pieceValue(b.$2).compareTo(pieceValue(a.$2)));
  return targets.length >= 2 ? targets : const [];
}

/// Opponent pieces the piece on [square] attacks that are worth attacking:
/// higher value than the attacker, or undefended (pawns included). Used to
/// describe what a good move does ("attacks the queen and the d6 pawn").
List<(Square, Role)> notableAttacks(Position position, Square square) {
  final board = position.board;
  final piece = board.pieceAt(square);
  if (piece == null) return const [];
  final attacked = attacks(piece, square, board.occupied) & board.bySide(piece.color.opposite);
  final attackerValue = pieceValue(piece.role);
  final out = <(Square, Role)>[];
  for (final sq in attacked.squares) {
    final role = board.roleAt(sq)!;
    if (role == Role.king) continue;
    final defended = attackersOf(board, sq, piece.color.opposite, board.occupied).isNotEmpty;
    if (pieceValue(role) > attackerValue || !defended) out.add((sq, role));
  }
  out.sort((a, b) => pieceValue(b.$2).compareTo(pieceValue(a.$2)));
  return out;
}

/// A pin or skewer created by a line piece.
class LineTactic {
  const LineTactic({
    required this.isPin,
    required this.attacker,
    required this.front,
    required this.frontRole,
    required this.back,
    required this.backRole,
  });
  final bool isPin;
  final Square attacker;
  final Square front;
  final Role frontRole;
  final Square back;
  final Role backRole;
}

const _rookDirs = [(1, 0), (-1, 0), (0, 1), (0, -1)];
const _bishopDirs = [(1, 1), (1, -1), (-1, 1), (-1, -1)];

/// Finds a pin (front piece worth less than the one behind it, or the king
/// behind) or skewer (front piece worth more, the one behind can then be
/// taken) by the line piece on [square].
LineTactic? lineTactic(Position position, Square square) {
  final board = position.board;
  final piece = board.pieceAt(square);
  if (piece == null) return null;
  final dirs = switch (piece.role) {
    Role.rook => _rookDirs,
    Role.bishop => _bishopDirs,
    Role.queen => [..._rookDirs, ..._bishopDirs],
    _ => const <(int, int)>[],
  };
  final enemy = piece.color.opposite;
  for (final (df, dr) in dirs) {
    Square? front;
    var f = square.file + df, r = square.rank + dr;
    while (f >= 0 && f < 8 && r >= 0 && r < 8) {
      final sq = Square.fromCoords(File(f), Rank(r));
      final p = board.pieceAt(sq);
      if (p != null) {
        if (front == null) {
          if (p.color != enemy) break;
          front = sq;
        } else {
          if (p.color != enemy) break;
          final frontRole = board.roleAt(front)!;
          final fv = pieceValue(frontRole), bv = pieceValue(p.role);
          if (frontRole == Role.pawn) break;
          if (bv > fv && pieceValue(piece.role) < bv) {
            return LineTactic(
              isPin: true,
              attacker: square,
              front: front,
              frontRole: frontRole,
              back: sq,
              backRole: p.role,
            );
          }
          if (fv > bv && p.role != Role.pawn && pieceValue(p.role) >= 3) {
            final defended = attackersOf(board, sq, enemy, board.occupied.withoutSquare(front)).isNotEmpty;
            if (!defended || pieceValue(p.role) > pieceValue(piece.role)) {
              return LineTactic(
                isPin: false,
                attacker: square,
                front: front,
                frontRole: frontRole,
                back: sq,
                backRole: p.role,
              );
            }
          }
          break;
        }
      }
      f += df;
      r += dr;
    }
  }
  return null;
}

/// Whether [position] is checkmate with the mated king on its back rank,
/// mated by a rook or queen along that rank.
bool isBackRankMate(Position position) {
  if (!position.isCheckmate) return false;
  final side = position.turn;
  final king = position.board.kingOf(side);
  if (king == null) return false;
  final backRank = side == Side.white ? Rank.first : Rank.eighth;
  if (king.rank != backRank) return false;
  for (final sq in position.checkers.squares) {
    final role = position.board.roleAt(sq);
    if ((role == Role.rook || role == Role.queen) && sq.rank == backRank) return true;
  }
  return false;
}
