import 'dart:math' as math;

import 'package:dartchess/dartchess.dart';
import 'package:review_core/review_core.dart';

/// How strict the blunder check is: it stops a move that loses at least
/// [threshold] expected points.
///
/// With fading on, it relaxes as the coach's "Blunder check" skill rises
/// past the player's overall rating. Big blunders are still caught.
class TrainingWheels {
  const TrainingWheels({this.skill, this.overall, this.provisional = true, this.habits = const {}});

  /// The coach's ratings: the Blunder check skill, and overall.
  final double? skill, overall;

  /// The skill has too little evidence to go by.
  final bool provisional;

  /// What the player keeps allowing, by the pattern that punishes it, and
  /// its name ("You walk into forks"). These stay at [strictest] until the
  /// habit is fixed.
  final Map<Motif, String> habits;

  /// The habit [verdict]'s move would repeat, if any.
  String? habitIn(MoveVerdict verdict) => habits[verdict.motif];

  /// How strict to be with [verdict].
  double thresholdFor(MoveVerdict verdict, {required bool fade}) =>
      habitIn(verdict) == null ? threshold(fade: fade) : strictest;

  static const strictest = 0.15;
  static const loosest = 0.35;

  /// [strictest] without fading or before the coach knows the skill. With
  /// fading, it rises in a straight line from [strictest] at 100 points
  /// below the overall rating to [loosest] at 200 points above it.
  double threshold({required bool fade}) {
    final s = skill, o = overall;
    if (!fade || s == null || o == null || provisional) return strictest;
    final t = ((s - o + 100) / 300).clamp(0.0, 1.0);
    return strictest + t * (loosest - strictest);
  }

  /// How the check is set, for the game screen.
  String describe({required bool fade}) {
    final t = threshold(fade: fade);
    if (t <= strictest) return 'Stops any move that throws away much of your position.';
    final still = habits.isEmpty ? '' : ' It stays strict on your habits.';
    if (t >= loosest) return 'Your blunder checking is strong: it now stops only big blunders.$still';
    return 'Eased as your blunder checking improved: it stops clear mistakes only.$still';
  }
}

/// The coach's quick verdict on one of your moves.
class MoveVerdict {
  const MoveVerdict({
    required this.san,
    required this.moveClass,
    required this.epBefore,
    required this.epAfter,
    required this.reason,
    this.threat,
    this.motif,
    this.comment,
  }) : engine = true;

  /// A warning from the quick check that runs without the engine.
  const MoveVerdict.flagged({required this.san, required this.reason, this.threat, this.motif})
    : moveClass = MoveClass.blunder,
      epBefore = 1,
      epAfter = 0,
      comment = null,
      engine = false;

  final String san;
  final MoveClass moveClass;

  /// Your expected points with the best move, and after this one.
  final double epBefore, epAfter;

  /// What goes wrong after the move ("Your knight on f3 can be taken."),
  /// for the blunder check. Empty when nothing does.
  final String reason;

  /// The reply that punishes it, in UCI, to draw on the board.
  final String? threat;
  final Motif? motif;

  /// One line for the coach commentary ("Nf3 is an excellent move.").
  final String? comment;

  /// Whether the engine judged the move (otherwise only the quick check did,
  /// and the expected points are placeholders).
  final bool engine;

  double get loss => math.max(0, epBefore - epAfter);

  /// Whether the blunder check stops this move at [threshold]. A game that
  /// is already lost is left alone.
  bool stops(double threshold) => loss >= threshold && epBefore >= 0.1;
}

/// A hint for the side to move: the idea, then the piece, then the move.
class GameHint {
  const GameHint({required this.idea, required this.uci});

  /// "You can win material."
  final String idea;

  /// The engine's move, standard UCI.
  final String uci;

  NormalMove get move => Move.parse(uci)! as NormalMove;
}

double _ep(Eval e, Side side, WinProbabilityConfig wp) => e.expectedPoints(side, k: wp.k, cpClamp: wp.cpClamp);

String _pct(double ep) => '${(ep * 100).round()}%';

