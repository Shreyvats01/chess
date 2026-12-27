import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/coach/coach_providers.dart';
import 'package:hindsight/coach/coach_service.dart';
import 'package:hindsight/coach/playout_controller.dart';
import 'package:hindsight/design/theme.dart';
import 'package:hindsight/play/play_controller.dart';
import 'package:hindsight/play/play_setup.dart';
import 'package:hindsight/play/position_judge.dart';
import 'package:hindsight/providers.dart';
import 'package:hindsight/settings/settings_controller.dart';
import 'package:hindsight/ui/badges/training.dart';
import 'package:hindsight/ui/train/playouts_screen.dart';
import 'package:hindsight/ui/widgets/board/chess_board.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'scripted_play.dart';

const _mateIn1 = '7k/8/6K1/8/8/8/8/5Q2 w - - 0 1';

PlayoutView _view(
  String id, {
  String? opponent = 'Rival',
  PlayoutGoal goal = PlayoutGoal.win,
  int attempts = 0,
  bool passed = false,
  bool due = false,
}) => PlayoutView(
  id: 'playout:$id:41',
  goal: goal,
  fen: _mateIn1,
  ply: 41,
  played: 'f1f7',
  game: id,
  opponent: opponent,
  atMs: 0,
  keep: 0.8,
  moves: 12,
  slip: 0.15,
  skill: 'conversion',
  skillName: 'Converting a win',
  attempts: attempts,
  passed: passed,
  due: due,
);

class _FakeCoach implements CoachService {
  _FakeCoach(this.list);
  final List<PlayoutView> list;
  final recorded = <(String id, bool success, int hints)>[];

  @override
  Future<List<PlayoutView>> playouts() async => list;

  @override
  Future<Drill> playoutDrill(String id) async => Drill(
    id: '$id:1',
    kind: DrillKind.playout,
    accepted: const [],
    idea: '',
    why: 'Test',
    rated: true,
    step: 0,
    steps: 0,
  );

  @override
  Future<DrillFeedback> record(Drill drill, {required bool success, required int ms, required int hints}) async {
    recorded.add((drill.id, success, hints));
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

/// Only the bot to play next matters here.
class _Progress implements Progress {
  @override
  int get suggestedBot => 1250;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late SharedPreferences prefs;
  final setups = <PlaySetup>[];

  setUp(() async {
    SharedPreferences.setMockInitialValues({'settings.v1': '{"sound": false}'});
    prefs = await SharedPreferences.getInstance();
    setups.clear();
  });

  Future<void> pump(WidgetTester tester, _FakeCoach coach, Widget home) async {
    await tester.binding.setSurfaceSize(const Size(420, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    // Outlives the widgets, as in the app: the drill gives the engine back after it is closed.
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        coachProvider.overrideWithValue(coach),
        reviewConfigProvider.overrideWithValue(reviewConfig),
        progressProvider.overrideWith((ref) async => _Progress()),
        positionJudgeProvider.overrideWithValue(() => ScriptedJudge(1000)),
        botFactoryProvider.overrideWithValue((setup) {
          setups.add(setup);
          return PawnBot();
        }),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(theme: buildTheme(), home: home),
      ),
    );
    await tester.pump();
    await tester.pump();
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
  }

  Future<void> move(WidgetTester tester, (int, int) from, (int, int) to) async {
    final board = tester.getRect(find.byType(ChessBoard));
    final s = board.width / 8;
    Offset at((int, int) q) => board.topLeft + Offset((q.$1 + 0.5) * s, (7 - q.$2 + 0.5) * s);
    await tester.tapAt(at(from));
    await tester.pump();
    await tester.tapAt(at(to));
    await settle(tester);
  }

  testWidgets('the list: what is due, what is new, and how the others went', (tester) async {
    await SavedPlayout.store(prefs, const SavedPlayout(id: 'playout:b:41'));
    await pump(
      tester,
      _FakeCoach([
        _view('a', attempts: 1, due: true),
        _view('b', opponent: null, goal: PlayoutGoal.hold),
        _view('c', opponent: 'Other', attempts: 2, passed: true),
      ]),
      const PlayoutsScreen(),
    );
    expect(
      [
        for (final l in ['Due again', 'New', 'Played']) find.text(l).evaluate().length,
      ],
      [1, 1, 1],
    );
    expect(find.text('Win it against Rival'), findsOneWidget);
    expect(find.text('Hold it'), findsOneWidget);
    expect(find.text('Move 21  ·  not yet'), findsOneWidget);
    expect(find.text('Move 21  ·  begun'), findsOneWidget);
    expect(find.text('Move 21  ·  went well'), findsOneWidget);
  });

  testWidgets('without one it says where they come from', (tester) async {
    await pump(tester, _FakeCoach([]), const PlayoutsScreen());
    expect(find.text('Nothing to play out yet'), findsOneWidget);
  });

  testWidgets('one is played against a bot at your level, and recorded', (tester) async {
    final coach = _FakeCoach([_view('a')]);
    await pump(tester, coach, const PlayoutsScreen());
    await tester.tap(find.text('Win it against Rival'));
    await settle(tester);
    expect(find.text('Win it this time.'), findsOneWidget);
    expect(find.text('Coach bot 1200  ·  Converting a win  ·  Move 0 of 12'), findsOneWidget);
    expect(find.text('You were winning here'), findsOneWidget);
    expect((setups.single.botRating, setups.single.guidance), (1250, Guidance.off));
    // The move from the game: stalemate. Back, and mate.
    await move(tester, (5, 0), (5, 6));
    expect(find.text('Stalemate: the king has no move, so it is a draw.'), findsOneWidget);
    await tester.tap(find.text('Take it back'));
    await settle(tester);
    await move(tester, (5, 0), (5, 7));
    expect(find.text('Checkmate.'), findsOneWidget);
    expect(coach.recorded, [('playout:a:41:1', false, 1)]);
    expect(prefs.containsKey(SavedPlayout.key), isFalse);
    // Another try starts clean.
    await tester.tap(find.text('Try again'));
    await settle(tester);
    await move(tester, (5, 0), (5, 7));
    expect(coach.recorded.last, ('playout:a:41:1', true, 0));
    expect(find.text('You won it in 1 move. In the game you played Qf7.'), findsOneWidget);
  });

  testWidgets('a quest opens the first that waits, or says none does', (tester) async {
    Widget home() => Scaffold(
      body: Consumer(
        builder: (context, ref, _) => TextButton(
          onPressed: () => startQuest(
            context,
            ref,
            const Quest(
              slot: 0,
              kind: QuestKind.playout,
              key: '',
              title: 'Play out',
              detail: '',
              target: 1,
              progress: 0,
              done: false,
            ),
          ),
          child: const Text('go'),
        ),
      ),
    );
    await pump(tester, _FakeCoach([_view('c', attempts: 1), _view('d')]), home());
    await tester.tap(find.text('go'));
    await settle(tester);
    expect(tester.widget<PlayoutScreen>(find.byType(PlayoutScreen)).def.game, 'd');
    await tester.pumpWidget(const SizedBox());
    await pump(tester, _FakeCoach([_view('c', attempts: 1)]), home());
    await tester.tap(find.text('go'));
    await settle(tester);
    expect(find.text('No position waits right now. Your games bring new ones.'), findsOneWidget);
  });
}
