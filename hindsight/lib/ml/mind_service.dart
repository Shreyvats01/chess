import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:coach_bridge/coach_bridge.dart' as cb;
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../coach/coach_service.dart' show deviceClock;
import '../memory/memory_governor.dart';

export 'package:coach_bridge/coach_bridge.dart'
    show
        MindBench,
        MindEstimate,
        MindFactor,
        MindFingerprint,
        MindGameMove,
        MindHabit,
        MindMove,
        MindPoint,
        MindPrediction,
        MindRival,
        MindSlips,
        MindStyle,
        MindTier,
        MindTrap;

/// The coach brain: a Maia-3 model file kept on the phone, loaded when
/// something needs it and unloaded after a few idle minutes, or sooner when
/// the memory is needed.
///
/// The Light model comes with the app ([bundled]) and is unpacked when it is
/// first needed. The player can download the Full one from a URL the build
/// was given ([downloadBase]), or import either file. Every file is checked
/// against the two published files' size and SHA-256 before it is kept, and
/// again each time it is loaded.
class MindService implements HeavyPart {
  MindService(this.dir, {this.bundled, MemoryGovernor? memory, this.keep = const Duration(minutes: 3)})
    : _memory = memory ?? MemoryGovernor();

  /// Where the model file lives (`<app support>/mind`).
  final Directory dir;
  final MemoryGovernor _memory;

  /// Reads a model file that came with the app; throws when it did not.
  final Future<ByteData> Function(String file)? bundled;
  Future<cb.MindTier?>? _unpacking;
  Future<cb.MindTier>? _loading;

  @override
  String get label => 'coach brain';
  @override
  final Duration keep;

  /// What each model takes in memory, in MB, once loaded and at its highest
  /// while it loads. Measured on Linux.
  static ({int loaded, int loading}) cost(String tier) =>
      tier == 'maia3-5m' ? (loaded: 60, loading: 75) : (loaded: 120, loading: 165);

  /// Where "Download" fetches `<file name>` from: the project's public
  /// release unless the build names another
  /// (`--dart-define=MIND_MODEL_URL=https://…/`, empty for none). Whatever
  /// the source, a file is kept only if its size and SHA-256 are exactly a
  /// published model's.
  static const downloadBase = String.fromEnvironment(
    'MIND_MODEL_URL',
    defaultValue: 'https://github.com/Shreyvats01/chess/releases/download/Important-files/',
  );

  /// The download's host, to show where the file comes from.
  static String get downloadHost => Uri.tryParse(downloadBase)?.host ?? '';

  /// Threads a forward pass may use.
  static const threads = 2;

  Future<List<cb.MindTier>> tiers() => cb.mindTiers();

  File _fileOf(cb.MindTier t) => File(p.join(dir.path, t.file));

  /// The model on the phone, if any: the one that came with the app, unless
  /// the player has another or removed it. A file is only ever kept after
  /// its checksum matched, so its name is enough here.
  Future<cb.MindTier?> installed() async {
    final all = await tiers();
    for (final t in all.reversed) {
      if (_fileOf(t).existsSync()) return t;
    }
    if (_removed.existsSync()) return null;
    return _unpacking ??= unpack(all.first);
  }

  /// Marks that the player does not want the model that came with the app.
  File get _removed => File(p.join(dir.path, 'removed'));

