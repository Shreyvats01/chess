import 'dart:io' as io;

import 'package:dartchess/dartchess.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/coach/coach_providers.dart';
import 'package:hindsight/coach/coach_service.dart';
import 'package:hindsight/coach/strategy.dart';
import 'package:hindsight/design/theme.dart';
import 'package:hindsight/settings/settings_controller.dart';
import 'package:hindsight/ui/train/strategy_screen.dart';
import 'package:hindsight/ui/widgets/board/chess_board.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Coach implements CoachService {
  (String, int, int)? done;
  @override
  Future<DrillFeedback> strategyDone(String id, int right, int total, int ms) async {
    done = (id, right, total);
    return const DrillFeedback(
      xp: 13,
      skills: [],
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
  testWidgets('a lesson: told, a move at the second try, a choice, done', (tester) async {
    SharedPreferences.setMockInitialValues({'settings.v1': '{"sound": false}'});
    final prefs = await SharedPreferences.getInstance();
    final coach = _Coach();
    await tester.binding.setSurfaceSize(const Size(420, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final lesson = parseStrategy(io.File('assets/lessons/strategy.json').readAsStringSync()).first;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs), coachProvider.overrideWithValue(coach)],
        child: MaterialApp(
          theme: buildTheme(),
          home: StrategyLessonScreen(lesson: lesson),
        ),
      ),
    );
    Future<void> tap(String text) async {
      await tester.ensureVisible(find.text(text));
      await tester.tap(find.text(text));
      await tester.pumpAndSettle();
    }

    Future<void> play(String uci) async {
      tester.widget<ChessBoard>(find.byType(ChessBoard)).onMove!(Move.parse(uci)! as NormalMove);
      await tester.pumpAndSettle();
    }

    await tap('Next');
    await play('g1h2');
    expect(find.text('Kh2 is not what this lesson is about. Look once more.'), findsOneWidget);
    await play('d2d5');
    expect(find.text('There it is. Rxd5.'), findsOneWidget, reason: 'only the first try counts');
    await tap('Next');
    // The answer is not marked on the board before it is given.
    expect(tester.widget<ChessBoard>(find.byType(ChessBoard)).marks, isEmpty);
    await tap('The d6 pawn');
    expect(find.text('Right. The d6 pawn.'), findsOneWidget);
    expect(tester.widget<ChessBoard>(find.byType(ChessBoard)).marks, [Square.d6]);
    await tap('Finish');
    expect(find.text('Lesson done'), findsOneWidget);
    expect(coach.done, ('weak_pawns', 1, 2));
  });
}
