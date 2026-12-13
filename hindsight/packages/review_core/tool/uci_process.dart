// Minimal UCI client over a Stockfish process, for developer tools that
// generate test fixtures. Not used by the app (which links Stockfish in).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dartchess/dartchess.dart' hide File;
import 'package:review_core/review_core.dart';

class UciProcess {
  UciProcess._(this._process) {
    _process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(_lines.add);
  }

  final Process _process;
  final StreamController<String> _lines = StreamController.broadcast();

  static Future<UciProcess> start(String path, {String? nnue, int threads = 4, int hash = 128}) async {
    final p = UciProcess._(await Process.start(path, const []));
    p._send('uci');
    await p._until((l) => l == 'uciok');
    if (nnue != null) p._send('setoption name EvalFile value $nnue');
    p._send('setoption name Threads value $threads');
    p._send('setoption name Hash value $hash');
    p._send('isready');
    await p._until((l) => l == 'readyok');
    return p;
  }

  void _send(String s) => _process.stdin.writeln(s);

  Future<String> _until(bool Function(String) test) =>
      _lines.stream.firstWhere(test);

  /// Analyses [fen] (+ [moves]) and returns a [PositionEval] (White's view).
  Future<PositionEval> analyse(String fen, {List<String> moves = const [], int depth = 18, int multiPv = 2}) async {
    final pos = moves.fold<Position>(
      Chess.fromSetup(Setup.parseFen(fen)),
      (p, u) => p.play(parseUciMove(p, u)!),
    );
    if (pos.isCheckmate) return PositionEval(eval: Eval.checkmated(pos.turn));
    if (pos.isStalemate || pos.isInsufficientMaterial) return const PositionEval(eval: Eval.draw);
    _send('setoption name MultiPV value $multiPv');
    _send('position fen $fen${moves.isEmpty ? '' : ' moves ${moves.join(' ')}'}');
    final lines = <int, List<String>>{};
    final sub = _lines.stream.listen((l) {
      if (!l.startsWith('info ') || !l.contains(' pv ') || l.contains('bound')) return;
      final t = l.split(' ');
      final mpv = int.parse(t[t.indexOf('multipv') + 1]);
      lines[mpv] = t;
    });
    _send('go depth $depth');
    await _until((l) => l.startsWith('bestmove'));
    await sub.cancel();
    final out = <EngineLine>[];
    for (final k in (lines.keys.toList()..sort())) {
      final t = lines[k]!;
      final i = t.indexOf('score');
      final kind = t[i + 1];
      final v = int.parse(t[i + 2]);
      final eval = Eval.fromUci(cp: kind == 'cp' ? v : null, mate: kind == 'mate' ? v : null, sideToMove: pos.turn);
      final pv = t.sublist(t.indexOf('pv') + 1).take(8).toList();
      out.add(EngineLine(uci: pv.first, eval: eval, pv: pv));
    }
    return PositionEval(eval: out.first.eval, lines: out, depth: depth);
  }

  void quit() {
    _send('quit');
  }
}
