// The plan in the app: four questions, Today's strip in every state, the
// plan's page, the look back on a week, and the report.
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/coach/coach_providers.dart';
import 'package:hindsight/coach/coach_service.dart';
import 'package:hindsight/design/design.dart';
import 'package:hindsight/design/theme.dart';
import 'package:hindsight/reminders/reminders.dart';
import 'package:hindsight/settings/settings_controller.dart';
import 'package:hindsight/ui/plan/make_plan_screen.dart';
import 'package:hindsight/ui/plan/plan_card.dart';
import 'package:hindsight/ui/plan/plan_screen.dart';
import 'package:hindsight/ui/plan/plan_text.dart';
import 'package:hindsight/ui/plan/report_screen.dart';
import 'package:hindsight/ui/plan/week_check_screen.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Monday 7 December 2026.
final _monday = dayOf(DateTime(2026, 12, 7));

const _intake = Intake(want: Want.tactics, days: 0x1F, minutes: 10, weeks: 4, cue: 'After dinner');

TaskView _task(TaskKind kind, String title, {int target = 1, int progress = 0, String key = ''}) => TaskView(
  kind: kind,
  title: title,
  detail: 'About $title',
  key: key,
  target: target,
  progress: progress,
  done: progress >= target,
);

WeekView _week(int n, {bool begun = false, bool closed = false, int trained = 0}) => WeekView(
  week: n,
  purpose: Purpose.values[n - 1],
  title: const ['Learn', 'Drill', 'Apply', 'Prove'][n - 1],
  about: 'What week $n is for',
  firstDay: _monday + 7 * (n - 1),
  lastDay: _monday + 7 * n - 1,
  planned: 5,
  trained: trained,
  tasks: [
    _task(TaskKind.lesson, 'Lesson: Forks', key: 'forks', progress: begun ? 1 : 0),
    _task(TaskKind.goal, '12 positions', target: 12, progress: begun ? 5 : 0),
    _task(TaskKind.games, 'Play 1 game'),
  ],
  begun: begun,
  closed: closed,
);

const _goals = [
  GoalView(
    id: 'habit:missed:fork',
    title: 'Find forks',
    main: true,
    why: 'You missed 8 of your last 10 chances.',
    before: 'missed 19 of 24',
    since: 'missed 1 of 6',
    verdict: Verdict.likely,
    over: false,
  ),
  GoalView(
    id: 'winning',
    title: 'Win your won games',
    main: false,
    why: '',
    before: '',
    since: '',
    verdict: Verdict.open,
    over: false,
  ),
];

PlanView _plan({
  PlanStatus status = PlanStatus.active,
  bool checkDue = false,
  String offer = '',
  String note = '',
  String focus = '',
  String news = '',
  int week = 2,
  Intake intake = _intake,
}) => PlanView(
  id: 7,
  status: status,
  intake: intake,
  goals: _goals,
  weeks: [
    for (var n = 1; n <= 4; n++)
      _week(n, begun: n <= week, closed: n < week, trained: n < week ? 5 : (n == week ? 3 : 0)),
  ],
  week: week,
  trainsToday: true,
  nextDay: _monday + 8,
  checkDue: checkDue,
  offer: offer,
  changes: note.isEmpty ? const [] : [PlanNote(atMs: 1796000000000, text: note)],
  note: note,
  focus: focus,
  news: news,
);

final _report = PlanReport(
  id: 7,
  firstDay: _monday,
  lastDay: _monday + 27,
  planned: 20,
  trained: 17,
  minutes: 185,
  puzzles: 96,
  games: 9,
  reviews: 1,
  lessons: 3,
  lost: const ReportLine(
    title: 'Points lost to mistakes',
    text: '1.90 points a game, over 9 games (before: 2.30).',
    verdict: Verdict.open,
    more: 14,
  ),
  goals: const [
    ReportLine(
      title: 'Find forks',
      text: 'You missed 3 of 14 chances (before: 9 of 15).',
      verdict: Verdict.clear,
      rating: (1200, 1290),
    ),
    ReportLine(
      title: 'Win your won games',
      text: 'You won 7 of the 9 games you were winning (before: 11 of 20).',
      verdict: Verdict.likely,
      more: 4,
    ),
  ],
  check: (5, 8),
  next: const WantView(
    want: Want.endgames,
    title: 'Play better endgames',
    why: 'Endgames cost you about 0.30 points a game.',
  ),
);

