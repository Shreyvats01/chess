import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/coach/coach_service.dart';
import 'package:hindsight/data/online_games.dart';
import 'package:hindsight/design/theme.dart';
import 'package:hindsight/settings/settings_controller.dart';
import 'package:hindsight/ui/progress/progress_screen.dart';
import 'package:hindsight/ui/badges/week.dart';
import 'package:hindsight/ui/today/today_screen.dart';
import 'package:hindsight/ui/train/train_screen.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

late SharedPreferences _prefs;

Widget _app(Widget child) => ProviderScope(
  overrides: [sharedPreferencesProvider.overrideWithValue(_prefs)],
  child: MaterialApp(
    theme: buildTheme(),
    home: Scaffold(body: child),
  ),
);

const _weekly = Weekly(xp: 120, activeDays: 4, puzzles: 30, solved: 22, reviews: 9, minutes: 41, ratingChange: 35);

Today _today({
  SessionView? session,
  bool hasPuzzles = true,
  int games = 3,
  int dueCards = 0,
  Streak streak = const Streak(current: 6, best: 9, todayMet: false),
  Repair? repair,
  int daysMet = 40,
  bool badgesShown = true,
  bool trained = false,
}) => Today(
  coachLine: 'Forks cost you most this week. Let\'s fix that.',
  streak: streak,
  repair: repair,
  daysMet: daysMet,
  badgesShown: badgesShown,
  freezes: 1,
  xpToday: 15,
  goalXp: 50,
  goalMet: false,
  trained: trained,
  week: const [DayMark.kept, DayMark.frozen, DayMark.off, DayMark.missed, DayMark.kept, DayMark.open, DayMark.blank],
  milestone: 7,
  freezeIn: 3,
  level: const XpLevel(level: 12, xp: 90, need: 250, file: 2, rank: 4, queens: 2, boards: 0),
  race: Race(xp: 120, usual: 200, best: 310, daysLeft: 2),
  dueCards: dueCards,
  newMistakes: 2,
  budgetMin: 10,
  session: session,
  hasPuzzles: hasPuzzles,
  placementDone: true,
  games: games,
  rating: 1480,
  ratingRd: 90,
  weekly: _weekly,
);

SkillView _skill(String id, String name, String group, double rating) => SkillView(
  id: id,
  name: name,
  blurb: '',
  group: group,
  rating: rating,
  rd: 80,
  provisional: false,
  evidence: 30,
  pointsPerGame: 0.2,
  games: 5,
  priority: 1,
  change30D: 12,
  lessonStep: 0,
);

