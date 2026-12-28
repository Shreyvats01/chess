import 'dart:math' as math;

import 'package:dartchess/dartchess.dart';

import 'game.dart';
import 'tactics.dart';

/// Why a move was worse when no single tactic answers it: what is different
/// at the end of the line that was played and at the end of the best one.
class Reason {
  const Reason(this.kind, this.text, this.phrase, this.size);

  /// "material", "sacrifice", "king", "castling", "passed", "pawns", "development",
  /// "passive".
  final String kind;

  /// The cause, what follows from it, and what to ask the next time.
  final String text;

  /// Short past-tense phrase for summaries.
  final String phrase;

  /// How much it weighs, in about a pawn's worth.
  final double size;
}

/// The strongest reason for the move [played] in [before], or null when none
/// is clear. [reply] is the engine's line after it, [best] the better line
/// from [before]; both UCI.
Reason? whyWorse(Position before, NormalMove played, List<String> reply, List<String> best) {
  final first = best.isEmpty ? null : parseUciMove(before, best.first);
  if (first == null || first == played) return null;
  final x = _Lines(before, played, first, reply, best);
  final found = [
    x.material(),
    x.sacrifice(),
    x.king(),
    x.castling(),
    x.passedPawn(),
    x.pawns(),
    x.development(),
    x.passive(),
  ].nonNulls.toList()..sort((a, b) => b.size.compareTo(a.size));
  return found.firstOrNull;
}

/// The positions along a line, the start first.
List<Position> _walk(Position start, List<String> ucis) {
  final out = [start];
  for (final u in ucis.take(8)) {
    final m = parseUciMove(out.last, u);
    if (m == null) break;
    out.add(out.last.play(m));
  }
  return out;
}

class _Lines {
  _Lines(this.before, this.played, this.first, this.reply, this.best)
    : side = before.turn,
      mine = _walk(before.play(played), reply),
      better = _walk(before, best);

  final Position before;
  final NormalMove played, first;
  final List<String> reply, best;
  final Side side;

  /// After the played move and after the best one, to the end of each line.
  final List<Position> mine, better;

  Side get opp => side.opposite;
  Board get start => before.board;
  Board get end => mine.last.board;
  Board get bestEnd => better.last.board;
  Role get role => start.roleAt(played.from)!;
  late final String bestSan = sanOfUci(before, first.uci);
  late final bool castles = before.makeSan(played).$2.startsWith('O-O');

  /// Material for [side], with a capture that is still open settled.
  int _balance(List<Position> line) {
    final sign = side == Side.white ? 1 : -1;
    final last = line.last;
    var b = sign * materialBalance(last.board);
    if (line.length < 2) return b;
    // The square that was captured on last can still be recaptured.
    for (final sq in last.board.bySide(last.turn.opposite).squares) {
      final was = line[line.length - 2].board.pieceAt(sq);
      if (was != null && was.color == last.turn) {
        final gain = bestCaptureGain(last, sq, last.turn).gain;
        b += last.turn == side ? gain : -gain;
      }
    }
    return b;
  }

  static String _worth(int n) => switch (n) {
    1 => 'a pawn',
    2 => 'two pawns\' worth',
    3 || 4 => 'a piece',
    5 || 6 => 'a rook\'s worth',
    _ => 'a lot of material',
  };

  Reason? material() {
    // A line that is cut short proves nothing about material.
    if (mine.length < 4) return null;
    final had = (side == Side.white ? 1 : -1) * materialBalance(start);
    final lost = had - _balance(mine), won = _balance(better) - had;
    final line = numberedLine(mine.first, sanLine(mine.first, reply, max: 5));
    if (lost >= 1 && won > -lost) {
      return Reason(
        'material',
        'It loses ${_worth(lost)}: $line. Before you let go of a move, look for what it allows.',
        'lost ${_worth(lost)}',
        2.0 * lost,
      );
    }
    if (won >= 1 && lost <= 0) {
      final line = numberedLine(before, sanLine(before, best, max: 5));
      return Reason(
        'material',
        '$bestSan wins ${_worth(won)}${had < 0 ? ' back' : ''}: $line. Look at every capture and check first.',
        'missed $bestSan',
        1.4 * won,
      );
    }
    return null;
  }

