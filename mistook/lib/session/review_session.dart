import 'dart:async';
import 'dart:isolate';

import 'package:dartchess/dartchess.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:review_core/review_core.dart';
import 'package:stockfish_bridge/stockfish_bridge.dart';

import '../coach/game_learner.dart';
import '../data/review_store.dart';
import '../engine/position_analysis.dart';
import '../providers.dart';
import '../settings/settings.dart';
import '../settings/settings_controller.dart';

enum SessionStage { loading, quickPass, fullPass, done, cancelled, error }

class AnalysisProgress {
  const AnalysisProgress({required this.full, required this.index, required this.total, this.depth});
  final bool full;
  final int index;
  final int total;
  final int? depth;

  /// "Analyzing move 23 of 71": position k is the one after ply k, and the
  /// user counts plies as moves.
  String get label {
    final moves = total - 1;
    final current = index.clamp(1, moves < 1 ? 1 : moves);
    return full ? 'Refining move $current of $moves' : 'Analyzing move $current of $moves';
  }

  double get fraction => total == 0 ? 1 : (index + 1) / total;
}

class ReviewSession {
  const ReviewSession({
    required this.id,
    required this.game,
    required this.reviewSide,
    required this.analysis,
    required this.stage,
    required this.engineKey,
    this.book,
    this.review,
    this.progress,
    this.error,
    this.stale = false,
  });

  final String id;
  final ImportedGame game;
  final Side reviewSide;
  final GameAnalysis analysis;
  final MemoryOpeningBook? book;
  final GameReview? review;
  final SessionStage stage;
  final AnalysisProgress? progress;
  final String? error;

  /// Cached analysis made with different engine settings.
  final bool stale;
  final String engineKey;

  bool get analysing => stage == SessionStage.quickPass || stage == SessionStage.fullPass;
  bool get hasReview => review != null;

  ReviewSession copyWith({
    Side? reviewSide,
    GameAnalysis? analysis,
    MemoryOpeningBook? book,
    GameReview? Function()? review,
    SessionStage? stage,
    AnalysisProgress? Function()? progress,
    String? Function()? error,
    bool? stale,
    String? engineKey,
  }) => ReviewSession(
    id: id,
    game: game,
    reviewSide: reviewSide ?? this.reviewSide,
    analysis: analysis ?? this.analysis,
    book: book ?? this.book,
    review: review != null ? review() : this.review,
    stage: stage ?? this.stage,
    progress: progress != null ? progress() : this.progress,
    error: error != null ? error() : this.error,
    stale: stale ?? this.stale,
    engineKey: engineKey ?? this.engineKey,
  );
}

/// What a background review computation needs (all sendable).
class ReviewJob {
  ReviewJob(this.config, this.book, this.game, this.analysis, this.settings);
  final ReviewConfig config;
  final MemoryOpeningBook book;
  final ImportedGame game;
  final GameAnalysis analysis;
  final ReviewSettings settings;

  GameReview run() => GameReviewer(config: config, book: book).review(game, analysis, settings);
}

Future<GameReview> reviewInBackground(ReviewJob job) => Isolate.run(job.run);

final reviewSessionProvider = NotifierProvider<ReviewSessionController, ReviewSession?>(ReviewSessionController.new);

/// Drives one game's analysis and review: the quick pass (depth 12,
/// MultiPV 5) for a provisional summary, then the full pass (MultiPV 2 at
/// the chosen strength) refining it live. Only one game is reviewed at a
/// time.
class ReviewSessionController extends Notifier<ReviewSession?> {
  int _generation = 0;
  EngineSearch? _current;
  final Set<String> _pauseReasons = {};
  Completer<void>? _resume;
  bool _reviewQueued = false;
  bool _reviewRunning = false;
  DateTime _lastSave = DateTime.fromMillisecondsSinceEpoch(0);

  static const quickDepth = 12;
  static const quickMultiPv = 5;

  @override
  ReviewSession? build() => null;

  AppSettings get _settings => ref.read(settingsProvider);