class _Coach implements CoachService {
  _Coach({this.now, this.informed = true, Map<String, String>? profile, this.instead}) : kept = profile ?? {};

  PlanView? now;
  final bool informed;
  final WantView? instead;
  final Map<String, String> kept;
  final previews = <Intake>[];
  final started = <Intake>[];
  final steps = <PlanStep>[];
  final times = <(String, int?)>[];
  final minutes = <int>[];
  Feel? felt;
  WeekCheck? check;

  @override
  Future<PlanOptions> planOptions() async => PlanOptions(
    wants: [
      WantView(
        want: Want.tactics,
        title: 'See more tactics',
        why: informed ? 'You miss forks. You missed 8 of your last 10 chances.' : '',
      ),
      const WantView(want: Want.wonGames, title: 'Stop losing won games', why: ''),
      const WantView(want: Want.event, title: 'Get ready for an event', why: ''),
    ],
    informed: informed,
    minutes: 15,
  );

  @override
  Future<PlanPreview> previewPlan(Intake intake) async {
    previews.add(intake);
    return PlanPreview(
      intake: intake,
      goals: _goals,
      weeks: [for (var n = 1; n <= 4; n++) _week(n)],
      instead: intake.want == Want.tactics ? null : instead,
      check: !informed,
      wish: intake.wish == null ? '' : 'From 1200 (Lichess rapid) that is a real step.',
    );
  }

  @override
  Future<PlanView> startPlan(Intake intake) async {
    started.add(intake);
    return now = _plan(week: 1, intake: intake);
  }

  @override
  Future<PlanView?> plan() async => now;
  @override
  Future<PlanView?> movePlan(PlanStep step) async {
    steps.add(step);
    if (step == PlanStep.seen) now = null;
    return now;
  }

  @override
  Future<PlanView?> setPlanTime(String cue, int? remindAt) async {
    times.add((cue, remindAt));
    return now = _plan(
      intake: Intake(want: Want.tactics, days: 0x1F, minutes: 10, weeks: 4, cue: cue, remindAt: remindAt),
    );
  }

  @override
  Future<PlanView?> setPlanMinutes(int m) async {
    minutes.add(m);
    return now;
  }

  @override
  Future<WeekCheck?> checkWeek(Feel feel) async {
    felt = feel;
    return check;
  }

  @override
  Future<PlanReport> planReport(int id) async => _report;
  @override
  Future<List<PastPlan>> finishedPlans() async => [
    PastPlan(id: 7, firstDay: _monday, lastDay: _monday + 27, title: 'Take free pieces'),
  ];
  @override
  Future<String?> profile(String key) async => kept[key];
  @override
  Future<void> setProfile(String key, String value) async => kept[key] = value;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Phone implements ReminderPhone {
  _Phone({this.lets = true, this.supported = true});
  bool lets;
  int asked = 0;

  @override
  final bool supported;
  @override
  Future<bool> allowed() async => lets && asked > 0;
  @override
  Future<bool> ask() async {
    asked++;
    return lets;
  }

  @override
  Future<void> hold(List<Reminder> reminders) async {}
}

void main() {
  late SharedPreferences prefs;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  Future<void> show(
    WidgetTester tester,
    Widget child, {
    required _Coach coach,
    _Phone? phone,
    double text = 1,
    Size size = const Size(360, 800),
  }) async {
    tester.view.physicalSize = size * 3;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          coachProvider.overrideWithValue(coach),
          reminderPhoneProvider.overrideWithValue(phone ?? _Phone()),
        ],
        child: MaterialApp(
          theme: buildTheme(),
          builder: (context, c) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(text), disableAnimations: true),
            child: c!,
          ),
          home: child,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Looks for [f] from the top of the page to its end.
  Future<void> look(WidgetTester tester, Finder f) async {
    if (f.evaluate().isNotEmpty) return;
    final page = find.byType(Scrollable).first;
    tester.state<ScrollableState>(page).position.jumpTo(0);
    await tester.pumpAndSettle();
    for (var i = 0; i < 40 && f.evaluate().isEmpty; i++) {
      await tester.drag(page, const Offset(0, -200));
      await tester.pumpAndSettle();
    }
    expect(f, findsWidgets);
  }