/// Judges [move] from [before], given quick engine verdicts on the position
/// before it ([evalBefore], best lines first) and after it ([evalAfter]).
///
/// [previous] is the opponent's last move and [epPreviousOwn] your expected
/// points after your own last move, for the Great and Miss classes.
MoveVerdict assessMove({
  required Position before,
  required NormalMove move,
  required PositionEval evalBefore,
  required PositionEval evalAfter,
  required ReviewConfig config,
  required int ply,
  int rating = 1500,
  GamePly? previous,
  double? epPreviousOwn,
  MoveClass? opponentPrevious,
}) {
  final wp = config.winProbability;
  final mover = before.turn;
  final normal = before.normalizeMove(move) as NormalMove;
  final (after, san) = before.makeSan(normal);
  final uci = standardUci(before, normal);
  final best = evalBefore.best;
  final epBefore = _ep(best?.eval ?? evalBefore.eval, mover, wp);
  // A move the engine also looked at from the position before is scored
  // from that search, so the best move never shows a loss from noise.
  final line = evalBefore.lineFor(uci);
  final epAfter = line != null ? _ep(line.eval, mover, wp) : math.min(epBefore, _ep(evalAfter.eval, mover, wp));
  final second = evalBefore.lines.where((l) => l.uci != uci).firstOrNull;

  final facts = MoveFacts(
    before: before,
    move: normal,
    after: after,
    uci: uci,
    rating: rating,
    epBefore: epBefore,
    epAfter: epAfter,
    bestUci: best?.uci,
    epAlternative: second == null ? null : _ep(second.eval, mover, wp),
    epPreviousOwn: epPreviousOwn ?? epBefore,
    opponentPrevious: opponentPrevious,
    bookEligible: false,
    inBook: false,
    thematic: false,
    isRecapture: previous != null && isRecapture(before, normal, previous.move, previous.before),
  );
  final result = classifyMove(facts, config.classification, const ClassificationOptions());
  final threat = _threat(before, normal, after, evalBefore, evalAfter, epBefore, epAfter);

  String? comment;
  try {
    final explained = explainMove(
      ExplainInput(
        ply: GamePly(ply: ply, move: normal, san: san, uci: uci, before: before, after: after),
        moveClass: result.moveClass,
        before: evalBefore,
        after: evalAfter,
        evalBefore: best?.eval ?? evalBefore.eval,
        evalAfter: line?.eval ?? evalAfter.eval,
        epBefore: epBefore,
        epAfter: epAfter,
        sacrifice: result.sacrifice,
        greatReason: result.reason,
        previous: previous,
        previousClass: opponentPrevious,
      ),
    );
    comment = explained.text;
  } catch (_) {
    // The explanation is a nicety; the verdict stands without it.
  }

  return MoveVerdict(
    san: san,
    moveClass: result.moveClass,
    epBefore: epBefore,
    epAfter: epAfter,
    reason: threat.$1,
    threat: threat.$2,
    motif: threat.$3,
    comment: comment,
  );
}

/// What goes wrong after a move, from the engine's reply: (text, reply UCI,
/// motif). The reply is shown as an arrow; the text does not name it, so
/// the player still has to see it.
(String, String?, Motif?) _threat(
  Position before,
  NormalMove move,
  Position after,
  PositionEval evalBefore,
  PositionEval evalAfter,
  double epBefore,
  double epAfter,
) {
  final mover = before.turn, opp = mover.opposite;
  final replyUci = evalAfter.best?.uci;
  final reply = replyUci == null ? null : parseUciMove(after, replyUci);

  final ea = evalAfter.eval, eb = evalBefore.best?.eval ?? evalBefore.eval;
  if (ea.isMate && ea.matingSide == opp && !(eb.isMate && eb.matingSide == opp)) {
    final n = ea.mate!.abs();
    return (n <= 1 ? 'This allows mate in one.' : 'This allows a forced mate in $n.', replyUci, Motif.mate);
  }
  if (eb.isMate && eb.matingSide == mover && !(ea.isMate && ea.matingSide == mover)) {
    final n = eb.mate!.abs();
    return ('You have a forced mate in $n here. Look again.', null, Motif.mate);
  }
  if (reply != null) {
    final victim = after.board.pieceAt(reply.to);
    if (victim != null && victim.color == mover && victim.role != Role.king) {
      final gain = seeCapture(after.board, reply.from, reply.to);
      if (gain > 0) {
        final capturer = after.board.roleAt(reply.from);
        final exchange = victim.role == Role.rook && (capturer == Role.knight || capturer == Role.bishop) && gain <= 2;
        final text = exchange
            ? 'This gives up the exchange.'
            : 'Your ${roleName(victim.role)} on ${reply.to.name} can be taken.';
        return (text, replyUci, Motif.hanging);
      }
    }
    final played = after.play(reply);
    final targets = forkTargets(played, reply.to);
    if (targets.isNotEmpty) {
      final names = [for (final (_, r) in targets.take(2)) roleName(r)];
      return ('This allows a fork of your ${names.join(' and ')}.', replyUci, Motif.fork);
    }
    final line = lineTactic(played, reply.to);
    if (line != null) {
      final kind = line.isPin ? 'pin' : 'skewer';
      return (
        'This allows a $kind against your ${roleName(line.frontRole)}.',
        replyUci,
        line.isPin ? Motif.pin : Motif.skewer,
      );
    }
  }
  final bestUci = evalBefore.best?.uci;
  final best = bestUci == null ? null : parseUciMove(before, bestUci);
  if (best != null && best != move) {
    final victim = before.board.pieceAt(best.to);
    if (victim != null && victim.color == opp && seeCapture(before.board, best.from, best.to) >= 2) {
      return ('You can win material here. Look again.', null, Motif.missedMaterial);
    }
  }
  if (epBefore - epAfter <= 0) return ('', null, null);
  return ('This drops your chances from ${_pct(epBefore)} to ${_pct(epAfter)}.', replyUci, null);
}