void main() {
  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    _prefs = await SharedPreferences.getInstance();
  });

  testWidgets('Today offers a session with a choice of length', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    int? started;
    await tester.pumpWidget(
      _app(
        TodayView(
          today: _today(dueCards: 4),
          onStart: (m) => started = m,
          onContinue: (_) {},
          onReview: () {},
          onImport: (_) {},
        ),
      ),
    );
    expect(find.text('Forks cost you most this week. Let\'s fix that.'), findsOneWidget);
    expect(find.text('4 positions are due for review'), findsOneWidget);
    await tester.tap(find.text('20 min'));
    await tester.pump();
    await tester.tap(find.text('Start'));
    expect(started, 20);
    await tester.scrollUntilVisible(find.text('This week'), 300);
    expect(find.text('4/7'), findsOneWidget);
    expect(find.text('+35'), findsOneWidget);
    expect(find.text('80 XP to your usual week'), findsOneWidget);
    expect(find.text('120 XP  ·  usual 200  ·  best 310  ·  2 days left'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Level 12'), 300);
    expect(find.text('160 XP to level 13'), findsOneWidget);
  });

  testWidgets('the week is told in words, not only in marks', (tester) async {
    await tester.pumpWidget(
      _app(TodayView(today: _today(), onStart: (_) {}, onContinue: (_) {}, onReview: () {}, onImport: (_) {})),
    );
    expect(
      find.bySemanticsLabel(
        'This week: Monday trained, Tuesday kept by a freeze, Wednesday a day off, Thursday no training, '
        'Friday trained, Saturday today, still open',
      ),
      findsOneWidget,
    );
    expect(find.text('6-day streak  ·  1 to 7  ·  1 freeze saved'), findsOneWidget);
  });

  test('the race is against your own weeks only', () {
    Race race(int xp, {int? usual, int? best}) => Race(xp: xp, usual: usual, best: best, daysLeft: 3);
    expect(RaceView.title(race(80)), 'Your first full week');
    expect(RaceView.title(race(150, usual: 200, best: 310)), '50 XP to your usual week');
    expect(RaceView.title(race(200, usual: 200, best: 310)), '110 XP to your best week');
    expect(RaceView.title(race(310, usual: 200, best: 310)), 'Level with your best week');
    expect(RaceView.title(race(311, usual: 200, best: 310)), 'Your best week yet');
  });

  testWidgets('Today shows the plan of an unfinished session', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    int? continued;
    const session = SessionView(
      id: 7,
      budgetMin: 10,
      blocks: [
        BlockView(kind: BlockKind.warmup, title: 'Warm-up', why: '', count: 2, done: 2, solved: 2),
        BlockView(
          kind: BlockKind.focus,
          title: 'Focus: forks',
          why: 'Forks cost you 0.3 points a game.',
          skillName: 'Forks',
          count: 5,
          done: 1,
          solved: 1,
        ),
      ],
      done: false,
      xp: 10,
      step: 3,
      steps: 7,
    );
    await tester.pumpWidget(
      _app(
        TodayView(
          today: _today(session: session),
          onStart: (_) {},
          onContinue: (id) => continued = id,
          onReview: () {},
          onImport: (_) {},
        ),
      ),
    );
    expect(find.text('3 of 7'), findsOneWidget);
    expect(find.text('Focus: forks'), findsOneWidget);
    expect(find.text('1/5'), findsOneWidget);
    await tester.tap(find.text('Focus: forks'));
    await tester.pumpAndSettle();
    expect(find.text('Forks cost you 0.3 points a game.'), findsOneWidget);
    Navigator.of(tester.element(find.text('Forks cost you 0.3 points a game.'))).pop();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Continue'));
    expect(continued, 7);
  });

  testWidgets('a streak that ended shows what stays, never a zero', (tester) async {
    Future<void> show(Today t) => tester.pumpWidget(
      _app(
        TodayView(
          today: t,
          onStart: (_) {},
          onContinue: (_) {},
          onReview: () {},
          onImport: (_) {},
          quests: const Text('the quests'),
        ),
      ),
    );
    const over = Streak(current: 0, best: 12, todayMet: false);
    await show(_today(streak: over, repair: const Repair(days: 12, xpLeft: 85)));
    expect(find.text('Your 12-day streak ended. 85 XP today brings it back.'), findsOneWidget);
    await show(_today(streak: over));
    expect(find.text('Best streak 12 days  ·  40 days trained in all'), findsOneWidget);
    await show(_today(streak: const Streak(current: 0, best: 0, todayMet: false), daysMet: 0));
    expect(find.textContaining('0-day'), findsNothing);
    await tester.scrollUntilVisible(find.text('the quests'), 200);
    // Hidden in Settings: neither streaks nor quests.
    await show(_today(badgesShown: false));
    expect(find.text('the quests', skipOffstage: false), findsNothing);
    expect(find.textContaining('streak'), findsNothing);
    expect(find.textContaining('Level', skipOffstage: false), findsNothing);
    expect(find.textContaining('usual week', skipOffstage: false), findsNothing);
  });

  testWidgets('Today asks for games and a puzzle library when it has neither', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    GameSite? site;
    await tester.pumpWidget(
      _app(
        TodayView(
          today: _today(hasPuzzles: false, games: 0),
          onStart: (_) {},
          onContinue: (_) {},
          onReview: () {},
          onImport: (s) => site = s,
        ),
      ),
    );
    expect(find.byType(LibraryNeededCard), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Learn from your games'), 300);
    await tester.scrollUntilVisible(find.text('From Lichess'), 200);
    await tester.ensureVisible(find.text('From Lichess'));
    await tester.pump();
    await tester.tap(find.text('From Lichess'));
    expect(site, GameSite.lichess);
  });

  testWidgets('Progress ranks costs and groups skills', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    String? picked;
    final progress = Progress(
      rating: 1512,
      ratingRd: 60,
      ratingHistory: const [(1, 1450), (2, 1490), (3, 1512)],
      skills: [_skill('forks', 'Forks', 'tactics', 1400), _skill('rook_endgames', 'Rook endgames', 'endgames', 1550)],
      costs: const [
        Cost(skill: 'forks', name: 'Forks', points: 0.31),
        Cost(skill: 'hanging', name: 'Hanging pieces', points: 0.12),
      ],
      games: GamesSummary(
        games: 6,
        accuracy: 78,
        recentAccuracy: Float64List.fromList([70, 75, 81, 79, 84, 80]),
        mistakesPerGame: 2.5,
        blundersPerGame: 0.8,
        accuracyByPhase: const [88, 74, null],
        timeTroubleMistakes: 3,
        timeTroubleShare: 0.2,
      ),
      openings: const [OpeningView(name: 'Italian Game', games: 4, score: 0.625, accuracy: 81)],
      puzzles: 120,
      puzzlesSolved30D: 40,
      puzzles30D: 55,
      cards: 18,
      dueCards: 3,
      reviews: 64,
      knowledge: const KnowledgeReport(
        predictions: 320,
        needed: 200,
        baseLoss: 0.52,
        loss: 0.49,
        active: true,
        weekAway: -0.12,
        twentiethToday: -0.2,
      ),
      knowledgeOff: false,
      suggestedBot: 1210,
      strength: const [
        Strength(
          id: 'bots',
          name: 'Against the app\'s bots',
          rating: 1212,
          rd: 81,
          games: 14,
          needs: 0,
          change: 40,
          line: [(0, 1172), (86400000, 1212)],
        ),
        Strength(id: 'lichess:blitz', name: 'Lichess blitz', rating: 1433, games: 1, needs: 0, line: [(0, 1433)]),
      ],
      slips: const SlipReport(
        moves: 640,
        needed: 300,
        mistakeRate: 0.08,
        patterns: [
          SlipPattern(
            id: 'winning',
            label: 'When you are winning',
            advice: 'Check their checks.',
            skill: 'conversion',
            moves: 200,
            rate: 0.2,
            otherRate: 0.05,
          ),
        ],
      ),
    );
    bool? knowledge;
    await tester.pumpWidget(
      _app(ProgressView(progress: progress, onSkill: (id, _) => picked = id, onKnowledge: (on) => knowledge = on)),
    );
    expect(find.text('1512'), findsOneWidget);
    expect(find.text('1130 to 1290  ·  14 games without help'), findsOneWidget);
    expect(find.text('1 game'), findsOneWidget);
    await tester.tap(find.text('Against the app\'s bots'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Up 40 in three months.'), findsOneWidget);
    expect(find.text('Last 2 days with games, between 1172 and 1212'), findsOneWidget);
    Navigator.of(tester.element(find.textContaining('Up 40 in three months.'))).pop();
    await tester.pumpAndSettle();
    expect(find.text('What\'s costing you points'), findsOneWidget);
    expect(find.text('Hanging pieces'), findsOneWidget);
    await tester.tap(find.text('Forks').first);
    expect(picked, 'forks');
    await tester.scrollUntilVisible(find.text('How your form changes'), 300);
    expect(
      find.text(
        'On a puzzle you solve 75% of the time when fresh: after a week away from a skill, 63%; '
        'by your 20th puzzle of a day, 55%.',
      ),
      findsOneWidget,
    );
    await tester.ensureVisible(find.text('Pick puzzles with it'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pick puzzles with it'));
    expect(knowledge, isFalse);
    await tester.scrollUntilVisible(find.text('When you are winning'), 300);
    expect(find.text('A mistake every 5 moves, against every 20 otherwise. Check their checks.'), findsOneWidget);
    await tester.tap(find.text('When you are winning'));
    expect(picked, 'conversion');
    await tester.scrollUntilVisible(find.text('Italian Game'), 300);
    expect(find.text('Italian Game'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Positions in review'), 300);
    expect(find.text('18  ·  3 due'), findsOneWidget);
  });

  test('your form says nothing until the knowledge memory has earned it', () {
    KnowledgeReport report({int n = 320, bool active = false, double week = 0, double day = 0}) => KnowledgeReport(
      predictions: n,
      needed: 200,
      baseLoss: 0.5,
      loss: 0.5,
      active: active,
      weekAway: week,
      twentiethToday: day,
    );
    expect(formText(report(n: 57)), ('Still learning your form', '57 of 200 rated puzzles'));
    expect(formText(report()).$1, 'Your results follow your ratings');
    expect(formText(report(active: true, week: -0.01, day: 0.02)).$2, startsWith('Your results differ'));
    expect(
      formText(report(active: true, day: -0.1)).$2,
      'On a puzzle you solve 75% of the time when fresh: by your 20th puzzle of a day, 65%.',
    );
  });
}
