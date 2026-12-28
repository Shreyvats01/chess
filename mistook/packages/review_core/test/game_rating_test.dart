import 'dart:math' as math;

import 'package:review_core/review_core.dart';
import 'package:test/test.dart';

import 'helpers.dart';

void main() {
  final config = loadConfig().gameRating;
  final estimator = GameRatingEstimator(config);

  test('F(x) = sign(x)·ln(1+|x|)', () {
    expect(scaledEval(0), 0);
    expect(scaledEval(1), closeTo(math.log(2), 1e-12));
    expect(scaledEval(-3), closeTo(-math.log(4), 1e-12));
  });

  test('deltas come from the scaled evaluations, never negative', () {
    final m = RatingMove.fromEvals([1.0, 0.5, -2.0], 0.5, playedIndex: 1);
    expect(m.deltas[0], 0);
    expect(m.deltas[1], closeTo(math.log(2) - math.log(1.5), 1e-12));
    expect(m.deltas[2], closeTo(math.log(2) + math.log(3), 1e-12));
    final outside = RatingMove.fromEvals([1.0, 0.5], -1.0);
    expect(outside.deltas.length, 3);
    expect(outside.played, 2);
  });

  test('move probabilities sum to 1 at every rating', () {
    const deltas = [0.0, 0.05, 0.2, 0.6, 1.4];
    for (final r in [100.0, 800.0, 1500.0, 2400.0, 3200.0]) {
      var total = 0.0;
      for (var i = 0; i < deltas.length; i++) {
        total += math.exp(estimator.logProbability(RatingMove(deltas, i), r));
      }
      expect(total, closeTo(1, 1e-9), reason: 'rating $r');
    }
  });

  test('stronger ratings favour the best move more', () {
    final best = RatingMove(const [0.0, 0.3, 0.8], 0);
    final worst = RatingMove(const [0.0, 0.3, 0.8], 2);
    expect(estimator.logProbability(best, 2500), greaterThan(estimator.logProbability(best, 800)));
    expect(estimator.logProbability(worst, 2500), lessThan(estimator.logProbability(worst, 800)));
  });

  test('fewer than 5 scoring moves gives no rating', () {
    final moves = List.generate(4, (_) => RatingMove(const [0.0, 0.2], 0));
    expect(estimator.estimate(moves, const RatingPrior(1500, 300)), isNull);
    expect(estimator.estimate([...moves, moves.first], const RatingPrior(1500, 300)), isNotNull);
  });

  test('accurate play raises the estimate, poor play lowers it', () {
    final good = List.generate(30, (_) => RatingMove(const [0.0, 0.15, 0.5, 1.0, 1.6], 0));
    final bad = List.generate(30, (i) => RatingMove(const [0.0, 0.15, 0.5, 1.0, 1.6], i.isEven ? 3 : 4));
    const prior = RatingPrior(1500, 300);
    final g = estimator.estimate(good, prior)!;
    final b = estimator.estimate(bad, prior)!;
    expect(g.mean, greaterThan(1500));
    expect(b.mean, lessThan(1500));
    expect(g.low, lessThanOrEqualTo(g.mean));
    expect(g.high, greaterThanOrEqualTo(g.mean));
    expect(g.rating % 50, 0);
  });

  test('prior: weighted towards the opponent, wider for big gaps and unrated', () {
    final p = RatingPrior.fromRatings(config, own: 1000, opponent: 1200);
    expect(p.mean, closeTo(0.6 * 1200 + 0.4 * 1000, 1e-9));
    expect(p.sigma, 300);
    expect(RatingPrior.fromRatings(config, own: 1000, opponent: 1500).sigma, 450);
    final unrated = RatingPrior.fromRatings(config);
    expect(unrated.mean, 1500);
    expect(unrated.sigma, 600);
  });

  test('sensitivity s(R) is clamped', () {
    expect(config.sensitivity(100), closeTo(0.288, 1e-9));
    expect(config.sensitivity(3200), closeTo(0.05, 1e-9));
    expect(config.sensitivity(-1000), 0.30);
  });
}
