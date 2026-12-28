import 'dart:async';

import 'package:dartchess/dartchess.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/coach/coach_providers.dart';
import 'package:hindsight/coach/coach_service.dart';
import 'package:hindsight/coach/puzzle_controller.dart';
import 'package:hindsight/coach/refuter.dart';
import 'package:hindsight/design/theme.dart';
import 'package:hindsight/engine/engine_host.dart';
import 'package:hindsight/engine/engine_leases.dart';
import 'package:hindsight/play/position_judge.dart';
import 'package:hindsight/settings/settings_controller.dart';
import 'package:hindsight/ui/train/drill_screen.dart';
import 'package:hindsight/ui/widgets/board/chess_board.dart';
import 'package:material_ui/material_ui.dart';
import 'package:review_core/review_core.dart';
import 'package:shared_preferences/shared_preferences.dart';

NormalMove mv(String uci) => Move.parse(uci)! as NormalMove;

/// Black's king steps into a knight fork: Nc7+ wins the rook on a8.
const _fen = 'r2k4/8/8/3N4/8/8/8/4K3 b - - 0 1';
const _moves = ['d8e8', 'd5c7', 'e8d7', 'c7a8'];

class _FakeCoach implements CoachService {
  final recorded = <bool>[];

  Drill get _drill => Drill(
    id: 'd',
    kind: DrillKind.puzzle,
    block: BlockKind.mix,
    idea: 'Look for a double attack.',
    why: '',
    accepted: const [],
    rated: false,
    puzzle: const Puzzle(
      id: 'p',
      fen: _fen,
      moves: _moves,
      rating: 900,
      rd: 80,
      plays: 100,
      popularity: 90,
      themes: ['fork'],
    ),
    step: 0,
    steps: 1,
  );

  @override
  Future<Drill?> sessionNext(int id) async => _drill;

  @override
  Future<DrillFeedback> record(Drill drill, {required bool success, required int ms, required int hints}) async {
    recorded.add(success);
    return const DrillFeedback(
      xp: 3,
      skills: [],
      retired: false,
      goalMetNow: false,
      streak: Streak(current: 1, best: 1, todayMet: false),
      sessionDone: false,
      sessionXp: 3,
    );
  }

