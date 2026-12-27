import 'dart:async';

import 'package:dartchess/dartchess.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:review_core/review_core.dart';
import 'package:stockfish_bridge/stockfish_bridge.dart';

import '../coach/coach_providers.dart';
import '../coach/coach_service.dart' show HabitKind, HabitStatus, Habits;
import '../engine/position_analysis.dart';
import '../memory/memory_governor.dart';
import '../providers.dart';
import '../settings/settings_controller.dart';
import 'game_coach.dart';

/// Quick full-strength searches for the coach during a game: the blunder
/// check, hints and commentary.
abstract class PositionJudge {
  /// The engine's verdict on [position], reached from [startFen] by [ucis].
  /// Null when the search was cancelled before it found anything.
  Future<PositionEval?> judge({
    required String startFen,
    required List<String> ucis,
    required Position position,
    required int depth,
    int multiPv = 1,
    int? movetimeMs,
  });

  /// Stops every search this judge started.
  void cancel();
}

/// The game's Stockfish, at full strength. Searches queue behind the bot's.
class EngineJudge implements PositionJudge {
  EngineJudge(this.engine);

  final Future<StockfishEngine> Function() engine;
  final Set<EngineSearch> _running = {};

  @override
  Future<PositionEval?> judge({
    required String startFen,
    required List<String> ucis,
    required Position position,
    required int depth,
    int multiPv = 1,
    int? movetimeMs,
  }) async {
    final terminal = terminalEval(position);
    if (terminal != null) return PositionEval(eval: terminal);
    final e = await engine();
    EngineSearch? search;
    try {
      final (eval, _) = await analysePosition(
        e,
        position,
        startFen: startFen,
        moves: ucis,
        depth: depth,
        movetimeMs: movetimeMs,
        multiPv: multiPv,
        onStart: (s) => _running.add(search = s),
      );
      return eval;
    } finally {
      _running.remove(search);
    }
  }

  @override
  void cancel() {
    for (final s in _running.toList()) {
      s.stop();
    }
    _running.clear();
  }
}

/// The engine for games: the shared Stockfish with the user's settings.
Future<StockfishEngine> playEngine(Ref ref) {
  final s = ref.read(settingsProvider);
  return ref.read(engineHostProvider).configured(threads: s.threads, hashMb: s.hashMb, priority: MemoryPriority.game);
}

/// Makes the judge for a game. Tests replace it.
final positionJudgeProvider = Provider<PositionJudge Function()>(
  (ref) =>
      () => EngineJudge(() => playEngine(ref)),
);

/// The pattern the blunder check names for each idea a habit can be about.
const _patterns = {
  'loose': Motif.hanging,
  'fork': Motif.fork,
  'pin': Motif.pin,
  'skewer': Motif.skewer,
  'back_rank': Motif.backRank,
  'mate': Motif.mate,
  'mate_in_one': Motif.mate,
};

/// The habits the blunder check watches for: things still being allowed.
Map<Motif, String> watchedHabits(Habits habits) => {
  // The most costly come first, and give a shared pattern its name.
  for (final h in habits.habits.reversed)
    if (h.kind == HabitKind.allowed && h.status != HabitStatus.fixed && !h.dormant) ?_patterns[h.motif]: h.label,
};

/// The coach's ratings that set how strict the blunder check is, and the
/// habits it stays strict on. Without the coach (or before it knows the
/// skill), the check is at its strictest.
final trainingWheelsProvider = FutureProvider<TrainingWheels>((ref) async {
  try {
    final p = await ref.watch(progressProvider.future);
    final skill = p.skills.where((s) => s.id == 'blunder_check').firstOrNull;
    final habits = await ref.watch(habitsEnabledProvider.future)
        ? watchedHabits(await ref.watch(habitsProvider.future))
        : const <Motif, String>{};
    return TrainingWheels(
      skill: skill?.rating,
      overall: p.rating,
      provisional: skill?.provisional ?? true,
      habits: habits,
    );
  } catch (_) {
    return const TrainingWheels();
  }
});
