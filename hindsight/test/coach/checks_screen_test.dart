import 'package:dartchess/dartchess.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/coach/coach_providers.dart';
import 'package:hindsight/coach/coach_service.dart';
import 'package:hindsight/coach/refuter.dart';
import 'package:hindsight/design/theme.dart';
import 'package:hindsight/settings/settings_controller.dart';
import 'package:hindsight/ui/train/checks_screen.dart';
import 'package:material_ui/material_ui.dart';
import 'package:review_core/review_core.dart' show Punishment;
import 'package:shared_preferences/shared_preferences.dart';

const _fen = 'rn1q1k1r/1pp1bpp1/5n2/p3pb1p/P2PP3/1PN5/2P1N1PP/R1BQKB1R b KQ - 0 11';

class _Coach implements CoachService {
  final done = <(int, int, bool)>[];
  @override
  Future<List<CheckView>> checks(int n) async => const [
    CheckView(fen: _fen, first: 'g7g6', safe: false, best: 'f6e4', loss: 0.5, game: 'g', opponent: 'Rival'),
    CheckView(fen: _fen, first: 'f6e4', second: 'g7g6', safe: true, best: 'f6e4', loss: 0.5),
  ];
  @override
  Future<DrillFeedback> checksDone(int right, int total, int ms, {required bool timed}) async {
    done.add((right, total, timed));
    return DrillFeedback(
      xp: 3 * right,
      skills: const [],
      retired: false,
      goalMetNow: false,
      streak: const Streak(current: 1, best: 1, todayMet: true),
      sessionDone: false,
      sessionXp: 0,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Refuter implements Refuter {
  @override
  Future<void> warm() async {}
  @override
  Future<Punishment?> answer(Position before, NormalMove move, {required List<NormalMove> solutions}) async =>
      const Punishment(
        text: 'g6 loses the bishop to exf5.',
        reply: NormalMove(from: Square.e4, to: Square.f5),
      );
  @override
  void dispose() {}
}

void main() {
  Future<_Coach> open(WidgetTester tester, {bool timed = false}) async {
    SharedPreferences.setMockInitialValues({'settings.v1': '{"sound": false}'});
    final prefs = await SharedPreferences.getInstance();
    final coach = _Coach();
    await tester.binding.setSurfaceSize(const Size(420, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          coachProvider.overrideWithValue(coach),
          refuterProvider.overrideWithValue(_Refuter()),
        ],
        child: MaterialApp(
          theme: buildTheme(),
          home: ChecksScreen(timed: timed),
        ),
      ),
    );
    await tester.pump();
    return coach;
  }

  testWidgets('a round: asked, answered, explained, and counted once', (tester) async {
    final coach = await open(tester);
    expect(find.text('Is g6 safe?'), findsOneWidget);
    expect(find.text('1 of 2  ·  From your game against Rival'), findsOneWidget);
    await tester.tap(find.text('Safe'));
    await tester.pump();
    await tester.pump();
    expect(find.text('Not this time. g6 is not safe.'), findsOneWidget);
    expect(find.text('g6 loses the bishop to exf5.'), findsOneWidget);
    expect(find.text('Better was Nxe4.'), findsOneWidget);
    await tester.tap(find.text('Next'));
    await tester.pump();
    expect(find.text('Which is safe: Nxe4 or g6?'), findsOneWidget);
    await tester.tap(find.text('Nxe4'));
    await tester.pump();
    expect(find.text('Right. Nxe4 is safe, g6 is not.'), findsOneWidget);
    await tester.tap(find.text('See how it went'));
    await tester.pump();
    await tester.pump();
    expect(find.text('1 of 2 right'), findsOneWidget);
    expect(coach.done, [(1, 2, false)]);
  });

  testWidgets('against the clock it goes straight on', (tester) async {
    final coach = await open(tester, timed: true);
    await tester.tap(find.text('Not safe'));
    await tester.pump();
    await tester.tap(find.text('g6'));
    await tester.pump();
    await tester.pump();
    expect(coach.done, [(1, 2, true)]);
    expect(find.text('1 of 2 right'), findsOneWidget);
  });
}
