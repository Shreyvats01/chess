import 'dart:math' as math;

import 'package:dartchess/dartchess.dart';

/// An engine evaluation from White's point of view: centipawns, or mate in N
/// (positive when White mates, negative when Black mates, 0 when the side to
/// move is already checkmated, in which case [matedSide] says who).
class Eval {
  const Eval.cp(int this.cp) : mate = null, matedSide = null;

  const Eval.mate(int this.mate, {this.matedSide}) : cp = null;

  /// Converts a UCI score, which is from the side to move's point of view.
  factory Eval.fromUci({int? cp, int? mate, required Side sideToMove}) {
    final sign = sideToMove == Side.white ? 1 : -1;
    if (mate != null) {
      if (mate == 0) return Eval.mate(0, matedSide: sideToMove);
      return Eval.mate(mate * sign);
    }
    return Eval.cp((cp ?? 0) * sign);
  }

  /// The side to move is checkmated.
  factory Eval.checkmated(Side side) => Eval.mate(0, matedSide: side);

  static const Eval draw = Eval.cp(0);

  final int? cp;
  final int? mate;
  final Side? matedSide;

  bool get isMate => mate != null;

  /// The side that is mating (or has mated), if this is a mate score.
  Side? get matingSide {
    if (mate == null) return null;
    if (mate == 0) return matedSide?.opposite;
    return mate! > 0 ? Side.white : Side.black;
  }

  /// Centipawns from [side]'s point of view; mate scores map to ±[mateCp].
  int cpFor(Side side, {int mateCp = 100000}) {
    final sign = side == Side.white ? 1 : -1;
    if (isMate) return matingSide == side ? mateCp : -mateCp;
    return cp! * sign;
  }

  /// Pawns from [side]'s point of view, with mate capped at ±[mateCap].
  double pawnsFor(Side side, {required double mateCap}) {
    if (isMate) return matingSide == side ? mateCap : -mateCap;
    final p = cpFor(side) / 100.0;
    return p.clamp(-mateCap, mateCap);
  }

  /// Expected points (0 = certain loss, 1 = certain win) for [side] with
  /// curve slope [k]; centipawns are clamped to ±[cpClamp] first.
  double expectedPoints(Side side, {required double k, required int cpClamp}) {
    if (isMate) return matingSide == side ? 1.0 : 0.0;
    final c = cpFor(side).clamp(-cpClamp, cpClamp);
    return winProbability(c.toDouble(), k);
  }

  Map<String, Object?> toJson() => {
    if (cp != null) 'cp': cp,
    if (mate != null) 'mate': mate,
    if (matedSide != null) 'mated': matedSide!.name,
  };

  static Eval fromJson(Map<String, Object?> json) {
    if (json['mate'] != null) {
      final mated = json['mated'] as String?;
      return Eval.mate(
        json['mate']! as int,
        matedSide: mated == null ? null : Side.values.byName(mated),
      );
    }
    return Eval.cp(json['cp']! as int);
  }

  @override
  bool operator ==(Object other) =>
      other is Eval &&
      other.cp == cp &&
      other.mate == mate &&
      other.matedSide == matedSide;

  @override
  int get hashCode => Object.hash(cp, mate, matedSide);

  @override
  String toString() => formatEval(this);
}

/// Lichess's win-probability curve: 1/2 + 1/2 · (2 / (1 + e^(−k·cp)) − 1).
double winProbability(double cp, double k) =>
    0.5 + 0.5 * (2 / (1 + math.exp(-k * cp)) - 1);

const String _minus = '−';

/// Formats an eval in pawns: `+1.35`, `−0.40`, `0.00`, `M3`, `−M2`, `1-0`.
String formatEval(Eval eval) {
  if (eval.isMate) {
    if (eval.mate == 0) return eval.matingSide == Side.white ? '1-0' : '0-1';
    final n = eval.mate!.abs();
    return eval.mate! > 0 ? 'M$n' : '${_minus}M$n';
  }
  final pawns = eval.cp! / 100.0;
  if (pawns.abs() < 0.005) return '0.00';
  final text = pawns.abs().toStringAsFixed(2);
  return pawns > 0 ? '+$text' : '$_minus$text';
}

/// Formats an eval to one decimal, as in coach comments (`+1.2 → −2.8`).
String formatEvalShort(Eval eval) {
  if (eval.isMate) return formatEval(eval);
  final pawns = eval.cp! / 100.0;
  if (pawns.abs() < 0.05) return '0.0';
  final text = pawns.abs().toStringAsFixed(1);
  return pawns > 0 ? '+$text' : '$_minus$text';
}

/// Formats an eval as White's win percentage, e.g. `62%`.
String formatWinPercent(Eval eval, {double k = 0.00368208}) {
  final ep = eval.expectedPoints(Side.white, k: k, cpClamp: 1000);
  return '${(ep * 100).round()}%';
}

/// Describes an eval in words: "White is slightly better, +0.4".
String describeEval(Eval eval) {
  final short = formatEvalShort(eval);
  if (eval.isMate) {
    final side = eval.matingSide == Side.white ? 'White' : 'Black';
    if (eval.mate == 0) return '$side has delivered checkmate';
    return '$side has a forced mate, $short';
  }
  final cp = eval.cp!;
  final side = cp > 0 ? 'White' : 'Black';
  final a = cp.abs();
  if (a < 30) return 'The position is equal, $short';
  if (a < 80) return '$side is slightly better, $short';
  if (a < 200) return '$side is better, $short';
  if (a < 400) return '$side is clearly better, $short';
  return '$side is winning, $short';
}
