import 'dart:math' as math;

import 'config.dart';

/// One scoring decision: the scaled loss δ of each candidate move (best
/// first, δ = 0 for the best) and which candidate was played.
class RatingMove {
  RatingMove(this.deltas, this.played)
    : assert(deltas.isNotEmpty && played >= 0 && played < deltas.length);

  final List<double> deltas;
  final int played;

  /// Builds a decision from candidate evaluations in pawns from the mover's
  /// view (best first, mate already capped). [playedPawns] is the played
  /// move's value; [playedIndex] is its index among the candidates, or null
  /// if it is not one of them (it is then added).
  factory RatingMove.fromEvals(
    List<double> candidatePawns,
    double playedPawns, {
    int? playedIndex,
  }) {
    final values = [...candidatePawns];
    var played = playedIndex;
    if (played == null) {
      values.add(playedPawns);
      played = values.length - 1;
    }
    final best = values.reduce(math.max);
    final fb = scaledEval(best);
    return RatingMove([for (final v in values) math.max(0.0, fb - scaledEval(v))], played);
  }
}

/// F(x) = sign(x) · ln(1 + |x|): a pawn dropped at +5 counts for less than
/// a pawn dropped at 0.
double scaledEval(double pawns) =>
    pawns.sign * math.log(1 + pawns.abs());

/// Posterior summary of a rating estimate.
class RatingEstimate {
  const RatingEstimate({
    required this.mean,
    required this.low,
    required this.high,
    required this.scoringMoves,
    required this.roundTo,
  });

  /// Posterior mean (unrounded).
  final double mean;

  /// Bounds of the central credible interval (unrounded).
  final double low, high;
  final int scoringMoves;
  final int roundTo;

  int get rating => _round(mean);
  int get lowRounded => _round(low);
  int get highRounded => _round(high);

  int _round(double v) => (v / roundTo).round() * roundTo;

  Map<String, Object?> toJson() => {
    'mean': mean,
    'low': low,
    'high': high,
    'moves': scoringMoves,
    'roundTo': roundTo,
  };

  static RatingEstimate fromJson(Map<String, Object?> j) => RatingEstimate(
    mean: (j['mean']! as num).toDouble(),
    low: (j['low']! as num).toDouble(),
    high: (j['high']! as num).toDouble(),
    scoringMoves: j['moves']! as int,
    roundTo: j['roundTo'] as int? ?? 50,
  );
}

/// A normal prior over ratings.
class RatingPrior {
  const RatingPrior(this.mean, this.sigma);
  final double mean, sigma;

  /// Prior built from the players' listed ratings (section 7, step 6).
  factory RatingPrior.fromRatings(GameRatingConfig c, {int? own, int? opponent}) {
    if (own != null && opponent != null) {
      final mean = c.opponentWeight * opponent + (1 - c.opponentWeight) * own;
      final sigma = (own - opponent).abs() > c.largeGap ? c.largeGapSigma : c.priorSigma;
      return RatingPrior(mean, sigma);
    }
    final known = own ?? opponent;
    if (known != null) return RatingPrior(known.toDouble(), c.priorSigma);
    return RatingPrior(c.noRatingMean, c.noRatingSigma);
  }
}

/// Bayesian Game Rating: the Regan–Haworth move-choice model scored over a
/// rating grid, combined with a prior from the players' ratings.
class GameRatingEstimator {
  GameRatingEstimator(this.config)
    : grid = [
        for (var r = config.gridMin; r <= config.gridMax; r += config.gridStep)
          r.toDouble(),
      ];

  final GameRatingConfig config;
  final List<double> grid;

  /// ln p(played move) at rating [rating] for one decision.
  double logProbability(RatingMove move, double rating) {
    final s = config.sensitivity(rating);
    final c = config.consistencyAt(rating);
    // 1/y_i = exp((δ_i / s)^c); p_i = p0^(1/y_i) = exp(t · e_i), t = ln p0.
    final e = [
      for (final d in move.deltas) d <= 0 ? 1.0 : _safeExp(math.pow(d / s, c).toDouble()),
    ];
    final n = e.length;
    double total(double t) {
      var sum = 0.0;
      for (final x in e) {
        sum += math.exp(t * x);
      }
      return sum;
    }

    // Σ exp(t·e_i) = 1 has its root in [−ln n, 0] because min e_i = 1.
    var lo = -math.log(n) - 1e-9, hi = 0.0;
    for (var i = 0; i < 60; i++) {
      final mid = (lo + hi) / 2;
      if (total(mid) > 1) {
        hi = mid;
      } else {
        lo = mid;
      }
    }
    final t = (lo + hi) / 2;
    final pModel = math.exp(t * e[move.played]);
    final p = (1 - config.lapseRate) * pModel + config.lapseRate / n;
    return math.log(math.max(p, 1e-300));
  }

  /// LL(R) = τ · Σ ln p(played at R), for every grid rating.
  List<double> logLikelihood(List<RatingMove> moves) => [
    for (final r in grid)
      config.tempering *
          moves.fold<double>(0, (sum, m) => sum + logProbability(m, r)),
  ];

  /// Posterior estimate, or null with fewer than [minMoves] decisions
  /// (defaults to the config's minimum).
  RatingEstimate? estimate(List<RatingMove> moves, RatingPrior prior, {int? minMoves}) {
    if (moves.length < (minMoves ?? config.minScoringMoves)) return null;
    final ll = logLikelihood(moves);
    final logPost = [
      for (var i = 0; i < grid.length; i++)
        -math.pow(grid[i] - prior.mean, 2) / (2 * prior.sigma * prior.sigma) + ll[i],
    ];
    final maxLog = logPost.reduce(math.max);
    final weights = [for (final l in logPost) math.exp(l - maxLog)];
    final total = weights.reduce((a, b) => a + b);
    final post = [for (final w in weights) w / total];
    var mean = 0.0;
    for (var i = 0; i < grid.length; i++) {
      mean += grid[i] * post[i];
    }
    final tail = (1 - config.interval) / 2;
    return RatingEstimate(
      mean: mean,
      low: _quantile(post, tail),
      high: _quantile(post, 1 - tail),
      scoringMoves: moves.length,
      roundTo: config.roundTo,
    );
  }

  double _quantile(List<double> post, double q) {
    var cdf = 0.0;
    for (var i = 0; i < grid.length; i++) {
      final next = cdf + post[i];
      if (next >= q) {
        // Interpolate within the grid cell.
        final frac = post[i] == 0 ? 0.0 : (q - cdf) / post[i];
        final left = grid[i] - config.gridStep / 2;
        return (left + frac * config.gridStep).clamp(grid.first, grid.last);
      }
      cdf = next;
    }
    return grid.last;
  }

  static double _safeExp(double x) => x > 700 ? double.maxFinite : math.exp(x);
}