  Future<void> tap(WidgetTester tester, String text) async {
    final f = find.text(text);
    await look(tester, f);
    await tester.ensureVisible(f.first);
    await tester.pumpAndSettle();
    await tester.tap(f.first);
    await tester.pumpAndSettle();
  }

  /// A page that opens the questions, so that they can be left.
  Widget door() => Consumer(
    builder: (context, ref, _) => Scaffold(
      body: Column(
        children: [
          const SizedBox(height: 60),
          TextButton(onPressed: () => openMakePlan(context), child: const Text('open')),
          switch (ref.watch(planProvider).value) {
            final p? => PlanCard(plan: p),
            null => const Text('no plan'),
          },
        ],
      ),
    ),
  );

  group('words', () {
    test('days', () {
      expect(daysText(0x7F), 'Every day');
      expect(daysText(0x1F), 'Monday to Friday');
      expect(daysText(0x60), 'Saturday and Sunday');
      expect(daysText(0x04), 'Wednesday');
      expect(daysText(0x15), 'Mon, Wed, Fri');
    });

    test('dates', () {
      expect(dateOf(_monday).weekday, DateTime.monday);
      expect(dayOf(dateOf(_monday)), _monday);
      expect(shortDate(_monday), '7 Dec');
      expect(dateSpan(_monday, _monday + 6), '7 to 13 Dec');
      expect(dateSpan(_monday + 21, _monday + 27), '28 Dec to 3 Jan');
      expect(weekdayOf(_monday), 'Monday');
    });
  });

