import 'package:dartchess/dartchess.dart';
import 'package:review_core/review_core.dart';
import 'package:test/test.dart';

import 'helpers.dart';

void main() {
  final config = loadConfig();
  final wp = config.winProbability;

  test('win probability curve matches Lichess', () {
    expect(winProbability(0, wp.k), closeTo(0.5, 1e-12));
    // Lichess: 50 + 50 * (2 / (1 + exp(-0.00368208 * 100)) - 1) = 59.1%.
    expect(winProbability(100, wp.k) * 100, closeTo(59.10, 0.01));
    expect(winProbability(-300, wp.k) * 100, closeTo(24.89, 0.01));
  });

  test('UCI scores convert to White point of view', () {
    expect(Eval.fromUci(cp: 50, sideToMove: Side.black), const Eval.cp(-50));
    expect(Eval.fromUci(mate: 3, sideToMove: Side.black).matingSide, Side.black);
    final mated = Eval.fromUci(mate: 0, sideToMove: Side.white);
    expect(mated.matingSide, Side.black);
  });

  test('mate counts as 1.00 for the mating side; cp is clamped', () {
    const mate = Eval.mate(4);
    expect(mate.expectedPoints(Side.white, k: wp.k, cpClamp: 1000), 1.0);
    expect(mate.expectedPoints(Side.black, k: wp.k, cpClamp: 1000), 0.0);
    expect(
      const Eval.cp(5000).expectedPoints(Side.white, k: wp.k, cpClamp: 1000),
      const Eval.cp(1000).expectedPoints(Side.white, k: wp.k, cpClamp: 1000),
    );
  });

  test('rating-aware k flattens the curve for lower ratings', () {
    expect(wp.kFor(500, ratingAware: true), closeTo(wp.k * 0.7, 1e-12));
    expect(wp.kFor(1500, ratingAware: true), closeTo(wp.k * 0.9, 1e-12));
    expect(wp.kFor(3000, ratingAware: true), closeTo(wp.k * 1.2, 1e-12));
    expect(wp.kFor(null, ratingAware: true), closeTo(wp.k * 0.9, 1e-12));
    expect(wp.kFor(500, ratingAware: false), wp.k);
  });

  test('formats evals', () {
    expect(formatEval(const Eval.cp(135)), '+1.35');
    expect(formatEval(const Eval.cp(-40)), '−0.40');
    expect(formatEval(const Eval.cp(0)), '0.00');
    expect(formatEval(const Eval.mate(3)), 'M3');
    expect(formatEval(const Eval.mate(-2)), '−M2');
    expect(formatEvalShort(const Eval.cp(-280)), '−2.8');
    expect(describeEval(const Eval.cp(40)), 'White is slightly better, +0.4');
  });

  test('evals round-trip through JSON', () {
    for (final e in [const Eval.cp(-12), const Eval.mate(-3), Eval.checkmated(Side.black)]) {
      expect(Eval.fromJson(e.toJson()), e);
    }
  });
}
