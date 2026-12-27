import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:stockfish_bridge/stockfish_bridge.dart';

import '../memory/device_memory.dart';
import '../memory/memory_governor.dart';

/// The NNUE network Stockfish 19 expects (see tool/fetch_nnue.sh).
const nnueFileName = 'nn-1a298aa575a0.nnue';
const nnueAsset = 'assets/nnue/$nnueFileName';

class EngineUnavailable implements Exception {
  EngineUnavailable(this.message);
  final String message;
  @override
  String toString() => message;
}

/// The engine's size: how many threads search, and how large its hash is.
typedef EngineSize = ({int threads, int hashMb});

/// What Stockfish takes in memory, measured on Linux: 110 MB of it is the
/// network, and each thread brings tables of its own and a share of tables
/// that double in size at two, four and eight threads.
abstract final class EngineCost {
  static const minHashMb = 16;
  static const least = 163;

  static int mb(EngineSize s) {
    var shared = 1;
    while (shared < s.threads) {
      shared *= 2;
    }
    return 123 + 6 * s.threads + 18 * shared + s.hashMb;
  }

  /// The largest size up to [want] that takes no more than [mb]. The hash
  /// gives way first: at the depths the app searches to, threads matter more.
  static EngineSize fit(int mb, EngineSize want) {
    var size = want;
    while (EngineCost.mb(size) > mb) {
      if (size.hashMb > minHashMb) {
        size = (threads: size.threads, hashMb: math.max(minHashMb, size.hashMb ~/ 2));
      } else if (size.threads > 1) {
        size = (threads: size.threads - 1, hashMb: size.hashMb);
      } else {
        break;
      }
    }
    return size;
  }
}

/// Owns the single Stockfish instance. The engine starts on first use, at
/// the size there is memory for, and ends when it has not been used for a
/// while or the app is out of sight; the next use starts it again.
class EngineHost implements HeavyPart {
  EngineHost(
    this._supportDir, {
    MemoryGovernor? memory,
    this.keep = const Duration(minutes: 5),
    this.libraryPath,
    this.networkPath,
  }) : _memory = memory ?? MemoryGovernor();

  final Directory _supportDir;
  final MemoryGovernor _memory;

  /// The engine's library and network, when not the app's own (host tests).
  final String? libraryPath, networkPath;

  Future<StockfishEngine>? _engine;
  Future<void> _closed = Future.value();
  EngineSize? _applied;

  /// A smaller size to take once it has started, or the running search is
  /// over.
  ({int mb, Completer<void> done})? _smaller;
  String _netPath = '';

  @override
  String get label => 'engine';
  @override
  final Duration keep;

  Future<StockfishEngine> _start() async {
    try {
      await _closed;
      final net = networkPath == null ? await _networkFile() : File(networkPath!);
      final engine = await StockfishEngine.spawn(libraryPath: libraryPath);
      _netPath = net.path;
      engine.onSearching = (searching) => searching ? unawaited(_memory.begin(this)) : _idle();
      return engine;
    } catch (e) {
      _engine = null;
      _memory.settle(this, 0);
      if (e is EngineUnavailable) rethrow;
      throw EngineUnavailable('The engine failed to start: $e');
    }
  }

  void _idle() {
    _memory.end(this);
    final smaller = _smaller;
    _smaller = null;
    if (smaller != null) smaller.done.complete(shrinkTo(smaller.mb));
  }

  /// The engine, ready to search with [threads] and [hashMb], or fewer if
  /// memory is short. Ask again before each search: between two searches it
  /// may be closed, and a search on a closed engine ends at once, stopped.
  Future<StockfishEngine> configured({
    required int threads,
    required int hashMb,
    MemoryPriority priority = MemoryPriority.screen,
  }) async {
    final EngineSize want = (threads: threads, hashMb: hashMb);
    final int granted;
    try {
      granted = await _memory.reserve(
        this,
        want: math.max(EngineCost.least, EngineCost.mb(want)),
        least: EngineCost.least,
        priority: priority,
      );
    } on NotEnoughMemory catch (e) {
      throw EngineUnavailable('$e');
    }
    final size = EngineCost.fit(granted, want);
    while (true) {
      final starting = _engine ??= _start();
      final engine = await starting;
      // Something else needed room while it was starting.
      final smaller = _applied == null ? _smaller : null;
      if (smaller != null) _smaller = null;
      try {
        await _resize(engine, smaller == null ? size : EngineCost.fit(smaller.mb, size));
      } on StateError {
        // Closed in the meantime: start over. Anything else is an error.
        if (identical(_engine, starting)) rethrow;
      } finally {
        smaller?.done.complete();
      }
      if (identical(_engine, starting)) return engine;
    }
  }