  group('making a plan', () {
    testWidgets('four questions, then all of it on one page', (tester) async {
      final coach = _Coach();
      final phone = _Phone();
      await show(tester, door(), coach: coach, phone: phone);
      await tap(tester, 'open');
      expect(find.text('Your coach would start here'), findsOneWidget);
      expect(find.text('You miss forks. You missed 8 of your last 10 chances.'), findsOneWidget);
      await tap(tester, 'Continue');

      // Fifteen minutes is not one of the choices: the next one down.
      expect(find.textContaining('Monday to Friday: 50 minutes a week.'), findsOneWidget);
      await tap(tester, 'Sat');
      await tap(tester, '20 min');
      expect(find.textContaining('Mon, Tue, Wed, Thu, Fri, Sat: 2 h a week.'), findsOneWidget);
      await tap(tester, 'Continue');

      // It cannot go on without an answer.
      expect(find.text('Remind me'), findsNothing);
      await tap(tester, 'Continue');
      expect(find.text('When?'), findsOneWidget);
      await tap(tester, 'After dinner');
      expect(find.text('After dinner, I open Hindsight and do today\'s session.'), findsOneWidget);
      await tap(tester, 'Remind me');
      expect(phone.asked, 1);
      expect(find.text('7:30 PM'), findsOneWidget);
      // Another moment of the day moves the reminder with it.
      await tap(tester, 'Before bed');
      expect(find.text('9:30 PM'), findsOneWidget);
      await tap(tester, 'Continue');

      await tester.enterText(find.byType(TextField), '1400');
      await tap(tester, 'See the plan');
      const answered = Intake(
        want: Want.tactics,
        days: 0x3F,
        minutes: 20,
        weeks: 4,
        cue: 'Before bed',
        remindAt: 21 * 60 + 30,
        wish: 1400,
      );
      expect(coach.previews, [answered]);
      for (final text in [
        'Find forks',
        'Win your won games',
        '1. Learn',
        '4. Prove',
        'Lesson: Forks',
        'From 1200 (Lichess rapid) that is a real step.',
      ]) {
        await look(tester, find.text(text));
      }
      expect(coach.started, isEmpty);

      // Change goes back to the first question, with the answers kept.
      await tap(tester, 'Change');
      for (var i = 0; i < 3; i++) {
        await tap(tester, 'Continue');
      }
      await tap(tester, 'See the plan');
      expect(coach.previews.last, answered);
      await tap(tester, 'Start');
      expect(coach.started, [answered]);
      expect(coach.kept[remindersKey], 'yes');
      expect(find.text('Week 1 of 4  ·  Learn'), findsOneWidget, reason: 'back where it began, with the plan');
    });

    testWidgets('"not now" is final', (tester) async {
      final coach = _Coach();
      Future<void> make() async {
        await tap(tester, 'open');
        await tap(tester, 'Continue');
        await tap(tester, 'Continue');
        await tap(tester, 'After breakfast');
      }

      await show(tester, door(), coach: coach);
      await make();
      expect(find.text('Remind me'), findsOneWidget);
      await tap(tester, 'Continue');
      await tap(tester, 'See the plan');
      await tap(tester, 'Start');
      expect((coach.started.single.remindAt, coach.kept[remindersKey]), (null, 'no'));
      await make();
      expect(find.text('Remind me'), findsNothing);
    });

    testWidgets('a phone that does not let it says so', (tester) async {
      final coach = _Coach();
      await show(tester, door(), coach: coach, phone: _Phone(lets: false));
      await tap(tester, 'open');
      await tap(tester, 'Continue');
      await tap(tester, 'Continue');
      await tap(tester, 'After dinner');
      await tap(tester, 'Remind me');
      expect(find.textContaining('does not let Hindsight remind you'), findsOneWidget);
      expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
    });

    testWidgets('a device without reminders does not speak of them', (tester) async {
      final coach = _Coach();
      await show(tester, door(), coach: coach, phone: _Phone(supported: false));
      await tap(tester, 'open');
      await tap(tester, 'Continue');
      await tap(tester, 'Continue');
      await tap(tester, 'After dinner');
      expect(find.text('Remind me'), findsNothing);
      await tap(tester, 'Continue');
      await tap(tester, 'See the plan');
      await tap(tester, 'Start');
      expect(coach.kept, isNot(contains(remindersKey)), reason: 'it was not asked, so it is not a no');
    });

    testWidgets('an event sets the length', (tester) async {
      final coach = _Coach(informed: false);
      await show(tester, door(), coach: coach);
      await tap(tester, 'open');
      expect(find.textContaining('does not know enough of your games yet'), findsOneWidget);
      // Nothing is chosen for a player nobody knows.
      expect(tester.widget<HButton>(find.widgetWithText(HButton, 'Continue')).onPressed, isNull);
      await tap(tester, 'Get ready for an event');
      await tap(tester, 'OK');
      final day = dayOf(DateTime.now()) + 21;
      expect(find.text(shortDate(day)), findsOneWidget);
      await tap(tester, 'Continue');
      await tap(tester, 'Continue');
      await tap(tester, 'After dinner');
      await tap(tester, 'Continue');
      expect(find.text('Until ${shortDate(day)}'), findsOneWidget);
      expect(find.text('Four weeks'), findsNothing);
      await tap(tester, 'See the plan');
      expect((coach.previews.single.want, coach.previews.single.eventDay), (Want.event, day));
      await look(tester, find.textContaining('knows only a few of your games'));
    });

    testWidgets('what costs more is offered, once', (tester) async {
      const other = WantView(want: Want.tactics, title: 'See more tactics', why: 'You miss forks.');
      final coach = _Coach(instead: other);
      await show(tester, door(), coach: coach);
      await tap(tester, 'open');
      await tap(tester, 'Stop losing won games');
      await tap(tester, 'Continue');
      await tap(tester, 'Continue');
      await tap(tester, 'After dinner');
      await tap(tester, 'Continue');
      await tap(tester, 'See the plan');
      expect(find.text('Something else costs you more'), findsOneWidget);
      await tap(tester, 'See more tactics instead');
      expect(coach.previews.map((i) => i.want), [Want.wonGames, Want.tactics]);
      expect(find.text('Something else costs you more'), findsNothing);
    });
  });

