// The end of a run says what it moved, and nothing it did not.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/coach/coach_providers.dart';
import 'package:hindsight/coach/coach_service.dart';
import 'package:hindsight/design/theme.dart';
import 'package:hindsight/settings/settings_controller.dart';
import 'package:hindsight/ui/badges/level.dart';
import 'package:hindsight/ui/badges/week.dart';
import 'package:hindsight/ui/train/recap.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _none = Moments(first: false, news: [], months: [], finds: [], records: []);

class _Coach implements CoachService {
  _Coach(this.now, this.after, {this.shown = true});
  final Today now;
  final Quests after;
  final bool shown;

  @override
  Future<bool> badgesShown() async => shown;
  @override
  Future<Today> today() async => now;
  @override
  Future<Quests> quests() async => after;
  @override
  Future<Moments> moments() async => _none;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

XpLevel _level(int xp) => XpLevel(level: 12, xp: xp, need: 250, file: 2, rank: 4, queens: 2, boards: 0);

Today _today({required int xp, required bool trained, int streak = 4}) => Today(
  coachLine: '',
  streak: Streak(current: streak, best: 9, todayMet: trained),
  daysMet: 40,
  badgesShown: true,
  freezes: 0,
  xpToday: xp,
  goalXp: 50,
  goalMet: false,
  trained: trained,
  week: [DayMark.kept, if (trained) DayMark.kept else DayMark.open, for (var i = 0; i < 5; i++) DayMark.blank],
  milestone: 7,
  freezeIn: 3,
  level: _level(xp),
  race: Race(xp: xp, daysLeft: 6),
  dueCards: 0,
  newMistakes: 0,
  budgetMin: 10,
  hasPuzzles: true,
  placementDone: true,
  games: 1,
  rating: 1500,
  ratingRd: 80,
  weekly: const Weekly(xp: 0, activeDays: 0, puzzles: 0, solved: 0, reviews: 0, minutes: 0, ratingChange: 0),
);

Quests _quests({required bool done}) => Quests(
  quests: [
    Quest(
      slot: 0,
      kind: QuestKind.session,
      key: '',
      title: 'Finish today\'s session',
      detail: '',
      target: 1,
      progress: done ? 1 : 0,
      done: done,
    ),
    const Quest(
      slot: 1,
      kind: QuestKind.review,
      key: 'g',
      title: 'Done this morning',
      detail: '',
      target: 1,
      progress: 1,
      done: true,
    ),
  ],
  canSwap: false,
  month: const MonthView(year: 2026, month: 12, points: 3, target: 23, earned: false, open: true),
  envelope: Envelope(done: done ? 2 : 1, need: 2, waiting: done ? 1 : 0, opened: false),
);

DrillFeedback _fb(int xp, {double? from, double? to}) => DrillFeedback(
  xp: xp,
  skills: [if (from != null) SkillChange(skill: 'forks', name: 'Forks', before: from, after: to!)],
  retired: false,
  goalMetNow: false,
  streak: const Streak(current: 1, best: 1, todayMet: false),
  sessionDone: false,
  sessionXp: 0,
);

void main() {
  late SharedPreferences prefs;
  setUp(() async {
    SharedPreferences.setMockInitialValues({'settings.v1': '{"sound":false}'});
    prefs = await SharedPreferences.getInstance();
  });

  Future<void> show(WidgetTester tester, CoachService coach, Widget child, {double text = 1}) async {
    tester.view.physicalSize = const Size(720, 1280);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs), coachProvider.overrideWithValue(coach)],
        child: MaterialApp(
          theme: buildTheme(),
          builder: (context, c) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(text)),
            child: c!,
          ),
          home: Scaffold(body: child),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  test('a run counts what was right in a row, and what grew', () {
    final run = RunTally()
      ..add(_fb(10, from: 1400, to: 1410), success: true)
      ..add(_fb(10, from: 1410, to: 1422), success: true)
      ..add(_fb(2, from: 1422, to: 1412), success: false)
      ..add(_fb(10), success: true);
    expect((run.xp, run.done, run.solved, run.best, run.row), (32, 4, 3, 2, 1));
    // From where it began to where it ended, not the best step on the way.
    expect((run.improved?.name, run.improved?.before, run.improved?.after), ('Forks', 1400, 1412));
    expect((RunTally()..add(_fb(2, from: 1400, to: 1390), success: false)).improved, isNull);
  });

  testWidgets('a session shows what it moved', (tester) async {
    final before = (today: _today(xp: 10, trained: false), quests: _quests(done: false));
    final coach = _Coach(_today(xp: 95, trained: true, streak: 5), _quests(done: true));
    final run = RunTally()..add(_fb(85), success: true);
    await show(tester, coach, RunSummary(rush: false, run: run, best: null, news: RunNews(before), onDone: () {}));
    expect(find.text('+85 XP'), findsOneWidget);
    expect(find.text('1 of 1 solved'), findsOneWidget);
    expect(find.text('155 XP to level 13'), findsOneWidget);
    expect(find.text('5 days in a row'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('A sealed move waits for you'), 100);
    expect(find.text('Finish today\'s session'), findsOneWidget);
    expect(find.text('Done this morning'), findsNothing, reason: 'the run did not do that');
  });

  testWidgets('a run that kept no day and did no quest says neither', (tester) async {
    final before = (today: _today(xp: 95, trained: true), quests: _quests(done: true));
    final coach = _Coach(_today(xp: 100, trained: true), _quests(done: true));
    await show(tester, coach, SingleChildScrollView(child: RunNews(before)));
    expect(find.byType(LevelView), findsOneWidget);
    expect(find.byType(WeekStrip), findsNothing);
    expect(find.text('Quest done'), findsNothing);
  });

  testWidgets('hidden in Settings, only the training itself is told', (tester) async {
    final before = (today: _today(xp: 10, trained: false), quests: _quests(done: false));
    final coach = _Coach(_today(xp: 95, trained: true), _quests(done: true), shown: false);
    final run = RunTally()..add(_fb(85), success: true);
    await show(tester, coach, RunSummary(rush: false, run: run, best: null, news: RunNews(before), onDone: () {}));
    expect(find.text('1 of 1 solved'), findsOneWidget);
    expect(find.byType(LevelView), findsNothing);
    expect(find.textContaining('in a row'), findsNothing);
  });

  testWidgets('nothing to train is said plainly, and a rush by its record', (tester) async {
    final coach = _Coach(_today(xp: 0, trained: false), _quests(done: false));
    await show(tester, coach, RunSummary(rush: false, run: RunTally(), best: null, onDone: () {}));
    expect(find.text('Nothing to train right now'), findsOneWidget);
    expect(find.textContaining('XP'), findsNothing);
    final rush = RunTally();
    for (var i = 0; i < 9; i++) {
      rush.add(_fb(2), success: true);
    }
    await show(tester, coach, RunSummary(rush: true, run: rush, best: 9, onDone: () {}), text: 2);
    expect(find.text('9 solved'), findsOneWidget);
    expect(find.text('A new best'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