  /// The reply gives material up, and is best all the same.
  Reason? sacrifice() {
    final m = reply.isEmpty ? null : parseUciMove(mine.first, reply.first);
    if (m == null || reply.length < 3) return null;
    final board = mine.first.board;
    final piece = board.roleAt(m.from)!;
    final taken = board.pieceAt(m.to);
    if (piece == Role.king || piece == Role.pawn || taken == null || taken.color != side) return null;
    if (seeCapture(board, m.from, m.to) > -2) return null;
    final san = sanOfUci(mine.first, m.uci);
    return Reason(
      'sacrifice',
      'It allows $san: the ${roleName(piece)} is given up, and what follows is worth more. '
          'A capture that looks impossible is still worth a look.',
      'allowed a sacrifice',
      1.7,
    );
  }

  static bool _pawnOn(Board b, Side s, int file) =>
      (b.piecesOf(s, Role.pawn) & SquareSet.fromFile(File(file))).isNotEmpty;

  bool get _heavyAttack =>
      (end.piecesOf(opp, Role.queen).isNotEmpty) && (end.byRole(Role.rook) & end.bySide(opp)).isNotEmpty;

  Reason? king() {
    final k = end.kingOf(side), was = start.kingOf(side), atBest = bestEnd.kingOf(side);
    if (k == null || was == null || atBest == null || !_heavyAttack) return null;
    // Only a king that stays where it lives has a shelter to lose.
    if (k.rank != (side == Side.white ? Rank.first : Rank.eighth) || (k.file >= 3 && k.file <= 4)) return null;
    if ((k.file - was.file).abs() > 1 || (k.file - atBest.file).abs() > 1) return null;
    for (final f in [k.file, k.file + 1, k.file - 1]) {
      if (f < 0 || f > 7) continue;
      if (_pawnOn(start, side, f) && !_pawnOn(end, side, f) && _pawnOn(bestEnd, side, f)) {
        final name = File(f).name;
        return Reason(
          'king',
          'It opens the $name-file next to the king, and ${sideName(opp)} still has a queen and a rook to use it. '
              'Before a pawn near the king goes, ask what stands behind it.',
          'opened the king',
          f == k.file ? 1.8 : 1.5,
        );
      }
    }
    // A pawn that shielded the king has left it.
    if (role == Role.pawn && (played.from.file - was.file).abs() <= 1 && was.file != 3 && was.file != 4) {
      final steps = (played.to.rank - (side == Side.white ? Rank.second : Rank.seventh)).abs();
      if (steps >= 2 && first.from != played.from) {
        return Reason(
          'king',
          'It takes the ${played.from.file.name}-pawn away from the king, and a pawn cannot come back. '
              'Move those pawns only when there is nothing better to do.',
          'weakened the king',
          1.1,
        );
      }
    }
    return null;
  }

  Reason? castling() {
    final had = before.castles.castlingRights & SquareSet.fromRank(side == Side.white ? Rank.first : Rank.eighth);
    if (had.isEmpty || castles || role != Role.king) return null;
    if (end.piecesOf(opp, Role.queen).isEmpty) return null;
    return Reason(
      'castling',
      'The king has moved, so it can no longer castle, and it stays in the middle with the queens on. '
          'Castle first when you can.',
      'gave up castling',
      1.6,
    );
  }

  static bool _isPassed(Board b, Side s, Square sq) {
    for (final p in b.piecesOf(s.opposite, Role.pawn).squares) {
      if ((p.file - sq.file).abs() > 1) continue;
      if (s == Side.white ? p.rank > sq.rank : p.rank < sq.rank) return false;
    }
    return true;
  }

  static int _steps(Side s, Square sq) => s == Side.white ? sq.rank : 7 - sq.rank;

