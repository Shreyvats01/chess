import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:dartchess/dartchess.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:review_core/review_core.dart';

import '../coach/coach_providers.dart';
import '../coach/coach_service.dart' show Lookalike;
import '../coach/game_learner.dart';
import '../data/review_store.dart';
import '../engine/engine_leases.dart';
import '../ml/mind_service.dart';
import '../providers.dart';
import '../session/batch_analyzer.dart';
import '../session/review_session.dart';
import '../settings/settings_controller.dart';
import 'assists.dart';
import 'bot.dart';
import 'deja_vu.dart';
import 'game_coach.dart';
import 'game_record.dart';
import 'human_bot.dart';
import 'nemesis.dart';
import 'rival.dart';
import 'shadow.dart';
import 'play_setup.dart';
import 'position_judge.dart';
import 'time_control.dart';

/// Makes the opponent for a game. Tests replace it.
final botFactoryProvider = Provider<Bot Function(PlaySetup setup)>((ref) {
  return (setup) => switch (setup.opponent) {
    Opponent.coach => StockfishBot(rating: setup.botRating, engine: () => playEngine(ref)),
    Opponent.human => HumanBot(rating: setup.botRating, mind: ref.read(mindProvider)),
    Opponent.shadow || Opponent.nextLevel => switch (ref.read(mindFingerprintProvider).value) {
      final f? => shadowBot(
        mind: ref.read(mindProvider),
        fingerprint: f,
        phases: ref.read(reviewConfigProvider).phases,
        control: setup.control,
        repertoire: () => ref.read(repertoireProvider(setup.side.opposite).future),
        boost: setup.opponent == Opponent.nextLevel ? nextLevelBoost : 0,
        name: setup.opponent.label,
      ),
      // No fingerprint yet: the network at the chosen rating.
      null => HumanBot(rating: setup.botRating, mind: ref.read(mindProvider), name: setup.opponent.label),
    },
    Opponent.rival => switch (ref.read(mindRivalProvider).value) {
      final r? => rivalBot(mind: ref.read(mindProvider), rival: r, phases: ref.read(reviewConfigProvider).phases),
      null => HumanBot(rating: setup.botRating, mind: ref.read(mindProvider), name: setup.opponent.label),
    },
    Opponent.nemesis => NemesisBot(
      rating: setup.botRating,
      mind: ref.read(mindProvider),
      you:
          ref.read(mindFingerprintProvider).value?.groups.where((g) => g.group == 'all').firstOrNull?.rating ??
          setup.botRating,
      phases: ref.read(reviewConfigProvider).phases,
    ),
  };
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
    this.pending,
    this.hint,
    this.hintLevel = 0,
    this.hintLoading = false,
    this.comment,
    this.caught = 0,
    this.hintsUsed = 0,
    this.notice,
    this.recall,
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

  /// Your move while the blunder check looks at it, or after it stopped it.
  final PendingMove? pending;

  /// A hint for your move: [hintLevel] 1 shows the idea, 2 the piece and 3
  /// the move.
  final GameHint? hint;
  final int hintLevel;
  final bool hintLoading;

  /// The coach's word on your last move.
  final CoachLine? comment;

  /// Moves the blunder check stopped, and hints shown, this game.
  final int caught;
  final int hintsUsed;

  /// A passing message ("No hint right now"), until your next move.
  final String? notice;

  /// A past mistake of yours that this position looks like, until your move.
  final Lookalike? recall;

  Side get you => setup.side;
  bool get over => outcome != null;
  bool get checking => pending != null && pending!.verdict == null;

  /// The engine is at work on a move, the bot's or yours.
  bool get thinking => botThinking || checking || hintLoading;
  bool get yourTurn => !over && position.turn == you && !botThinking && pending == null;
  NormalMove? get lastMove => pending?.move ?? (moves.isEmpty ? null : moves.last.move);

  /// What the board shows: your move while it is checked or questioned.
  Position get board => pending?.after ?? position;

  /// Takebacks: with guidance on, once you have moved.
  bool get canTakeBack => !over && pending == null && setup.guidance.takebacks && moves.any((m) => m.after.turn != you);

  /// A hint, when the coach gives them and it is your move.
  bool get canHint => yourTurn && setup.guidance.givesHints && hintLevel < 3 && !hintLoading;

  /// A draw offer: after move 10, and not within 10 plies of one declined.
  bool get canOfferDraw =>
      !over && moves.length >= 20 && (drawDeclinedAt == null || moves.length >= drawDeclinedAt! + 10);

  /// Before you have made a move, leaving the game aborts it.
  bool get canAbort => !over && !moves.any((m) => m.after.turn != you);
}

/// Your move while the blunder check looks at it ([verdict] null), or once
/// it has stopped it.
@immutable
class PendingMove {
  const PendingMove(this.move, this.after, {this.verdict, this.habit});
  final NormalMove move;
  final Position after;
  final MoveVerdict? verdict;

  /// The habit it would repeat: "You walk into forks".
  final String? habit;
}

/// One line of coach commentary.
@immutable
class CoachLine {
  const CoachLine(this.text, this.moveClass);
  final String text;
  final MoveClass moveClass;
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
    this.assists = const GameAssists(),
  });

  final PlaySetup setup;
  final String startFen;
  final List<String> ucis;

  /// The mover's clock after each move, in milliseconds (empty if untimed).
  final List<int> clocks;
  final int takebacks;
  final DateTime startedAt;

  /// The help used so far.
  final GameAssists assists;

  Map<String, Object?> toJson() => {
    'v': 1,
    'setup': setup.toJson(),
    'fen': startFen,
    'moves': ucis,
    'clocks': clocks,
    'takebacks': takebacks,
    'started': startedAt.toUtc().toIso8601String(),
    if (!assists.isEmpty) 'assists': assists.toJson(),
  };

  static PlaySnapshot fromJson(Map<String, Object?> json) => PlaySnapshot(
    setup: PlaySetup.fromJson((json['setup']! as Map).cast<String, Object?>()),
    startFen: json['fen']! as String,
    ucis: (json['moves']! as List).cast<String>(),
    clocks: (json['clocks'] as List? ?? const []).cast<int>(),
    takebacks: json['takebacks'] as int? ?? 0,
    startedAt: DateTime.parse(json['started']! as String),
    assists: json['assists'] is Map
        ? GameAssists.fromJson((json['assists']! as Map).cast<String, Object?>())
        : const GameAssists(),
  );
}

