import 'dart:async';
import 'dart:convert';

import 'package:dartchess/dartchess.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:review_core/review_core.dart';

import '../coach/game_learner.dart';
import '../data/review_store.dart';
import '../engine/engine_leases.dart';
import '../providers.dart';
import '../session/batch_analyzer.dart';
import '../session/review_session.dart';
import '../settings/settings_controller.dart';
import 'bot.dart';
import 'game_record.dart';
import 'play_setup.dart';
import 'time_control.dart';

/// Makes the opponent for a game. Tests replace it.
final botFactoryProvider = Provider<Bot Function(PlaySetup setup)>((ref) {
  return (setup) => StockfishBot(
    rating: setup.botRating,
    engine: () {
      final s = ref.read(settingsProvider);
      return ref.read(engineHostProvider).configured(threads: s.threads, hashMb: s.hashMb);
    },
  );
});

/// The game in progress, or the one that just ended; null before the first.
final playControllerProvider = NotifierProvider<PlayController, PlayState?>(PlayController.new);

/// A game the app was closed in the middle of, to resume.
final savedGameProvider = Provider<PlaySnapshot?>((ref) {
  ref.watch(playControllerProvider.select((s) => s?.moves.length));
  final raw = ref.watch(sharedPreferencesProvider).getString(PlayController.savedKey);
  if (raw == null) return null;
  try {
    return PlaySnapshot.fromJson((jsonDecode(raw) as Map).cast<String, Object?>());
  } catch (_) {
    return null;
  }
});

/// What the game screen shows.
@immutable
class PlayState {
  const PlayState({
    required this.setup,
    required this.botName,
    required this.position,
    required this.moves,
    this.clock,
    this.outcome,
    this.botThinking = false,
    this.error,
    this.takebacks = 0,
    this.drawDeclinedAt,
    this.reviewId,
  });

  final PlaySetup setup;
  final String botName;
  final Position position;
  final List<PlayedMove> moves;

  /// Null in a game without a clock.
  final GameClock? clock;
  final GameResult? outcome;
  final bool botThinking;

  /// Why the bot could not move (the engine failed).
  final String? error;
  final int takebacks;

  /// The ply at which the bot last declined a draw.
  final int? drawDeclinedAt;

  /// The saved game's review id, once it has ended.
  final String? reviewId;

  Side get you => setup.side;
  bool get over => outcome != null;
  bool get yourTurn => !over && position.turn == you && !botThinking;
  NormalMove? get lastMove => moves.isEmpty ? null : moves.last.move;

  /// Takebacks: with guidance on, once you have moved.
  bool get canTakeBack => !over && setup.guidance.takebacks && moves.any((m) => m.after.turn != you);

  /// A draw offer: after move 10, and not within 10 plies of one declined.
  bool get canOfferDraw =>
      !over && moves.length >= 20 && (drawDeclinedAt == null || moves.length >= drawDeclinedAt! + 10);

  /// Before you have made a move, leaving the game aborts it.
  bool get canAbort => !over && !moves.any((m) => m.after.turn != you);
}

/// A game in progress, as saved between app runs.
class PlaySnapshot {
  const PlaySnapshot({
    required this.setup,
    required this.startFen,
    required this.ucis,
    required this.clocks,
    required this.takebacks,
    required this.startedAt,
  });

  final PlaySetup setup;
  final String startFen;
  final List<String> ucis;

  /// The mover's clock after each move, in milliseconds (empty if untimed).
  final List<int> clocks;
  final int takebacks;
  final DateTime startedAt;

  Map<String, Object?> toJson() => {
    'v': 1,
    'setup': setup.toJson(),
    'fen': startFen,
    'moves': ucis,
    'clocks': clocks,
    'takebacks': takebacks,
    'started': startedAt.toUtc().toIso8601String(),
  };

  static PlaySnapshot fromJson(Map<String, Object?> json) => PlaySnapshot(
    setup: PlaySetup.fromJson((json['setup']! as Map).cast<String, Object?>()),
    startFen: json['fen']! as String,
    ucis: (json['moves']! as List).cast<String>(),
    clocks: (json['clocks'] as List? ?? const []).cast<int>(),
    takebacks: json['takebacks'] as int? ?? 0,
    startedAt: DateTime.parse(json['started']! as String),
  );
}