  Future<void> _resize(StockfishEngine engine, EngineSize size) async {
    if (_applied != size) {
      _applied = size;
      try {
        await engine.configure(EngineOptions(evalFile: _netPath, threads: size.threads, hashMb: size.hashMb));
      } catch (_) {
        _applied = null;
        rethrow;
      }
    }
    _memory.settle(this, EngineCost.mb(size));
  }

  @override
  Future<void> shrinkTo(int mb) async {
    final starting = _engine;
    if (starting == null) return;
    final size = _applied;
    final engine = size == null ? null : await starting;
    // Stockfish takes new sizes between searches, and some searches run
    // until they are stopped.
    if (size == null || engine == null || engine.searching) {
      final done = _smaller?.done ?? Completer<void>();
      _smaller = (mb: math.min(mb, _smaller?.mb ?? mb), done: done);
      return done.future;
    }
    try {
      await _resize(engine, EngineCost.fit(mb, size));
    } on StateError {
      // Closed: nothing left to shrink.
    }
  }

  @override
  Future<void> free() async {
    final starting = _engine;
    if (starting == null) return;
    _engine = null;
    _applied = null;
    _smaller?.done.complete();
    _smaller = null;
    final closed = Completer<void>();
    _closed = closed.future;
    try {
      await (await starting).dispose();
    } finally {
      closed.complete();
    }
  }

  /// Stockfish loads its network from a path. On iOS and Linux the app's
  /// assets are plain files, used where they are; on Android they are inside
  /// the APK, and the network is copied out of it once.
  Future<File> _networkFile() async {
    // The file name carries the network's hash, so an existing complete copy
    // (written to .part, then renamed) is always the right one.
    final target = File(p.join(_supportDir.path, 'nnue', nnueFileName));
    final app = p.dirname(Platform.resolvedExecutable);
    final bundled = switch (Platform.operatingSystem) {
      'ios' => File(p.join(app, 'Frameworks', 'App.framework', 'flutter_assets', nnueAsset)),
      'linux' => File(p.join(app, 'data', 'flutter_assets', nnueAsset)),
      _ => null,
    };
    if (bundled != null && bundled.existsSync()) {
      // Earlier versions made a copy here too: 98 MB that nothing needs.
      if (target.existsSync()) unawaited(target.delete().then((_) {}, onError: (_) {}));
      return bundled;
    }
    if (target.existsSync() && target.lengthSync() > 0) return target;
    await target.parent.create(recursive: true);
    final part = File('${target.path}.part');
    try {
      if (Platform.isAndroid) {
        // Piece by piece: loaded as an asset it would be in memory whole.
        await DeviceMemory.channel.invokeMethod<void>('copyAsset', {'asset': nnueAsset, 'to': part.path});
      } else {
        final data = await rootBundle.load(nnueAsset);
        await part.writeAsBytes(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes), flush: true);
      }
    } on FileSystemException catch (e) {
      throw EngineUnavailable('The Stockfish network could not be saved: ${e.osError?.message ?? e.message}');
    } on PlatformException catch (e) {
      throw EngineUnavailable(
        e.code == 'missing' ? _missing : 'The Stockfish network could not be saved: ${e.message}',
      );
    } catch (_) {
      throw EngineUnavailable(_missing);
    }
    await part.rename(target.path);
    return target;
  }

  static const _missing = 'The Stockfish network file is missing from this build. Run tool/fetch_nnue.sh and rebuild.';
}
