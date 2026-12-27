import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/coach/coach_providers.dart';
import 'package:hindsight/coach/coach_service.dart';
import 'package:hindsight/design/theme.dart';
import 'package:hindsight/ml/mind_service.dart';
import 'package:hindsight/play/position_judge.dart';
import 'package:hindsight/settings/settings_controller.dart';
import 'package:hindsight/ui/progress/habit_screen.dart';
import 'package:hindsight/ui/progress/habits_group.dart';
import 'package:hindsight/ui/review/review_screen.dart';
import 'package:hindsight/ui/summary/learn_card.dart';
import 'package:hindsight/ui/train/drill_screen.dart';
import 'package:hindsight/ui/train/question_view.dart';
import 'package:hindsight/ui/widgets/board/chess_board.dart';
import 'package:material_ui/material_ui.dart';
import 'package:review_core/review_core.dart' show Motif;
import 'package:shared_preferences/shared_preferences.dart';

const _check = HabitCheck(chances: 0, loss: 0, baseLoss: 0);
const _start = 'rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1';

HabitMoment moment(String game, int ply, {bool caught = false}) => HabitMoment(
  game: game,
  ply: ply,
  atMs: DateTime(2026, 3, 4).millisecondsSinceEpoch,
  fen: _start,
  played: 'e2e4',
  best: 'd2d4',
  caught: caught,
  cause: Cause.blindSpot,
);

Habit habit(
  String motif,
  String label, {
  HabitKind kind = HabitKind.missed,
  HabitStatus status = HabitStatus.active,
  bool dormant = false,
  int? needed = 5,
  List<HabitMoment> moments = const [],
  List<HabitTaken> taken = const [],
  int misses = 6,
}) => Habit(
  key: '${kind.name}:$motif',
  kind: kind,
  motif: motif,
  label: label,
  detail: 'Mostly with a knight.',
  summary: 'You missed 4 of your last 6 chances.',
  advice: 'Two pieces stood where a single piece could hit both.',
  noun: '${motif}s',
  skill: 'forks',
  status: status,
  dormant: dormant,
  rate: 0.6,
  formedRate: 0.75,
  target: 0.45,
  recentChances: 6,
  recentMisses: 4,
  chances: 9,
  misses: misses,
  peerRate: 0.35,
  cost: 0.12,
  activeP: 0.9,
  needed: needed,
  causes: const [
    CauseCount(cause: Cause.rushed, count: 1),
    CauseCount(cause: Cause.overlooked, count: 4),
    CauseCount(cause: Cause.blindSpot, count: 1),
  ],
  formedMs: 0,
  statusMs: 0,
  lastMs: 0,
  curve: Float64List.fromList([0.75, 0.7, 0.6]),
  moments: moments,
  taken: taken,
);

Habits habitList(List<Habit> list, {double? now, double? before, int games = 12}) => Habits(
  habits: list,
  games: games,
  lostNow: now,
  lostBefore: before,
  window: now == null ? 0 : 6,
  checkMissed: _check,
  checkAllowed: _check,
);

const _question = Question(
  prompt: 'What gave it away?',
  options: ['A piece had no defender.', 'Two pieces stood on one line.', 'The king was open.'],
  answer: 1,
  explain: 'Look for skewers.',
);

class _FakeCoach implements CoachService {
  _FakeCoach(this.drills);
  final List<Drill> drills;
  final recorded = <(String, bool)>[];
  final forgotten = <String>[];
  Habits list = habitList([]);
  bool retired = false;

  @override
  Future<Drill?> sessionNext(int id) async => drills.isEmpty ? null : drills.removeAt(0);

  @override
  Future<DrillFeedback> record(Drill drill, {required bool success, required int ms, required int hints}) async {
    recorded.add((drill.id, success));
    return DrillFeedback(
      xp: 3,
      skills: const [],
      retired: retired,
      goalMetNow: false,
      streak: const Streak(current: 1, best: 1, todayMet: false),
      sessionDone: false,
      sessionXp: 3,
    );
  }

