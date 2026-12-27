// The phone's reminders follow the plan: set anew after every change, and
// none without leave.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/coach/coach_service.dart';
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
}
