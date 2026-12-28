import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../coach/coach_providers.dart';
import '../coach/coach_service.dart';
import '../ml/mind_service.dart';
import '../settings/settings_controller.dart';
import 'fetch_file.dart';

/// What the app can add to itself, in the order it is fetched: the small one
/// that changes every game first.
enum Extra {
  brain('Coach brain'),
  puzzles('Puzzle library');

  const Extra(this.title);
  final String title;
}

enum ExtraStage {
  /// Its turn comes after another one.
  waiting,
  downloading,

  /// The download is there; the library is being built from it.
  building,
  done,
  failed,
}

/// How far one download is.
@immutable
class ExtraState {
  const ExtraState(this.stage, {this.received = 0, this.total = 0, this.kept = 0, this.built, this.error});

  final ExtraStage stage;

  /// Bytes; [total] is 0 when it is not known.
  final int received, total;

  /// Puzzles in the library so far, and how much of the export is read.
  final int kept;
  final double? built;
  final String? error;

  bool get active => stage != ExtraStage.done && stage != ExtraStage.failed;

  double? get fraction => switch (stage) {
    ExtraStage.downloading when total > 0 => received / total,
    ExtraStage.building => built,
    ExtraStage.done => 1,
    _ => null,
  };

  /// "118 of 270 MB", "412k puzzles so far".
  String get detail => switch (stage) {
    ExtraStage.waiting => 'Waiting for its turn',
    ExtraStage.downloading when received == 0 => 'Connecting…',
    ExtraStage.downloading when total > 0 => '${_mb(received)} of ${_mb(total)} MB',
    ExtraStage.downloading => '${_mb(received)} MB',
    ExtraStage.building => '${countText(kept)} puzzles so far',
    ExtraStage.done => 'Ready',
    ExtraStage.failed => error ?? 'That did not work',
  };

  static String _mb(int bytes) => (bytes / 1e6).toStringAsFixed(bytes < 1e7 ? 1 : 0);

  @override
  bool operator ==(Object other) =>
      other is ExtraState &&
      (other.stage, other.received, other.total, other.kept, other.built, other.error) ==
          (stage, received, total, kept, built, error);
  @override
  int get hashCode => Object.hash(stage, received, total, kept, built, error);
}

/// "980", "412k", "1.2M".
String countText(int n) => n >= 1000000
    ? '${(n / 1e6).toStringAsFixed(1)}M'
    : (n >= 1000 ? '${(n / 1000).toStringAsFixed(n >= 10000 ? 0 : 1)}k' : '$n');

typedef ExtraStates = Map<Extra, ExtraState>;

final downloadsProvider = NotifierProvider<Downloads, ExtraStates>(Downloads.new);

/// Fetches the coach brain and the puzzle library, one after the other,
/// whatever screen is open. What was asked for is remembered until it is
/// there: after a lost connection, or when the app was closed, it goes on
/// where it stopped.
class Downloads extends Notifier<ExtraStates> {
  StreamSubscription<Object?>? _sub;
  Completer<void>? _step;
  bool _running = false;

  /// What was last asked for, to try it again.
  final Map<Extra, String> _asked = {};

  static String _key(Extra e) => 'download.${e.name}';

  @override
  ExtraStates build() => const {};

  bool get active => state.values.any((s) => s.active);

  /// What is wanted: the model's id, or the library's size. Null when it is
  /// not.
  String? _wanted(Extra e) => ref.read(sharedPreferencesProvider).getString(_key(e));

  Future<void> _want(Extra e, String? what) async {
    final prefs = ref.read(sharedPreferencesProvider);
    await (what == null ? prefs.remove(_key(e)) : prefs.setString(_key(e), what));
  }

  void _set(Extra e, ExtraState? s) {
    final next = {...state};
    s == null ? next.remove(e) : next[e] = s;
    state = next;
  }

  /// Asks for the model [tier].
  Future<void> getBrain(MindTier tier) => _get(Extra.brain, tier.id);

  /// Asks for the full puzzle library of this [size].
  Future<void> getPuzzles([LibrarySize size = LibrarySize.best]) => _get(Extra.puzzles, size.name);

  Future<void> _get(Extra e, String what) async {
    if (state[e]?.active ?? false) return;
    _asked[e] = what;
    _set(e, const ExtraState(ExtraStage.waiting));
    await _want(e, what);
    await _run();
  }

  /// Goes on with what was asked for and is not there yet: after a start, or
  /// when the app is opened again.
  Future<void> resume() async {
    for (final e in Extra.values) {
      if (_wanted(e) != null && !(state[e]?.active ?? false)) _set(e, const ExtraState(ExtraStage.waiting));
    }
    await _run();
  }

  /// Tries one that failed again.
  Future<void> retry(Extra e) async {
    final what = _wanted(e) ?? _asked[e];
    if (what != null) await _get(e, what);
  }

  /// Builds the library from a file the player has.
  Future<void> buildFrom(String path, LibrarySize size) async {
    if (active) return;
    _set(Extra.puzzles, const ExtraState(ExtraStage.building, built: 0));
    _running = true;
    try {
      await _build(size, input: path);
      await _done(Extra.puzzles);
    } catch (e) {
      _failed(Extra.puzzles, e);
    } finally {
      _running = false;
    }
    await _run();
  }

