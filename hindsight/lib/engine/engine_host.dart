import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:stockfish_bridge/stockfish_bridge.dart';

/// The NNUE network Stockfish 19 expects (see tool/fetch_nnue.sh).
const nnueFileName = 'nn-1a298aa575a0.nnue';
const nnueAsset = 'assets/nnue/$nnueFileName';

class EngineUnavailable implements Exception {
  EngineUnavailable(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Owns the single Stockfish instance. The engine starts on first use; the
/// network file is copied out of the app bundle once, because Stockfish
/// loads it from a path.
class EngineHost {
  EngineHost(this._supportDir);

  final Directory _supportDir;
  Future<StockfishEngine>? _engine;
  EngineOptions? _applied;

  Future<StockfishEngine> engine() => _engine ??= _start();

  Future<StockfishEngine> _start() async {
    try {
      final net = await _networkFile();
      final engine = await StockfishEngine.spawn();
      _netPath = net.path;
      return engine;
    } catch (e) {
      _engine = null;
      if (e is EngineUnavailable) rethrow;
      throw EngineUnavailable('The engine failed to start: $e');
    }
  }

  late String _netPath;

  /// Applies thread and hash settings when they changed.
  Future<StockfishEngine> configured({required int threads, required int hashMb}) async {
    final e = await engine();
    final options = EngineOptions(evalFile: _netPath, threads: threads, hashMb: hashMb);
    final last = _applied;
    if (last == null || last.threads != threads || last.hashMb != hashMb) {
      await e.configure(options);
      _applied = options;
    }
    return e;
  }

  Future<File> _networkFile() async {
    // The file name carries the network's hash, so an existing complete copy
    // (written to .part, then renamed) is always the right one.
    final target = File(p.join(_supportDir.path, 'nnue', nnueFileName));
    if (target.existsSync() && target.lengthSync() > 0) return target;
    ByteData data;
    try {
      data = await rootBundle.load(nnueAsset);
    } catch (_) {
      throw EngineUnavailable(
        'The Stockfish network file is missing from this build. Run tool/fetch_nnue.sh and rebuild.',
      );
    }
    await target.parent.create(recursive: true);
    final tmp = File('${target.path}.part');
    await tmp.writeAsBytes(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes), flush: true);
    await tmp.rename(target.path);
    return target;
  }

  void stopAll() {
    final f = _engine;
    if (f != null) unawaited(f.then((e) => e.stopAll()));
  }
}
