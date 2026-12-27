import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// What a heavy part is wanted for, the most pressing first.
enum MemoryPriority {
  /// A game in progress: the bot's move, the blunder check.
  game,

  /// A screen the player is looking at: a review, "At your level".
  screen,

  /// Work the player started: measuring their rating, studying a rival.
  task,

  /// Work nobody waits for: analysing a batch of imported games.
  background,
}

/// Something that takes tens of megabytes or more while it is loaded, and
/// can be loaded again when it is needed: the engine, the coach brain.
abstract interface class HeavyPart {
  String get label;

  /// How long to keep it loaded when nothing uses it.
  Duration get keep;

  /// Frees everything. Only called while nothing uses it.
  Future<void> free();

  /// Gives some back, to hold [mb] or as near to it as it can get. Completes
  /// when it has, which may be after what it is doing now.
  Future<void> shrinkTo(int mb);
}

/// There is no room to load something without risking that the system ends
/// the app.
class NotEnoughMemory implements Exception {
  const NotEnoughMemory(this.what);
  final String what;
  @override
  String toString() => 'There is not enough free memory for the $what right now. Closing other apps helps.';
}

class _Held {
  int mb = 0;
  int uses = 0;
  MemoryPriority priority = MemoryPriority.background;
  DateTime? lastUsed;
  Timer? idle;
}

