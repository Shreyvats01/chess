import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../coach/coach_providers.dart';
import '../coach/coach_service.dart';
import '../settings/settings_controller.dart';

/// The day as the coach counts them.
int _dayOf(DateTime d) => DateTime.utc(d.year, d.month, d.day).difference(DateTime.utc(1970)).inDays;

/// The reminders for a player without a plan, and the one that a streak is
/// about to end. A plan's own come first: there is never more than one a day.
///
/// They are set some days ahead and set anew whenever the app is used, so
/// what is still waiting when the app stays closed stops by itself after
/// [dailyAhead] of them.
List<Reminder> dailyReminders({
  required DateTime now,
  required Today today,
  required List<Reminder> plan,
  required bool planRuns,
  required int? minute,
  required bool streak,
}) {
  final day0 = _dayOf(now), minuteNow = now.hour * 60 + now.minute;
  final trained = today.goalMet || (today.session?.done ?? false);
  final out = [...plan];
  if (minute != null && !planRuns) {
    final first = trained || minute <= minuteNow ? 1 : 0;
    for (var i = 0; i < dailyAhead; i++) {
      out.add(
        Reminder(
          day: day0 + first + i,
          minute: minute,
          title: 'Time for ${today.budgetMin} minutes of chess',
          text: i == dailyAhead - 1
              ? 'This is the last reminder for now. Your coach is here whenever you want to go on.'
              : _what(today, i),
        ),
      );
    }
  }
  if (streak && today.streak.current >= 3) {
    final day = today.goalMet || minuteNow >= streakMinute ? day0 + 1 : day0;
    if (!out.any((r) => r.day.toInt() == day)) {
      out.add(
        Reminder(
          day: day,
          minute: streakMinute,
          title: 'Your ${today.streak.current}-day streak',
          text: today.freezes > 0
              ? 'A few minutes today keep it going. If not, a freeze covers the day.'
              : 'A few minutes today keep it going.',
        ),
      );
    }
  }
  out.sort((a, b) => a.day.toInt().compareTo(b.day.toInt()));
  return out;
}

/// How many daily reminders wait at most.
const dailyAhead = 5;

/// The evening reminder of a streak: 20:30.
const streakMinute = 20 * 60 + 30;

/// What waits, one thing at a time. What is due only grows until then.
String _what(Today t, int turn) {
  final things = [
    if (t.dueCards > 0)
      t.dueCards == 1
          ? 'One position is due, just before you would forget it.'
          : '${t.dueCards} positions are due, just before you would forget them.',
    if (t.newMistakes > 0)
      t.newMistakes == 1
          ? 'A mistake from your games is ready to practise.'
          : '${t.newMistakes} mistakes from your games are ready to practise.',
    'Today\'s session is ready when you are.',
  ];
  return things[turn % things.length];
}

/// What the player chose about reminders outside a plan.
class DailyReminders {
  DailyReminders(this._ref);
  final Ref _ref;

  static const minuteKey = 'remind.daily', streakKey = 'remind.streak';

  SharedPreferences get _prefs => _ref.read(sharedPreferencesProvider);

  /// The minute of the day; null when there is none.
  int? get minute => _prefs.getInt(minuteKey);
  bool get streak => _prefs.getBool(streakKey) ?? false;

  /// Changes them, and has the phone's reminders set anew.
  Future<void> setMinute(int? m) async {
    await (m == null ? _prefs.remove(minuteKey) : _prefs.setInt(minuteKey, m));
    _ref.invalidate(planProvider);
  }

  Future<void> setStreak(bool on) async {
    await _prefs.setBool(streakKey, on);
    _ref.invalidate(planProvider);
  }

  /// [plan] and what comes beside it.
  Future<List<Reminder>> beside(List<Reminder> plan) async {
    if (minute == null && !streak) return plan;
    final coach = _ref.read(coachProvider);
    final running = await coach.plan();
    return dailyReminders(
      now: DateTime.now(),
      today: await coach.today(),
      plan: plan,
      planRuns: running != null && running.status != PlanStatus.finished,
      minute: minute,
      streak: streak,
    );
  }
}

final dailyRemindersProvider = Provider<DailyReminders>(DailyReminders.new);