/// Runs a game against a bot: moves, clocks, the bot's turns, takebacks,
/// draws and resignation. A finished game is saved as a review straight
/// away, then analysed and learned from in the background.
class PlayController extends Notifier<PlayState?> {
  static const savedKey = 'play.current';
  static const _lease = 'play';

  GameRecord? _record;
  GameClock? _clock;
  Bot? _bot;
  BotMove? _lastBotMove;
  Timer? _flagTimer;
  int _generation = 0;
  DateTime _startedAt = DateTime.now();

  /// The clock before each move: (white, black), for takebacks.
  final List<(Duration, Duration)> _clockHistory = [];

  @override
  PlayState? build() {
    ref.onDispose(() {
      _flagTimer?.cancel();
      _bot?.cancel();
    });
    return null;
  }

  /// Starts a new game.
  Future<void> start(PlaySetup setup) => _begin(setup);

  /// Resumes the game saved when the app was closed. Throws if it no
  /// longer replays (it is then forgotten).
  Future<void> resume(PlaySnapshot saved) => _begin(saved.setup, saved: saved);

  Future<void> _begin(PlaySetup setup, {PlaySnapshot? saved}) async {
    _stop();
    final generation = ++_generation;
    final control = setup.control;
    final clock = control.timed ? GameClock(control) : null;
    _clockHistory.clear();
    var takebacks = 0;
    GameRecord record;
    if (saved == null) {
      record = GameRecord(Chess.initial);
    } else {
      try {
        record = GameRecord(Chess.fromSetup(Setup.parseFen(saved.startFen)));
        var white = control.base ?? Duration.zero, black = white;
        var c = 0;
        for (final uci in saved.ucis) {
          _clockHistory.add((white, black));
          final mover = record.turn;
          final after = clock != null && c < saved.clocks.length ? Duration(milliseconds: saved.clocks[c++]) : null;
          record.playUci(uci, clock: after);
          if (after != null && mover == Side.white) white = after;
          if (after != null && mover == Side.black) black = after;
        }
        clock?.restore(white: white, black: black);
        takebacks = saved.takebacks;
      } catch (_) {
        await _clearSaved();
        rethrow;
      }
    }
    _record = record;
    _clock = clock;
    _bot = ref.read(botFactoryProvider)(setup);
    _lastBotMove = null;
    _startedAt = saved?.startedAt ?? DateTime.now();
    ref.read(engineLeasesProvider.notifier).acquire(_lease);
    ref.read(reviewSessionProvider.notifier).pause(_lease);
    state = PlayState(
      setup: setup,
      botName: _bot!.name,
      position: record.position,
      moves: record.moves,
      clock: clock,
      takebacks: takebacks,
    );
    await _persist();
    if (generation != _generation) return;
    _startClock();
    if (record.turn != setup.side) await _botTurn(generation);
  }

  /// Plays your move. Ignored when it is not your turn or the move is
  /// illegal.
  Future<void> move(NormalMove move) async {
    final s = state, record = _record;
    if (s == null || record == null || !s.yourTurn) return;
    if (!record.position.isLegal(move)) return;
    if (_flagged()) return;
    _play(move);
    if (state!.over) return;
    await _botTurn(_generation);
  }

  /// Asks the bot to move again after an engine failure.
  Future<void> retry() async {
    final s = state;
    if (s == null || s.over || s.position.turn == s.you || s.botThinking) return;
    _startClock();
    await _botTurn(_generation);
  }

  /// Takes back your last move (and the bot's reply, if it has made one).
  Future<void> takeBack() async {
    final s = state, record = _record;
    if (s == null || record == null || !s.canTakeBack) return;
    _generation++;
    _bot?.cancel();
    final plies = record.turn == s.you ? 2 : 1;
    final keep = record.length - plies;
    record.undo(plies);
    final (white, black) = _clockHistory[keep];
    _clockHistory.removeRange(keep, _clockHistory.length);
    _clock?.restore(white: white, black: black);
    _lastBotMove = null;
    _emit(botThinking: false, takebacks: s.takebacks + 1, error: null);
    _startClock();
    await _persist();
  }

