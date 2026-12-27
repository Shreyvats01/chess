import 'package:dartchess/dartchess.dart';

import 'analysis.dart';
import 'game.dart';
import 'tactics.dart';

/// What a wrong move runs into: the best reply, and one sentence about it.
class Punishment {
  const Punishment({required this.text, this.reply});

  /// "Qxd5 loses the queen to Rd1."
  final String text;

  /// The reply to show on the board. Null when there is none, or when it
  /// would give the solution away; then [text] tells the result only.
  final NormalMove? reply;

  @override
  String toString() => text;
}

/// Explains why [played] is wrong in [before], from the engine's verdict
/// [after] on the position it leads to. Null when there is nothing to say.
///
/// Every claim is read off the engine's line: material counts as lost only
/// once the captures are over, and only if it is not won back later in the
/// line. [solutions] are the moves the player is looking for: a reply that
/// points at one is neither shown nor named.
Punishment? punish({
  required Position before,
  required NormalMove played,
  required PositionEval after,
  Iterable<NormalMove> solutions = const [],
}) {
  if (!before.isLegal(played)) return null;
  final you = before.turn;
  final san = before.makeSan(played).$2;
  final next = before.play(played);
  if (next.isCheckmate) return null;
  if (next.isStalemate) return Punishment(text: '$san is stalemate, so the game is a draw.');
  if (next.isInsufficientMaterial) {
    return Punishment(text: '$san leaves too little to mate with, so the game is a draw.');
  }
  final line = after.best?.pv ?? const <String>[];
  final reply = line.isEmpty ? null : parseUciMove(next, line.first);
  if (reply == null) return null;

  final hides = _pointsAt(solutions, played, reply);
  final shown = hides == null ? reply : null;
  final replySan = next.makeSan(reply).$2;
  final to = shown == null ? null : replySan.replaceAll(RegExp(r'[+#]'), '');
  Punishment say(String text) => Punishment(text: text, reply: shown);

  final eval = after.eval;
  if (eval.isMate) {
    final n = eval.mate!.abs();
    if (eval.matingSide == you) return say('$san still forces mate, but there is a faster one.');
    if (n <= 1) return say(to == null ? '$san allows mate in one.' : '$san allows $to, mate.');
    return say('$san allows mate in $n${to == null ? '' : ', starting with $to'}.');
  }

  final cp = eval.cpFor(you);
  final settled = _Settled.of(before, played, line);
  if (settled != null && settled.explains(cp)) {
    final (what, price) = settled.words(before, you, vague: hides == _Leak.piece);
    return say(
      price == null
          ? '$san loses $what${to == null ? '' : ' to $to'}.'
          : '$san gives up $what for $price${to == null ? '' : ' after $to'}.',
    );
  }
  if (cp >= 150) return say('$san keeps an advantage, but there is something better.');
  final state = switch (cp) {
    >= 50 => 'leaves you only a small edge',
    > -50 => 'leaves the position level',
    > -150 => 'leaves you slightly worse',
    > -400 => 'leaves you worse',
    _ => 'leaves you losing',
  };
  return say(to == null ? '$san $state.' : '$san is met by $to, which $state.');
}

enum _Leak {
  /// The reply shows where the solution goes.
  square,

  /// The reply takes the piece the solution moves.
  piece,
}

/// How [reply] would point at a move the player should find for themselves.
_Leak? _pointsAt(Iterable<NormalMove> solutions, NormalMove played, NormalMove reply) {
  _Leak? leak;
  for (final s in solutions) {
    if (s.from != played.from && reply.to == s.from) return _Leak.piece;
    // It moves the target away, or takes, blocks or guards on the square.
    if (reply.from == s.to || reply.to == s.to) leak = _Leak.square;
  }
  return leak;
}

/// The material that has changed hands once the captures are over.
class _Settled {
  const _Settled(this.lost, this.won, {required this.sure, required this.had, required this.down});

