// The phone's reminders follow the plan: set anew after every change, and
// none without leave.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/coach/coach_service.dart';
import 'package:hindsight/reminders/daily.dart';
import 'package:hindsight/reminders/reminders.dart';
import 'package:hindsight/ui/plan/plan_text.dart';

const _one = Reminder(
  day: 20800,
  minute: 1170,
  title: 'After dinner: 10 minutes of chess',
  text: 'Four positions are due.',
);

class _Coach implements CoachService {
  int asked = 0;
  Completer<void>? wait;
  List<Reminder> says = const [_one];

  @override
  Future<List<Reminder>> reminders() async {
    asked++;
    await wait?.future;
    return says;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Phone implements ReminderPhone {
  bool lets = true, fails = false;
  final held = <List<Reminder>>[];

  @override
  bool supported = true;
  @override
  Future<bool> allowed() async => lets;
  @override
  Future<bool> ask() async => lets;
  @override
  Future<void> hold(List<Reminder> reminders) async {
    if (fails) throw StateError('no');
    held.add(reminders);
  }
}

void main() {
  test('a reminder is due by the phone\'s own clock', () {
    final day = dayOf(DateTime(2026, 3, 29));
    expect(dueAt(Reminder(day: day, minute: 1170, title: '', text: '')), DateTime(2026, 3, 29, 19, 30));
    expect(dueAt(Reminder(day: day, minute: 0, title: '', text: '')), DateTime(2026, 3, 29));
  });

  test('what the coach says is what the phone holds', () async {
    final coach = _Coach(), phone = _Phone();
    final keeper = ReminderKeeper(phone, coach);
    await keeper.sync();
    expect(phone.held, [
      const [_one],
    ]);
    coach.says = const [];
    await keeper.sync();
    expect(phone.held.last, isEmpty, reason: 'trained, paused or ended: none is left');
  });

  test('without leave it holds none, and the coach does not count any as missed', () async {
    final coach = _Coach(), phone = _Phone()..lets = false;
    await ReminderKeeper(phone, coach).sync();
    expect(phone.held, [isEmpty]);
    expect(coach.asked, 0);
  });

  test('changes while it is at work make it run once more, not many times', () async {
    final coach = _Coach()..wait = Completer(), phone = _Phone();
    final keeper = ReminderKeeper(phone, coach);
    final all = [for (var i = 0; i < 5; i++) keeper.sync()];
    await pumpEventQueue();
    coach.wait!.complete();
    await Future.wait(all);
    expect(coach.asked, 2);
  });

  test('a phone that fails is tried again the next time', () async {
    final coach = _Coach(), phone = _Phone()..fails = true;
    final keeper = ReminderKeeper(phone, coach);
    await keeper.sync();
    phone.fails = false;
    await keeper.sync();
    expect(phone.held, hasLength(1));
  });

  test('a device without them is left alone', () async {
    final coach = _Coach(), phone = _Phone()..supported = false;
    await ReminderKeeper(phone, coach).sync();
    expect(coach.asked, 0);
    expect(phone.held, isEmpty);
  });

  group('outside a plan', () {
    final evening = DateTime(2026, 5, 4, 18), day = dayOf(evening);
    Today today({int streak = 0, bool trained = false, int due = 4}) => _Today(streak, trained, due);
    List<(int, int)> when({
      Today? t,
      DateTime? now,
      List<Reminder> plan = const [],
      bool planRuns = false,
      int? minute = 19 * 60,
      bool streak = false,
    }) => [
      for (final r in dailyReminders(
        now: now ?? evening,
        today: t ?? today(),
        plan: plan,
        planRuns: planRuns,
        minute: minute,
        streak: streak,
      ))
        (r.day.toInt() - day, r.minute),
    ];

    test('one a day, for some days, then silence', () {
      expect(when(), [for (var i = 0; i < 5; i++) (i, 1140)]);
      final said = dailyReminders(
        now: evening,
        today: today(),
        plan: const [],
        planRuns: false,
        minute: 1140,
        streak: false,
      );
      expect(said.first.text, contains('4 positions are due'));
      expect(said.last.text, contains('last reminder'));
    });

    test('none today once trained, or when the time is past', () {
      expect(when(t: today(trained: true)).first.$1, 1);
      expect(when(now: DateTime(2026, 5, 4, 20)).first.$1, 1);
    });

    test('a plan has its own', () {
      expect(
        when(
          planRuns: true,
          plan: [Reminder(day: day, minute: 480, title: '', text: '')],
        ),
        [(0, 480)],
      );
    });

    test('a streak is spoken of on a day without another reminder', () {
      expect(when(t: today(streak: 6), minute: null, streak: true), [(0, streakMinute)]);
      expect(when(t: today(streak: 6), streak: true), isNot(contains((0, streakMinute))));
      expect(when(t: today(streak: 6, trained: true), minute: null, streak: true), [(1, streakMinute)]);
      expect(when(t: today(streak: 2), minute: null, streak: true), isEmpty);
    });
  });
}

class _Today implements Today {
  _Today(int days, this.trained, this.dueCards) : streak = Streak(current: days, best: days, todayMet: trained);
  @override
  final Streak streak;

  /// The session or the goal: a day needs only one of them.
  @override
  final bool trained;
  @override
  final int dueCards;
  @override
  int get budgetMin => 10;
  @override
  int get newMistakes => 0;
  @override
  int get freezes => 0;
  @override
  Null get session => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
