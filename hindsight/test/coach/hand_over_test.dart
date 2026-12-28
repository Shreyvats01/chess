import 'package:dartchess/dartchess.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/coach/coach_providers.dart';
import 'package:hindsight/coach/coach_service.dart';
import 'package:hindsight/design/theme.dart';
import 'package:hindsight/play/bot.dart';
import 'package:hindsight/play/last_setup.dart';
import 'package:hindsight/play/play_controller.dart';
import 'package:hindsight/play/play_setup.dart';
import 'package:hindsight/play/position_judge.dart';
import 'package:hindsight/play/time_control.dart';
import 'package:hindsight/providers.dart';
import 'package:hindsight/settings/settings_controller.dart';
import 'package:hindsight/ui/play/game_screen.dart';
import 'package:hindsight/ui/train/drill_screen.dart';
import 'package:hindsight/ui/train/endgame_screen.dart';
import 'package:hindsight/ui/train/playouts_screen.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'scripted_play.dart';

const _endgame = EndgameView(
  id: 'kqk-centre',
  group: 'Basic mates',
  title: 'Queen mate from the centre',
  goal: EndgameGoal.win,
  fen: '7k/8/6K1/8/8/8/8/1Q6 w - - 0 1',
  judge: EndgameJudge.tablebase,
  limit: 5,
  skill: 'queen_endgames',
  skillName: 'Queen endgames',
  rating: 800,
  idea: 'Mate on the back rank.',
  about: 'A first mate.',
  stars: 0,
  attempts: 0,
  due: true,
);

/// A session of an endgame, then a game.
class _FakeCoach implements CoachService {
  var left = [DrillKind.endgame, DrillKind.game];
  final putOffs = <DrillKind>[];

  /// XP of the session from before the screen was opened.
  var before = 0;
  final played = <int>[];

  @override
  Future<Drill?> sessionNext(int id) async => left.isEmpty
      ? null
      : Drill(
          id: '${left.first}',
          kind: left.first,
          puzzle: left.first == DrillKind.game
              ? null
              : Puzzle(
                  id: left.first == DrillKind.endgame ? 'endgame:kqk-centre' : playout().id,
                  fen: '7k/8/6K1/8/8/8/8/1Q6 w - - 0 1',
                  moves: const [],
                  rating: 800,
                  rd: 0,
                  plays: 0,
                  popularity: 0,
                  themes: const [],
                ),
          accepted: const [],
          idea: '',
          why: left.first == DrillKind.endgame ? 'It is due again.' : 'Your last game was 4 days ago.',
          baseMin: left.first == DrillKind.game ? 15 : null,
          session: 7,
          block: switch (left.first) {
            DrillKind.endgame => BlockKind.endgame,
            DrillKind.playout => BlockKind.playout,
            _ => BlockKind.game,
          },
          rated: false,
          step: 2 - left.length,
          steps: 2,
        );

  SessionView get _view => SessionView(
    id: 7,
    budgetMin: 20,
    blocks: const [],
    done: left.isEmpty,
    xp: before + (left.isEmpty ? 32 : 0),
    step: 0,
    steps: 2,
  );

  @override
  Future<SessionView> session(int id) async => _view;

  @override
  Future<Drill> playoutDrill(String id) async => Drill(
    id: '$id:1',
    kind: DrillKind.playout,
    accepted: const [],
    idea: '',
    why: '',
    rated: true,
    step: 0,
    steps: 0,
  );

  @override
  Future<SessionView> putOff(int id) async {
    putOffs.add(left.removeAt(0));
    return _view;
  }