  /// Offers a draw. Returns whether the bot accepted.
  bool offerDraw() {
    final s = state, record = _record, bot = _bot;
    if (s == null || record == null || bot == null || !s.canOfferDraw) return false;
    final accepted = bot.acceptsDraw(_turnFor(record), _lastBotMove);
    if (accepted) {
      _finish(const GameResult(GameEnd.agreement));
    } else {
      _emit(drawDeclinedAt: record.length);
    }
    return accepted;
  }

  void resign() {
    final s = state;
    if (s == null || s.over) return;
    _finish(GameResult(GameEnd.resignation, winner: s.you.opposite));
  }

  /// Leaves a game no one has moved in yet; nothing is saved.
  Future<void> abort() async {
    final s = state;
    if (s == null || !s.canAbort) return;
    _stop();
    state = null;
    await _clearSaved();
  }

  /// Stops the clock while the app is in the background.
  void pauseClock() {
    _clock?.pause();
    _flagTimer?.cancel();
    unawaited(_persist());
  }

  void resumeClock() {
    final s = state;
    if (s == null || s.over) return;
    _startClock();
  }

  /// Forgets a finished game (back to the new-game screen).
  void close() {
    if (state?.over ?? false) state = null;
  }

  // ------------------------------------------------------------ internals

  BotTurn _turnFor(GameRecord record) => BotTurn(
    startFen: record.start.fen,
    ucis: record.ucis,
    position: record.position,
    timeLeft: _clock?.remaining(record.turn),
    increment: state?.setup.control.increment ?? Duration.zero,
  );

  Future<void> _botTurn(int generation) async {
    final record = _record, bot = _bot;
    if (record == null || bot == null || state == null || state!.over) return;
    _emit(botThinking: true, error: null);
    BotMove? reply;
    try {
      reply = await bot.choose(_turnFor(record));
    } catch (e) {
      if (generation != _generation || state == null) return;
      // Not the bot's fault on the clock: stop it until the retry.
      _clock?.pause();
      _flagTimer?.cancel();
      _emit(botThinking: false, error: 'The engine could not move: $e');
      return;
    }
    if (generation != _generation || state == null || state!.over) return;
    if (reply == null) {
      _emit(botThinking: false);
      return;
    }
    if (_flagged()) return;
    try {
      final move = Move.parse(reply.uci);
      if (move is! NormalMove || !record.position.isLegal(move)) throw ArgumentError(reply.uci);
      _lastBotMove = reply;
      _play(move, bot: true);
    } catch (_) {
      _clock?.pause();
      _flagTimer?.cancel();
      _emit(botThinking: false, error: 'The engine played an illegal move (${reply.uci}).');
    }
  }

  /// Plays [move] for the side to move: presses its clock, then ends the
  /// game if the rules say so.
  void _play(NormalMove move, {bool bot = false}) {
    final record = _record!;
    final mover = record.turn;
    final clock = _clock;
    _clockHistory.add(clock == null ? (Duration.zero, Duration.zero) : (clock.remaining(Side.white), clock.remaining(Side.black)));
    final after = clock?.press(mover);
    record.play(move, clock: after);
    final outcome = record.automaticOutcome();
    _emit(botThinking: false);
    if (outcome != null) {
      _finish(outcome);
      return;
    }
    _startClock();
    unawaited(_persist());
  }

  /// Runs the clock of the side to move, once both sides have moved.
  void _startClock() {
    final clock = _clock, record = _record;
    _flagTimer?.cancel();
    if (clock == null || record == null || state == null || state!.over) return;
    if (record.length < 2) {
      clock.pause();
      return;
    }
    final side = record.turn;
    clock.start(side);
    _flagTimer = Timer(clock.remaining(side) + const Duration(milliseconds: 20), _flagged);
  }

  /// Ends the game if the side to move has run out of time.
  bool _flagged() {
    final clock = _clock, record = _record;
    if (clock == null || record == null || state == null || state!.over) return false;
    final side = clock.running;
    if (side == null || !clock.flagged(side)) return false;
    _finish(record.timeoutOutcome(side));
    return true;
  }

