import 'dart:async';
import 'dart:io' as io;

import 'package:dartchess/dartchess.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mistook/coach/coach_service.dart' show Lookalike;
import 'package:mistook/data/review_store.dart';
import 'package:mistook/engine/engine_leases.dart';
import 'package:mistook/engine/position_analysis.dart';
import 'package:mistook/play/assists.dart';
import 'package:mistook/play/bot.dart';
import 'package:mistook/play/deja_vu.dart';
import 'package:mistook/play/game_coach.dart';
import 'package:mistook/play/game_record.dart';
import 'package:mistook/play/play_controller.dart';
import 'package:mistook/play/play_setup.dart';
import 'package:mistook/play/position_judge.dart';
import 'package:mistook/play/time_control.dart';
import 'package:mistook/providers.dart';
import 'package:mistook/session/review_session.dart';
import 'package:mistook/settings/settings_controller.dart';
import 'package:review_core/review_core.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Plays the moves it is given, in order, then the first legal move.
class _ScriptBot extends Bot {
  _ScriptBot(this.script, {this.drawScore});
  final List<String> script;
  int? drawScore;
  int turns = 0;
  Completer<void>? hold;

  @override
  String get name => 'Test bot';
  @override
  int get rating => 1500;

  @override
  Future<BotMove?> choose(BotTurn turn) async {
    final h = hold;
    if (h != null) await h.future;
    final i = turns++;
    if (i < script.length) return BotMove(script[i], scoreCp: drawScore);
    final legal = turn.position.legalMoves.entries.firstWhere((e) => e.value.isNotEmpty);
    return BotMove(
      NormalMove(from: legal.key, to: legal.value.squares.first).uci,
      scoreCp: drawScore,
    );
  }

  @override
  void cancel() {}
}

/// The engine for the coach's help: lines (UCI, centipawns for the side to
/// move) from [lines], or the first legal move at 0.00.
class _FakeJudge implements PositionJudge {
  _FakeJudge([this.lines]);
  final List<(String, int)>? Function(List<String> ucis)? lines;
  int calls = 0;
  bool fail = false;

  /// Positions (their moves, "e2e4 e7e5") that get no answer until completed.
  final held = <String, Completer<void>>{};

  @override
  Future<PositionEval?> judge({
    required String startFen,
    required List<String> ucis,
    required Position position,
    required int depth,
    int multiPv = 1,
    int? movetimeMs,
  }) async {
    calls++;
    await held[ucis.join(' ')]?.future;
    if (fail) throw StateError('no engine');
    final terminal = terminalEval(position);
    if (terminal != null) return PositionEval(eval: terminal);
    var out = lines?.call(ucis);
    if (out == null) {
      final first = position.legalMoves.entries.firstWhere((e) => e.value.isNotEmpty);
      out = [(standardUci(position, NormalMove(from: first.key, to: first.value.squares.first)), 0)];
    }
    final evals = [
      for (final (uci, cp) in out)
        EngineLine(
          uci: uci,
          eval: Eval.fromUci(cp: cp, sideToMove: position.turn),
          pv: [uci],
        ),
    ];
    return PositionEval(eval: evals.first.eval, lines: evals, depth: depth);
  }

  @override
  void cancel() {}
}

/// After 1.e4 e5, Nf3 is best and Ba6 hangs the bishop.
List<(String, int)>? _hangingBishop(List<String> ucis) {
  final line = ucis.join(' ');
  if (line == 'e2e4 e7e5') return [('g1f3', 30), ('b1c3', 20)];
  if (line == 'e2e4 e7e5 f1a6') return [('b7a6', 300)];
  return null;
}

/// The reviews, and what makes them wait.
class _Reviews extends ReviewSessionController {
  final waitingFor = <String>{};

  @override
  ReviewSession? build() => null;
  @override
  void pause(String reason) => waitingFor.add(reason);
  @override
  void resume(String reason) => waitingFor.remove(reason);
}

NormalMove _m(String uci) => Move.parse(uci)! as NormalMove;

