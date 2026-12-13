import 'dart:convert';
import 'dart:math' as math;

import 'classification.dart';

/// Every threshold and weight the review uses, read from
/// `assets/config/review_config.json`. Nothing here has a hard-coded default:
/// the JSON file is the single source of truth.
class ReviewConfig {
  ReviewConfig._(this.json)
    : version = json['version'] as int,
      winProbability = WinProbabilityConfig._(_map(json, 'winProbability')),
      classification = ClassificationConfig._(_map(json, 'classification')),
      accuracy = AccuracyConfig._(_map(json, 'accuracy')),
      gameRating = GameRatingConfig._(_map(json, 'gameRating')),
      phases = PhaseConfig._(_map(json, 'phases')),
      phaseGrades = PhaseGradeConfig._(_map(json, 'phaseGrades')),
      keyMoments = KeyMomentConfig._(_map(json, 'keyMoments'));

  factory ReviewConfig.fromJson(Map<String, Object?> json) =>
      ReviewConfig._(json);

  factory ReviewConfig.parse(String source) =>
      ReviewConfig._((jsonDecode(source) as Map).cast<String, Object?>());

  final Map<String, Object?> json;

  /// Bumped whenever values change, so cached reviews can be marked stale.
  final int version;
  final WinProbabilityConfig winProbability;
  final ClassificationConfig classification;
  final AccuracyConfig accuracy;
  final GameRatingConfig gameRating;
  final PhaseConfig phases;
  final PhaseGradeConfig phaseGrades;
  final KeyMomentConfig keyMoments;
}

Map<String, Object?> _map(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value is! Map) {
    throw FormatException('review config: missing section "$key"');
  }
  return value.cast<String, Object?>();
}

double _d(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value is! num) {
    throw FormatException('review config: "$key" must be a number');
  }
  return value.toDouble();
}

int _i(Map<String, Object?> json, String key) => _d(json, key).round();

class WinProbabilityConfig {
  WinProbabilityConfig._(Map<String, Object?> j)
    : k = _d(j, 'k'),
      cpClamp = _i(j, 'cpClamp'),
      unknownRating = _i(j, 'unknownRating'),
      ratingBase = _d(_map(j, 'ratingAware'), 'base'),
      ratingSlope = _d(_map(j, 'ratingAware'), 'slope'),
      ratingMin = _d(_map(j, 'ratingAware'), 'min'),
      ratingMax = _d(_map(j, 'ratingAware'), 'max');

  /// Slope of Lichess's win-probability curve.
  final double k;
  final int cpClamp;
  final int unknownRating;
  final double ratingBase, ratingSlope, ratingMin, ratingMax;

  /// The curve's k for a mover rated [rating], or the plain k when
  /// rating-aware mode is off.
  double kFor(int? rating, {required bool ratingAware}) {
    if (!ratingAware) return k;
    final r = rating ?? unknownRating;
    final scale = (ratingBase + ratingSlope * r).clamp(ratingMin, ratingMax);
    return k * scale;
  }
}

class ClassificationConfig {
  ClassificationConfig._(Map<String, Object?> j)
    : bestMaxLoss = _d(j, 'bestMaxLoss'),
      excellent = _d(_map(j, 'thresholds'), 'excellent'),
      good = _d(_map(j, 'thresholds'), 'good'),
      inaccuracy = _d(_map(j, 'thresholds'), 'inaccuracy'),
      mistake = _d(_map(j, 'thresholds'), 'mistake'),
      strictness = _map(
        j,
        'strictness',
      ).map((k, v) => MapEntry(k, (v! as num).toDouble())),
      bookMinGames = _i(_map(j, 'book'), 'minGames'),
      bookMaxLoss = _d(_map(j, 'book'), 'maxLoss'),
      thematicLines = (_map(j, 'book')['thematicLines']! as List)
          .cast<String>(),
      brilliant = BrilliantConfig._(_map(j, 'brilliant')),
      great = GreatConfig._(_map(j, 'great')),
      miss = MissConfig._(_map(j, 'miss'));

  final double bestMaxLoss;
  final double excellent, good, inaccuracy, mistake;
  final Map<String, double> strictness;
  final int bookMinGames;
  final double bookMaxLoss;

  /// Offbeat lines (SAN, with move numbers) that count as Book even when
  /// unsound.
  final List<String> thematicLines;
  final BrilliantConfig brilliant;
  final GreatConfig great;
  final MissConfig miss;