  @override
  Future<DrillFeedback?> gamePlayed({required int plies, required int ms}) async {
    played.add(plies);
    left.remove(DrillKind.game);
    return null;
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

class _Bot extends Bot {
  @override
  String get name => 'Test bot';
  @override
  int get rating => 1500;
  @override
  Future<BotMove?> choose(BotTurn turn) async => null;
  @override
  void cancel() {}
}

void main() {
  late SharedPreferences prefs;
  late _FakeCoach coach;

  setUp(() async {
    SharedPreferences.setMockInitialValues({'settings.v1': '{"sound": false}'});
    prefs = await SharedPreferences.getInstance();
    coach = _FakeCoach();
  });

  Future<ProviderContainer> open(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(420, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final c = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        coachProvider.overrideWithValue(coach),
        reviewConfigProvider.overrideWithValue(reviewConfig),
        endgamesProvider.overrideWith((_) async => const [_endgame]),
        playoutsProvider.overrideWith((_) async => [playout()]),
        botFactoryProvider.overrideWithValue((_) => _Bot()),
        positionJudgeProvider.overrideWithValue(() => ScriptedJudge(600)),
        progressProvider.overrideWith((_) async => _Progress()),
      ],
    );
    addTearDown(c.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          theme: buildTheme(),
          home: const Scaffold(body: Text('home')),
        ),
      ),
    );
    tester
        .state<NavigatorState>(find.byType(Navigator))
        .push(MaterialPageRoute<void>(builder: (_) => const DrillScreen(source: SessionDrills(7, 'Today'))));
    await _settle(tester);
    return c;
  }

  testWidgets('a session that ends with parts put off shows the XP for its end, and only what is new', (tester) async {
    coach.before = 50;
    await open(tester);
    for (var i = 0; i < 2; i++) {
      await tester.tap(find.text('Not today'));
      await _settle(tester);
    }
    expect(coach.putOffs, [DrillKind.endgame, DrillKind.game]);
    expect(find.text('+32 XP'), findsOneWidget);
  });

  testWidgets('an endgame says what it is, opens its own board, and can wait', (tester) async {
    await open(tester);
    expect(find.text('Queen mate from the centre'), findsOneWidget);
    expect(find.text('It is due again.'), findsOneWidget);
    await tester.tap(find.text('Play it out'));
    await _settle(tester);
    expect(find.byType(EndgameDrillScreen), findsOneWidget);
    // Left without playing: it is offered again.
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await _settle(tester);
    expect(find.text('Play it out'), findsOneWidget);
    await tester.tap(find.text('Not today'));
    await _settle(tester);
    expect(coach.putOffs, [DrillKind.endgame]);
    expect(find.text('A game'), findsOneWidget);
  });

  testWidgets('so does a position from your own game', (tester) async {
    coach.left = [DrillKind.playout, DrillKind.game];
    await open(tester);
    expect(find.text('Win it against Rival'), findsOneWidget);
    expect(find.text('Up to 12 moves against a bot at your level.'), findsOneWidget);
    await tester.tap(find.text('Play it out'));
    await _settle(tester);
    expect(tester.widget<PlayoutScreen>(find.byType(PlayoutScreen)).def.id, playout().id);
    expect(find.text('Win it this time.'), findsOneWidget);
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await _settle(tester);
    await tester.tap(find.text('Not today'));
    await _settle(tester);
    expect(coach.putOffs, [DrillKind.playout]);
  });

  testWidgets('a game starts with the coach\'s clock and your last help, and ends the session', (tester) async {
    await const LastSetup(rating: 1350, guidance: Guidance.off).save(prefs);
    coach.left.removeAt(0);
    final c = await open(tester);
    expect(find.text('Your last game was 4 days ago.'), findsOneWidget);
    expect(find.textContaining('coach bot at 1350, 15 + 10, with no help'), findsOneWidget);
    await tester.tap(find.text('Play'));
    await _settle(tester);
    expect(find.byType(GameScreen), findsOneWidget);
    final s = c.read(playControllerProvider)!;
    expect((s.setup.botRating, s.setup.guidance), (1350, Guidance.off));
    expect(s.setup.control, const TimeControl(Duration(minutes: 15), Duration(seconds: 10)));

    // Back to the session with the game still on.
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await _settle(tester);
    expect(find.text('Your game goes on'), findsOneWidget);
    await tester.tap(find.text('Continue'));
    await _settle(tester);
    expect(find.byType(GameScreen), findsOneWidget);
    c.read(playControllerProvider.notifier).resign();
    await _settle(tester);
    expect(coach.played, hasLength(1));
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await _settle(tester);
    expect(find.text('Session done'), findsOneWidget);
    expect(find.text('+32 XP'), findsWidgets);
  });

  test('the last setup survives, and an old or broken one does not stop a game', () async {
    const s = LastSetup(
      rating: 1700,
      side: SideChoice.black,
      control: TimeControl.untimed(),
      guidance: Guidance.hints,
      fade: false,
      opponent: Opponent.shadow,
    );
    await s.save(prefs);
    final back = LastSetup.load(prefs);
    expect(
      (back.rating, back.side, back.control, back.guidance, back.fade, back.opponent),
      (s.rating, s.side, s.control, s.guidance, s.fade, s.opponent),
    );
    await prefs.setString('play.setup', '1450|white|600000|5000|hints');
    expect((LastSetup.load(prefs).rating, LastSetup.load(prefs).fade), (1450, true));
    await prefs.setString('play.setup', 'x|y');
    expect(LastSetup.load(prefs).rating, isNull);
    expect(
      (suggestedBotRating(null), suggestedBotRating(1337), suggestedBotRating(200)),
      (1200, 1350, PlaySetup.minRating),
    );
    expect(SideChoice.black.pick(), Side.black);
  });
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}
