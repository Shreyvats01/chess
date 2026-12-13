import 'package:dartchess/dartchess.dart';
import 'package:review_core/review_core.dart';
import 'package:stockfish_bridge/stockfish_bridge.dart';

/// Converts engine lines (side-to-move scores) into White's point of view.
PositionEval positionEvalFromLines(Position position, List<UciLine> lines, {int? depth}) {
  final out = <EngineLine>[
    for (final l in lines)
      if (l.pv.isNotEmpty)
        EngineLine(
          uci: l.pv.first,
          eval: Eval.fromUci(cp: l.score.cp, mate: l.score.mate, sideToMove: position.turn),
          pv: l.pv.take(8).toList(),
        ),
  ];
  if (out.isEmpty) return PositionEval(eval: terminalEval(position) ?? Eval.draw, depth: depth ?? 0);
  return PositionEval(eval: out.first.eval, lines: out, depth: depth ?? (lines.isEmpty ? 0 : lines.first.depth));
}

/// The evaluation of a finished position, or null if play can continue.
Eval? terminalEval(Position position) {
  if (position.isCheckmate) return Eval.checkmated(position.turn);
  if (position.isStalemate || position.isInsufficientMaterial) return Eval.draw;
  return null;
}

/// Runs one search for [position], reached from [startFen] by [moves].
Future<(PositionEval?, bool stopped)> analysePosition(
  StockfishEngine engine,
  Position position, {
  required String startFen,
  required List<String> moves,
  int? depth,
  int? movetimeMs,
  required int multiPv,
  void Function(EngineSearch search)? onStart,
}) async {
  final terminal = terminalEval(position);
  if (terminal != null) return (PositionEval(eval: terminal), false);
  final search = engine.search(SearchRequest(
    fen: startFen,
    moves: moves,
    depth: depth,
    movetimeMs: movetimeMs,
    multiPv: multiPv,
  ));
  onStart?.call(search);
  final result = await search.result;
  if (result.lines.isEmpty) return (null, result.stopped);
  return (positionEvalFromLines(position, result.lines, depth: result.depth), result.stopped);
}
