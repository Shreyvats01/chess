import 'eval.dart';

/// One engine line (a MultiPV entry) at a position.
class EngineLine {
  const EngineLine({required this.uci, required this.eval, this.pv = const []});

  /// The line's first move, standard UCI.
  final String uci;

  /// Evaluation after playing the line, White's point of view.
  final Eval eval;

  /// Principal variation in UCI, starting with [uci] (first 8 plies stored).
  final List<String> pv;

  Map<String, Object?> toJson() => {'uci': uci, 'eval': eval.toJson(), 'pv': pv};

  static EngineLine fromJson(Map<String, Object?> j) => EngineLine(
    uci: j['uci']! as String,
    eval: Eval.fromJson((j['eval']! as Map).cast<String, Object?>()),
    pv: (j['pv'] as List? ?? const []).cast<String>(),
  );
}

/// The engine's verdict on one position.
class PositionEval {
  const PositionEval({required this.eval, this.lines = const [], this.depth = 0});

  /// Evaluation of the position (White's point of view). For terminal
  /// positions this is the game result (mate 0 or 0.00).
  final Eval eval;

  /// MultiPV lines, best first. Empty for checkmate and stalemate.
  final List<EngineLine> lines;
  final int depth;

  EngineLine? get best => lines.isEmpty ? null : lines.first;
  EngineLine? get second => lines.length < 2 ? null : lines[1];

  /// The line starting with [uci], if the engine considered it.
  EngineLine? lineFor(String uci) {
    for (final l in lines) {
      if (l.uci == uci) return l;
    }
    return null;
  }

  Map<String, Object?> toJson() => {
    'eval': eval.toJson(),
    'depth': depth,
    'lines': [for (final l in lines) l.toJson()],
  };

  static PositionEval fromJson(Map<String, Object?> j) => PositionEval(
    eval: Eval.fromJson((j['eval']! as Map).cast<String, Object?>()),
    depth: j['depth'] as int? ?? 0,
    lines: [
      for (final l in (j['lines'] as List? ?? const []))
        EngineLine.fromJson((l as Map).cast<String, Object?>()),
    ],
  );
}

/// Engine results for every position P0 … Pn of a game.
///
/// [quick] comes from the quick pass (depth 12, MultiPV 5) and supplies the
/// candidate moves for Game Rating. [full] comes from the full pass (MultiPV
/// 2 at the chosen strength) and is preferred for everything else; until a
/// position has a full result the quick result stands in.
class GameAnalysis {
  GameAnalysis({required this.quick, required this.full})
    : assert(quick.length == full.length);

  factory GameAnalysis.empty(int positions) => GameAnalysis(
    quick: List<PositionEval?>.filled(positions, null),
    full: List<PositionEval?>.filled(positions, null),
  );

  final List<PositionEval?> quick;
  final List<PositionEval?> full;

  int get length => quick.length;

  /// Best available evaluation of position [index].
  PositionEval? at(int index) => full[index] ?? quick[index];

  bool get quickComplete => quick.every((e) => e != null);
  bool get fullComplete => full.every((e) => e != null);
  int get fullCount => full.where((e) => e != null).length;

  Map<String, Object?> toJson() => {
    'quick': [for (final e in quick) e?.toJson()],
    'full': [for (final e in full) e?.toJson()],
  };

  static GameAnalysis fromJson(Map<String, Object?> j) => GameAnalysis(
    quick: [
      for (final e in (j['quick']! as List))
        e == null ? null : PositionEval.fromJson((e as Map).cast()),
    ],
    full: [
      for (final e in (j['full']! as List))
        e == null ? null : PositionEval.fromJson((e as Map).cast()),
    ],
  );
}