  /// Multiplier for the threshold table for a strictness name.
  double strictnessFactor(String name) => strictness[name] ?? 1.0;
}

class BrilliantConfig {
  BrilliantConfig._(Map<String, Object?> j)
    : maxLoss = _d(j, 'maxLoss'),
      minSacrifice = _i(j, 'minSacrifice'),
      lowRatingMinSacrifice = _i(j, 'lowRatingMinSacrifice'),
      lowRatingBelow = _i(j, 'lowRatingBelow'),
      maxSecondBestEp = _d(j, 'maxSecondBestEp'),
      minEpAfter = _d(j, 'minEpAfter');

  final double maxLoss;
  final int minSacrifice, lowRatingMinSacrifice, lowRatingBelow;
  final double maxSecondBestEp, minEpAfter;
}

class GreatConfig {
  GreatConfig._(Map<String, Object?> j)
    : maxLoss = _d(j, 'maxLoss'),
      onlyMoveGap = _d(j, 'onlyMoveGap'),
      lowRatingOnlyMoveGap = _d(j, 'lowRatingOnlyMoveGap'),
      lowRatingBelow = _i(j, 'lowRatingBelow'),
      losingBelow = _d(j, 'losingBelow'),
      winningAbove = _d(j, 'winningAbove'),
      checkEscapeMaxLegal = _i(j, 'checkEscapeMaxLegal'),
      winningCaptureMinGain = _i(j, 'winningCaptureMinGain');

  final double maxLoss, onlyMoveGap, lowRatingOnlyMoveGap;
  final int lowRatingBelow;
  final double losingBelow, winningAbove;
  final int checkEscapeMaxLegal;

  /// A capture that wins at least this much material outright (SEE, in
  /// pawns) is never Great: taking a piece the opponent left en prise is
  /// Best, not a hard find. 0 disables the rule.
  final int winningCaptureMinGain;
}

class MissConfig {
  MissConfig._(Map<String, Object?> j)
    : winningEp = _d(j, 'winningEp'),
      minLoss = _d(j, 'minLoss'),
      blunderLoss = _d(j, 'blunderLoss'),
      blunderEpAfter = _d(j, 'blunderEpAfter');

  final double winningEp, minLoss, blunderLoss, blunderEpAfter;
}

class AccuracyConfig {
  AccuracyConfig._(Map<String, Object?> j)
    : a = _d(j, 'a'),
      b = _d(j, 'b'),
      c = _d(j, 'c'),
      bonus = _d(j, 'bonus'),
      windowDivisor = _i(j, 'windowDivisor'),
      minWindow = _i(j, 'minWindow'),
      maxWindow = _i(j, 'maxWindow'),
      minWeight = _d(j, 'minWeight'),
      maxWeight = _d(j, 'maxWeight'),
      bookAccuracy = _d(j, 'bookAccuracy');

  final double a, b, c, bonus;
  final int windowDivisor, minWindow, maxWindow;
  final double minWeight, maxWeight, bookAccuracy;
}

class GameRatingConfig {
  GameRatingConfig._(Map<String, Object?> j)
    : _json = j,
      gridMin = _i(j, 'gridMin'),
      gridMax = _i(j, 'gridMax'),
      gridStep = _i(j, 'gridStep'),
      sIntercept = _d(_map(j, 'sensitivity'), 'intercept'),
      sSlope = _d(_map(j, 'sensitivity'), 'slope'),
      sMin = _d(_map(j, 'sensitivity'), 'min'),
      sMax = _d(_map(j, 'sensitivity'), 'max'),
      consistency = _d(j, 'consistency'),
      consistencySlope = (j['consistencySlope'] as num?)?.toDouble() ?? 0,
      tempering = _d(j, 'tempering'),
      lapseRate = _d(j, 'lapseRate'),
      opponentWeight = _d(j, 'opponentWeight'),
      priorSigma = _d(j, 'priorSigma'),
      noRatingMean = _d(j, 'noRatingMean'),
      noRatingSigma = _d(j, 'noRatingSigma'),
      largeGap = _d(j, 'largeGap'),
      largeGapSigma = _d(j, 'largeGapSigma'),
      skipAbsEvalPawns = _d(j, 'skipAbsEvalPawns'),
      mateCapPawns = _d(j, 'mateCapPawns'),
      candidates = _i(j, 'candidates'),
      minScoringMoves = _i(j, 'minScoringMoves'),
      roundTo = _i(j, 'roundTo'),
      interval = _d(j, 'interval');