  group('Today\'s strip', () {
    Future<void> card(WidgetTester tester, _Coach coach) => show(
      tester,
      Scaffold(
        body: Center(child: PlanCard(plan: coach.now!)),
      ),
      coach: coach,
    );

    testWidgets('where the plan is, spoken too', (tester) async {
      final handle = tester.ensureSemantics();
      await card(tester, _Coach(now: _plan()));
      expect(find.text('Week 2 of 4  ·  Drill'), findsOneWidget);
      expect(find.bySemanticsLabel('Your plan: week 2 of 4, Drill. Find forks. 3 of 5 days trained'), findsOneWidget);
      handle.dispose();
    });

    testWidgets('one thing at a time: the look back, then the offer, then the note', (tester) async {
      await card(
        tester,
        _Coach(
          now: _plan(checkDue: true, offer: 'Three days of 5 minutes would fit better.', note: 'A busy week.'),
        ),
      );
      expect(find.text('Look back on week 2'), findsOneWidget);
      expect(find.textContaining('would fit better'), findsNothing);
      expect(find.text('A busy week.'), findsNothing);

      final offered = _Coach(
        now: _plan(offer: 'Three days of 5 minutes would fit better.', note: 'A busy week.'),
      );
      await card(tester, offered);
      expect(find.text('A busy week.'), findsNothing);
      await tap(tester, 'Make it smaller');
      expect(offered.steps, [PlanStep.takeOffer]);

      final noted = _Coach(now: _plan(note: 'A busy week.'));
      await card(tester, noted);
      await tester.tap(find.byTooltip('Got it'));
      await tester.pumpAndSettle();
      expect(noted.steps, [PlanStep.noteSeen]);
    });

    testWidgets('paused, it asks for nothing', (tester) async {
      await card(
        tester,
        _Coach(
          now: _plan(status: PlanStatus.paused, checkDue: true, note: 'A busy week.'),
        ),
      );
      expect(find.text('Your plan is paused'), findsOneWidget);
      expect(find.byType(DayDots), findsNothing);
      expect(find.text('A busy week.'), findsNothing);
    });

    testWidgets('finished, it leads to the report, which is then read', (tester) async {
      final coach = _Coach(
        now: _plan(status: PlanStatus.finished, week: 4, news: 'Your plan is done.'),
      );
      await card(tester, coach);
      await tap(tester, 'Your plan\'s report');
      expect(find.text('You trained on 17 of 20 days'), findsOneWidget);
      expect(coach.steps, [PlanStep.seen]);
    });
  });

  group('the plan\'s page', () {
    testWidgets('what it asks, what it is about, what changed', (tester) async {
      final coach = _Coach(now: _plan(note: 'A little easier this week.'));
      await show(tester, const PlanScreen(), coach: coach);
      expect(find.text('Week 2 of 4'), findsOneWidget);
      expect(find.text('5/12'), findsOneWidget);
      for (final text in [
        'Before: missed 19 of 24\nSince: missed 1 of 6',
        'Likely',
        'Now',
        'A little easier this week.',
        'Plans you finished',
      ]) {
        await look(tester, find.text(text));
      }
      // A goal says how sure it is.
      await tap(tester, 'Find forks');
      expect(find.textContaining('it probably got better'), findsOneWidget);
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
      // A week to come says it may change.
      await tap(tester, '4. Prove');
      expect(find.text('Week 4: Prove'), findsOneWidget);
      expect(find.textContaining('As it looks now'), findsOneWidget);
    });

    testWidgets('minutes, time, pause, and an end that asks', (tester) async {
      final coach = _Coach(now: _plan());
      await show(tester, const PlanScreen(), coach: coach);
      await tap(tester, 'Minutes a day');
      await tap(tester, '20 min');
      expect(coach.minutes, [20]);
      await tap(tester, 'When');
      await tap(tester, 'Before bed');
      expect(coach.times, [('Before bed', null)]);
      await tap(tester, 'Reminders');
      await tap(tester, 'Remind me');
      expect(coach.times.last, ('Before bed', 21 * 60 + 30));
      expect(coach.kept[remindersKey], 'yes');
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
      await tap(tester, 'Pause');
      await tap(tester, 'End this plan');
      await tap(tester, 'Keep it');
      expect(coach.steps, [PlanStep.pause]);
      await tap(tester, 'End this plan');
      await tap(tester, 'End it');
      expect(coach.steps, [PlanStep.pause, PlanStep.stop]);
    });
  });

  group('the look back', () {
    testWidgets('one question, and what follows from it', (tester) async {
      final coach = _Coach(now: _plan(checkDue: true))
        ..check = WeekCheck(
          week: _week(2, begun: true, closed: true, trained: 4),
          moved: 'Forks: you missed 1 of 6 chances.',
          changes: const ['A little easier this week.'],
          next: _week(3),
        );
      await show(tester, const WeekCheckScreen(), coach: coach);
      expect(find.text('You trained on 3 of the 5 days you chose.'), findsOneWidget);
      await tap(tester, 'Too hard');
      expect(coach.felt, Feel.tooHard);
      expect(find.text('Forks: you missed 1 of 6 chances.'), findsOneWidget);
      expect(find.text('A little easier this week.'), findsOneWidget);
      expect(find.text('What week 3 is for. From Monday.'), findsOneWidget);
    });

    testWidgets('the last one leads to the report', (tester) async {
      final coach = _Coach(now: _plan(checkDue: true, week: 4))
        ..check = WeekCheck(
          week: _week(4, begun: true, closed: true, trained: 5),
          moved: 'You did it.',
          changes: const [],
        );
      await show(tester, const WeekCheckScreen(), coach: coach);
      coach.now = _plan(status: PlanStatus.finished, week: 4, news: 'Your plan is done.');
      await tap(tester, 'About right');
      expect(find.text('That was the last week'), findsOneWidget);
      await tap(tester, 'See the report');
      expect(find.text('You trained on 17 of 20 days'), findsOneWidget);
    });
  });

