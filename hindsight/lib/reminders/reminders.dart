import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../coach/coach_service.dart';
import '../notifications/device_notices.dart';

/// The part of the phone that shows reminders. They are set on the phone
/// itself; nothing is sent anywhere.
abstract interface class ReminderPhone {
  /// Whether this device can show something at a set time.
  bool get supported;

  /// Whether the player lets the app show reminders.
  Future<bool> allowed();

  /// Asks the player, if the phone still lets the app ask.
  Future<bool> ask();

  /// Holds these and no others.
  Future<void> hold(List<Reminder> reminders);
}

/// When a reminder is due, by the phone's own clock.
DateTime dueAt(Reminder r) {
  final day = DateTime.utc(1970, 1, 1 + r.day.toInt());
  return DateTime(day.year, day.month, day.day, r.minute ~/ 60, r.minute % 60);
}

final reminderPhoneProvider = Provider<ReminderPhone>((ref) => ref.watch(deviceNoticesProvider));

/// Keeps the phone's reminders in step with the plan. One run at a time;
/// what is asked for meanwhile makes it run once more.
class ReminderKeeper {
  ReminderKeeper(this._phone, this._coach, {this.more});

  /// What to hold besides the plan's reminders, given those.
  final Future<List<Reminder>> Function(List<Reminder> plan)? more;

  final ReminderPhone _phone;
  final CoachService _coach;
  Future<void>? _running;
  bool _again = false;

  Future<void> sync() {
    if (!_phone.supported) return Future.value();
    if (_running case final running?) {
      _again = true;
      return running;
    }
    return _running = _run().whenComplete(() => _running = null);
  }

  Future<void> _run() async {
    do {
      _again = false;
      try {
        // Without leave there is nothing to hold, and nothing went by.
        if (!await _phone.allowed()) {
          await _phone.hold(const []);
          continue;
        }
        final plan = await _coach.reminders();
        await _phone.hold(await more?.call(plan) ?? plan);
      } catch (e) {
        debugPrint('The reminders could not be set: $e');
      }
    } while (_again);
  }
}
