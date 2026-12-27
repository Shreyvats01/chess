import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:timezone/timezone.dart' as tz;

import '../coach/coach_service.dart';
import '../reminders/reminders.dart';
import 'notices.dart';

/// The notification numbers. Reminders count from 1.
const _workId = 1000, _resultId = 1100, _remindersEnd = 100;

const _pressPort = 'dev.hindsight/notice-press';

/// A button was pressed without opening the app. Android calls this in an
/// isolate of its own; the app at work listens at the port.
@pragma('vm:entry-point')
void onNoticePress(NotificationResponse response) =>
    IsolateNameServer.lookupPortByName(_pressPort)?.send(response.actionId);

/// The phone's notifications, on Android and iOS. Nothing is sent anywhere:
/// all of them are made on the phone.
class DeviceNotices implements NoticePanel, ReminderPhone {
  static const _device = MethodChannel('dev.hindsight/device');

  final _plugin = FlutterLocalNotificationsPlugin();
  final _taps = StreamController<NoticeTarget>.broadcast();
  final _presses = StreamController<String>.broadcast();
  Future<void>? _ready;
  ReceivePort? _port;
  DateTime? _started;

  @override
  bool get supported => Platform.isAndroid || Platform.isIOS;
  @override
  bool get canWork => Platform.isAndroid;

  @override
  Stream<NoticeTarget> get taps {
    if (supported) unawaited(_init().catchError((Object e) => debugPrint('No notifications: $e')));
    return _taps.stream;
  }

  @override
  Stream<String> get presses => _presses.stream;

  Future<void> _init() => _ready ??= _start().catchError((Object e, StackTrace s) {
    _ready = null; // Tried again the next time.
    Error.throwWithStackTrace(e, s);
  });

  Future<void> _start() async {
    await _plugin.initialize(
      settings: const InitializationSettings(
        android: AndroidInitializationSettings('ic_reminder'),
        // Asked for when there is something to show, not at the start.
        iOS: DarwinInitializationSettings(
          requestAlertPermission: false,
          requestBadgePermission: false,
          requestSoundPermission: false,
        ),
      ),
      onDidReceiveNotificationResponse: _responded,
      onDidReceiveBackgroundNotificationResponse: onNoticePress,
    );
    if (_android case final android?) {
      _port = ReceivePort()..listen((id) => id is String ? _presses.add(id) : null);
      IsolateNameServer.removePortNameMapping(_pressPort);
      IsolateNameServer.registerPortWithName(_port!.sendPort, _pressPort);
      for (final c in NoticeChannel.values) {
        await android.createNotificationChannel(
          AndroidNotificationChannel(
            c.id,
            c.title,
            description: c.description,
            importance: c == NoticeChannel.work ? Importance.low : Importance.defaultImportance,
            playSound: c != NoticeChannel.work,
            enableVibration: c != NoticeChannel.work,
            showBadge: c != NoticeChannel.work,
          ),
        );
      }
    }
    final launch = await _plugin.getNotificationAppLaunchDetails();
    if (launch?.didNotificationLaunchApp ?? false) {
      if (launch!.notificationResponse case final response?) _responded(response);
    }
  }