  group('the report', () {
    testWidgets('says how sure it is, in words', (tester) async {
      final coach = _Coach();
      await show(tester, const ReportScreen(id: 7), coach: coach);
      expect(find.text('Clear'), findsOneWidget);
      expect(find.text('Likely'), findsOneWidget);
      expect(find.text('Can\'t tell yet'), findsOneWidget);
      expect(find.text('About 4 more games would settle it'), findsOneWidget);
      expect(find.text('Its puzzle rating: 1200, now 1290'), findsOneWidget);
      expect(find.text('3 h 5 min  ·  3 lessons'), findsOneWidget);
      expect(find.text('game reviewed'), findsOneWidget);
      expect(coach.steps, isEmpty, reason: 'an old report has nothing to mark');
    });

    testWidgets('is saved as a picture', (tester) async {
      (String, Uint8List)? saved;
      await show(
        tester,
        ReportScreen(
          id: 7,
          savePicture: (name, png) async {
            saved = (name, png);
            return true;
          },
        ),
        coach: _Coach(),
      );
      final button = find.text('Save as a picture');
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(button);
        for (var i = 0; i < 100 && saved == null; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      });
      await tester.pumpAndSettle();
      expect(saved!.$1, 'hindsight-plan-2027-01-03.png');
      expect(saved!.$2.sublist(1, 4), 'PNG'.codeUnits);
      expect(find.text('Picture saved.'), findsOneWidget);
    });

    testWidgets('offers the next plan, unless one is running', (tester) async {
      await show(tester, const ReportScreen(id: 7), coach: _Coach());
      await tap(tester, 'Play better endgames');
      expect(find.text('What do you want?'), findsOneWidget);
      await show(tester, const ReportScreen(id: 7), coach: _Coach(now: _plan()));
      expect(find.text('Play better endgames'), findsNothing);
    });
  });

  testWidgets('games carry the thing to keep in mind', (tester) async {
    await show(
      tester,
      const Scaffold(body: FocusCard()),
      coach: _Coach(now: _plan(focus: 'Trade pieces, not pawns.')),
    );
    expect(find.text('Trade pieces, not pawns.'), findsOneWidget);
    await show(
      tester,
      const Scaffold(body: FocusCard()),
      coach: _Coach(now: _plan()),
    );
    expect(find.text('Keep in mind'), findsNothing);
  });

  testWidgets('everything fits a small phone with large text', (tester) async {
    final due = _plan(
      checkDue: true,
      note: 'A busy week. The next one keeps the work on forks and leaves the extras out.',
    );
    for (final screen in [
      const PlanScreen(),
      const WeekCheckScreen(),
      const ReportScreen(id: 7),
      Scaffold(
        body: ListView(
          children: [
            PlanCard(plan: _plan(offer: 'Three days of 5 minutes would fit better.')),
            const PlanOffer(),
            PlanCard(plan: due),
          ],
        ),
      ),
    ]) {
      await show(
        tester,
        screen,
        coach: _Coach(now: due),
        text: 1.8,
        size: const Size(320, 640),
      );
      expect(tester.takeException(), isNull, reason: '${screen.runtimeType}');
    }
    final coach = _Coach();
    await show(tester, const MakePlanScreen(), coach: coach, text: 1.8, size: const Size(320, 640));
    await tap(tester, 'Continue');
    await tap(tester, 'Continue');
    await tap(tester, 'After dinner');
    await tap(tester, 'Continue');
    await tap(tester, 'See the plan');
    expect(coach.previews, hasLength(1));
    expect(tester.takeException(), isNull);
  });
}
