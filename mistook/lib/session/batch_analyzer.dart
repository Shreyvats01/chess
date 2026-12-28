import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:dartchess/dartchess.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:review_core/review_core.dart';
import 'package:stockfish_bridge/stockfish_bridge.dart';

import '../coach/coach_providers.dart';
import '../coach/game_learner.dart';
import '../data/review_store.dart';
import '../engine/engine_leases.dart';
import '../engine/position_analysis.dart';
import '../memory/memory_governor.dart';
import '../providers.dart';
import '../settings/settings.dart';
import '../settings/settings_controller.dart';
import 'review_session.dart';

/// One game for the batch, with the side the player had.
typedef BatchGame = ({ImportedGame game, Side side});

/// Evaluates position [index] of [game]; null when the search was stopped.
typedef PositionAnalyser = Future<PositionEval?> Function(ImportedGame game, int index);

/// Fills in the quick pass of [analysis] for every position still missing,
/// in order. Returns null when [cancelled] says to stop.
Future<GameAnalysis?> quickPass(
  ImportedGame game,
  GameAnalysis analysis,
  PositionAnalyser analyse, {
  bool Function()? cancelled,
  void Function(int index, int total)? onPosition,
}) async {
  final quick = [...analysis.quick];
  final total = quick.length;
  for (var i = 0; i < total; i++) {
    if (quick[i] != null || analysis.full[i] != null) continue;
    onPosition?.call(i, total);
    PositionEval? eval;
    while (eval == null) {
      if (cancelled?.call() ?? false) return null;
      eval = await analyse(game, i);
    }
    quick[i] = eval;
  }
  return GameAnalysis(quick: quick, full: analysis.full);
}

class BatchProgress {
  const BatchProgress({
    required this.total,
    this.done = 0,
    this.learned = 0,
    this.position = 0,
    this.positions = 0,
    this.running = true,
    this.error,
  });

  final int total;
  final int done;

  /// Games the coach learned from in this run (others were known already).
  final int learned;
  final int position, positions;
  final bool running;
  final String? error;

  double get fraction => total == 0 ? 1 : (done + (positions == 0 ? 0 : position / positions)) / total;

  BatchProgress copyWith({
    int? total,
    int? done,
    int? learned,
    int? position,
    int? positions,
    bool? running,
    String? error,
  }) => BatchProgress(
    total: total ?? this.total,
    done: done ?? this.done,
    learned: learned ?? this.learned,
    position: position ?? this.position,
    positions: positions ?? this.positions,
    running: running ?? this.running,
    error: error ?? this.error,
  );
}

/// The engine search the batch uses: a quick pass, depth 12, MultiPV 3.
final batchAnalyserProvider = Provider<PositionAnalyser>((ref) {
  return (game, index) async {
    final settings = ref.read(settingsProvider);
    // Out of sight it takes half the processor: the phone is used for
    // something else, or lies in a pocket.
    final threads = ref.read(memoryProvider).hidden ? math.max(1, settings.threads ~/ 2) : settings.threads;
    final engine = await ref
        .read(engineHostProvider)
        .configured(threads: threads, hashMb: settings.hashMb, priority: MemoryPriority.background);
    final (eval, stopped) = await analysePosition(
      engine,
      game.positions[index],
      startFen: game.isStandardStart ? 'startpos' : game.startFen,
      moves: [for (final p in game.plies.take(index)) p.uci],
      depth: BatchAnalyzer.depth,
      multiPv: BatchAnalyzer.multiPv,
      onStart: (s) => ref.read(batchAnalyzerProvider.notifier)._current = s,
    );
    // A search cut short, to step aside or because the engine was closed, is
    // done again.
    return stopped ? null : eval;
  };
});

final batchAnalyzerProvider = NotifierProvider<BatchAnalyzer, BatchProgress?>(BatchAnalyzer.new);

/// Analyses a list of the player's games in the background (quick pass
/// only), saves each review and hands it to the coach. It steps aside
/// while a game is being reviewed on screen: the engine is shared. What is
/// left is remembered, for when the app is closed before the end.
class BatchAnalyzer extends Notifier<BatchProgress?> {
  static const depth = 12;
  static const multiPv = 3;
  static const _leftKey = 'batch.left';

  int _generation = 0;
  EngineSearch? _current;

  /// Games added while a batch was running, done after it.
  final List<BatchGame> _queued = [];

  @override
  BatchProgress? build() => null;

  bool get running => state?.running ?? false;

  void cancel() {
    _generation++;
    _queued.clear();
    unawaited(_remember(const []));
    _current?.stop();
    _current = null;
    final s = state;
    if (s != null) state = s.copyWith(running: false);
  }

  /// Stops the search in progress; the position is done again when nothing
  /// more pressing needs the engine and the app is in sight.
  void stepAside() => _current?.stop();

  void dismiss() {
    if (!running) state = null;
  }

