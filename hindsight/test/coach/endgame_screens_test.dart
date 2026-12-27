import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/coach/coach_providers.dart';
import 'package:hindsight/coach/coach_service.dart';
import 'package:hindsight/design/theme.dart';
import 'package:hindsight/settings/settings_controller.dart';
import 'package:hindsight/ui/train/drill_widgets.dart';
import 'package:hindsight/ui/train/endgame_screen.dart';
import 'package:hindsight/ui/widgets/board/chess_board.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'recorded_tables.dart';

EndgameView _view(String id, String group, String title, {int stars = 0, int attempts = 0, bool due = false}) =>
    EndgameView(
      id: id,
      group: group,
      title: title,
      goal: EndgameGoal.win,
      fen: '7k/8/6K1/8/8/8/8/1Q6 w - - 0 1',
      judge: EndgameJudge.tablebase,
      limit: 5,
      skill: 'queen_endgames',
      skillName: 'Queen endgames',
      rating: 800,
      idea: 'Mate on the back rank.',
      about: 'A first mate.',
      stars: stars,
      attempts: attempts,
      due: due,
    );

/// The coach's endgame calls, with real tablebase verdicts.
class _FakeCoach implements CoachService {
  final tables = RecordedTables();
  final recorded = <(bool success, int hints)>[];

  @override
  Future<Drill> endgameDrill(String id) async => Drill(
    id: 'endgame:$id:1',
    kind: DrillKind.endgame,
    accepted: const [],
    idea: 'Mate on the back rank.',
    why: 'Test',
    rated: true,
    step: 0,
    steps: 0,
  );

  @override
  Future<TbProbe?> probe(String fen) => tables.probe(fen);

  @override
  Future<DrillFeedback> record(Drill drill, {required bool success, required int ms, required int hints}) async {
    recorded.add((success, hints));
    return const DrillFeedback(
      xp: 12,
      skills: [],
      nextReviewDays: 3,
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

void main() {
  late SharedPreferences prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({'settings.v1': '{"sound": false}'});
    prefs = await SharedPreferences.getInstance();
  });

  testWidgets('the list shows each group with stars and what is due', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          endgamesProvider.overrideWith(
            (ref) async => [
              _view('a', 'Basic mates', 'Queen mate', stars: 3, attempts: 2),
              _view('b', 'Basic mates', 'Rook mate', attempts: 1, due: true),
              _view('c', 'King and pawn', 'The opposition'),
            ],
          ),
        ],
        child: MaterialApp(theme: buildTheme(), home: const EndgamesScreen()),
      ),
    );
    await tester.pump();
    expect(find.text('Queen mate'), findsOneWidget);
    expect(find.text('2 tries'), findsOneWidget);
    expect(find.text('Due again  ·  1 try'), findsOneWidget);
    expect(find.text('A first mate.'), findsOneWidget);
    expect(tester.widgetList<Stars>(find.byType(Stars)).map((s) => s.n), [3, 0, 0]);
  });

  testWidgets('a drill is played on the board and recorded with its stars', (tester) async {
    await tester.binding.setSurfaceSize(const Size(420, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final coach = _FakeCoach();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs), coachProvider.overrideWithValue(coach)],
        child: MaterialApp(
          theme: buildTheme(),
          home: EndgameDrillScreen(def: _view('a', 'Basic mates', 'Queen mate')),
        ),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump();
    expect(find.text('Mate in 1 with best play; you have 5 moves.'), findsOneWidget);
    expect(find.text('The method'), findsOneWidget);
    expect(find.text('Show the piece'), findsOneWidget);

    // Qb1-b8 mate: tap the queen, then the square.
    final board = tester.getRect(find.byType(ChessBoard));
    final s = board.width / 8;
    Offset at(int file, int rank) => board.topLeft + Offset((file + 0.5) * s, (7 - rank + 0.5) * s);
    await tester.tapAt(at(1, 0));
    await tester.pump();
    await tester.tapAt(at(1, 7));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('Checkmate.'), findsOneWidget);
    expect(find.text('Done in 1 move: the quickest way.'), findsOneWidget);
    expect(coach.recorded, [(true, 0)]);
    expect(find.text('+12 XP'), findsOneWidget);
    expect(find.text('Back in 3 days'), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);
  });
}