  void _responded(NotificationResponse r) {
    if (r.actionId case final id? when id.isNotEmpty) return _presses.add(id);
    _taps.add(NoticeTarget.values.asNameMap()[r.payload] ?? NoticeTarget.today);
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
  Future<void> openSettings() async {
    if (supported) await _plugin.openAppNotificationSettings();
  }

  // ------------------------------------------------------------------ work

  AndroidNotificationDetails _workDetails(Notice n) => AndroidNotificationDetails(
    NoticeChannel.work.id,
    NoticeChannel.work.title,
    channelDescription: NoticeChannel.work.description,
    importance: Importance.low,
    priority: Priority.low,
    category: AndroidNotificationCategory.progress,
    ongoing: true,
    autoCancel: false,
    onlyAlertOnce: true,
    showWhen: false,
    showProgress: true,
    maxProgress: 100,
    progress: n.progress ?? 0,
    indeterminate: n.progress == null,
    color: _green,
    actions: [for (final a in n.actions) AndroidNotificationAction(a.id, a.label, cancelNotification: false)],
  );

  @override
  Future<void> startWork(Notice notice) async {
    if (!canWork) return;
    await _init();
    await _android!.startForegroundService(
      id: _workId,
      title: notice.title,
      body: notice.text,
      payload: notice.target.name,
      notificationDetails: _workDetails(notice),
      // Without the app there is no work, so Android need not bring it back.
      startType: AndroidServiceStartType.startNotSticky,
      foregroundServiceTypes: {AndroidServiceForegroundType.foregroundServiceTypeDataSync},
    );
    _started = DateTime.now();
    await _device.invokeMethod<void>('stayAwake', true);
  }

  @override
  Future<void> updateWork(Notice notice) async {
    if (!canWork) return;
    // The service keeps the notice with its number, however it is changed.
    await _plugin.show(
      id: _workId,
      title: notice.title,
      body: notice.text,
      payload: notice.target.name,
      notificationDetails: NotificationDetails(android: _workDetails(notice)),
    );
  }

  @override
  Future<void> endWork() async {
    if (!canWork) return;
    await _init();
    await _device.invokeMethod<void>('stayAwake', false);
    // Android ends an app whose service is stopped before it has shown its
    // notice, which it does a moment after it was started.
    final since = DateTime.now().difference(_started ?? DateTime(0));
    if (since < _settle) await Future<void>.delayed(_settle - since);
    await _android!.stopForegroundService();
    await _plugin.cancel(id: _workId);
  }

  // --------------------------------------------------------------- results

  @override
  Future<void> post(ResultKind kind, Notice notice, {bool silent = false}) async {
    if (!await allowed()) return;
    await _plugin.show(
      id: _resultId + kind.index,
      title: notice.title,
      body: notice.text,
      payload: notice.target.name,
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          NoticeChannel.results.id,
          NoticeChannel.results.title,
          channelDescription: NoticeChannel.results.description,
          category: AndroidNotificationCategory.status,
          styleInformation: BigTextStyleInformation(notice.text),
          color: _green,
          silent: silent,
        ),
        iOS: DarwinNotificationDetails(threadIdentifier: NoticeChannel.results.id, presentSound: !silent),
      ),
    );
  }

  @override
  Future<void> clear(ResultKind kind) async {
    if (!supported) return;
    await _init();
    await _plugin.cancel(id: _resultId + kind.index);
  }

  // ------------------------------------------------------------- reminders

  @override
  Future<void> hold(List<Reminder> reminders) async {
    if (!supported) return;
    await _init();
    // The ones waiting, and one still on the panel: it is answered or old.
    final ids = {
      for (final r in await _plugin.pendingNotificationRequests()) r.id,
      for (final r in await _plugin.getActiveNotifications()) ?r.id,
    };
    for (final id in ids.where((id) => id < _remindersEnd)) {
      await _plugin.cancel(id: id);
    }
    final now = DateTime.now();
    for (final (i, r) in reminders.indexed) {
      final at = dueAt(r);
      if (!at.isAfter(now)) continue;
      await _plugin.zonedSchedule(
        id: i + 1,
        title: r.title,
        body: r.text,
        payload: NoticeTarget.today.name,
        // The moment itself, so that no list of time zones is needed.
        scheduledDate: tz.TZDateTime.from(at, tz.UTC),
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        notificationDetails: NotificationDetails(
          android: AndroidNotificationDetails(
            NoticeChannel.reminders.id,
            NoticeChannel.reminders.title,
            channelDescription: NoticeChannel.reminders.description,
            category: AndroidNotificationCategory.reminder,
            styleInformation: BigTextStyleInformation(r.text),
            color: _green,
          ),
          iOS: DarwinNotificationDetails(threadIdentifier: NoticeChannel.reminders.id),
        ),
      );
    }
  }

  void dispose() {
    _port?.close();
    unawaited(_taps.close());
    unawaited(_presses.close());
  }

  static const _settle = Duration(seconds: 2);
  static const _green = Color(0xFF0F4C3A);
}

final deviceNoticesProvider = Provider<DeviceNotices>((ref) {
  final notices = DeviceNotices();
  ref.onDispose(notices.dispose);
  return notices;
});