/// Decides which heavy parts are in memory. Each asks here before it loads
/// or grows; when they do not all fit, the ones nobody uses go first, then
/// the ones in use give some back. With the app out of sight everything
/// goes, because a small app in the background is the last to be ended;
/// unless it is [working] there behind a notice, which keeps what it uses.
class MemoryGovernor extends ChangeNotifier {
  MemoryGovernor({
    this.budgetMb = 600,
    this.available,
    this.grace = const Duration(seconds: 3),
    this.recent = const Duration(seconds: 20),
    this.patience = const Duration(milliseconds: 1500),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  /// What the heavy parts may take together, in MB.
  int budgetMb;

  /// What the system would still let the app take, in MB, where it says.
  final int? Function()? available;

  /// How long the app has to be out of sight before its parts are freed, so
  /// that a glance at another app costs nothing. iOS suspends an app about
  /// five seconds after that, and Android may freeze it in ten.
  final Duration grace;

  /// A part used this recently is not freed for something that is no more
  /// pressing. Two parts that take turns, such as the bot and the blunder
  /// check, would otherwise throw each other out on every move.
  final Duration recent;

  /// How long to wait for a part in use to give some back, before going
  /// over the budget.
  final Duration patience;

  final DateTime Function() _now;
  final Map<HeavyPart, _Held> _parts = {};
  Future<void> _turn = Future.value();
  Completer<void> _change = Completer<void>();
  Timer? _hiding;
  bool _hidden = false;
  bool _working = false;

  /// Whether the app is out of sight.
  bool get hidden => _hidden;

  /// Whether work has to wait until the app is in sight again.
  bool get resting => _hidden && !_working;

  /// Whether the system lets the app go on out of sight, because a notice
  /// says what it does.
  bool get working => _working;
  set working(bool on) {
    if (_working == on) return;
    _working = on;
    if (!on && _hidden && !(_hiding?.isActive ?? false)) unawaited(freeAll());
    notifyListeners();
  }

  /// What each part holds now, in MB.
  Map<String, int> get held => {
    for (final e in _parts.entries)
      if (e.value.mb > 0) e.key.label: e.value.mb,
  };

  int get heldMb => _parts.values.fold(0, (n, h) => n + h.mb);

  /// Whether [part] could hold [mb] with every other part left as it is: for
  /// something nice to have, that is not worth pushing anything out.
  bool hasRoom(HeavyPart part, int mb) {
    final mine = _parts[part]?.mb ?? 0;
    final free = available?.call();
    return mb <= mine || (heldMb - mine + mb <= budgetMb && (free == null || mb - mine <= free * 2 ~/ 3));
  }

  /// A part counts as pressing as its most pressing use of late, so that a
  /// lesser use in between does not cost a game its engine or its bot.
  void _press(_Held h, MemoryPriority priority) {
    if (priority.index < h.priority.index || _now().difference(h.lastUsed ?? DateTime(0)) >= recent) {
      h.priority = priority;
    }
  }

  _Held _of(HeavyPart part) => _parts.putIfAbsent(part, _Held.new);

  /// One decision at a time: [f] runs when those before it are done.
  Future<T> _alone<T>(Future<T> Function() f) {
    final done = Completer<void>();
    final before = _turn;
    _turn = done.future;
    return before.then((_) => f()).whenComplete(done.complete);
  }

  void _changed() {
    final c = _change;
    _change = Completer<void>();
    c.complete();
    notifyListeners();
  }

  /// Makes room for [part] to hold [want] MB, or at least [least], and says
  /// how much it may take. For a game or a screen it always returns, over
  /// the budget if it must; other work waits until there is room. Throws
  /// [NotEnoughMemory] when the system itself has no room for [least].
  Future<int> reserve(HeavyPart part, {required int want, int? least, required MemoryPriority priority}) async {
    while (true) {
      final change = _change.future;
      final granted = await _alone(() => _fit(part, want, math.min(least ?? want, want), priority));
      if (granted != null) return granted;
      // Also after a while: what was in use a moment ago no longer is.
      await change.timeout(const Duration(seconds: 2), onTimeout: () {});
    }
  }

  Future<int?> _fit(HeavyPart part, int want, int least, MemoryPriority priority) async {
    final mine = _of(part);
    _press(mine, priority);
    mine.lastUsed = _now();
    final others = _parts.entries.where((e) => e.key != part).toList();
    int room() {
      final taken = others.fold(0, (n, e) => n + e.value.mb);
      final free = available?.call();
      // Half as much again stays free: an estimate is not a promise.
      final limit = free == null ? budgetMb : math.min(budgetMb, taken + mine.mb + free * 2 ~/ 3);
      return limit - taken;
    }

    bool mayGo(_Held h) =>
        h.uses == 0 && (h.priority.index > priority.index || _now().difference(h.lastUsed ?? DateTime(0)) >= recent);

    if (room() < least) {
      final idle = [
        for (final e in others)
          if (e.value.mb > 0 && mayGo(e.value)) e,
      ]..sort((a, b) => b.value.priority.index.compareTo(a.value.priority.index));
      for (final e in idle) {
        await _free(e.key, e.value);
        if (room() >= least) break;
      }
    }
    if (room() < least) {
      for (final e in others) {
        if (e.value.mb > 0) await _shrink(e.key, math.max(0, e.value.mb - (least - room())));
        if (room() >= least) break;
      }
    }
    if (room() < least) {
      if (priority.index >= MemoryPriority.task.index) return null;
      final free = available?.call();
      if (free != null && free < least - mine.mb) throw NotEnoughMemory(part.label);
    }
    mine.mb = room().clamp(least, want);
    // Given back even if it is never used. Loading takes a moment, so not
    // at once with the app out of sight.
    if (mine.uses == 0) _freeAfter(part, mine, _outOfSight ? const Duration(seconds: 10) : part.keep);
    _changed();
    return mine.mb;
  }

  /// Asks [part] to shrink, and waits for it, but not for long: a live
  /// analysis runs until it is stopped.
  Future<void> _shrink(HeavyPart part, int mb) async {
    try {
      await part.shrinkTo(mb).timeout(patience, onTimeout: () {});
    } catch (e) {
      debugPrint('Shrinking the ${part.label} failed: $e');
    }
  }

  /// [part] holds [mb] now: less than it was given, or nothing.
  void settle(HeavyPart part, int mb) {
    final h = _of(part);
    if (h.mb == mb) return;
    h.mb = mb;
    if (mb == 0) h.idle?.cancel();
    _changed();
  }

  bool get _outOfSight => resting && !(_hiding?.isActive ?? false);

  void _freeAfter(HeavyPart part, _Held h, Duration wait) {
    h.idle?.cancel();
    h.idle = Timer(wait, () => unawaited(_freeIfIdle(part)));
  }

  /// [part] is in use until [end]: it stays loaded. Completes when it is not
  /// being freed either.
  Future<void> begin(HeavyPart part, {MemoryPriority? priority}) {
    final h = _of(part);
    h.uses++;
    if (priority != null) _press(h, priority);
    h.lastUsed = _now();
    h.idle?.cancel();
    return _alone(() async {});
  }

  void end(HeavyPart part) {
    final h = _of(part);
    if (h.uses > 0) h.uses--;
    h.lastUsed = _now();
    if (h.uses > 0) return;
    _freeAfter(part, h, _outOfSight ? Duration.zero : part.keep);
  }

  Future<void> _freeIfIdle(HeavyPart part) => _alone(() async {
    final h = _of(part);
    if (h.uses == 0 && h.mb > 0) await _free(part, h);
  });

  Future<void> _free(HeavyPart part, _Held h) async {
    h.idle?.cancel();
    try {
      await part.free();
    } catch (e) {
      debugPrint('Freeing the ${part.label} failed: $e');
    }
    h.mb = 0;
    _changed();
  }

  /// Frees every part that is not in use, however recently it was. The ones
  /// in use, other than for a game, give back what they can.
  Future<void> freeAll() async {
    for (final e in _parts.entries.toList()) {
      if (e.value.uses == 0) {
        await _freeIfIdle(e.key);
      } else if (e.value.priority != MemoryPriority.game) {
        await _alone(() => _shrink(e.key, 0));
      }
    }
  }

  /// Frees what the work out of sight has not used for a moment.
  Future<void> _freeUnused() async {
    for (final e in _parts.entries.toList()) {
      if (e.value.uses == 0 && _now().difference(e.value.lastUsed ?? DateTime(0)) >= grace) await _freeIfIdle(e.key);
    }
  }

  /// The app went out of sight.
  void hide() {
    if (_hidden) return;
    _hidden = true;
    _hiding = Timer(grace, () => unawaited(_working ? _freeUnused() : freeAll()));
    notifyListeners();
  }

  /// The app is in sight again.
  void show() {
    if (!_hidden) return;
    _hidden = false;
    _hiding?.cancel();
    _hiding = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _hiding?.cancel();
    for (final h in _parts.values) {
      h.idle?.cancel();
    }
    super.dispose();
  }
}

final memoryProvider = Provider<MemoryGovernor>((ref) {
  final governor = MemoryGovernor();
  ref.onDispose(governor.dispose);
  return governor;
});
