import 'package:dartchess/dartchess.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:review_core/review_core.dart';

import '../coach/coach_providers.dart';
import '../coach/coach_service.dart' show Lookalike;
import '../ml/mind_service.dart';
import '../providers.dart';

/// Looks for a past mistake of the player's that the position they are to
/// move in looks like. [previous] is the opponent's last move, and [eval]
/// the engine's verdict on the position.
typedef Recall = Future<Lookalike?> Function(Position position, GamePly? previous, PositionEval eval);

/// Only a chance of a kind the player has missed before is worth asking the
/// coach brain about, so most positions never load it.
final recallProvider = Provider<Recall>(
  (ref) => (position, previous, eval) async {
    final best = eval.best, second = eval.second;
    if (best == null || second == null) return null;
    if (await ref.read(mindInstalledProvider.future) == null) return null;
    final wp = ref.read(reviewConfigProvider).winProbability;
    double ep(EngineLine l) => l.eval.expectedPoints(position.turn, k: wp.k, cpClamp: wp.cpClamp);
    final key = await ref
        .read(coachProvider)
        .knownChance(
          fen: position.fen,
          prevFen: previous?.before.fen,
          prevMove: previous?.uci,
          bestLine: best.pv.isEmpty ? [best.uci] : best.pv,
          epBefore: ep(best),
          gap: (ep(best) - ep(second)).clamp(0.0, 1.0),
        );
    return key == null ? null : ref.read(mindProvider).dejaVu(fen: position.fen, key: key);
  },
);