  Future<void> _remember(List<BatchGame> left) async {
    final prefs = ref.read(sharedPreferencesProvider);
    if (left.isEmpty) {
      await prefs.remove(_leftKey);
      return;
    }
    final s = state!;
    await prefs.setString(
      _leftKey,
      jsonEncode({
        'done': s.done,
        'learned': s.learned,
        'games': [
          for (final g in left) {'pgn': g.game.pgn, 'side': g.side.name},
        ],
      }),
    );
  }

  /// Goes on with the games that were left when the app was closed.
  Future<void> resume() async {
    final text = ref.read(sharedPreferencesProvider).getString(_leftKey);
    if (text == null || running) return;
    try {
      final saved = jsonDecode(text) as Map<String, Object?>;
      final games = <BatchGame>[
        for (final g in (saved['games']! as List<Object?>).cast<Map<String, Object?>>())
          (game: importPgn(g['pgn']! as String), side: Side.values.byName(g['side']! as String)),
      ];
      await run(games, done: saved['done']! as int, learned: saved['learned']! as int);
    } catch (e) {
      debugPrint('The games left to analyse could not be read: $e');
      await _remember(const []);
    }
  }

  /// Analyses [games]. While a batch is running they join its queue. [done]
  /// and [learned] count games of the same batch from before.
  Future<void> run(List<BatchGame> games, {int done = 0, int learned = 0}) async {
    if (games.isEmpty) return;
    if (running) {
      _queued.addAll(games);
      state = state!.copyWith(total: state!.total + games.length);
      return;
    }
    final generation = ++_generation;
    bool cancelled() => generation != _generation;
    state = BatchProgress(total: done + games.length, done: done, learned: learned);
    final queue = [...games];
    await _remember(queue);
    while (queue.isNotEmpty || _queued.isNotEmpty) {
      if (queue.isEmpty) {
        queue.addAll(_queued);
        _queued.clear();
      }
      final g = queue.removeAt(0);
      if (cancelled()) return;
      try {
        if (await _one(g, cancelled)) state = state!.copyWith(learned: state!.learned + 1);
      } catch (e) {
        debugPrint('Batch analysis of a game failed: $e');
        if (cancelled()) return;
        state = state!.copyWith(error: 'Some games could not be analysed.');
      }
      if (cancelled()) return;
      state = state!.copyWith(done: state!.done + 1, position: 0, positions: 0);
      await _remember([...queue, ..._queued]);
      if (cancelled()) return;
      ref.invalidate(recentReviewsProvider);
    }
    state = state!.copyWith(running: false);
    refreshCoachFrom(ref);
  }

  /// Analyses, saves and learns from one game. False when the coach had
  /// already learned from it.
  Future<bool> _one(BatchGame g, bool Function() cancelled) async {
    final game = g.game;
    final id = ReviewStore.gameId(game);
    if (await ref.read(learnedGameProvider(id).future)) return false;
    final settings = ref.read(settingsProvider);
    final store = ref.read(reviewStoreProvider);
    final cached = await store.load(id);
    var analysis = cached?.analysis;
    if (analysis == null || analysis.length != game.plies.length + 1) {
      analysis = GameAnalysis.empty(game.plies.length + 1);
    }
    final analyse = ref.read(batchAnalyserProvider);
    final filled = await quickPass(
      game,
      analysis,
      (game, i) async {
        await _waitForEngine(cancelled);
        if (cancelled()) return null;
        final eval = await analyse(game, i);
        _current = null;
        return eval;
      },
      cancelled: cancelled,
      onPosition: (i, n) => state = state!.copyWith(position: i, positions: n),
    );
    if (filled == null) return false;
    final book = await ref
        .read(bookRepositoryProvider)
        .forGame(
          game,
          polyglotPath: settings.bookSource == BookSource.polyglot ? settings.polyglotPath : null,
          minGames: ref.read(reviewConfigProvider).classification.bookMinGames,
        );
    final review = await reviewInBackground(
      ReviewJob(ref.read(reviewConfigProvider), book, game, filled, settings.reviewSettings(g.side)),
    );
    if (cancelled()) return false;
    if (cached == null || !cached.complete) {
      await store.save(
        game: game,
        analysis: filled,
        review: review,
        engineKey: settings.engineKey,
        complete: false,
        reviewSide: g.side,
      );
    }
    await ref.read(gameLearnerProvider).learn(id: id, game: game, review: review, analysis: filled, side: g.side);
    return true;
  }

  /// Waits while a review on screen, or a game, is using the engine, and
  /// while the app is out of sight without leave to work there.
  Future<void> _waitForEngine(bool Function() cancelled) async {
    while (!cancelled() &&
        (ref.read(memoryProvider).resting ||
            (ref.read(reviewSessionProvider)?.analysing ?? false) ||
            ref.read(engineLeasesProvider).isNotEmpty)) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
  }
}
