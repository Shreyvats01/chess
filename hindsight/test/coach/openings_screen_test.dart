import 'package:dartchess/dartchess.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/coach/chosen_lines.dart';
import 'package:hindsight/coach/coach_providers.dart';
import 'package:hindsight/coach/coach_service.dart';
import 'package:hindsight/coach/repertoire.dart';
import 'package:hindsight/data/book_repository.dart';
import 'package:hindsight/design/theme.dart';
import 'package:hindsight/providers.dart';
import 'package:hindsight/settings/settings_controller.dart';
import 'package:hindsight/ui/train/openings_screen.dart';
import 'package:hindsight/ui/widgets/board/chess_board.dart';
import 'package:material_ui/material_ui.dart';
import 'package:review_core/review_core.dart' show BookMove, epdOf;
import 'package:shared_preferences/shared_preferences.dart';

import 'opening_trainer_test.dart' show after, move;

/// As White: 1.e4, always met by 1...c5, then the costly 2.Bc4.
Repertoire _white() => Repertoire(Side.white, [
  move([], 'e4', games: 2, book: true, best: 'e2e4'),
  move(['e4'], 'c5', mine: false, games: 2),
  move(['e4', 'c5'], 'Bc4', games: 2, loss: 0.12, best: 'g1f3', leak: true),
]);

class _FakeCoach implements CoachService {
  final recorded = <(String fen, bool success)>[];

  @override
  Future<Drill?> openingDrill(Side side, String fen, {bool line = false}) async =>
      epdOf(Chess.fromSetup(Setup.parseFen(fen))) == epdOf(after(['e4', 'c5']))
      ? Drill(
          id: 'card:1:$fen',
          kind: DrillKind.card,
          accepted: const [],
          idea: 'Find the stronger move.',
          why: 'A move from your openings that cost you points.',
          rated: true,
          step: 0,
          steps: 0,
        )
      : null;

  @override
  Future<DrillFeedback> record(Drill drill, {required bool success, required int ms, required int hints}) async {
    recorded.add((drill.id.substring('card:1:'.length), success));
    return const DrillFeedback(
      xp: 5,
      skills: [],
      nextReviewDays: 1,
      retired: false,
      goalMetNow: false,
      streak: Streak(current: 1, best: 1, todayMet: true),
      sessionDone: false,
      sessionXp: 0,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeBooks implements BookRepository {
  @override
  Future<List<BookMove>> movesFrom(String epd) async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late SharedPreferences prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({'settings.v1': '{"sound": false}'});
    prefs = await SharedPreferences.getInstance();
  });

  Widget app(Widget home, {Repertoire Function(Side side)? repertoire, CoachService? coach}) => ProviderScope(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      repertoireProvider.overrideWith((ref, side) async => repertoire?.call(side) ?? Repertoire(side, const [])),
      bookRepositoryProvider.overrideWithValue(_FakeBooks()),
      if (coach != null) coachProvider.overrideWithValue(coach),
    ],
    child: MaterialApp(theme: buildTheme(), home: home),
  );

  testWidgets('the overview lists the costly moves with the line to them', (tester) async {
    await tester.pumpWidget(
      app(const OpeningsScreen(), repertoire: (side) => side == Side.white ? _white() : Repertoire(side, const [])),
    );
    await tester.pump();
    expect(find.text('2 games  ·  3 positions  ·  1 leak'), findsOneWidget);
    expect(find.text('Practise your lines'), findsOneWidget);
    expect(find.text('1.e4 c5 2.Bc4'), findsOneWidget);
    expect(find.text('Missed a better move  ·  2 games  ·  better Nf3'), findsOneWidget);

    expect(find.text('−12%'), findsOneWidget);

    // Black has no games yet: the way to fill it from reviewed games.
    await tester.tap(find.text('As Black'));
    await tester.pump();
    await tester.pump();
    expect(find.text('No games as Black yet'), findsOneWidget);
    expect(find.text('Read my reviewed games'), findsOneWidget);
    expect(find.text('Practise your lines'), findsNothing);
  });