  Reason? passedPawn() {
    Square? far(Board b, Side s) {
      Square? out;
      for (final sq in b.piecesOf(s, Role.pawn).squares) {
        if (_isPassed(b, s, sq) && (out == null || _steps(s, sq) > _steps(s, out))) out = sq;
      }
      return out;
    }

    int steps(Board b, Side s) => switch (far(b, s)) {
      null => 0,
      final sq => _steps(s, sq),
    };
    final now = far(end, opp);
    if (now != null &&
        _steps(opp, now) >= 4 &&
        steps(bestEnd, opp) < _steps(opp, now) - 1 &&
        steps(start, opp) < _steps(opp, now)) {
      return Reason(
        'passed',
        'It lets ${sideName(opp)} have a passed pawn that gets to ${now.name}. No pawn can stop it any more, so a piece has to.',
        'allowed a passed pawn',
        0.5 * _steps(opp, now) - 0.6,
      );
    }
    final mineBest = far(bestEnd, side);
    if (mineBest != null && _steps(side, mineBest) >= 4 && steps(end, side) < _steps(side, mineBest) - 1) {
      return Reason(
        'passed',
        '$bestSan makes a passed pawn that gets to ${mineBest.name}. With few pieces left, a passed pawn is worth more than most other things.',
        'missed a passed pawn',
        0.5 * _steps(side, mineBest) - 0.7,
      );
    }
    return null;
  }

  Reason? pawns() {
    Set<int> alone(Board b) => {
      for (var f = 0; f < 8; f++)
        if (_pawnOn(b, side, f) && (f == 0 || !_pawnOn(b, side, f - 1)) && (f == 7 || !_pawnOn(b, side, f + 1))) f,
    };
    int doubled(Board b) => [
      for (var f = 0; f < 8; f++) math.max(0, (b.piecesOf(side, Role.pawn) & SquareSet.fromFile(File(f))).size - 1),
    ].fold(0, (a, n) => a + n);
    final fresh = alone(end).difference(alone(start)).difference(alone(bestEnd));
    final extra = doubled(end) - math.max(doubled(start), doubled(bestEnd));
    if (extra > 0 && fresh.isNotEmpty) {
      return Reason(
        'pawns',
        'It leaves doubled pawns and an isolated one on the ${File(fresh.first).name}-file. They cannot protect each other, so pieces have to.',
        'spoiled the pawns',
        1.0,
      );
    }
    if (fresh.isNotEmpty) {
      return Reason(
        'pawns',
        'It leaves an isolated pawn on the ${File(fresh.first).name}-file. No pawn can protect it, so a piece has to.',
        'isolated a pawn',
        0.8,
      );
    }
    return null;
  }

  static final _back = {Side.white: SquareSet.fromRank(Rank.first), Side.black: SquareSet.fromRank(Rank.eighth)};

  Reason? development() {
    if (before.fullmoves > 14) return null;
    final home = (start.byRole(Role.knight) | start.byRole(Role.bishop)) & start.bySide(side) & _back[side]!;
    if (home.size < 2) return null;
    final bestRole = start.roleAt(first.from);
    final bestCastles = bestSan.startsWith('O-O');
    if (!bestCastles && !home.has(first.from)) return null;
    if (castles || home.has(played.from)) return null;
    final what = switch (role) {
      Role.queen => 'The queen comes out early',
      Role.pawn => 'It moves a pawn',
      _ => 'It moves the ${roleName(role)}',
    };
    final instead = bestCastles ? 'castles' : 'brings out the ${roleName(bestRole!)}';
    return Reason(
      'development',
      '$what while ${home.size} of the knights and bishops are still at home. $bestSan $instead. In the opening, move a new piece each time.',
      'fell behind in development',
      1.2,
    );
  }

  Reason? passive() {
    if (role == Role.pawn || role == Role.king) return null;
    int reach(Board b, Square sq) => attacks(b.pieceAt(sq)!, sq, b.occupied).diff(b.bySide(side)).size;
    final had = reach(start, played.from), has = reach(mine.first.board, played.to);
    // It steps back to where it does little.
    if (_steps(side, played.to) >= _steps(side, played.from) || had - has < 3 || has > 3) return null;
    return Reason(
      'passive',
      'It puts the ${roleName(role)} on ${played.to.name}, where it reaches $has squares, down from $had. $bestSan keeps the pieces working.',
      'made the ${roleName(role)} passive',
      1.0,
    );
  }
}