  /// Opens [game]: from the cache when possible, otherwise analyses it.
  Future<void> open(ImportedGame game, {Side? reviewSide, bool reanalyse = false}) async {
    final generation = ++_generation;
    _stopCurrent();
    final id = ReviewStore.gameId(game);
    final settings = _settings;
    final store = ref.read(reviewStoreProvider);
    final cached = reanalyse ? null : await store.load(id);
    final side = reviewSide ?? cached?.reviewSide ?? Side.white;
    state = ReviewSession(
      id: id,
      game: game,
      reviewSide: side,
      analysis: GameAnalysis.empty(game.plies.length + 1),
      stage: SessionStage.loading,
      engineKey: settings.engineKey,
    );
    try {
      final book = await ref
          .read(bookRepositoryProvider)
          .forGame(
            game,
            polyglotPath: settings.bookSource == BookSource.polyglot ? settings.polyglotPath : null,
            minGames: ref.read(reviewConfigProvider).classification.bookMinGames,
          );
      if (generation != _generation) return;
      var analysis = cached?.analysis;
      if (analysis != null && analysis.length != game.plies.length + 1) analysis = null;
      state = state!.copyWith(book: book, analysis: analysis ?? state!.analysis);
      if (cached != null && analysis != null && cached.complete) {
        final stale = cached.engineKey != settings.engineKey;
        state = state!.copyWith(stage: SessionStage.done, stale: stale, engineKey: cached.engineKey);
        await _recompute(generation, save: false);
        final r = state?.review;
        if (r != null) await store.updateAccuracies(id, r.white.accuracy, r.black.accuracy);
        ref.invalidate(recentReviewsProvider);
        _learn();
        return;
      }
      await _analyse(generation);
    } catch (e) {
      if (generation != _generation) return;
      state = state?.copyWith(stage: SessionStage.error, error: () => e.toString());
    }
  }

  /// Re-runs the engine with the current settings.
  Future<void> rerun() async {
    final s = state;
    if (s == null) return;
    await open(s.game, reviewSide: s.reviewSide, reanalyse: true);
  }

  void cancel() {
    _generation++;
    _stopCurrent();
    final s = state;
    if (s != null && s.analysing) {
      state = s.copyWith(stage: s.review == null ? SessionStage.cancelled : SessionStage.done, progress: () => null);
      if (s.review != null) unawaited(_save(complete: false));
    }
  }

  void close() {
    cancel();
    state = null;
  }

  void setReviewSide(Side side) {
    final s = state;
    if (s == null || s.reviewSide == side) return;
    state = s.copyWith(reviewSide: side);
    unawaited(_recompute(_generation, save: false));
  }

  /// Classification settings changed: recompute from the cached analysis.
  Future<void> reclassify() async {
    final s = state;
    if (s == null) return;
    final settings = _settings;
    final book = await ref
        .read(bookRepositoryProvider)
        .forGame(
          s.game,
          polyglotPath: settings.bookSource == BookSource.polyglot ? settings.polyglotPath : null,
          minGames: ref.read(reviewConfigProvider).classification.bookMinGames,
        );
    state = state?.copyWith(book: book, stale: state!.stale || settings.engineKey != state!.engineKey);
    await _recompute(_generation, save: false);
  }

  /// Pauses the analysis (app in background, or the engine is needed for
  /// Explore / Retry). The current search is stopped and redone on resume.
  void pause(String reason) {
    if (_pauseReasons.add(reason) && _pauseReasons.length == 1) {
      _resume = Completer<void>();
      _current?.stop();
    }
  }

  void resume(String reason) {
    if (_pauseReasons.remove(reason) && _pauseReasons.isEmpty) {
      _resume?.complete();
      _resume = null;
    }
  }

  Future<void> _waitWhilePaused() async {
    while (_resume != null) {
      await _resume!.future;
    }
  }

  void _stopCurrent() {
    _current?.stop();
    _current = null;
  }