  @override
  List<ThemeChoice> themeTexts(List<String> keys) => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeJudge implements PositionJudge {
  _FakeJudge(this.answer);

  /// The verdict on a move, by its UCI.
  final Future<PositionEval?> Function(String uci) answer;
  final asked = <String>[];
  int cancelled = 0;

  @override
  Future<PositionEval?> judge({
    required String startFen,
    required List<String> ucis,
    required Position position,
    required int depth,
    int multiPv = 1,
    int? movetimeMs,
  }) {
    asked.add(ucis.single);
    expect(Chess.fromSetup(Setup.parseFen(startFen)).play(mv(ucis.single)).fen, position.fen);
    return answer(ucis.single);
  }

  @override
  void cancel() => cancelled++;
}

PositionEval verdict(int cp, String line) {
  final pv = line.split(' ');
  return PositionEval(
    eval: Eval.cp(cp),
    lines: [EngineLine(uci: pv.first, eval: Eval.cp(cp), pv: pv)],
  );
}

void main() {
  group('the puzzle while a wrong move is answered', () {
    PuzzleController begun() => PuzzleController(fen: _fen, moves: _moves)..begin();

    test('shows the move, the reply, and then the puzzle again', () {
      final p = begun();
      final at = p.position;
      expect(p.solutions, [mv('d5c7')]);
      expect(p.play(mv('d5f6')), MoveOutcome.wrong);
      p.tryOut(mv('d5f6'));
      expect((p.answering, p.awaitingPlayer, p.boardMove), (true, false, mv('d5f6')));
      expect(p.position, same(at), reason: 'the puzzle itself waits');
      expect(p.play(mv('d5c7')), MoveOutcome.wrong, reason: 'not while the reply is shown');
      p.answer(Punishment(text: 'x', reply: mv('e8e7')));
      expect(p.boardMove, mv('e8e7'));
      expect(p.boardPosition.turn, Side.white);
      p.takeBack();
      expect((p.answering, p.boardPosition.fen, p.punishment?.text), (false, at.fen, 'x'));
      expect(p.play(mv('d5c7')), MoveOutcome.correct);
      expect(p.punishment, isNull);
    });

    test('with no reply to show, the sentence is kept; starting again clears it', () {
      final p = begun()..tryOut(mv('d5b6'));
      p.answer(const Punishment(text: 'x'));
      expect(p.boardMove, mv('d5b6'));
      p.takeBack();
      expect(p.punishment, isNotNull);
      p.restart();
      expect((p.punishment, p.answering), (null, false));
    });

    test('every first move that would be right is known', () {
      final p = PuzzleController(fen: _fen, moves: _moves, accepted: const ['d5b6'])..begin();
      expect(p.solutions.toSet(), {mv('d5c7'), mv('d5b6')});
    });
  });

  group('on the screen', () {
    late SharedPreferences prefs;
    late _FakeCoach coach;

    setUp(() async {
      SharedPreferences.setMockInitialValues({'settings.sound': false});
      prefs = await SharedPreferences.getInstance();
      coach = _FakeCoach();
    });

    Future<ProviderContainer> open(WidgetTester tester, _FakeJudge judge, {bool engine = true}) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          retry: (_, _) => null,
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            coachProvider.overrideWithValue(coach),
            refuterJudgeProvider.overrideWithValue(judge),
            refuterEngineProvider.overrideWithValue(() async => throw EngineUnavailable('none')),
          ],
          child: MaterialApp(
            theme: buildTheme(),
            home: const DrillScreen(source: SessionDrills(1, 'Practice')),
          ),
        ),
      );
      // The puzzle loads, and the opponent moves after a beat.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
      await tester.pump(const Duration(milliseconds: 700));
      return ProviderScope.containerOf(tester.element(find.byType(DrillScreen)));
    }

    ChessBoard board(WidgetTester tester) => tester.widget(find.byType(ChessBoard));

    Future<void> play(WidgetTester tester, String uci) async {
      board(tester).onMove!(mv(uci));
      await tester.pump();
    }

    testWidgets('a wrong move is played, answered, explained and taken back', (tester) async {
      final judge = _FakeJudge((_) async => verdict(-20, 'e8d7'));
      final container = await open(tester, judge);
      final before = board(tester).position.fen;
      await play(tester, 'd5f4');
      expect(board(tester).lastMove, mv('d5f4'));
      expect(board(tester).onMove, isNull);
      expect(find.text('Not quite.'), findsOneWidget);
      expect(container.read(engineLeasesProvider), isEmpty, reason: 'given back as soon as the answer is there');
      await tester.pump(const Duration(milliseconds: 330));
      await tester.pump();
      expect(board(tester).lastMove, mv('e8d7'));
      const said = 'Nf4 is met by Kd7, which leaves the position level.';
      expect(find.text(said), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 1700));
      await tester.pump();
      expect(board(tester).position.fen, before);
      expect(board(tester).onMove, isNotNull);
      expect(find.text('Not quite. Try another move.'), findsOneWidget);
      expect(find.text(said), findsOneWidget, reason: 'it can still be read');
      await play(tester, 'd5c7');
      expect(find.text(said), findsNothing);
      await tester.pump(const Duration(milliseconds: 400));
      await play(tester, 'c7a8');
      await tester.pumpAndSettle();
      expect(coach.recorded, [false]);
      expect(judge.asked, ['d5f4']);
    });

    testWidgets('a piece can be dragged up the board, though the page scrolls', (tester) async {
      await open(tester, _FakeJudge((_) async => null));
      final area = tester.getRect(find.byType(ChessBoard));
      final s = area.width / 8;
      Offset at(Square q) => area.topLeft + Offset((q.file.value + .5) * s, (7 - q.rank.value + .5) * s);
      // The way a phone reports a finger: a few pixels at a time.
      final from = at(Square.d5), to = at(Square.c7);
      final finger = await tester.startGesture(from);
      for (var i = 1; i <= 30; i++) {
        await finger.moveTo(Offset.lerp(from, to, i / 30)!);
        await tester.pump(const Duration(milliseconds: 8));
      }
      await finger.up();
      await tester.pump();
      expect(board(tester).position.board.roleAt(Square.c7), Role.knight);
      expect(find.text('Not quite.'), findsNothing);
      // The opponent replies after a beat.
      await tester.pump(const Duration(milliseconds: 400));
      expect(board(tester).lastMove, mv('e8d7'));
      await tester.pumpAndSettle();
    });

    testWidgets('a touch on the board goes on at once', (tester) async {
      await open(tester, _FakeJudge((_) async => verdict(-20, 'e8d7')));
      final before = board(tester).position.fen;
      await play(tester, 'd5f4');
      await tester.pump(const Duration(milliseconds: 330));
      await tester.pump();
      expect(board(tester).position.fen, isNot(before));
      await tester.tap(find.byType(ChessBoard));
      await tester.pump();
      expect(board(tester).position.fen, before);
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('without an engine the move is just taken back', (tester) async {
      await open(tester, _FakeJudge((_) async => throw EngineUnavailable('none')));
      final before = board(tester).position.fen;
      await play(tester, 'd5f4');
      await tester.pump(const Duration(milliseconds: 330));
      await tester.pump();
      expect(board(tester).position.fen, before);
      expect(find.text('Not quite. Try another move.'), findsOneWidget);
    });

    testWidgets('an engine that never answers does not hold the puzzle up', (tester) async {
      final judge = _FakeJudge((_) => Completer<PositionEval?>().future);
      final container = await open(tester, judge);
      final before = board(tester).position.fen;
      await play(tester, 'd5f4');
      expect(container.read(engineLeasesProvider), {'refute'});
      await tester.pump(Refuter.patience);
      await tester.pump();
      expect(board(tester).position.fen, before);
      expect(container.read(engineLeasesProvider), isEmpty);
      expect(judge.cancelled, 1);
    });

    testWidgets('after the result, the puzzle can be tried again', (tester) async {
      await open(tester, _FakeJudge((_) async => verdict(-20, 'e8d7')));
      await play(tester, 'd5c7');
      await tester.pump(const Duration(milliseconds: 400));
      await play(tester, 'c7a8');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Try again'));
      await tester.pump(const Duration(milliseconds: 700));
      expect(board(tester).onMove, isNotNull);
      await play(tester, 'd5f4');
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 2));
      await play(tester, 'd5c7');
      await tester.pump(const Duration(milliseconds: 400));
      await play(tester, 'c7a8');
      await tester.pumpAndSettle();
      expect(coach.recorded, [true], reason: 'the first result stands');
    });

    testWidgets('leaving at any moment is clean', (tester) async {
      for (final wait in [0, 100, 340, 900]) {
        final container = await open(
          tester,
          _FakeJudge((_) async {
            await Future<void>.delayed(const Duration(milliseconds: 200));
            return verdict(-20, 'e8d7');
          }),
        );
        await play(tester, 'd5f4');
        await tester.pump(Duration(milliseconds: wait));
        final navigator = tester.state<NavigatorState>(find.byType(Navigator));
        unawaited(navigator.pushReplacement(MaterialPageRoute<void>(builder: (_) => const SizedBox())));
        await tester.pump();
        await tester.pump(const Duration(seconds: 3));
        await tester.pump();
        expect(tester.takeException(), isNull, reason: 'after $wait ms');
        expect(find.byType(DrillScreen), findsNothing);
        expect(container.read(engineLeasesProvider), isEmpty);
        await tester.pumpWidget(const SizedBox());
      }
    });
  });
}
