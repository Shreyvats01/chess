import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../downloads/downloads.dart';
import '../memory/memory_governor.dart';
import '../session/batch_analyzer.dart';
import '../settings/settings_controller.dart';
import 'notices.dart';

/// The buttons of the notice.
abstract final class WorkAction {
  static const stopGames = 'stop-games', stopDownloads = 'stop-downloads';
}

/// The notice about everything at work now; null when nothing is. One notice
/// for all of it: the analysis leads, because its games are what the player
/// waits for. How far it is stands in the title: folded, Android shows the
/// bar in place of the text.
Notice? describeWork(BatchProgress? batch, ExtraStates extras) {
  final games = batch != null && batch.running ? batch : null;
  final active = [
    for (final e in Extra.values)
      if (extras[e] case final s? when s.active) (e, s),
  ];
  // The one at work, not one that waits for its turn.
  final extra = active.where((x) => x.$2.stage != ExtraStage.waiting).firstOrNull ?? active.firstOrNull;
  if (games == null && extra == null) return null;
  const percent = _percent;
  if (games != null) {
    final also = extra == null
        ? ''
        : ' · ${extra.$1.title}${extra.$2.fraction == null ? '' : ' ${percent(extra.$2.fraction!)}%'}';
    return Notice(
      title: '${games.done} of ${games.total} games analysed',
      text: 'Your coach learns from your games$also',
      target: NoticeTarget.today,
      progress: percent(games.fraction),
      actions: [
        NoticeAction(WorkAction.stopGames, extra == null ? 'Stop' : 'Stop analysis'),
        if (extra != null) const NoticeAction(WorkAction.stopDownloads, 'Stop download'),
      ],
    );
  }
  final (e, s) = extra!;
  final more = active.length > 1 ? ' · ${active.last.$1.title} is next' : '';
  final what = switch ((e, s.stage)) {
    (_, ExtraStage.building) => 'Building the puzzle library',
    (Extra.brain, _) => 'Downloading the coach brain',
    (Extra.puzzles, _) => 'Downloading the puzzle library',
  };
  return Notice(
    title: s.fraction == null ? what : '$what · ${percent(s.fraction!)}%',
    text: '${s.detail}$more',
    target: e == Extra.brain ? NoticeTarget.brain : NoticeTarget.puzzles,
    progress: s.fraction == null ? null : percent(s.fraction!),
    actions: const [NoticeAction(WorkAction.stopDownloads, 'Stop')],
  );
}

int _percent(double fraction) => (fraction.clamp(0, 1) * 100).floor();

/// The notice about a finished analysis; null when there is nothing to say.
Notice? describeGames(BatchProgress b) {
  if (b.running || b.done == 0) return null;
  final games = b.done == 1 ? '1 game is analysed' : '${b.done} games are analysed';
  return Notice(
    title: games,
    text: b.learned == 0
        ? 'Your coach knew them already.'
        : 'Your coach learned from ${b.learned == b.done ? (b.done == 1 ? 'it' : 'all of them') : '${b.learned} of them'}. '
              'Today\'s session uses them.',
    target: NoticeTarget.today,
  );
}

/// The notice about a download that ended; null while it runs.
Notice? describeExtra(Extra e, ExtraState s) => switch ((s.stage, e)) {
  (ExtraStage.done, Extra.brain) => const Notice(
    title: 'The coach brain is ready',
    text: 'Opponents and advice now fit players of your rating better.',
    target: NoticeTarget.play,
  ),
  (ExtraStage.done, Extra.puzzles) => const Notice(
    title: 'The puzzle library is ready',
    text: 'Puzzles for every level and theme, also without a connection.',
    target: NoticeTarget.train,
  ),
  (ExtraStage.failed, _) => Notice(
    title: '${e.title}: the download stopped',
    text: '${s.error ?? ''} Tap to try again.'.trim(),
    target: e == Extra.brain ? NoticeTarget.brain : NoticeTarget.puzzles,
  ),
  _ => null,
};

/// Whether the player wants to hear when something is ready.
const resultNoticesKey = 'notices.results';
const _askedKey = 'notices.asked';

/// Asks once to show notices, at the moment the player starts something that
/// goes on in the background. A "no" is an answer: Settings can change it.
Future<void> askForNotices(WidgetRef ref) async {
  final prefs = ref.read(sharedPreferencesProvider);
  final panel = ref.read(noticePanelProvider);
  if (prefs.getBool(_askedKey) ?? false) return;
  await prefs.setBool(_askedKey, true);
  try {
    if (!await panel.allowed()) await panel.ask();
  } catch (e) {
    debugPrint('Could not ask to show notices: $e');
  }
}

/// Night: what is ready then is said without a sound.
bool isNight(DateTime t) => t.hour >= 22 || t.hour < 8;