  final Map<String, Object?> _json;
  final int gridMin, gridMax, gridStep;
  final double sIntercept, sSlope, sMin, sMax;

  /// Regan-Haworth consistency c at rating 0, and its change per rating
  /// point (0 unless calibration fitted a rating-dependent c).
  final double consistency, consistencySlope;
  final double tempering, opponentWeight, priorSigma;

  /// Probability mass spread uniformly over the candidates, so one random
  /// slip cannot dominate the likelihood (a lapse component).
  final double lapseRate;
  final double noRatingMean, noRatingSigma, largeGap, largeGapSigma;
  final double skipAbsEvalPawns, mateCapPawns;
  final int candidates, minScoringMoves, roundTo;
  final double interval;

  /// Sensitivity s(R).
  double sensitivity(double rating) =>
      (sIntercept + sSlope * rating).clamp(sMin, sMax);

  /// Consistency c(R).
  double consistencyAt(double rating) =>
      math.max(0.05, consistency + consistencySlope * rating);

  /// Parameters for a game on rating [scale] ("chesscom", "lichess") and
  /// time control [category]. A scale listed under `ratingScales` replaces
  /// the defaults with its own values and its own `byTimeControl` table,
  /// since the sites' ratings differ; other games use the defaults.
  GameRatingConfig forGame({String? scale, String? category}) {
    final scales = _json['ratingScales'];
    final o = scale == null || scales is! Map ? null : scales[scale];
    final base = o is Map ? _merged({...o.cast<String, Object?>(), 'byTimeControl': o['byTimeControl'] ?? const {}}) : this;
    return base.forTimeControl(category);
  }

  /// Parameters fitted for one time control ("bullet", "blitz", "rapid",
  /// "classical", "daily"), falling back to these values.
  GameRatingConfig forTimeControl(String? category) {
    final overrides = _json['byTimeControl'];
    if (category == null || overrides is! Map) return this;
    final o = overrides[category];
    if (o is! Map) return this;
    final merged = _merged(o.cast<String, Object?>());
    merged._json.remove('byTimeControl');
    return merged;
  }

  GameRatingConfig _merged(Map<String, Object?> overrides) {
    final merged = <String, Object?>{..._json}..remove('ratingScales');
    overrides.forEach((key, value) {
      if (value is Map && merged[key] is Map && key != 'byTimeControl') {
        merged[key] = {
          ...(merged[key]! as Map).cast<String, Object?>(),
          ...value.cast<String, Object?>(),
        };
      } else {
        merged[key] = value;
      }
    });
    return GameRatingConfig._(merged);
  }
}

class PhaseConfig {
  PhaseConfig._(Map<String, Object?> j)
    : middlegameMajorsMinorsMax = _i(j, 'middlegameMajorsMinorsMax'),
      backrankSparseBelow = _i(j, 'backrankSparseBelow'),
      mixednessAbove = _i(j, 'mixednessAbove'),
      endgameMajorsMinorsMax = _i(j, 'endgameMajorsMinorsMax');

  final int middlegameMajorsMinorsMax;
  final int backrankSparseBelow;
  final int mixednessAbove;
  final int endgameMajorsMinorsMax;
}

class PhaseGradeBand {
  PhaseGradeBand(this.icon, this.minDelta, this.requiresBrilliant);
  final MoveClass icon;

  /// Lower bound of the band (inclusive); null for the last band.
  final double? minDelta;
  final bool requiresBrilliant;
}

class PhaseGradeConfig {
  PhaseGradeConfig._(Map<String, Object?> j)
    : minScoringMoves = _i(j, 'minScoringMoves'),
      performancePriorSigma = _d(j, 'performancePriorSigma'),
      bands = [
        for (final b in (j['bands']! as List).cast<Map>())
          PhaseGradeBand(
            MoveClass.parse(b['icon'] as String),
            (b['minDelta'] as num?)?.toDouble(),
            b['requiresBrilliant'] == true,
          ),
      ],
      blunderCap = MoveClass.parse(j['blunderCap']! as String),
      collapseFrom = _d(j, 'collapseFrom');

  final int minScoringMoves;
  final double performancePriorSigma;
  final List<PhaseGradeBand> bands;
  final MoveClass blunderCap;
  final double collapseFrom;
}

class KeyMomentConfig {
  KeyMomentConfig._(Map<String, Object?> j)
    : count = _i(j, 'count'),
      minSwing = _d(j, 'minSwing');

  final int count;
  final double minSwing;
}