  /// Stops [e] and forgets it, with what was received.
  Future<void> cancel(Extra e) async {
    final was = state[e];
    _set(e, null);
    await _want(e, null);
    if (was?.stage == ExtraStage.downloading || was?.stage == ExtraStage.building) {
      if (was!.stage == ExtraStage.building) ref.read(coachProvider).cancelImport();
      await _sub?.cancel();
      if (!(_step?.isCompleted ?? true)) _step!.complete();
    }
    try {
      await _drop(e);
    } catch (error) {
      debugPrint('What was left of a download could not be removed: $error');
    }
  }

  Future<void> _drop(Extra e) async {
    switch (e) {
      case Extra.puzzles:
        final file = ref.read(coachProvider).puzzleDownload;
        await dropPart(file);
        if (file.existsSync()) await file.delete();
      case Extra.brain:
        final mind = ref.read(mindProvider);
        for (final t in await mind.tiers()) {
          await dropPart(mind.downloadOf(t));
        }
    }
  }

  /// Stops without forgetting anything: the app is about to start again.
  Future<void> pause() async {
    if (state[Extra.puzzles]?.stage == ExtraStage.building) ref.read(coachProvider).cancelImport();
    await _sub?.cancel();
  }

  /// Takes a finished or failed one off the screen.
  void dismiss(Extra e) {
    if (state[e]?.active ?? true) return;
    _set(e, null);
    unawaited(_want(e, null));
  }

  Future<void> _run() async {
    if (_running) return;
    _running = true;
    try {
      while (ref.mounted) {
        final next = Extra.values.where((e) => state[e]?.stage == ExtraStage.waiting).firstOrNull;
        if (next == null) return;
        try {
          await switch (next) {
            Extra.brain => _brain(),
            Extra.puzzles => _puzzles(),
          };
          if (ref.mounted && (state[next]?.active ?? false)) await _done(next);
        } catch (e) {
          _failed(next, e);
        }
      }
    } finally {
      _running = false;
    }
  }

  Future<void> _done(Extra e) async {
    if (!ref.mounted || state[e] == null) return; // Cancelled at the last moment.
    await _want(e, null);
    switch (e) {
      case Extra.brain:
        ref.invalidate(mindInstalledProvider);
      case Extra.puzzles:
        ref.invalidate(packsProvider);
        ref.invalidate(themesProvider);
        refreshCoachFrom(ref);
    }
    _set(e, const ExtraState(ExtraStage.done));
  }

  void _failed(Extra e, Object error) {
    if (!ref.mounted || state[e] == null) return;
    debugPrint('${e.title}: $error');
    _set(e, ExtraState(ExtraStage.failed, error: downloadErrorText(error) ?? coachErrorText(error)));
    // Anything else would fail in the same way each time the app is opened.
    if (!isConnectionError(error)) unawaited(_want(e, null));
  }

  /// Runs [stream] to its end, or until it is cancelled.
  Future<void> _follow<T>(Stream<T> stream, void Function(T) onData) async {
    final step = _step = Completer<void>();
    final sub = _sub = stream.listen(
      onData,
      onError: (Object e, StackTrace s) {
        if (!step.isCompleted) step.completeError(e, s);
      },
      onDone: () {
        if (!step.isCompleted) step.complete();
      },
    );
    try {
      await step.future;
    } finally {
      unawaited(sub.cancel());
      _sub = null;
    }
  }

  void _received(Extra e, (int, int) r) {
    if (ref.mounted && state[e] != null) _set(e, ExtraState(ExtraStage.downloading, received: r.$1, total: r.$2));
  }

  Future<void> _brain() async {
    final mind = ref.read(mindProvider);
    final id = _wanted(Extra.brain);
    final tier = (await mind.tiers()).where((t) => t.id == id).firstOrNull;
    if (tier == null) return cancel(Extra.brain);
    if ((await mind.installed())?.id == tier.id) return;
    _received(Extra.brain, (0, tier.bytes.toInt()));
    await _follow(mind.download(tier), (r) => _received(Extra.brain, r));
  }

  Future<void> _puzzles() async {
    final coach = ref.read(coachProvider);
    final size = LibrarySize.values.asNameMap()[_wanted(Extra.puzzles)] ?? LibrarySize.best;
    if (!coach.puzzleDownload.existsSync()) {
      _received(Extra.puzzles, (0, 0));
      await _follow(coach.download(), (r) => _received(Extra.puzzles, r));
    }
    if (!ref.mounted || state[Extra.puzzles] == null) return;
    try {
      await _build(size);
    } catch (_) {
      // Perhaps the file is damaged: the next try begins with a new one.
      if (ref.mounted) await _drop(Extra.puzzles);
      rethrow;
    }
  }

  Future<void> _build(LibrarySize size, {String? input}) {
    _set(Extra.puzzles, const ExtraState(ExtraStage.building, built: 0));
    return _follow(ref.read(coachProvider).importLibrary(size, input: input), (u) {
      if (!ref.mounted || state[Extra.puzzles] == null) return;
      _set(Extra.puzzles, ExtraState(ExtraStage.building, kept: u.kept.toInt(), built: u.fraction));
    });
  }
}