  /// Pieces the player lost and won, without the even trades.
  final List<Role> lost, won;

  /// The pieces can be named: they went at once, without a promotion.
  final bool sure;

  /// The player's lead in points before the move, and what it cost.
  final int had, down;

  /// Whether the loss is what the evaluation [cp] is about, and not made up
  /// for by the position: a pawn given for an attack is not "lost".
  bool explains(int cp) => cp <= 100 * (had - down) + (down >= 3 ? 150 : 50 * down);

  /// The reply, an answer to it, and one more capture: "at once".
  static const soon = 2;

  static int _balance(Position p, Side side) {
    final b = materialBalance(p.board);
    return side == Side.white ? b : -b;
  }

  /// Whether nobody is in check or can win material by taking: the count of
  /// pieces can be trusted here.
  static bool _quiet(Position p) {
    if (p.isCheck) return false;
    for (final (square, piece) in p.board.pieces) {
      if (piece.color != p.turn && piece.role != Role.king && bestCaptureGain(p, square, p.turn).gain > 0) return false;
    }
    return true;
  }

  /// The first quiet moment in [line] at which the player is down on what
  /// they had before [played], if they stay down as much until its end. A
  /// pawn or two count only when they go at once: later in the line, either
  /// side could have chosen otherwise.
  static _Settled? of(Position before, NormalMove played, List<String> line) {
    final you = before.turn;
    final had = _balance(before, you);
    var p = before;
    final lost = <Role>[], won = <Role>[];
    var promoted = false;
    void take(NormalMove m) {
      final victim = p.board.pieceAt(m.to);
      final taken = victim != null && victim.color != p.turn
          ? victim.role
          : (capturedValue(p, m) > 0 ? Role.pawn : null);
      if (taken != null) (p.turn == you ? won : lost).add(taken);
      promoted = promoted || m.promotion != null;
      p = p.play(m);
    }

    take(played);
    _Settled? found;
    for (final (i, uci) in line.indexed) {
      final m = parseUciMove(p, uci);
      if (m == null) break;
      take(m);
      if (!_quiet(p)) continue;
      final now = had - _balance(p, you);
      if (found == null) {
        if (now < 1 || (now < 3 && i > soon)) continue;
        found = _Settled([...lost], [...won], sure: i <= soon && !promoted, had: had, down: now);
      } else if (now < found.down) {
        return null; // Won back: it was a detour, not a loss.
      }
    }
    return found?._even();
  }

  /// Without the pieces traded for one of the same value.
  _Settled _even() {
    final l = [...lost]..sort((a, b) => pieceValue(b).compareTo(pieceValue(a)));
    final w = [...won];
    l.removeWhere((role) {
      final i = w.indexWhere((x) => pieceValue(x) == pieceValue(role));
      if (i >= 0) w.removeAt(i);
      return i >= 0;
    });
    return _Settled(l, w, sure: sure, had: had, down: down);
  }

  /// What was lost, and what for: ("the queen", null), ("the knight", "a pawn").
  (String, String?) words(Position before, Side you, {required bool vague}) {
    if (vague || !sure) return ('material', null);
    if (lost.isNotEmpty && won.isEmpty && lost.every((r) => r == Role.pawn)) {
      return (
        switch (lost.length) {
          1 => 'a pawn',
          2 => 'two pawns',
          _ => 'several pawns',
        },
        null,
      );
    }
    if (lost.length != 1) return ('material', null);
    final role = lost.single;
    if (role == Role.rook && won.length == 1 && pieceValue(won.single) == 3) return ('the exchange', null);
    final several = before.board.piecesOf(you, role).squares.length > 1;
    final piece = '${several ? 'a' : 'the'} ${roleName(role)}';
    if (won.isEmpty) return (piece, null);
    if (won.length == 1) return (piece, 'a ${roleName(won.single)}');
    if (won.length == 2 && won.every((r) => r == Role.pawn)) return (piece, 'two pawns');
    return ('material', null);
  }
}