/// The blunder check without an engine: a move that allows mate in one or
/// leaves a piece where it can be won. Used when the engine cannot run.
(String, String?, Motif?)? staticThreat(Position before, NormalMove move) {
  final mover = before.turn;
  final normal = before.normalizeMove(move) as NormalMove;
  final after = before.play(normal);
  if (after.isGameOver) return null;
  for (final MapEntry(key: from, value: targets) in after.legalMoves.entries) {
    for (final to in targets.squares) {
      final m = NormalMove(from: from, to: to);
      final played = after.play(after.normalizeMove(m));
      if (played.isCheckmate) return ('This allows mate in one.', standardUci(after, m), Motif.mate);
    }
  }
  if (after.isCheck) return null;
  final already = {for (final h in hangingPieces(before, mover)) h.square: h.loss};
  final taken = capturedValue(before, normal);
  for (final h in hangingPieces(after, mover)) {
    final was = already[h.square] ?? 0;
    if (h.loss <= was || h.loss - taken < 2 || h.capturer == null) continue;
    return (
      'Your ${roleName(h.role)} on ${h.square.name} can be taken.',
      h.capturer!.name + h.square.name,
      Motif.hanging,
    );
  }
  return null;
}

/// A hint for the side to move in [position], from the engine's verdict.
GameHint? hintFor(Position position, PositionEval eval) {
  final bestUci = eval.best?.uci;
  final best = bestUci == null ? null : parseUciMove(position, bestUci);
  if (best == null) return null;
  final mover = position.turn;
  final e = eval.best!.eval;
  final after = position.play(best);

  String idea;
  if (e.isMate && e.matingSide == mover && e.mate!.abs() <= 5) {
    idea = e.mate!.abs() == 1 ? 'There is mate in one.' : 'There is a forced mate in ${e.mate!.abs()}.';
  } else if (position.board.sideAt(best.to) == mover.opposite && seeCapture(position.board, best.from, best.to) >= 2) {
    idea = 'You can win material.';
  } else if (forkTargets(after, best.to).isNotEmpty) {
    idea = 'Look for a double attack.';
  } else if (lineTactic(after, best.to) case final t?) {
    idea = t.isPin ? 'Look for a pin.' : 'Look for a skewer.';
  } else if (hangingPieces(position, mover).firstOrNull case final h?) {
    idea = 'Your ${roleName(h.role)} on ${h.square.name} is in danger.';
  } else if (after.isCheck) {
    idea = 'Start with a check.';
  } else if (position.board.roleAt(best.from) == Role.king && (best.to.file - best.from.file).abs() >= 2) {
    idea = 'Get your king to safety.';
  } else if (position.board.roleAt(best.from) == Role.pawn) {
    idea = 'A pawn move is the key here.';
  } else {
    idea = 'No tactic here: improve your least active piece.';
  }
  return GameHint(idea: idea, uci: standardUci(position, best));
}
