import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:timezone/timezone.dart' as tz;

import '../coach/coach_service.dart';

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

class DeviceReminders implements ReminderPhone {
  DeviceReminders();

  final _plugin = FlutterLocalNotificationsPlugin();
  Future<void>? _ready;

  @override
  bool get supported => Platform.isAndroid || Platform.isIOS;

  Future<void> _init() async {
    try {
      await (_ready ??= _plugin.initialize(
        settings: const InitializationSettings(
          android: AndroidInitializationSettings('ic_reminder'),
          // Asked for when the player wants reminders, not at the start.
          iOS: DarwinInitializationSettings(
            requestAlertPermission: false,
            requestBadgePermission: false,
            requestSoundPermission: false,
          ),
        ),
      ));
    } catch (_) {
      _ready = null; // Tried again the next time.
      rethrow;
    }
  }

  AndroidFlutterLocalNotificationsPlugin? get _android =>
      _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
  IOSFlutterLocalNotificationsPlugin? get _ios =>
      _plugin.resolvePlatformSpecificImplementation<IOSFlutterLocalNotificationsPlugin>();

  @override
  Future<bool> allowed() async {
    if (!supported) return false;
    await _init();
    if (_android case final android?) return await android.areNotificationsEnabled() ?? false;
    return (await _ios?.checkPermissions())?.isEnabled ?? false;
  }

  @override
  Future<bool> ask() async {
    if (!supported) return false;
    await _init();
    if (_android case final android?) return await android.requestNotificationsPermission() ?? false;
    return await _ios?.requestPermissions(alert: true, sound: true) ?? false;
  }

  @override
  Future<void> hold(List<Reminder> reminders) async {
    if (!supported) return;
    await _init();
    await _plugin.cancelAll();
    final now = DateTime.now();
    for (final (i, r) in reminders.indexed) {
      final at = dueAt(r);
      if (!at.isAfter(now)) continue;
      await _plugin.zonedSchedule(
        id: i + 1,
        title: r.title,
        body: r.text,
        // The moment itself, so that no list of time zones is needed.
        scheduledDate: tz.TZDateTime.from(at, tz.UTC),
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        notificationDetails: NotificationDetails(
          android: AndroidNotificationDetails(
            'plan',
            'Plan reminders',
            channelDescription: 'At most one a day, on the training days of your plan',
            category: AndroidNotificationCategory.reminder,
            styleInformation: BigTextStyleInformation(r.text),
          ),
          iOS: const DarwinNotificationDetails(threadIdentifier: 'plan'),
        ),
      );
    }
  }
}

final reminderPhoneProvider = Provider<ReminderPhone>((ref) => DeviceReminders());

/// Keeps the phone's reminders in step with the plan. One run at a time;
/// what is asked for meanwhile makes it run once more.
class ReminderKeeper {
  ReminderKeeper(this._phone, this._coach);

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
        await _phone.hold(await _phone.allowed() ? await _coach.reminders() : const []);
      } catch (e) {
        debugPrint('The reminders could not be set: $e');
      }
    } while (_again);
  }
}
