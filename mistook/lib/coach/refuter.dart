import 'dart:async';

import 'package:dartchess/dartchess.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:review_core/review_core.dart';

import '../engine/engine_leases.dart';
import '../play/position_judge.dart';
import '../providers.dart';
import '../session/batch_analyzer.dart';
import '../session/review_session.dart';
import '../settings/settings_controller.dart';

/// Finds what a wrong answer runs into, while a drill is open.
final refuterProvider = Provider.autoDispose<Refuter>((ref) {
  final refuter = Refuter(ref);
  ref.onDispose(refuter.dispose);
  return refuter;
});

class Refuter {
  Refuter(this._ref) : _judge = _ref.read(refuterJudgeProvider);

  final Ref _ref;
  final PositionJudge _judge;

  static const _lease = 'refute';

  /// How long the engine looks. The best reply to a mistake is rarely deep.
  static const searchMs = 300;
  static const searchDepth = 18;

  /// How long the player waits at most, should the engine still be starting.
  static const patience = Duration(milliseconds: 1500);

  /// Starts the engine, so that the first wrong answer does not wait for it.
  Future<void> warm() async {
    try {
      await _ref.read(refuterEngineProvider)();
    } catch (e) {
      debugPrint('No engine to answer wrong moves with: $e');
    }
  }

  /// The reply to [move], and a sentence about it; null when the engine is
  /// not there in time or has nothing to say.
  Future<Punishment?> answer(Position before, NormalMove move, {required List<NormalMove> solutions}) async {
    final leases = _ref.read(engineLeasesProvider.notifier);
    final review = _ref.read(reviewSessionProvider.notifier);
    // Reviews in the background make way, and go on right after.
    leases.acquire(_lease);
    review.pause(_lease);
    _ref.read(batchAnalyzerProvider.notifier).stepAside();
    try {
      final after = await _judge
          .judge(
            startFen: before.fen,
            ucis: [standardUci(before, move)],
            position: before.play(move),
            depth: searchDepth,
            movetimeMs: searchMs,
          )
          .timeout(patience);
      return after == null ? null : punish(before: before, played: move, after: after, solutions: solutions);
    } catch (e) {
      debugPrint('The wrong move stays unanswered: $e');
      return null;
    } finally {
      _judge.cancel();
      review.resume(_lease);
      leases.release(_lease);
    }
  }

  void dispose() => _judge.cancel();
}

/// The engine for this: the shared Stockfish with the user's settings.
final refuterEngineProvider = Provider(
  (ref) => () {
    final s = ref.read(settingsProvider);
    return ref.read(engineHostProvider).configured(threads: s.threads, hashMb: s.hashMb);
  },
);

/// Judges a wrong answer. Tests replace it.
final refuterJudgeProvider = Provider<PositionJudge>((ref) => EngineJudge(ref.read(refuterEngineProvider)));
