import 'dart:math' as math;

import 'package:dartchess/dartchess.dart';

import 'analysis.dart';
import 'classification.dart';
import 'config.dart';
import 'divider.dart';
import 'explain.dart';
import 'game.dart';
import 'summary.dart';

/// Whether the player went wrong at a moment or got a hard one right.
enum MomentKind { mistake, found }

/// One of a player's moments in a reviewed game, with what the coach needs
/// to learn from it: the position, the engine's line, the refutation and how
/// much was at stake. Moves are in standard UCI.
class TrainingMoment {
  const TrainingMoment({
    required this.kind,
    required this.ply,
    required this.fen,
    required this.played,
    required this.best,
    required this.bestLine,
    required this.punishLine,
    required this.accepted,
    required this.epBefore,
    required this.epLoss,
    required this.onlyMoveGap,
    required this.moveClass,
    required this.phase,
    required this.note,
    this.prevFen,
    this.prevMove,
    this.motif,
    this.clockMs,
    this.extra = false,
  });

  final MomentKind kind;
  final int ply;

  /// Before the player's move.
  final String fen;

  /// The position before the opponent's last move, and that move: a drill
  /// starts there so the player sees what just happened.
  final String? prevFen, prevMove;
  final String played, best;

  /// The engine's line from [fen], starting with [best].
  final List<String> bestLine;

  /// The engine's line after [played], starting with the opponent's reply.
  final List<String> punishLine;

  /// Other first moves about as good as [best].
  final List<String> accepted;

  /// The player's expected points before the move, and what the move lost.
  final double epBefore, epLoss;

  /// Expected points between the best and second-best moves: large when only
  /// one move works.
  final double onlyMoveGap;
  final MoveClass moveClass;
  final GamePhase phase;
  final Motif? motif;
  final int? clockMs;

  /// The review's comment on the move.
  final String note;

  /// A found moment past [MomentOptions.maxFound]: it earns nothing, but it
  /// counts as a chance the player took.
  final bool extra;

  TrainingMoment _asExtra() => TrainingMoment(
    kind: kind,
    ply: ply,
    fen: fen,
    prevFen: prevFen,
    prevMove: prevMove,
    played: played,
    best: best,
    bestLine: bestLine,
    punishLine: punishLine,
    accepted: accepted,
    epBefore: epBefore,
    epLoss: epLoss,
    onlyMoveGap: onlyMoveGap,
    moveClass: moveClass,
    phase: phase,
    motif: motif,
    clockMs: clockMs,
    note: note,
    extra: true,
  );
}

/// Thresholds for [trainingMoments].
class MomentOptions {
  const MomentOptions({this.minLoss = 0.08, this.criticalGap = 0.15, this.acceptMargin = 0.03, this.maxFound = 3});

  /// A move that loses at least this much is a mistake to learn from.
  final double minLoss;

  /// A best move this far ahead of the next one is a critical find.
  final double criticalGap;

  /// Other moves within this much of the best also count as solutions.
  final double acceptMargin;

  /// At most this many found moments per game are credited (the hardest);
  /// the others are marked [TrainingMoment.extra].
  final int maxFound;
}

/// The moments in [review] where [side] made a mistake or found the only
/// good move, in game order.
List<TrainingMoment> trainingMoments(
  ImportedGame game,
  GameReview review,
  GameAnalysis analysis,
  Side side, {
  required WinProbabilityConfig winProbability,
  MomentOptions options = const MomentOptions(),
}) {
  final wp = winProbability;
  double ep(EngineLine l) => l.eval.expectedPoints(side, k: wp.k, cpClamp: wp.cpClamp);
  final mistakes = <TrainingMoment>[];
  final found = <TrainingMoment>[];
  for (final m in review.moves) {
    if (m.side != side || m.moveClass == MoveClass.book || m.moveClass == MoveClass.forced) continue;
    final before = analysis.at(m.ply - 1);
    final best = before?.best;
    if (before == null || best == null) continue;
    final ply = game.plies[m.ply - 1];
    final bestEp = ep(best);
    final second = before.second;
    final gap = second == null ? 0.0 : math.max(0.0, bestEp - ep(second));
    final played = m.uci;
    final isMistake = m.epLoss >= options.minLoss && played != best.uci;
    final isFound = !isMistake && played == best.uci && gap >= options.criticalGap;
    if (!isMistake && !isFound) continue;
    final prev = m.ply >= 2 ? game.plies[m.ply - 2] : null;
    final moment = TrainingMoment(
      kind: isMistake ? MomentKind.mistake : MomentKind.found,
      ply: m.ply,
      fen: ply.before.fen,
      prevFen: prev?.before.fen,
      prevMove: prev?.uci,
      played: played,
      best: best.uci,
      bestLine: best.pv.isEmpty ? [best.uci] : best.pv,
      punishLine: isMistake ? (analysis.at(m.ply)?.best?.pv ?? const []) : const [],
      accepted: [
        for (final l in before.lines.skip(1))
          if (ep(l) >= bestEp - options.acceptMargin) l.uci,
      ],
      epBefore: m.epBefore,
      epLoss: m.epLoss,
      onlyMoveGap: gap,
      moveClass: m.moveClass,
      phase: m.phase,
      motif: m.motif,
      clockMs: m.clockMs,
      note: m.comment,
    );
    (isMistake ? mistakes : found).add(moment);
  }
  found.sort((a, b) => b.onlyMoveGap.compareTo(a.onlyMoveGap));
  return [
    ...mistakes,
    ...found.take(options.maxFound),
    for (final m in found.skip(options.maxFound)) m._asExtra(),
  ]..sort((a, b) => a.ply.compareTo(b.ply));
}
