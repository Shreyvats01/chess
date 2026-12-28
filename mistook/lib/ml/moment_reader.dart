import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../coach/coach_providers.dart';
import '../engine/engine_leases.dart';
import '../memory/memory_governor.dart';
import '../session/batch_analyzer.dart';
import '../session/review_session.dart';
import 'mind_service.dart';

final momentReaderProvider = Provider<MomentReader>(MomentReader.new);

/// Has the coach brain read the player's recorded chances and mistakes: how
/// many at their level find the move, and what the position looks like. A
/// few at a time, while nothing else needs the phone: it waits for games,
/// reviews and batches, and while the app is out of sight.
class MomentReader {
  MomentReader(this._ref, {this.poll = const Duration(seconds: 2)}) {
    _ref.onDispose(() => _stopped = true);
  }

  final Ref _ref;
  final Duration poll;
  bool _stopped = false, _running = false, _again = false;

  /// Moments read in one go: under a second of work.
  static const step = 8;

  bool get running => _running;

  bool get _busy =>
      _ref.read(memoryProvider).resting ||
      (_ref.read(reviewSessionProvider)?.analysing ?? false) ||
      (_ref.read(batchAnalyzerProvider)?.running ?? false) ||
      _ref.read(engineLeasesProvider).isNotEmpty;

  /// Reads whatever has not been read. Does nothing without the brain.
  Future<void> run() async {
    if (_running) {
      _again = true;
      return;
    }
    _running = true;
    var read = 0;
    try {
      do {
        _again = false;
        if (_stopped || await _ref.read(mindInstalledProvider.future) == null) return;
        while (true) {
          while (!_stopped && _busy) {
            await Future<void>.delayed(poll);
          }
          if (_stopped) return;
          final n = await _ref.read(mindProvider).readMoments(limit: step);
          read += n;
          if (n == 0) break;
        }
      } while (_again && !_stopped);
    } catch (e) {
      // Tried again after the next game, or the next start.
      debugPrint('The coach brain could not read the mistakes: $e');
    } finally {
      _running = false;
      if (read > 0 && !_stopped) {
        refreshCoachFrom(_ref);
        _ref.invalidate(lookalikesProvider);
      }
    }
  }
}