Future<void> _settle() => Future<void>.delayed(const Duration(milliseconds: 20));

/// Waits up to two seconds for [done].
Future<void> _until(bool Function() done) async {
  for (var i = 0; i < 100 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  late io.Directory dir;
  late ReviewStore store;
  late SharedPreferences prefs;

  setUpAll(() => sqfliteFfiInit());

  setUp(() async {
    dir = await io.Directory.systemTemp.createTemp('play-test');
    store = await ReviewStore.open(databaseFactoryFfi, dir);
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  tearDown(() => dir.delete(recursive: true));

  final config = ReviewConfig.parse(io.File('assets/config/review_config.json').readAsStringSync());

  ProviderContainer container(Bot bot, {PositionJudge? judge, Recall? recall, _Reviews? reviews}) {
    final c = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        reviewStoreProvider.overrideWithValue(store),
        reviewConfigProvider.overrideWithValue(config),
        botFactoryProvider.overrideWithValue((_) => bot),
        reviewSessionProvider.overrideWith(() => reviews ?? _Reviews()),
        positionJudgeProvider.overrideWithValue(() => judge ?? _FakeJudge()),
        recallProvider.overrideWithValue(recall ?? (_, _, _) async => null),
        trainingWheelsProvider.overrideWith((ref) async => const TrainingWheels()),
      ],
    );
    addTearDown(c.dispose);
    return c;
  }

  const untimed = PlaySetup(botRating: 1500, side: Side.white, control: TimeControl.untimed());

  test('a game: moves, the bot replies, resignation saves it', () async {
    final c = container(_ScriptBot(['e7e5', 'b8c6']));
    final play = c.read(playControllerProvider.notifier);
    await play.start(untimed);
    expect(c.read(engineLeasesProvider), contains('play'));
    expect(c.read(playControllerProvider)!.yourTurn, isTrue);

    await play.move(_m('e2e4'));
    var s = c.read(playControllerProvider)!;
    expect(s.moves.map((m) => m.uci), ['e2e4', 'e7e5']);
    expect(s.yourTurn, isTrue);
    expect(c.read(savedGameProvider)!.ucis, ['e2e4', 'e7e5']);

    // Not your turn, or illegal: ignored.
    await play.move(_m('e7e6'));
    expect(c.read(playControllerProvider)!.moves.length, 2);

    play.resign();
    await _until(() => c.read(playControllerProvider)!.reviewId != null);
    s = c.read(playControllerProvider)!;
    expect(s.outcome, const GameResult(GameEnd.resignation, winner: Side.black));
    expect(c.read(engineLeasesProvider), isEmpty);
    expect(prefs.getString(PlayController.savedKey), isNull);
    expect(s.reviewId, isNotNull);
    final saved = (await store.load(s.reviewId!))!;
    expect(saved.pgn, contains('[Result "0-1"]'));
    expect(saved.pgn, contains('[MistookPlayer "White"]'));
    expect(saved.pgn, contains('[BlackElo "1500"]'));
  });

  test('the bot moves first when you have black, and can mate', () async {
    final c = container(_ScriptBot(['f2f3', 'g2g4']));
    final play = c.read(playControllerProvider.notifier);
    await play.start(untimed.copyWith(side: Side.black));
    expect(c.read(playControllerProvider)!.moves.single.uci, 'f2f3');
    await play.move(_m('e7e5'));
    await play.move(_m('d8h4'));
    await _settle();
    final s = c.read(playControllerProvider)!;
    expect(s.outcome, const GameResult(GameEnd.checkmate, winner: Side.black));
    expect(s.outcome!.describe(s.you), 'You won by checkmate');
  });

  test('takebacks undo your move and the reply, and restore the clocks', () async {
    final c = container(_ScriptBot(['e7e5', 'g8f6', 'b8c6']));
    final play = c.read(playControllerProvider.notifier);
    await play.start(untimed.copyWith(control: const TimeControl(Duration(minutes: 5), Duration(seconds: 3))));
    await play.move(_m('e2e4'));
    await play.move(_m('g1f3'));
    var s = c.read(playControllerProvider)!;
    expect(s.moves.length, 4);
    expect(s.clock!.running, Side.white, reason: 'clocks run once both sides have moved');
    final whiteAfterFirst = s.moves[0].clock!;
    expect(whiteAfterFirst, const Duration(minutes: 5), reason: 'no increment for a move made before the clock ran');

    expect(s.canTakeBack, isTrue);
    await play.takeBack();
    s = c.read(playControllerProvider)!;
    expect(s.moves.map((m) => m.uci), ['e2e4', 'e7e5']);
    expect(s.takebacks, 1);
    // White's clock runs again from where it was before the move.
    expect(s.clock!.running, Side.white);
    expect(s.clock!.remaining(Side.white), greaterThan(const Duration(minutes: 4, seconds: 59)));

    // A real game allows none.
    final c2 = container(_ScriptBot(['e7e5']));
    final p2 = c2.read(playControllerProvider.notifier);
    await p2.start(untimed.copyWith(guidance: Guidance.off));
    await p2.move(_m('e2e4'));
    expect(c2.read(playControllerProvider)!.canTakeBack, isFalse);
  });

  test('running out of time loses the game', () async {
    final c = container(_ScriptBot(['e7e5', 'g8f6']));
    final play = c.read(playControllerProvider.notifier);
    await play.start(untimed.copyWith(control: const TimeControl(Duration(milliseconds: 300), Duration.zero)));
    await play.move(_m('e2e4'));
    await play.move(_m('g1f3'));
    await play.move(_m('f1c4'));
    // White's clock runs from its second move: 300 ms.
    await Future<void>.delayed(const Duration(milliseconds: 450));
    final s = c.read(playControllerProvider)!;
    expect(s.outcome, const GameResult(GameEnd.timeout, winner: Side.black));
  });

  test('a game in progress is saved and resumes', () async {
    final c = container(_ScriptBot(['e7e5', 'b8c6']));
    await c
        .read(playControllerProvider.notifier)
        .start(untimed.copyWith(control: const TimeControl(Duration(minutes: 3), Duration(seconds: 2))));
    await c.read(playControllerProvider.notifier).move(_m('e2e4'));
    await c.read(playControllerProvider.notifier).move(_m('g1f3'));
    final saved = c.read(savedGameProvider)!;
    expect(saved.ucis, ['e2e4', 'e7e5', 'g1f3', 'b8c6']);
    expect(saved.clocks.length, 4);

    final c2 = container(_ScriptBot(['f8c5']));
    final play = c2.read(playControllerProvider.notifier);
    await play.resume(c2.read(savedGameProvider)!);
    var s = c2.read(playControllerProvider)!;
    expect(s.moves.length, 4);
    expect(s.yourTurn, isTrue);
    expect(
      s.clock!.remaining(Side.black),
      saved.clocks[3] == 0 ? Duration.zero : Duration(milliseconds: saved.clocks[3]),
    );
    await play.move(_m('f1c4'));
    s = c2.read(playControllerProvider)!;
    expect(s.moves.last.uci, 'f8c5');
  });

  test('a saved game that no longer replays is dropped', () async {
    final c = container(_ScriptBot([]));
    final bad = PlaySnapshot(
      setup: untimed,
      startFen: Chess.initial.fen,
      ucis: const ['e2e5'],
      clocks: const [],
      takebacks: 0,
      startedAt: DateTime.now(),
    );
    await expectLater(c.read(playControllerProvider.notifier).resume(bad), throwsA(anything));
    expect(prefs.getString(PlayController.savedKey), isNull);
  });

  test('draw offers: declined, then accepted when the bot is worse', () async {
    final bot = _ScriptBot([
      'e7e6',
      'd7d6',
      'g7g6',
      'b7b6',
      'a7a6',
      'h7h6',
      'c7c6',
      'f7f6',
      'e6e5',
      'd6d5',
      'a6a5',
      'h6h5',
    ], drawScore: 50);
    final c = container(bot);
    final play = c.read(playControllerProvider.notifier);
    await play.start(untimed);
    for (final m in ['g1f3', 'f3g1', 'b1c3', 'c3b1', 'g1h3', 'h3g1', 'b1a3', 'a3b1', 'g1f3', 'f3g1']) {
      expect(c.read(playControllerProvider)!.canOfferDraw, isFalse, reason: 'not before move 10');
      await play.move(_m(m));
    }
    var s = c.read(playControllerProvider)!;
    expect(s.moves.length, 20);
    expect(s.canOfferDraw, isTrue);
    expect(play.offerDraw(), isFalse, reason: 'the bot thinks it is better');
    expect(c.read(playControllerProvider)!.canOfferDraw, isFalse, reason: 'not again straight away');

    bot.drawScore = -120;
    for (final m in ['b1c3', 'c3b1', 'g1f3', 'f3g1', 'b1c3']) {
      await play.move(_m(m));
    }
    s = c.read(playControllerProvider)!;
    expect(s.canOfferDraw, isTrue);
    expect(play.offerDraw(), isTrue);
    expect(c.read(playControllerProvider)!.outcome, const GameResult(GameEnd.agreement));
  });

  test('abort before your first move saves nothing', () async {
    final c = container(_ScriptBot(['e2e4']));
    final play = c.read(playControllerProvider.notifier);
    await play.start(untimed.copyWith(side: Side.black));
    expect(c.read(playControllerProvider)!.canAbort, isTrue);
    await play.abort();
    expect(c.read(playControllerProvider), isNull);
    expect(await store.recent(), isEmpty);
    expect(c.read(engineLeasesProvider), isEmpty);
  });

  test('a bot move made while the game is out of sight does not start your clock', () async {
    final bot = _ScriptBot(['e7e5', 'b8c6']);
    final c = container(bot);
    final play = c.read(playControllerProvider.notifier);
    await play.start(untimed.copyWith(control: const TimeControl(Duration(minutes: 5), Duration.zero)));
    await play.move(_m('e2e4'));
    final clock = c.read(playControllerProvider)!.clock!;
    expect(clock.running, Side.white);
    bot.hold = Completer<void>();
    final moving = play.move(_m('g1f3'));
    await _settle();
    expect(clock.running, Side.black);
    play.pauseClock();
    bot.hold!.complete();
    await moving;
    expect(c.read(playControllerProvider)!.moves.length, 4);
    expect(clock.running, isNull);
    play.resumeClock();
    expect(clock.running, Side.white);
  });

  test('a game out of sight leaves the engine to the reviews until you are back', () async {
    final bot = _ScriptBot(['e7e5', 'b8c6']);
    final reviews = _Reviews();
    final c = container(bot, reviews: reviews);
    final play = c.read(playControllerProvider.notifier);
    void expectHeld(bool held, String reason) {
      expect(c.read(engineLeasesProvider), held ? {'play'} : isEmpty, reason: reason);
      expect(reviews.waitingFor, held ? {'play'} : isEmpty, reason: reason);
    }

    await play.start(untimed);
    await play.move(_m('e2e4'));
    expectHeld(true, 'you are playing');
    play.pauseClock();
    await _settle();
    expectHeld(false, 'the game waits, unfinished');
    play.resumeClock();
    await _settle();
    expectHeld(true, 'you are back');

    bot.hold = Completer<void>();
    final moving = play.move(_m('g1f3'));
    await _settle();
    play.pauseClock();
    await _settle();
    expectHeld(true, 'the bot is still thinking');
    bot.hold!.complete();
    await moving;
    await _settle();
    expectHeld(false, 'the bot has moved');

    play.resumeClock();
    play.resign();
    play.resumeClock();
    await _settle();
    expectHeld(false, 'the game is over');
  });

  group('coach help', () {
    test('the blunder check stops a hanging move; taking it back teaches the coach', () async {
      final c = container(_ScriptBot(['e7e5', 'b8c6']), judge: _FakeJudge(_hangingBishop));
      final play = c.read(playControllerProvider.notifier);
      await play.start(untimed);
      await play.move(_m('e2e4'));
      await play.move(_m('f1a6'));
      var s = c.read(playControllerProvider)!;
      final verdict = s.pending!.verdict!;
      expect(verdict.reason, 'Your bishop on a6 can be taken.');
      expect(verdict.threat, 'b7a6');
      expect(s.yourTurn, isFalse);
      expect(s.canTakeBack, isFalse);
      expect(s.moves.length, 2);
      expect(s.board.board.roleAt(Square.a6), Role.bishop);
      expect(s.lastMove, _m('f1a6'));

      play.retractMove();
      s = c.read(playControllerProvider)!;
      expect(s.pending, isNull);
      expect(s.caught, 1);
      expect(s.yourTurn, isTrue);
      expect(s.board.board.roleAt(Square.a6), isNull);

      await play.move(_m('g1f3'));
      s = c.read(playControllerProvider)!;
      expect(s.pending, isNull);
      expect(s.moves.map((m) => m.uci), ['e2e4', 'e7e5', 'g1f3', 'b8c6']);

      play.resign();
      await _until(() => c.read(playControllerProvider)!.reviewId != null);
      final assists = GameAssists.load(prefs, c.read(playControllerProvider)!.reviewId!)!;
      final caught = assists.caught.single;
      expect(caught.ply, 3);
      expect(caught.played, 'f1a6');
      expect(caught.best, 'g1f3');
      expect(caught.prevMove, 'e7e5');
      expect(caught.prevFen, isNotNull);
      expect(caught.epLoss, greaterThan(0.15));
      expect(caught.note, contains('Your bishop on a6 can be taken.'));
      expect(assists.helped, contains(3));
      expect(assists.unaided, isFalse);
    });

    test('keeping a stopped move plays it', () async {
      final c = container(_ScriptBot(['e7e5', 'b7a6']), judge: _FakeJudge(_hangingBishop));
      final play = c.read(playControllerProvider.notifier);
      await play.start(untimed);
      await play.move(_m('e2e4'));
      await play.move(_m('f1a6'));
      await play.keepMove();
      final s = c.read(playControllerProvider)!;
      expect(s.pending, isNull);
      expect(s.caught, 0);
      expect(s.moves.map((m) => m.uci), ['e2e4', 'e7e5', 'f1a6', 'b7a6']);
    });

    test('the check eases off as blunder checking improves', () async {
      final c = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          reviewStoreProvider.overrideWithValue(store),
          reviewConfigProvider.overrideWithValue(config),
          botFactoryProvider.overrideWithValue((_) => _ScriptBot(['e7e5', 'b7a6'])),
          positionJudgeProvider.overrideWithValue(() => _FakeJudge(_hangingBishop)),
          trainingWheelsProvider.overrideWith(
            (ref) async => const TrainingWheels(skill: 1900, overall: 1500, provisional: false),
          ),
        ],
      );
      addTearDown(c.dispose);
      final play = c.read(playControllerProvider.notifier);
      await play.start(untimed);
      await play.move(_m('e2e4'));
      // Ba6 loses about 0.28: below the eased threshold of 0.35.
      await play.move(_m('f1a6'));
      expect(c.read(playControllerProvider)!.moves.length, 4);
    });

    test('the check stays strict on a habit, and names it', () async {
      final c = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          reviewStoreProvider.overrideWithValue(store),
          reviewConfigProvider.overrideWithValue(config),
          botFactoryProvider.overrideWithValue((_) => _ScriptBot(['e7e5', 'b7a6'])),
          positionJudgeProvider.overrideWithValue(() => _FakeJudge(_hangingBishop)),
          trainingWheelsProvider.overrideWith(
            (ref) async => const TrainingWheels(
              skill: 1900,
              overall: 1500,
              provisional: false,
              habits: {Motif.hanging: 'You leave pieces hanging'},
            ),
          ),
        ],
      );
      addTearDown(c.dispose);
      final play = c.read(playControllerProvider.notifier);
      await play.start(untimed);
      await play.move(_m('e2e4'));
      await play.move(_m('f1a6'));
      final s = c.read(playControllerProvider)!;
      expect(s.moves.length, 2);
      expect(s.pending!.habit, 'You leave pieces hanging');
    });

    test('without the engine, the quick check still warns', () async {
      final judge = _FakeJudge()..fail = true;
      final c = container(_ScriptBot(['e7e5']), judge: judge);
      final play = c.read(playControllerProvider.notifier);
      await play.start(untimed);
      await play.move(_m('e2e4'));
      await play.move(_m('f1a6'));
      var s = c.read(playControllerProvider)!;
      expect(s.pending!.verdict!.engine, isFalse);
      expect(s.pending!.verdict!.reason, 'Your bishop on a6 can be taken.');
      play.retractMove();
      s = c.read(playControllerProvider)!;
      // Nothing to drill without the engine's lines.
      expect(s.caught, 0);
      expect(s.yourTurn, isTrue);
    });

    test('hints: the idea, then the piece, then the move', () async {
      final c = container(_ScriptBot(['e7e5', 'b8c6']), judge: _FakeJudge(_hangingBishop));
      final play = c.read(playControllerProvider.notifier);
      await play.start(untimed.copyWith(guidance: Guidance.hints));
      await play.move(_m('e2e4'));
      await play.hint();
      var s = c.read(playControllerProvider)!;
      expect(s.hintLevel, 1);
      expect(s.hint!.uci, 'g1f3');
      expect(s.hint!.idea, isNotEmpty);
      await play.hint();
      await play.hint();
      s = c.read(playControllerProvider)!;
      expect(s.hintLevel, 3);
      expect(s.canHint, isFalse);
      expect(s.hintsUsed, 3);
      await play.move(_m('g1f3'));
      s = c.read(playControllerProvider)!;
      expect(s.hint, isNull);
      expect(s.hintLevel, 0);
      expect(s.moves.length, 4);
    });

    test('a takeback drops the hint that is still loading', () async {
      final judge = _FakeJudge(_hangingBishop);
      final answer = judge.held['e2e4 e7e5'] = Completer<void>();
      final c = container(_ScriptBot(['e7e5']), judge: judge);
      final play = c.read(playControllerProvider.notifier);
      await play.start(untimed.copyWith(guidance: Guidance.hints));
      await play.move(_m('e2e4'));
      final hint = play.hint();
      expect(c.read(playControllerProvider)!.hintLoading, isTrue);

      await play.takeBack();
      expect(c.read(playControllerProvider)!.hintLoading, isFalse);
      expect(c.read(playControllerProvider)!.canHint, isTrue);

      answer.complete();
      await hint;
      var s = c.read(playControllerProvider)!;
      expect(s.canHint, isTrue);
      expect(s.hint, isNull);
      expect(s.hintsUsed, 0);
      final assists = c.read(savedGameProvider)!.assists;
      expect(assists.hints, 0);
      expect(assists.helped, isEmpty);

      // The next hint is for the position after the takeback.
      await play.hint();
      s = c.read(playControllerProvider)!;
      expect(s.hint, isNotNull);
      expect(s.hintsUsed, 1);
    });

    test('a takeback clears "No hint right now"', () async {
      final c = container(_ScriptBot(['e7e5']), judge: _FakeJudge()..fail = true);
      final play = c.read(playControllerProvider.notifier);
      await play.start(untimed.copyWith(guidance: Guidance.hints));
      await play.move(_m('e2e4'));
      await play.hint();
      expect(c.read(playControllerProvider)!.notice, startsWith('No hint right now'));
      await play.takeBack();
      expect(c.read(playControllerProvider)!.notice, isNull);
    });

    test('at the Coach level, a word on each move', () async {
      final c = container(_ScriptBot(['e7e5']), judge: _FakeJudge(_hangingBishop));
      final play = c.read(playControllerProvider.notifier);
      await play.start(untimed.copyWith(guidance: Guidance.coach));
      await play.move(_m('e2e4'));
      await play.move(_m('g1f3'));
      final line = c.read(playControllerProvider)!.comment!;
      expect(line.moveClass, MoveClass.best);
      expect(line.text, startsWith('Nf3 is the best move'));
    });

    group('reminders of past mistakes', () {
      const past = Lookalike(
        key: 'missed:fork',
        game: 'g1',
        ply: 21,
        atMs: 0,
        opponent: 'Ann',
        fen: 'r3k3/8/8/3N4/8/8/8/4K3 w - - 1 2',
        played: 'e1e2',
        best: 'd5c7',
        similarity: 0.9,
      );

      test('one is shown until your move, and that move is not credited', () async {
        final seen = <(String?, String?)>[];
        final c = container(
          _ScriptBot(['e7e5', 'b8c6']),
          judge: _FakeJudge(_hangingBishop),
          recall: (position, previous, eval) async {
            seen.add((previous?.uci, eval.best?.uci));
            return position.fullmoves == 2 ? past : null;
          },
        );
        final play = c.read(playControllerProvider.notifier);
        await play.start(untimed.copyWith(guidance: Guidance.hints));
        await play.move(_m('e2e4'));
        await _until(() => c.read(playControllerProvider)!.recall != null);
        expect(c.read(playControllerProvider)!.recall, past);
        expect(seen.last, ('e7e5', 'g1f3'));
        expect(c.read(playControllerProvider)!.hintsUsed, 0);
        await play.move(_m('g1f3'));
        await _settle();
        expect(c.read(playControllerProvider)!.recall, isNull);
        expect(c.read(savedGameProvider)!.assists.helped, {3});
      });

      test('at most two in a game, none without hints, and a failure is no matter', () async {
        Future<int> shown(Guidance guidance, Recall recall) async {
          final c = container(_ScriptBot(['e7e5', 'b8c6', 'g8f6']), judge: _FakeJudge(), recall: recall);
          final play = c.read(playControllerProvider.notifier);
          await play.start(untimed.copyWith(guidance: guidance));
          var n = 0;
          for (final m in ['e2e4', 'd2d4', 'b1c3']) {
            await _settle();
            if (c.read(playControllerProvider)!.recall != null) n++;
            await play.move(_m(m));
          }
          expect(c.read(playControllerProvider)!.moves.length, 6);
          return n;
        }

        expect(await shown(Guidance.hints, (_, _, _) async => past), 2);
        expect(await shown(Guidance.blunderCheck, (_, _, _) async => past), 0);
        expect(await shown(Guidance.hints, (_, _, _) async => throw StateError('no brain')), 0);
      });

      test('one that comes after you moved is dropped', () async {
        final late = Completer<Lookalike?>();
        final c = container(
          _ScriptBot(['e7e5', 'b8c6']),
          judge: _FakeJudge(),
          recall: (p, _, _) async => p.fullmoves == 1 ? late.future : null,
        );
        final play = c.read(playControllerProvider.notifier);
        await play.start(untimed.copyWith(guidance: Guidance.hints));
        await play.move(_m('e2e4'));
        late.complete(past);
        await _settle();
        expect(c.read(playControllerProvider)!.recall, isNull);
        expect(c.read(savedGameProvider)!.assists.helped, isEmpty);
      });
    });

    test('with guidance off, the engine is never asked', () async {
      final judge = _FakeJudge(_hangingBishop);
      final c = container(_ScriptBot(['e7e5', 'b7a6']), judge: judge);
      final play = c.read(playControllerProvider.notifier);
      await play.start(untimed.copyWith(guidance: Guidance.off));
      await play.move(_m('e2e4'));
      await play.move(_m('f1a6'));
      expect(judge.calls, 0);
      expect(c.read(playControllerProvider)!.moves.length, 4);
      expect(c.read(playControllerProvider)!.canTakeBack, isFalse);
      play.resign();
      await _until(() => c.read(playControllerProvider)!.reviewId != null);
      expect(GameAssists.load(prefs, c.read(playControllerProvider)!.reviewId!)!.unaided, isTrue);
    });
  });
}
