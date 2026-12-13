import 'dart:math' as math;

import 'config.dart';

/// Lichess's move accuracy from win percentages (0–100, mover's view):
/// a · e^(−b · (W_before − W_after)) + c, clamped to 0–100.
double moveAccuracy(double winBefore, double winAfter, AccuracyConfig c) {
  final wb = winBefore.clamp(0.0, 100.0);
  final wa = winAfter.clamp(0.0, 100.0);
  if (wa >= wb) return 100;
  final raw = c.a * math.exp(-c.b * (wb - wa)) + c.c + c.bonus;
  return raw.clamp(0.0, 100.0);
}

/// One move's input to game accuracy.
class AccuracyMove {
  const AccuracyMove({required this.white, required this.accuracy, this.skip = false});

  /// True for White's moves.
  final bool white;

  /// Move accuracy (Book moves already set to 100).
  final double accuracy;

  /// Forced moves are skipped entirely.
  final bool skip;
}

/// Per-move weights for game accuracy: the standard deviation of White's
/// win percentage over a sliding window of clamp(plies ÷ 10, 2, 8)
/// positions, clamped to [minWeight, maxWeight]. [whiteWin] holds White's
/// win percentage for P0 … Pn; the result has one weight per ply.
List<double> accuracyWeights(List<double> whiteWin, AccuracyConfig c) {
  final plies = whiteWin.length - 1;
  if (plies <= 0) return const [];
  final windowSize = (plies ~/ c.windowDivisor).clamp(c.minWindow, c.maxWindow);
  final size = math.min(windowSize, whiteWin.length);
  final windows = <List<double>>[];
  final firstWindow = whiteWin.take(size).toList();
  for (var i = 0; i < size - 2 && windows.length < plies; i++) {
    windows.add(firstWindow);
  }
  for (var i = 0; i + size <= whiteWin.length && windows.length < plies; i++) {
    windows.add(whiteWin.sublist(i, i + size));
  }
  while (windows.length < plies) {
    windows.add(windows.last);
  }
  return [for (final w in windows) _stdDev(w).clamp(c.minWeight, c.maxWeight)];
}

/// Lichess's game accuracy for one player: the volatility-weighted mean of
/// their move accuracies averaged with the harmonic mean. [moves] has one
/// entry per ply; only the player's moves whose index passes [include] are
/// used (all by default). Returns null when no move qualifies.
double? weightedAccuracy(
  List<AccuracyMove> moves,
  List<double> weights, {
  required bool white,
  bool Function(int index)? include,
}) {
  var weightedSum = 0.0, weightTotal = 0.0, inverseSum = 0.0;
  var count = 0;
  for (var i = 0; i < moves.length; i++) {
    final m = moves[i];
    if (m.white != white || m.skip) continue;
    if (include != null && !include(i)) continue;
    weightedSum += m.accuracy * weights[i];
    weightTotal += weights[i];
    inverseSum += 1 / math.max(1.0, m.accuracy);
    count++;
  }
  if (count == 0) return null;
  final weighted = weightedSum / weightTotal;
  final harmonic = count / inverseSum;
  return (weighted + harmonic) / 2;
}

/// Game accuracy for both players: (white, black).
(double?, double?) gameAccuracy(
  List<double> whiteWin,
  List<AccuracyMove> moves,
  AccuracyConfig c,
) {
  assert(whiteWin.length == moves.length + 1);
  final weights = accuracyWeights(whiteWin, c);
  return (
    weightedAccuracy(moves, weights, white: true),
    weightedAccuracy(moves, weights, white: false),
  );
}

double _stdDev(List<double> xs) {
  if (xs.isEmpty) return 0;
  final mean = xs.reduce((a, b) => a + b) / xs.length;
  final variance = xs.fold<double>(0, (s, x) => s + (x - mean) * (x - mean)) / xs.length;
  return math.sqrt(variance);
}