  @override
  Future<Habits> habits() async => list;

  @override
  Future<bool> habitsEnabled() async => true;

  @override
  Future<void> forgetHabit(String key) async {
    forgotten.add(key);
    list = habitList([]);
  }

  @override
  List<ThemeChoice> themeTexts(List<String> keys) => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeMind extends MindService {
  _FakeMind() : super(Directory('/nonexistent'));
  final ranked = <int>[];

  @override
  Future<MindTier?> installed() async =>
      MindTier(id: 'maia3-5m', name: 'Light', file: 'x', bytes: BigInt.one, params: 1, sha256: '');

  @override
  Future<void> rankPractice(int session) async {
    ranked.add(session);
    throw StateError('no');
  }
}

void main() {
  late SharedPreferences prefs;

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({'settings.sound': false});
    prefs = await SharedPreferences.getInstance();
  });

  void phone(WidgetTester tester) {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
  }

  Widget app(Widget child, {_FakeCoach? coach, MindService? mind, bool bare = false}) => ProviderScope(
    retry: (_, _) => null,
    overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      if (coach != null) coachProvider.overrideWithValue(coach),
      if (mind != null) mindProvider.overrideWithValue(mind),
    ],
    child: MaterialApp(
      theme: buildTheme(),
      home: bare ? child : Scaffold(body: SingleChildScrollView(child: child)),
    ),
  );

  group('Progress › Your habits', () {
    testWidgets('says what it takes when there are none', (tester) async {
      await tester.pumpWidget(app(HabitsGroup(habits: habitList([], games: 1), onOpen: (_) {})));
      expect(find.text('No repeated mistakes yet'), findsOneWidget);
      expect(find.textContaining('1 game looked at so far'), findsOneWidget);
    });

    testWidgets('shows the change, then where each habit stands', (tester) async {
      phone(tester);
      String? opened;
      await tester.pumpWidget(
        app(
          HabitsGroup(
            habits: habitList(
              [
                habit('fork', 'You miss forks', status: HabitStatus.returned),
                habit('pin', 'You miss pins', needed: 1),
                habit('loose', 'You leave pieces hanging', kind: HabitKind.allowed, status: HabitStatus.improving),
                habit('mate', 'You miss forced mates', status: HabitStatus.fixed, needed: null),
                habit('skewer', 'You miss skewers', dormant: true),
              ],
              now: 0.27,
              before: 0.42,
            ),
            onOpen: (k) => opened = k,
          ),
        ),
      );
      expect(find.text('0.27'), findsOneWidget);
      expect(find.text('down 36%'), findsOneWidget);
      expect(find.text('Came back'), findsOneWidget);
      expect(find.text('You missed 4 of your last 6 chances. Take the next 5 and it is fixed.'), findsOneWidget);
      expect(find.text('You missed 4 of your last 6 chances. Take the next one and it is fixed.'), findsOneWidget);
      expect(
        find.text('You missed 4 of your last 6 chances. 5 more games without it and it is fixed.'),
        findsOneWidget,
      );
      // A fixed one asks for nothing.
      expect(find.text('You missed 4 of your last 6 chances.'), findsOneWidget);
      expect(find.text('You miss skewers'), findsNothing);
      await tester.ensureVisible(find.text('Show all 5'));
      await tester.tap(find.text('Show all 5'));
      await tester.pump();
      expect(find.text('Not seen lately'), findsOneWidget);
      await tester.ensureVisible(find.text('You miss forks'));
      await tester.tap(find.text('You miss forks'));
      expect(opened, 'missed:fork');
    });

    testWidgets('a small change is not called one', (tester) async {
      await tester.pumpWidget(app(HabitsGroup(habits: habitList([], now: 0.40, before: 0.42), onOpen: (_) {})));
      expect(find.text('about the same'), findsOneWidget);
    });
  });

  testWidgets('a habit\'s page: the numbers, the games, training and forgetting', (tester) async {
    phone(tester);
    final coach = _FakeCoach([])
      ..list = habitList([
        habit('fork', 'You miss forks', moments: [moment('g2', 31), moment('g1', 12)]),
      ]);
    await tester.pumpWidget(app(const HabitScreen(habitKey: 'missed:fork'), coach: coach, bare: true));
    await tester.pumpAndSettle();
    expect(find.text('4 of 6 chances'), findsOneWidget);
    expect(find.textContaining('sure it is under 45%'), findsOneWidget);
    expect(find.textContaining('Mostly with a knight.'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Players at your level miss'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('35%'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Most at your level see it'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('4 of 6'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Move 16'), 200, scrollable: find.byType(Scrollable).first);
    expect(find.text('Train this'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Forget this habit'), 200, scrollable: find.byType(Scrollable).first);
    await tester.tap(find.text('Forget this habit'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Forget'));
    await tester.pumpAndSettle();
    expect(coach.forgotten, ['missed:fork']);
    expect(find.text('This is no longer one of your habits.'), findsOneWidget);
  });

  testWidgets('a question takes one answer and explains', (tester) async {
    final answers = <bool>[];
    await tester.pumpWidget(app(QuestionView(question: _question, onAnswer: answers.add)));
    await tester.tap(find.text('A piece had no defender.'));
    await tester.pump();
    expect(find.text('Not that one'), findsOneWidget);
    expect(find.text('Look for skewers.'), findsOneWidget);
    await tester.tap(find.text('Two pieces stood on one line.'));
    await tester.pump();
    expect(answers, [false]);
  });

  testWidgets('a habit session: the question shows the position, and Next waits for the answer', (tester) async {
    phone(tester);
    const puzzle = Puzzle(
      id: 'moment:g1:12',
      fen: _start,
      moves: ['e2e4', 'e7e5'],
      rating: 0,
      rd: 0,
      popularity: 0,
      plays: 0,
      themes: [],
    );
    Drill drill(DrillKind kind, {Question? question, String? note}) => Drill(
      id: kind.name,
      kind: kind,
      block: BlockKind.habit,
      idea: 'Look for a double attack.',
      why: '',
      accepted: const [],
      rated: false,
      puzzle: puzzle,
      question: question,
      note: note,
      step: 0,
      steps: 2,
    );
    final coach = _FakeCoach([
      drill(DrillKind.question, question: _question),
      drill(DrillKind.moment, note: 'You missed this one in your game.'),
    ])..retired = true;
    // The coach brain is asked to pick the practice; that it cannot is no matter.
    final mind = _FakeMind();
    await tester.pumpWidget(
      app(
        const DrillScreen(source: SessionDrills(1, 'You miss forks')),
        coach: coach,
        mind: mind,
        bare: true,
      ),
    );
    await tester.pumpAndSettle();
    expect(mind.ranked, [1]);
    expect(find.text('What gave it away?'), findsOneWidget);
    expect(find.byType(ChessBoard), findsOneWidget);
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    expect(find.text('What gave it away?'), findsOneWidget);
    await tester.tap(find.text('Two pieces stood on one line.'));
    await tester.pumpAndSettle();
    expect(find.text('That\'s it'), findsOneWidget);
    expect(coach.recorded, [('question', true)]);
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    expect(find.text('From your game'), findsOneWidget);
    expect(find.text('You missed this one in your game.'), findsOneWidget);
    // The opponent's move comes after a beat.
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.text('Solution'));
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 700));
    }
    expect(find.text('This position leaves your reviews'), findsOneWidget);
  });

  group('after a game', () {
    GameHabit h(HabitKind kind, String label, int chances, int misses, [HabitStatus? became]) => GameHabit(
      key: '${kind.name}:x',
      kind: kind,
      label: label,
      noun: 'forks',
      chances: chances,
      misses: misses,
      became: became,
    );

    test('says what happened to a habit', () {
      String text(GameHabit x) => habitLine(x).text;
      expect(text(h(HabitKind.missed, 'You miss forks', 2, 1, HabitStatus.new_)), 'A new habit: you miss forks.');
      expect(
        text(h(HabitKind.allowed, 'You get pinned', 1, 1, HabitStatus.returned)),
        'An old habit is back: you get pinned.',
      );
      expect(text(h(HabitKind.allowed, 'You get pinned', 1, 0, HabitStatus.fixed)), 'Fixed: you no longer get pinned.');
      expect(text(h(HabitKind.missed, 'You miss forks', 2, 0)), 'Habit held off: you took all 2 chances for forks.');
      expect(text(h(HabitKind.missed, 'You miss forks', 1, 1)), 'It happened again: you miss forks.');
      expect(
        text(h(HabitKind.missed, 'You miss forks', 3, 1)),
        'An old habit: you miss forks. You took 2 of 3 chances.',
      );
    });

    testWidgets('leaves out what merely did not happen', (tester) async {
      await tester.pumpWidget(
        app(HabitLines([h(HabitKind.allowed, 'You get pinned', 1, 0), h(HabitKind.missed, 'You miss forks', 1, 0)])),
      );
      expect(find.textContaining('get pinned'), findsNothing);
      expect(find.text('Habit held off: you took your chance for forks.'), findsOneWidget);
      await tester.pumpWidget(app(HabitLines([h(HabitKind.allowed, 'You get pinned', 1, 0, HabitStatus.improving)])));
      expect(find.byType(Divider), findsNothing);
    });
  });

  test('a move in review knows its habits and what came before', () {
    final habits = habitList([
      habit('fork', 'You miss forks', misses: 3, moments: [moment('g3', 20), moment('g2', 8), moment('g1', 12)]),
      habit('loose', 'You leave pieces hanging', kind: HabitKind.allowed, moments: [moment('g2', 8, caught: true)]),
    ]);
    expect(habitsAt(habits, 'g3', 20).single.before, 2);
    // The blunder check stopped the other habit's move: it was not played.
    expect(habitsAt(habits, 'g2', 8).map((n) => (n.key, n.before)), [('missed:fork', 1)]);
    expect(habitsAt(habits, 'g2', 9), isEmpty);
  });

  test('a chance taken in review says how many in a row', () {
    final habits = habitList([
      habit(
        'fork',
        'You miss forks',
        taken: const [
          HabitTaken(game: 'g3', ply: 20, streak: 5),
          HabitTaken(game: 'g1', ply: 8, streak: 1),
        ],
      ),
    ]);
    expect(habitHeldAt(habits, 'g3', 20), (
      key: 'missed:fork',
      title: 'You took this chance',
      subtitle: 'Forks: 5 chances in a row.',
    ));
    expect(habitHeldAt(habits, 'g1', 8)?.subtitle, 'Forks: the first since you last missed one.');
    expect(habitHeldAt(habits, 'g3', 8), isNull);
  });

  test('the blunder check watches what is still being allowed', () {
    Habit allowed(String motif, String label, {HabitStatus status = HabitStatus.active, bool dormant = false}) =>
        habit(motif, label, kind: HabitKind.allowed, status: status, dormant: dormant);
    final watched = watchedHabits(
      habitList([
        allowed('mate_in_one', 'You allow mate in one'),
        allowed('mate', 'You walk into forced mates'),
        allowed('fork', 'You walk into forks', status: HabitStatus.fixed),
        allowed('pin', 'You get pinned', dormant: true),
        allowed('trapped', 'You get your pieces trapped'),
        habit('skewer', 'You miss skewers'),
      ]),
    );
    expect(watched, {Motif.mate: 'You allow mate in one'});
  });
}