  testWidgets('line practice: your opponents\' reply, then your leak is caught and its card recorded', (tester) async {
    await tester.binding.setSurfaceSize(const Size(420, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final coach = _FakeCoach();
    await tester.pumpWidget(
      app(
        const OpeningLineScreen(side: Side.white),
        repertoire: (_) => _white(),
        coach: coach,
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();
    expect(find.text('Play your usual first move.'), findsOneWidget);

    final board = tester.getRect(find.byType(ChessBoard));
    final s = board.width / 8;
    Offset at(String square) {
      final file = square.codeUnitAt(0) - 'a'.codeUnitAt(0);
      final rank = int.parse(square[1]) - 1;
      return board.topLeft + Offset((file + 0.5) * s, (7 - rank + 0.5) * s);
    }

    Future<void> play(String from, String to) async {
      await tester.tapAt(at(from));
      await tester.pump();
      await tester.tapAt(at(to));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 400));
    }

    await play('e2', 'e4');
    expect(find.text('1.e4 c5'), findsOneWidget);
    expect(find.text('Good: your best move here.'), findsOneWidget);

    await play('f1', 'c4');
    expect(
      find.textContaining('This is the move that has cost you here, about 12% a game. Play Nf3 instead.'),
      findsOneWidget,
    );
    expect(find.text('1 of 2 right first time'), findsOneWidget);
    expect(coach.recorded.map((r) => r.$2), [false], reason: 'only the position with a card is recorded');
    expect(epdOf(Chess.fromSetup(Setup.parseFen(coach.recorded.single.$1))), epdOf(after(['e4', 'c5'])));

    await play('g1', 'f3');
    // Past your games and the (empty) book: the line ends.
    expect(find.textContaining('as far as your games and the book go'), findsOneWidget);
    expect(find.text('Again'), findsOneWidget);
  });

  testWidgets('chosen lines: picked in the sheet, practised, a miss becomes a card', (tester) async {
    SharedPreferences.setMockInitialValues({'settings.v1': '{"sound": false}'});
    final prefs = await SharedPreferences.getInstance();
    final coach = _LineCoach();
    await tester.binding.setSurfaceSize(const Size(420, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const caro = OpeningSystem(
      id: 'caro',
      slot: LineSlot.e4,
      name: 'The Caro-Kann',
      idea: 'Solid.',
      lines: [
        ['e4', 'c6', 'd4', 'd5'],
      ],
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          coachProvider.overrideWithValue(coach),
          bookRepositoryProvider.overrideWithValue(_FakeBooks()),
          openingSystemsProvider.overrideWith((ref) => const [caro]),
          repertoireProvider.overrideWith((ref, side) => Repertoire(side, const [])),
        ],
        child: MaterialApp(theme: buildTheme(), home: const OpeningsScreen()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('As Black'));
    await tester.pumpAndSettle();
    expect(find.text('Practise these lines'), findsNothing);
    await tester.tap(find.text('Against 1.e4'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('The Caro-Kann'));
    await tester.pumpAndSettle();
    expect(coach.saved, '{"e4":"caro"}');
    expect(find.text('2 moves to know. One you miss comes back in Review.'), findsOneWidget);
    await tester.tap(find.text('Practise these lines'));
    await tester.pumpAndSettle();
    Future<void> play(String uci) async {
      tester.widget<ChessBoard>(find.byType(ChessBoard)).onMove!(Move.parse(uci)! as NormalMove);
      await tester.pumpAndSettle();
    }

    await play('e7e5');
    expect(find.text('Your line goes on another way. Play c6 instead.'), findsOneWidget);
    expect(coach.missed, [('e2e4', 'c7c6')]);
    await play('c7c6');
    await play('d7d5');
    expect(find.text('The end of this line. 1 of 2 right first time.'), findsOneWidget);
    expect(coach.missed, hasLength(1));
  });
}

class _LineCoach implements CoachService {
  String? saved;
  final missed = <(String, String)>[];
  @override
  Future<String?> profile(String key) async => saved;
  @override
  Future<void> setProfile(String key, String value) async => saved = value;
  @override
  Future<Drill?> openingDrill(Side side, String fen, {bool line = false}) async => null;
  @override
  Future<void> lineMissed(
    Side side, {
    required String fen,
    required String previous,
    required List<String> moves,
  }) async => missed.add((previous, moves.first));
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
