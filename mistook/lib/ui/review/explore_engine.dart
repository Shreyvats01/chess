import 'dart:async';

import 'package:dartchess/dartchess.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:review_core/review_core.dart';
import 'package:stockfish_bridge/stockfish_bridge.dart';

import '../../engine/position_analysis.dart';
import '../../providers.dart';
import '../../session/review_session.dart';
import '../../settings/settings_controller.dart';

class LiveAnalysis {
  const LiveAnalysis({this.eval, this.lines = const [], this.depth = 0, this.error});
  final Eval? eval;
  final List<EngineLine> lines;
  final int depth;
  final String? error;
}

/// Live engine output for a position the user is exploring. While it runs
/// the background full pass is paused, since searches run one at a time.
class ExploreEngine {
  ExploreEngine(this._ref);

  final WidgetRef _ref;
  EngineSearch? _search;
  StreamSubscription<List<UciLine>>? _sub;

  /// The session whose analysis is paused while this runs. Kept, because
  /// [stop] is also called when the screen goes and `ref` no longer works.
  ReviewSessionController? _paused;
  int _token = 0;

  void Function(LiveAnalysis)? onUpdate;

  Future<void> analyse(Position position, {required String startFen, required List<String> moves}) async {
    final token = ++_token;
    _stopSearch();
    final terminal = terminalEval(position);
    if (terminal != null) {
      onUpdate?.call(LiveAnalysis(eval: terminal));
      return;
    }
    _pauseSession();
    try {
      final settings = _ref.read(settingsProvider);
      final engine = await _ref.read(engineHostProvider).configured(threads: settings.threads, hashMb: settings.hashMb);
      if (token != _token) return;
      final search = engine.search(
        SearchRequest(fen: startFen, moves: moves, infinite: true, multiPv: settings.exploreLines, streamUpdates: true),
      );
      _search = search;
      _sub = search.updates.listen((lines) {
        if (token != _token || lines.isEmpty) return;
        final pe = positionEvalFromLines(position, lines);
        onUpdate?.call(LiveAnalysis(eval: pe.eval, lines: pe.lines, depth: pe.depth));
      });
    } catch (e) {
      onUpdate?.call(LiveAnalysis(error: e.toString()));
    }
  }

  /// One fixed-depth evaluation (used by Retry).
  Future<PositionEval?> evaluate(
    Position position, {
    required String startFen,
    required List<String> moves,
    int depth = 14,
  }) async {
    ++_token;
    _stopSearch();
    _pauseSession();
    final settings = _ref.read(settingsProvider);
    final engine = await _ref.read(engineHostProvider).configured(threads: settings.threads, hashMb: settings.hashMb);
    final (eval, _) = await analysePosition(
      engine,
      position,
      startFen: startFen,
      moves: moves,
      depth: depth,
      multiPv: 1,
      onStart: (s) => _search = s,
    );
    _search = null;
    return eval;
  }

  void _pauseSession() {
    if (_paused != null) return;
    final ReviewSessionController session = _ref.read(reviewSessionProvider.notifier);
    session.pause('explore');
    _paused = session;
  }

  void _stopSearch() {
    _sub?.cancel();
    _sub = null;
    _search?.stop();
    _search = null;
  }

  /// Stops the live search and lets the background analysis continue.
  void stop() {
    ++_token;
    _stopSearch();
    _paused?.resume('explore');
    _paused = null;
  }
}