  /// Puts the model that came with the app in place. Null when this build
  /// has none of that kind.
  Future<cb.MindTier?> unpack(cb.MindTier tier) async {
    final read = bundled;
    if (read == null) return null;
    final part = File('${_fileOf(tier).path}.part');
    try {
      final data = await read(tier.file);
      await dir.create(recursive: true);
      await part.writeAsBytes(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes), flush: true);
      final got = await cb.mindIdentify(path: part.path);
      if (got.id != tier.id) return null;
      await _keep(part, got);
      return got;
    } catch (e) {
      debugPrint('No coach brain came with this build: $e');
      if (part.existsSync()) await part.delete();
      return null;
    }
  }

  /// Checks the file at [source] and keeps a copy, replacing any other model.
  Future<cb.MindTier> install(String source) async {
    final tier = await cb.mindIdentify(path: source);
    await dir.create(recursive: true);
    final part = File('${_fileOf(tier).path}.part');
    await File(source).copy(part.path);
    await _keep(part, tier);
    return tier;
  }

  /// Downloads [tier] from [downloadBase], reporting (received, total) bytes.
  Stream<(int, int)> download(cb.MindTier tier, {http.Client? client}) {
    final controller = StreamController<(int, int)>();
    () async {
      final c = client ?? http.Client();
      final part = File('${_fileOf(tier).path}.part');
      try {
        if (downloadBase.isEmpty) throw StateError('This build has no download address for the coach brain');
        await dir.create(recursive: true);
        final url = Uri.parse(downloadBase.endsWith('/') ? downloadBase : '$downloadBase/').resolve(tier.file);
        final response = await c.send(http.Request('GET', url));
        if (response.statusCode != 200) throw HttpException('Download failed (HTTP ${response.statusCode})', uri: url);
        final total = response.contentLength ?? tier.bytes.toInt();
        final sink = part.openWrite();
        var received = 0;
        try {
          await for (final chunk in response.stream) {
            sink.add(chunk);
            received += chunk.length;
            controller.add((received, total));
          }
        } finally {
          await sink.close();
        }
        final got = await cb.mindIdentify(path: part.path);
        if (got.id != tier.id) throw StateError('The download was ${got.name}, not ${tier.name}');
        await _keep(part, tier);
      } catch (e, s) {
        if (part.existsSync()) await part.delete();
        controller.addError(e, s);
      } finally {
        if (client == null) c.close();
        await controller.close();
      }
    }();
    return controller.stream;
  }

  /// Moves a checked file into place and removes the other tiers' files.
  Future<void> _keep(File part, cb.MindTier tier) async {
    await unload();
    await part.rename(_fileOf(tier).path);
    if (_removed.existsSync()) await _removed.delete();
    for (final t in await tiers()) {
      if (t.id != tier.id && _fileOf(t).existsSync()) await _fileOf(t).delete();
    }
  }

  /// Deletes the model. What it measured stays (the coach keeps it).
  Future<void> remove() async {
    await unload();
    for (final t in await tiers()) {
      if (_fileOf(t).existsSync()) await _fileOf(t).delete();
    }
    await dir.create(recursive: true);
    await _removed.create();
    _unpacking = null;
  }

  Future<void> unload() async {
    await free();
    _memory.settle(this, 0);
  }

  @override
  Future<void> shrinkTo(int mb) async {} // All or nothing.

  @override
  Future<void> free() async {
    final loading = _loading;
    if (loading != null) {
      try {
        await loading;
      } catch (_) {
        // A load that failed leaves nothing to free.
      }
    }
    await cb.mindUnload();
  }

  /// Runs [f] with the model loaded, loading it first if needed, for which
  /// work that nobody is looking at may have to wait. The model is unloaded
  /// once nothing has used it for [keep], or sooner if its memory is needed.
  Future<T> use<T>(Future<T> Function() f, {MemoryPriority priority = MemoryPriority.screen}) async {
    final kept = _memory.begin(this, priority: priority);
    try {
      await kept;
      if (await cb.mindLoaded() == null) await _load(priority);
      return await f();
    } finally {
      _memory.end(this);
    }
  }

  Future<void> _load(MemoryPriority priority) async {
    final tier = await installed();
    if (tier == null) throw StateError('Add the coach brain first: Settings › Coach brain');
    final needs = cost(tier.id);
    // Everyone waits for their own turn: a bot's move must not wait behind a
    // measurement that is waiting for room.
    await _memory.reserve(this, want: needs.loading, priority: priority);
    try {
      if (await cb.mindLoaded() == null) {
        await (_loading ??= cb.mindLoad(path: _fileOf(tier).path, threads: threads));
      }
      _memory.settle(this, needs.loaded);
    } catch (_) {
      _memory.settle(this, 0);
      rethrow;
    } finally {
      _loading = null;
    }
  }

  /// What players of [self] facing [opponent] play here. [asYou]: reweighted
  /// towards the player's own style, when their style model is in use
  /// ([asRival]: the rival's); [lowClock]: the one to move is short of time;
  /// [lastMoves]: the game's moves so far in standard UCI (style only, the
  /// last two are read).
  Future<cb.MindPrediction> predict({
    required String fen,
    required int self,
    required int opponent,
    int top = 0,
    bool asYou = false,
    bool asRival = false,
    bool lowClock = false,
    List<String> lastMoves = const [],
    MemoryPriority priority = MemoryPriority.screen,
  }) {
    final last = lastMoves.length > 2 ? lastMoves.sublist(lastMoves.length - 2) : lastMoves;
    final n = top == 0 ? 512 : top;
    return use(
      () => asYou
          ? cb.mindPredictAsYou(fen: fen, eloSelf: self, eloOppo: opponent, lowClock: lowClock, lastMoves: last, top: n)
          : asRival
          ? cb.mindPredictAsRival(fen: fen, eloSelf: self, eloOppo: opponent, lastMoves: last, top: n)
          : cb.mindPredict(fen: fen, eloSelf: self, eloOppo: opponent, top: n),
      priority: priority,
    );
  }

  /// Studies a rival from their moves and openings (replacing any earlier
  /// one). Progress and cancel as for [fingerprint].
  Future<cb.MindRival> rival({
    required String name,
    required String site,
    required List<cb.MindGameMove> moves,
    required List<cb.MindHabit> openings,
  }) => use(
    () => cb.mindRival(
      name: name,
      site: site,
      moves: moves,
      openings: openings,
      nowMs: DateTime.now().millisecondsSinceEpoch,
    ),
    priority: MemoryPriority.task,
  );

  Future<cb.MindRival?> savedRival() => cb.mindSavedRival();

  /// For each position (with its phase), the player's chance of a slip there
  /// and their expected score with best play; null without a slip model.
  Future<List<cb.MindTrap>?> traps({
    required List<String> fens,
    required List<String> phases,
    required int elo,
    bool lowClock = false,
  }) => use(
    () => cb.mindTraps(fens: fens, phases: phases, elo: elo, lowClock: lowClock),
    priority: MemoryPriority.game,
  );

  /// Reads up to [limit] of the player's recorded moments that this model
  /// has not read. Returns how many it read: 0 when nothing is left.
  Future<int> readMoments({required int limit}) =>
      use(() => cb.mindReadMoments(limit: limit), priority: MemoryPriority.background);

  /// [f] with the model loaded, or null when there is none, or when loading
  /// it would push something else out: for what can be missed.
  Future<T?> _ifRoom<T extends Object>(Future<T?> Function() f) async {
    if (await cb.mindLoaded() == null) {
      final tier = await installed();
      if (tier == null || !_memory.hasRoom(this, cost(tier.id).loading)) return null;
    }
    return use(f);
  }

  /// The player's past mistake with the idea [key] that a position looks
  /// like, or null.
  Future<cb.Lookalike?> dejaVu({required String fen, required String key}) =>
      _ifRoom(() => cb.mindDejaVu(fen: fen, key: key));

  /// Has a session practise its habit on the puzzles that look most like
  /// the player's own mistakes. Without it, any at their level will do.
  Future<void> rankPractice(int session) => _ifRoom(() => cb.mindRankPractice(session: session, clock: deviceClock()));

  Future<cb.MindBench> bench() => use(() => cb.mindBench(runs: 12));

  /// Measures the rating the player's recent moves fit best. Minutes for a
  /// first fit on a slow phone; later fits only score new games.
  Future<cb.MindFingerprint> fingerprint({int limit = 600}) => use(
    () => cb.mindFingerprint(limit: limit, nowMs: DateTime.now().millisecondsSinceEpoch),
    priority: MemoryPriority.task,
  );

  Future<cb.MindFingerprint?> savedFingerprint() => cb.mindSavedFingerprint();
  Future<double> progress() => cb.mindProgress();
  Future<void> cancel() => cb.mindCancel();

  /// A Full model this slow (one position, in ms) is better replaced by Light.
  static const slowFullMs = 150.0;
}

final mindProvider = Provider<MindService>((ref) => throw UnimplementedError('overridden in main'));

/// The installed model; null when none is, or when the coach cannot run here.
final mindInstalledProvider = FutureProvider<cb.MindTier?>((ref) async {
  try {
    return await ref.watch(mindProvider).installed();
  } catch (_) {
    return null;
  }
});

/// The rival last studied, or null (none, or no coach).
final mindRivalProvider = FutureProvider<cb.MindRival?>((ref) async {
  try {
    return await ref.watch(mindProvider).savedRival();
  } catch (_) {
    return null;
  }
});

/// The last fingerprint measured; null before the first.
final mindFingerprintProvider = FutureProvider<cb.MindFingerprint?>((ref) async {
  try {
    return await ref.watch(mindProvider).savedFingerprint();
  } catch (_) {
    return null;
  }
});