/// Keeps downloads and the analysis of games going with the app out of
/// sight, and the notification panel in step with them.
///
/// On Android a foreground service with a notice does it. Where there is none
/// (iOS), work waits for the app to be opened again, as it does when Android
/// refuses.
class BackgroundWork {
  BackgroundWork(
    this._ref, {
    this.every = const Duration(seconds: 1),
    this.limit = const Duration(hours: 5, minutes: 30),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final WidgetRef _ref;

  /// Android drops notices that change many times a second.
  final Duration every;

  /// Android stops this kind of service after six hours out of sight, and
  /// the app with it if it does not stop by itself.
  final Duration limit;
  final DateTime Function() _now;

  late final NoticePanel _panel = _ref.read(noticePanelProvider);
  late final MemoryGovernor _memory = _ref.read(memoryProvider);
  final _subs = <void Function()>[];
  Notice? _shown;
  Timer? _next, _tooLong;
  bool _on = false, _refused = false;
  Future<void> _turn = Future.value();

  void start() {
    final games = _ref.listenManual(batchAnalyzerProvider, (before, now) {
      if ((before?.running ?? false) && now != null && !now.running) _finished(ResultKind.games, describeGames(now));
      _sync();
    });
    final extras = _ref.listenManual(downloadsProvider, (before, now) {
      for (final e in Extra.values) {
        final s = now[e];
        if (s != null && !s.active && (before?[e]?.active ?? false)) {
          _finished(e == Extra.brain ? ResultKind.brain : ResultKind.puzzles, describeExtra(e, s));
        }
      }
      _sync();
    });
    final presses = _panel.presses.listen(_pressed);
    _subs.addAll([games.close, extras.close, presses.cancel]);
    _sync();
  }

  void _pressed(String id) {
    switch (id) {
      case WorkAction.stopGames:
        _ref.read(batchAnalyzerProvider.notifier).cancel();
      case WorkAction.stopDownloads:
        for (final e in Extra.values) {
          if (_ref.read(downloadsProvider)[e]?.active ?? false) {
            unawaited(_ref.read(downloadsProvider.notifier).cancel(e));
          }
        }
    }
  }

  Notice? get _wanted => describeWork(_ref.read(batchAnalyzerProvider), _ref.read(downloadsProvider));

  /// One call to the phone after the other.
  void _then(Future<void> Function() f) => _turn = _turn.then((_) => f()).catchError((Object e) {
    debugPrint('The notification panel: $e');
  });

  void _sync() {
    if (!_panel.canWork) return;
    final wanted = _wanted;
    if (wanted == null) {
      _next?.cancel();
      _next = null;
      _refused = false;
      if (_on) _end();
      return;
    }
    if (!_on) {
      // Android lets an app begin only while it is in sight.
      if (_refused || _memory.hidden) return;
      _on = true;
      _memory.working = true;
      _shown = wanted;
      _then(() async {
        try {
          await _panel.startWork(wanted);
        } catch (e) {
          debugPrint('Work stops with the app out of sight: $e');
          _on = false;
          _refused = true;
          _rest();
        }
      });
      return;
    }
    if (wanted == _shown || _next != null) return;
    _next = Timer(every, () {
      _next = null;
      final now = _wanted;
      if (!_on || now == null || now == _shown) return;
      _shown = now;
      _then(() => _panel.updateWork(now));
    });
  }

  void _end() {
    _on = false;
    _shown = null;
    _tooLong?.cancel();
    _rest();
    _then(_panel.endWork);
  }

  /// No more leave to work out of sight.
  void _rest() {
    _memory.working = false;
    // The engine is let go of: the position is done again later.
    if (_memory.resting) _ref.read(batchAnalyzerProvider.notifier).stepAside();
  }

  Future<void> _finished(ResultKind kind, Notice? notice) async {
    // In sight, the app itself shows it.
    if (notice == null || !_memory.hidden) return;
    if (!(_ref.read(sharedPreferencesProvider).getBool(resultNoticesKey) ?? true)) return;
    _then(() => _panel.post(kind, notice, silent: isNight(_now())));
  }

  /// The app went out of sight.
  void hidden() {
    if (!_on) return;
    _tooLong?.cancel();
    _tooLong = Timer(limit, () {
      if (!_on) return;
      _end();
      _then(
        () => _panel.post(
          ResultKind.games,
          const Notice(title: 'Paused', text: 'Open Hindsight to go on with the work in the background.'),
          silent: true,
        ),
      );
    });
  }

  /// The app is in sight again: what was said meanwhile is old.
  void shown() {
    _tooLong?.cancel();
    _refused = false;
    for (final kind in ResultKind.values) {
      _then(() => _panel.clear(kind));
    }
    unawaited(_ref.read(downloadsProvider.notifier).resume());
    _sync();
  }

  void dispose() {
    _next?.cancel();
    _tooLong?.cancel();
    for (final close in _subs) {
      close();
    }
    if (_on) _end();
  }
}