  void _finish(GameResult outcome) {
    final record = _record, s = state;
    if (record == null || s == null || s.over) return;
    _generation++;
    _bot?.cancel();
    _flagTimer?.cancel();
    _clock?.pause();
    _releaseEngine();
    _emit(botThinking: false, outcome: outcome);
    unawaited(_save(record, s.setup, outcome));
  }

  Future<void> _save(GameRecord record, PlaySetup setup, GameResult outcome) async {
    await _clearSaved();
    if (record.length == 0 || !ref.mounted) return;
    final you = _playerName();
    final botName = '${_bot?.name ?? 'Bot'} ${setup.botRating}';
    final pgn = record.toPgn(
      headers: playedGameHeaders(
        date: _startedAt,
        white: setup.side == Side.white ? you : botName,
        black: setup.side == Side.white ? botName : you,
        whiteElo: setup.side == Side.white ? null : setup.botRating,
        blackElo: setup.side == Side.white ? setup.botRating : null,
        control: setup.control,
        player: setup.side,
      ),
      outcome: outcome,
    );
    try {
      final game = importPgn(pgn);
      final store = ref.read(reviewStoreProvider);
      final id = ReviewStore.gameId(game);
      await store.save(
        game: game,
        analysis: GameAnalysis.empty(game.plies.length + 1),
        review: null,
        engineKey: '',
        complete: false,
        reviewSide: setup.side,
      );
      if (!ref.mounted) return;
      if (state?.outcome == outcome) state = _copy(reviewId: id);
      ref.invalidate(recentReviewsProvider);
      unawaited(ref.read(batchAnalyzerProvider.notifier).run([(game: game, side: setup.side)]));
    } catch (e) {
      debugPrint('Saving the game failed: $e');
    }
  }

  String _playerName() {
    for (final u in savedUsernames(ref)) {
      if (u.trim().isNotEmpty) return u.trim();
    }
    return 'You';
  }

  Future<void> _persist() async {
    final s = state, record = _record;
    if (s == null || record == null || s.over) return;
    final snapshot = PlaySnapshot(
      setup: s.setup,
      startFen: record.start.fen,
      ucis: record.ucis,
      clocks: [for (final m in record.moves) if (m.clock != null) m.clock!.inMilliseconds],
      takebacks: s.takebacks,
      startedAt: _startedAt,
    );
    await ref.read(sharedPreferencesProvider).setString(savedKey, jsonEncode(snapshot.toJson()));
  }

  Future<void> _clearSaved() => ref.read(sharedPreferencesProvider).remove(savedKey);

  void _releaseEngine() {
    ref.read(engineLeasesProvider.notifier).release(_lease);
    ref.read(reviewSessionProvider.notifier).resume(_lease);
  }

  void _stop() {
    _generation++;
    _bot?.cancel();
    _flagTimer?.cancel();
    _clock?.pause();
    _releaseEngine();
  }

  void _emit({bool? botThinking, Object? error = _keep, GameResult? outcome, int? takebacks, int? drawDeclinedAt}) {
    state = _copy(
      botThinking: botThinking,
      error: error,
      outcome: outcome,
      takebacks: takebacks,
      drawDeclinedAt: drawDeclinedAt,
    );
  }

  static const _keep = Object();

  PlayState _copy({
    bool? botThinking,
    Object? error = _keep,
    GameResult? outcome,
    int? takebacks,
    int? drawDeclinedAt,
    String? reviewId,
  }) {
    final s = state!, record = _record!;
    return PlayState(
      setup: s.setup,
      botName: s.botName,
      position: record.position,
      moves: record.moves,
      clock: _clock,
      outcome: outcome ?? s.outcome,
      botThinking: botThinking ?? s.botThinking,
      error: identical(error, _keep) ? s.error : error as String?,
      takebacks: takebacks ?? s.takebacks,
      drawDeclinedAt: drawDeclinedAt ?? s.drawDeclinedAt,
      reviewId: reviewId ?? s.reviewId,
    );
  }
}