  Future<void> _analyse(int generation) async {
    final settings = _settings;
    // Asked for before every search: the engine may have been closed while
    // the review was paused.
    Future<StockfishEngine> engine() =>
        ref.read(engineHostProvider).configured(threads: settings.threads, hashMb: settings.hashMb);
    final first = await engine();
    if (generation != _generation) return;
    await first.newGame();
    final game = state!.game;
    final n = game.plies.length;
    final startFen = game.isStandardStart ? 'startpos' : game.startFen;
    final ucis = [for (final p in game.plies) p.uci];

    Future<bool> pass({required bool full}) async {
      for (var i = 0; i <= n; i++) {
        if (generation != _generation) return false;
        final existing = full ? state!.analysis.full[i] : state!.analysis.quick[i];
        if (existing != null) continue;
        state = state!.copyWith(
          stage: full ? SessionStage.fullPass : SessionStage.quickPass,
          progress: () =>
              AnalysisProgress(full: full, index: i, total: n + 1, depth: full ? settings.depth : quickDepth),
        );
        while (true) {
          await _waitWhilePaused();
          if (generation != _generation) return false;
          final searcher = await engine();
          if (generation != _generation) return false;
          if (_resume != null) continue;
          final (eval, stopped) = await analysePosition(
            searcher,
            game.positions[i],
            startFen: startFen,
            moves: ucis.sublist(0, i),
            depth: full ? settings.depth : quickDepth,
            movetimeMs: full ? settings.movetimeMs : null,
            multiPv: full ? 2 : quickMultiPv,
            onStart: (s) => _current = s,
          );
          _current = null;
          if (generation != _generation) return false;
          if (stopped && _resume != null) continue; // paused mid-search: redo it
          if (eval == null) {
            if (stopped) continue;
            throw StateError('The engine returned no evaluation for position $i.');
          }
          final a = state!.analysis;
          final quick = [...a.quick];
          final fullList = [...a.full];
          (full ? fullList : quick)[i] = eval;
          state = state!.copyWith(
            analysis: GameAnalysis(quick: quick, full: fullList),
          );
          break;
        }
        if (full) _scheduleReview(generation);
      }
      return true;
    }

    if (!await pass(full: false)) return;
    await _recompute(generation, save: true);
    if (!await pass(full: true)) return;
    state = state!.copyWith(
      stage: SessionStage.done,
      progress: () => null,
      stale: false,
      engineKey: settings.engineKey,
    );
    await _recompute(generation, save: false);
    await _save(complete: true);
    ref.invalidate(recentReviewsProvider);
    _learn();
  }

  /// Hands a finished review of the player's own game to the coach. The
  /// review never depends on it, so failures are only logged.
  void _learn() {
    final s = state;
    final review = s?.review;
    if (s == null || review == null || !s.analysis.fullComplete) return;
    unawaited(() async {
      try {
        await ref
            .read(gameLearnerProvider)
            .learnIfOwn(id: s.id, game: s.game, review: review, analysis: s.analysis, side: s.reviewSide);
      } catch (e) {
        debugPrint('Coach could not learn from ${s.id}: $e');
      }
    }());
  }

  /// Recomputes the review at most a few times a second while the full pass
  /// refines evaluations.
  void _scheduleReview(int generation) {
    _reviewQueued = true;
    if (_reviewRunning) return;
    unawaited(() async {
      while (_reviewQueued && generation == _generation) {
        _reviewQueued = false;
        await _recompute(generation, save: DateTime.now().difference(_lastSave) > const Duration(seconds: 5));
        await Future<void>.delayed(const Duration(milliseconds: 400));
      }
    }());
  }

  Future<void> _recompute(int generation, {required bool save}) async {
    final s = state;
    if (s == null || s.book == null) return;
    if (!s.analysis.quickComplete && !s.analysis.fullComplete) return;
    _reviewRunning = true;
    try {
      final review = await reviewInBackground(
        ReviewJob(ref.read(reviewConfigProvider), s.book!, s.game, s.analysis, _settings.reviewSettings(s.reviewSide)),
      );
      if (generation != _generation || state == null || state!.id != s.id) return;
      state = state!.copyWith(review: () => review);
      if (save) await _save(complete: false);
    } finally {
      _reviewRunning = false;
    }
  }

  Future<void> _save({required bool complete}) async {
    final s = state;
    if (s == null) return;
    _lastSave = DateTime.now();
    await ref
        .read(reviewStoreProvider)
        .save(
          game: s.game,
          analysis: s.analysis,
          review: s.review,
          engineKey: s.engineKey,
          complete: complete,
          reviewSide: s.reviewSide,
        );
    ref.invalidate(recentReviewsProvider);
  }
}