/// Runs a game against a bot: moves, clocks, the bot's turns, takebacks,
/// draws and resignation, and the coach's help: the blunder check, hints
/// and commentary. A finished game is saved as a review straight away,
/// then analysed and learned from in the background.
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

  /// The game is out of sight (app in the background, or screen closed):
  /// no clock runs until it is back.
  bool _hidden = false;

  /// The clock before each move: (white, black), for takebacks.
  final List<(Duration, Duration)> _clockHistory = [];

  // The coach's help.
  PositionJudge? _judge;
  TrainingWheels _wheels = const TrainingWheels();
  int _rating = 1500;
  Future<PositionEval?>? _prefetch;
  String? _prefetchKey;

  /// The engine's verdicts on the position before your pending move and
  /// after it, for the caught-blunder record.
  (PositionEval, PositionEval)? _pendingEvals;

  /// Your expected points after your last move.
  double? _epOwn;
  final Set<int> _helped = {};
  final List<CaughtBlunder> _caught = [];
  int _hints = 0;

  /// Reminders of past mistakes shown, and where. Few, so that finding it
  /// yourself stays the rule.
  final Set<int> _reminded = {};
  static const _maxReminders = 2;

  @override
  PlayState? build() {
    ref.onDispose(() {
      _flagTimer?.cancel();
      _bot?.cancel();
      _judge?.cancel();
    });
    listenSelf((before, now) {
      if (_hidden && before?.thinking != now?.thinking) _shareEngine();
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
    _helped.clear();
    _caught.clear();
    _reminded.clear();
    _hints = 0;
    _epOwn = null;
    _prefetch = null;
    _prefetchKey = null;
    _pendingEvals = null;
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
        _helped.addAll(saved.assists.helped);
        _caught.addAll(saved.assists.caught);
        _hints = saved.assists.hints;
      } catch (_) {
        await _clearSaved();
        rethrow;
      }
    }
    _record = record;
    _clock = clock;
    _bot = ref.read(botFactoryProvider)(setup);
    _judge = setup.guidance.checksMoves ? ref.read(positionJudgeProvider)() : null;
    _wheels = const TrainingWheels();
    _lastBotMove = null;
    _startedAt = saved?.startedAt ?? DateTime.now();
    _reserveEngine();
    state = PlayState(
      setup: setup,
      botName: _bot!.name,
      position: record.position,
      moves: record.moves,
      clock: clock,
      takebacks: takebacks,
      caught: _caught.length,
      hintsUsed: _hints,
    );
    if (_judge != null) unawaited(_loadWheels(setup, generation));
    await _persist();
    if (generation != _generation) return;
    _startClock();
    if (record.turn != setup.side) {
      await _botTurn(generation);
    } else {
      _look();
    }
  }

  /// How strict the blunder check is, from the coach's ratings.
  Future<void> _loadWheels(PlaySetup setup, int generation) async {
    try {
      final wheels = await ref.read(trainingWheelsProvider.future);
      if (generation != _generation) return;
      _wheels = wheels;
      final overall = wheels.overall;
      if (overall != null) _rating = overall.round();
    } catch (_) {
      // Keep the strictest check.
    }
  }

  /// Plays your move. Ignored when it is not your turn or the move is
  /// illegal. With guidance on, the blunder check looks at it first, and
  /// may hold it for you to confirm or take back.
  Future<void> move(NormalMove move) async {
    final s = state, record = _record;
    if (s == null || record == null || !s.yourTurn) return;
    if (!record.position.isLegal(move)) return;
    if (_flagged()) return;
    final normal = record.position.normalizeMove(move) as NormalMove;
    if (_judge == null) {
      await _commit(normal, null);
      return;
    }
    final generation = _generation;
    final before = record.position;
    final after = before.play(normal);
    // The check's thinking time is not taken from your clock.
    _clock?.pause();
    _flagTimer?.cancel();
    state = _copy(pending: PendingMove(normal, after));
    final verdict = await _judgeMove(record, before, normal, after);
    if (generation != _generation || state == null || state!.over) return;
    _startClock();
    if (verdict != null && verdict.stops(_wheels.thresholdFor(verdict, fade: s.setup.fade))) {
      _helped.add(record.length + 1);
      state = _copy(
        pending: PendingMove(normal, after, verdict: verdict, habit: _wheels.habitIn(verdict)),
      );
      unawaited(_persist());
      return;
    }
    _pendingEvals = null;
    state = _copy(pending: null);
    await _commit(normal, verdict);
  }

  /// Plays the move the blunder check stopped, as it is.
  Future<void> keepMove() async {
    final p = state?.pending;
    if (p == null || p.verdict == null) return;
    if (_flagged()) return;
    _pendingEvals = null;
    state = _copy(pending: null);
    await _commit(p.move, p.verdict);
  }

  /// Takes back the move the blunder check stopped; the coach remembers it.
  void retractMove() {
    final s = state, p = s?.pending, record = _record;
    final verdict = p?.verdict;
    if (s == null || p == null || verdict == null || record == null) return;
    final evals = _pendingEvals;
    if (verdict.engine && evals != null) _caught.add(_caughtRecord(record, p, verdict, evals));
    _pendingEvals = null;
    state = _copy(pending: null, caught: _caught.length);
    unawaited(_persist());
  }

  /// Shows the next level of hint: the idea, then the piece, then the move.
  Future<void> hint() async {
    final s = state, record = _record;
    if (s == null || record == null || !s.canHint) return;
    if (s.hint != null) {
      state = _copy(hintLevel: s.hintLevel + 1, hintsUsed: ++_hints);
      unawaited(_persist());
      return;
    }
    final generation = _generation, at = record.length;
    state = _copy(hintLoading: true);
    PositionEval? eval;
    try {
      eval = await _prefetchJudge();
    } catch (_) {
      eval = null;
    }
    if (generation != _generation || state == null || _record?.length != at) return;
    final h = eval == null ? null : hintFor(record.position, eval);
    if (h == null) {
      state = _copy(hintLoading: false, notice: 'No hint right now: the engine did not answer.');
      return;
    }
    _helped.add(at + 1);
    state = _copy(hint: h, hintLevel: 1, hintLoading: false, hintsUsed: ++_hints);
    unawaited(_persist());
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
    _judge?.cancel();
    final plies = record.turn == s.you ? 2 : 1;
    final keep = record.length - plies;
    record.undo(plies);
    final (white, black) = _clockHistory[keep];
    _clockHistory.removeRange(keep, _clockHistory.length);
    _clock?.restore(white: white, black: black);
    _lastBotMove = null;
    _epOwn = null;
    _prefetchKey = null;
    state = _copy(
      botThinking: false,
      takebacks: s.takebacks + 1,
      error: null,
      hint: null,
      hintLevel: 0,
      hintLoading: false,
      notice: null,
      comment: null,
      recall: null,
    );
    _startClock();
    _look();
    await _persist();
  }

  /// Offers a draw. Returns whether the bot accepted.
  bool offerDraw() {
    final s = state, record = _record, bot = _bot;
    if (s == null || record == null || bot == null || !s.canOfferDraw || s.pending != null) return false;
    final accepted = bot.acceptsDraw(_turnFor(record), _lastBotMove);
    if (accepted) {
      _finish(const GameResult(GameEnd.agreement));
    } else {
      state = _copy(drawDeclinedAt: record.length);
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

  /// Stops the clock while the game is out of sight. A move the bot makes
  /// meanwhile does not start yours. Reviews in the background have the
  /// engine until you are back.
  void pauseClock() {
    _hidden = true;
    _shareEngine();
    _clock?.pause();
    _flagTimer?.cancel();
    unawaited(_persist());
  }

  void resumeClock() {
    _hidden = false;
    _shareEngine();
    final s = state;
    if (s == null || s.over || s.checking) return;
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

  /// Plays your move for good, says a word about it at the Coach level,
  /// then lets the bot reply.
  Future<void> _commit(NormalMove move, MoveVerdict? verdict) async {
    final s = state;
    if (s == null) return;
    if (verdict != null && verdict.engine) _epOwn = verdict.epAfter;
    final line = s.setup.guidance.comments && verdict?.comment != null
        ? CoachLine(verdict!.comment!, verdict.moveClass)
        : null;
    _play(move);
    state = _copy(hint: null, hintLevel: 0, comment: line, notice: null, recall: null);
    if (state!.over) return;
    await _botTurn(_generation);
  }

  /// Starts the engine on the position you are to move in, for the blunder
  /// check and hints. Returns the search, already started or reused.
  Future<PositionEval?>? _prefetchJudge() {
    final judge = _judge, record = _record, s = state;
    if (judge == null || record == null || s == null || s.over || record.turn != s.you) return null;
    final key = record.ucis.join(' ');
    if (key == _prefetchKey && _prefetch != null) return _prefetch;
    _prefetchKey = key;
    return _prefetch = judge
        .judge(
          startFen: record.start.fen,
          ucis: record.ucis,
          position: record.position,
          depth: 12,
          multiPv: 3,
          movetimeMs: 800,
        )
        .then<PositionEval?>(
          (e) => e,
          onError: (Object e) {
            debugPrint('The coach could not look at the position: $e');
            // Forget the failure, so the next look tries again.
            if (_prefetchKey == key) _prefetchKey = null;
            return null;
          },
        );
  }

  /// The blunder check's verdict on your move, or null when it has nothing
  /// to say. Without the engine, only the quick check runs.
  Future<MoveVerdict?> _judgeMove(GameRecord record, Position before, NormalMove move, Position after) async {
    final judge = _judge!;
    PositionEval? evalBefore, evalAfter;
    try {
      evalBefore = await _prefetchJudge();
      if (evalBefore?.best != null) {
        evalAfter = await judge.judge(
          startFen: record.start.fen,
          ucis: [...record.ucis, standardUci(before, move)],
          position: after,
          depth: 10,
          movetimeMs: 400,
        );
      }
    } catch (e) {
      debugPrint('The blunder check could not use the engine: $e');
    }
    if (evalBefore == null || evalBefore.best == null || evalAfter == null) {
      final t = staticThreat(before, move);
      if (t == null) return null;
      return MoveVerdict.flagged(san: before.makeSan(move).$2, reason: t.$1, threat: t.$2, motif: t.$3);
    }
    final config = ref.read(reviewConfigProvider);
    final previous = _lastPly(record);
    final verdict = assessMove(
      before: before,
      move: move,
      evalBefore: evalBefore,
      evalAfter: evalAfter,
      config: config,
      ply: record.length + 1,
      rating: _rating,
      previous: previous,
      epPreviousOwn: _epOwn,
      opponentPrevious: _botMoveClass(evalBefore, config),
    );
    _pendingEvals = (evalBefore, evalAfter);
    return verdict;
  }

  /// The bot's last move as a game ply, for the classifier.
  GamePly? _lastPly(GameRecord record) {
    final n = record.length;
    if (n == 0) return null;
    final last = record.moves[n - 1];
    final before = n >= 2 ? record.moves[n - 2].after : record.start;
    return GamePly(ply: n, move: last.move, san: last.san, uci: last.uci, before: before, after: last.after);
  }

  /// How the bot's last move went for it: a mistake or blunder when it gave
  /// up at least 0.1 or 0.2 expected points, from the two quick searches.
  MoveClass? _botMoveClass(PositionEval now, ReviewConfig config) {
    final own = _epOwn, best = now.best;
    if (own == null || best == null) return null;
    final wp = config.winProbability;
    final you = state!.you;
    final gift = best.eval.expectedPoints(you, k: wp.k, cpClamp: wp.cpClamp) - own;
    if (gift >= config.classification.mistake) return MoveClass.blunder;
    if (gift >= config.classification.inaccuracy) return MoveClass.mistake;
    return null;
  }

  CaughtBlunder _caughtRecord(
    GameRecord record,
    PendingMove p,
    MoveVerdict verdict,
    (PositionEval, PositionEval) evals,
  ) {
    final (before, after) = evals;
    final config = ref.read(reviewConfigProvider);
    final wp = config.winProbability;
    final you = state!.you;
    double ep(EngineLine l) => l.eval.expectedPoints(you, k: wp.k, cpClamp: wp.cpClamp);
    final best = before.best!;
    final second = before.second;
    final n = record.length;
    return CaughtBlunder(
      ply: n + 1,
      fen: record.position.fen,
      prevFen: n >= 1 ? (n >= 2 ? record.moves[n - 2].after : record.start).fen : null,
      prevMove: n >= 1 ? record.moves[n - 1].uci : null,
      played: standardUci(record.position, p.move),
      best: best.uci,
      bestLine: best.pv.isEmpty ? [best.uci] : best.pv,
      punishLine: after.best?.pv ?? const [],
      accepted: [
        for (final l in before.lines.skip(1))
          if (ep(l) >= ep(best) - 0.03) l.uci,
      ],
      epBefore: verdict.epBefore,
      epLoss: verdict.loss,
      onlyMoveGap: second == null ? 0 : (ep(best) - ep(second)).clamp(0, 1).toDouble(),
      moveClass: verdict.moveClass == MoveClass.blunder ? 'blunder' : 'mistake',
      motif: verdict.motif?.name,
      clockMs: _clock?.remaining(you).inMilliseconds,
      note: 'The blunder check stopped ${verdict.san}. ${verdict.reason}'.trim(),
    );
  }

  Future<void> _botTurn(int generation) async {
    final record = _record, bot = _bot;
    if (record == null || bot == null || state == null || state!.over) return;
    state = _copy(botThinking: true, error: null);
    BotMove? reply;
    try {
      reply = await bot.choose(_turnFor(record));
    } catch (e) {
      if (generation != _generation || state == null) return;
      // Not the bot's fault on the clock: stop it until the retry.
      _clock?.pause();
      _flagTimer?.cancel();
      state = _copy(
        botThinking: false,
        error: '${bot.name} could not move: ${e.toString().replaceFirst('Bad state: ', '')}',
      );
      return;
    }
    if (generation != _generation || state == null || state!.over) return;
    if (reply == null) {
      state = _copy(botThinking: false);
      return;
    }
    if (_flagged()) return;
    try {
      final move = Move.parse(reply.uci);
      if (move is! NormalMove || !record.position.isLegal(move)) throw ArgumentError(reply.uci);
      _lastBotMove = reply;
      _play(move);
    } catch (_) {
      _clock?.pause();
      _flagTimer?.cancel();
      state = _copy(botThinking: false, error: 'The engine played an illegal move (${reply.uci}).');
      return;
    }
    if (state != null && !state!.over) _look();
  }

  /// Has the coach look at the position you are to move in: for the blunder
  /// check and hints, and with hints on, for a chance like one you missed.
  void _look() {
    _prefetchJudge();
    if (state?.setup.guidance.givesHints ?? false) unawaited(_remind(_generation));
  }

  /// Says so when the position looks like one you went wrong in, and what
  /// you missed then is there again.
  Future<void> _remind(int generation) async {
    final record = _record;
    if (record == null || record.turn != state?.you) return;
    final at = record.length;
    if (_reminded.length >= _maxReminders && !_reminded.contains(at)) return;
    Lookalike? found;
    try {
      final eval = await _prefetchJudge();
      if (eval == null || generation != _generation || record.length != at) return;
      found = await ref.read(recallProvider)(record.position, _lastPly(record), eval);
    } catch (e) {
      debugPrint('The coach could not look for a past mistake: $e');
    }
    if (found == null || generation != _generation || record.length != at || !(state?.yourTurn ?? false)) return;
    _reminded.add(at);
    // What you find with a reminder is not credited to you.
    _helped.add(at + 1);
    state = _copy(recall: found);
    unawaited(_persist());
  }

  /// Plays [move] for the side to move: presses its clock, then ends the
  /// game if the rules say so.
  void _play(NormalMove move) {
    final record = _record!;
    final mover = record.turn;
    final clock = _clock;
    _clockHistory.add(
      clock == null ? (Duration.zero, Duration.zero) : (clock.remaining(Side.white), clock.remaining(Side.black)),
    );
    final after = clock?.press(mover);
    record.play(move, clock: after);
    final outcome = record.automaticOutcome();
    state = _copy(botThinking: false);
    if (outcome != null) {
      _finish(outcome);
      return;
    }
    _startClock();
    unawaited(_persist());
  }

  /// Runs the clock of the side to move, once both sides have moved and
  /// while the game is in sight.
  void _startClock() {
    final clock = _clock, record = _record;
    _flagTimer?.cancel();
    if (clock == null || record == null || state == null || state!.over) return;
    if (record.length < 2 || _hidden) {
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
    _judge?.cancel();
    _flagTimer?.cancel();
    _clock?.pause();
    _releaseEngine();
    _pendingEvals = null;
    state = _copy(botThinking: false, outcome: outcome, pending: null, hint: null, hintLevel: 0, hintLoading: false);
    final assists = GameAssists(
      helped: {..._helped},
      caught: [..._caught],
      hints: _hints,
      unaided: s.setup.guidance == Guidance.off && s.takebacks == 0 && _hints == 0,
      strength: _bot?.strength,
    );
    unawaited(_save(record, s.setup, outcome, assists));
    unawaited(_tellCoach(record.length));
  }

  /// Today's session may be waiting for a game.
  Future<void> _tellCoach(int plies) async {
    try {
      // A game that was put down and resumed is not as long as it looks.
      final ms = math.min(DateTime.now().difference(_startedAt).inMilliseconds, plies * 60000);
      await ref.read(coachProvider).gamePlayed(plies: plies, ms: ms);
      if (ref.mounted) refreshCoachFrom(ref);
    } catch (e) {
      debugPrint('The coach was not told of the game: $e');
    }
  }

  Future<void> _save(GameRecord record, PlaySetup setup, GameResult outcome, GameAssists assists) async {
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
      // Saved before the review starts, so the coach sees it when it learns.
      await assists.save(ref.read(sharedPreferencesProvider), id);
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
      clocks: [
        for (final m in record.moves)
          if (m.clock != null) m.clock!.inMilliseconds,
      ],
      takebacks: s.takebacks,
      startedAt: _startedAt,
      assists: GameAssists(helped: {..._helped}, caught: [..._caught], hints: _hints),
    );
    await ref.read(sharedPreferencesProvider).setString(savedKey, jsonEncode(snapshot.toJson()));
  }

  Future<void> _clearSaved() => ref.read(sharedPreferencesProvider).remove(savedKey);

  void _reserveEngine() {
    ref.read(engineLeasesProvider.notifier).acquire(_lease);
    ref.read(reviewSessionProvider.notifier).pause(_lease);
  }

  /// Keeps the engine for the game while you are at it, and after you left
  /// for as long as it thinks about a move. Then the reviews have it, however
  /// long the game waits. Screens call this while they open and close, when
  /// providers cannot change, so it is done right after.
  void _shareEngine() => scheduleMicrotask(() {
    if (!ref.mounted) return;
    final s = state;
    if (s == null || s.over) return; // Given back already.
    _hidden && !s.thinking ? _releaseEngine() : _reserveEngine();
  });

  void _releaseEngine() {
    ref.read(engineLeasesProvider.notifier).release(_lease);
    ref.read(reviewSessionProvider.notifier).resume(_lease);
  }

  void _stop() {
    _generation++;
    _bot?.cancel();
    _judge?.cancel();
    _flagTimer?.cancel();
    _clock?.pause();
    _releaseEngine();
  }

  static const _keep = Object();

  /// The state with the record's position and moves, and these changes.
  PlayState _copy({
    bool? botThinking,
    Object? error = _keep,
    GameResult? outcome,
    int? takebacks,
    int? drawDeclinedAt,
    String? reviewId,
    Object? pending = _keep,
    Object? hint = _keep,
    int? hintLevel,
    bool? hintLoading,
    Object? comment = _keep,
    int? caught,
    int? hintsUsed,
    Object? notice = _keep,
    Object? recall = _keep,
  }) {
    final s = state!, record = _record!;
    T? pick<T>(Object? v, T? old) => identical(v, _keep) ? old : v as T?;
    return PlayState(
      setup: s.setup,
      botName: s.botName,
      position: record.position,
      moves: record.moves,
      clock: _clock,
      outcome: outcome ?? s.outcome,
      botThinking: botThinking ?? s.botThinking,
      error: pick<String>(error, s.error),
      takebacks: takebacks ?? s.takebacks,
      drawDeclinedAt: drawDeclinedAt ?? s.drawDeclinedAt,
      reviewId: reviewId ?? s.reviewId,
      pending: pick<PendingMove>(pending, s.pending),
      hint: pick<GameHint>(hint, s.hint),
      hintLevel: hintLevel ?? s.hintLevel,
      hintLoading: hintLoading ?? s.hintLoading,
      comment: pick<CoachLine>(comment, s.comment),
      caught: caught ?? s.caught,
      hintsUsed: hintsUsed ?? s.hintsUsed,
      notice: pick<String>(notice, s.notice),
      recall: pick<Lookalike>(recall, s.recall),
    );
  }
}
