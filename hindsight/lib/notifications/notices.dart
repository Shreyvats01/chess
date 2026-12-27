import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'device_notices.dart';

/// What Hindsight says in the phone's notification panel. Each has a channel
/// of its own on Android, so that the player can silence one and keep the
/// others.
enum NoticeChannel {
  /// The one notice that shows while the app works out of sight. Silent.
  work('work', 'Background work', 'How far downloads and the analysis of your games are. Makes no sound.'),

  /// Something the player waited for is there, or needs them.
  results('results', 'Results', 'When your games are analysed or a download is ready'),

  /// The plan's and the daily reminders. Never more than one a day.
  reminders('plan', 'Training reminders', 'At most one a day, and none once you have trained');

  const NoticeChannel(this.id, this.title, this.description);
  final String id, title, description;
}

/// Where a tap on a notice leads.
enum NoticeTarget { today, train, play, progress, brain, puzzles }

/// A button on a notice.
@immutable
class NoticeAction {
  const NoticeAction(this.id, this.label);
  final String id, label;
  @override
  bool operator ==(Object other) => other is NoticeAction && other.id == id && other.label == label;
  @override
  int get hashCode => Object.hash(id, label);
}

/// A notice as it stands. Two that look the same are equal, so that nothing
/// is sent twice.
@immutable
class Notice {
  const Notice({
    required this.title,
    required this.text,
    this.target = NoticeTarget.today,
    this.progress,
    this.actions = const [],
  });

  final String title, text;
  final NoticeTarget target;

  /// 0 to 100; null for work without an end in sight. Only for work.
  final int? progress;
  final List<NoticeAction> actions;

  @override
  bool operator ==(Object other) =>
      other is Notice &&
      other.title == title &&
      other.text == text &&
      other.target == target &&
      other.progress == progress &&
      listEquals(other.actions, actions);
  @override
  int get hashCode => Object.hash(title, text, target, progress, Object.hashAll(actions));
  @override
  String toString() => 'Notice($title | $text | $progress)';
}

/// The things that can be ready. A newer notice about the same thing takes
/// the place of the older one.
enum ResultKind { games, brain, puzzles }

/// The phone's notification panel.
abstract interface class NoticePanel {
  /// Whether this device can go on working behind a notice.
  bool get canWork;

  Future<bool> allowed();
  Future<bool> ask();

  /// Opens the phone's own settings for these notices.
  Future<void> openSettings();

  /// Shows [notice] and keeps the app at work with it. Only with the app in
  /// sight. Throws when the phone does not let it.
  Future<void> startWork(Notice notice);
  Future<void> updateWork(Notice notice);
  Future<void> endWork();

  Future<void> post(ResultKind kind, Notice notice, {bool silent = false});

  /// Takes back what [post] showed.
  Future<void> clear(ResultKind kind);

  /// Taps on a notice, also the one that opened the app.
  Stream<NoticeTarget> get taps;

  /// Presses of a notice's button, by [NoticeAction.id].
  Stream<String> get presses;
}

final noticePanelProvider = Provider<NoticePanel>((ref) => ref.watch(deviceNoticesProvider));
