import 'package:dartchess/dartchess.dart';

import 'config.dart';
import 'tactics.dart';

/// Move classifications, in the order the summary table lists them.
enum MoveClass {
  brilliant('Brilliant', '!!'),
  great('Great', '!'),
  best('Best', '★'),
  excellent('Excellent', ''),
  good('Good', ''),
  book('Book', ''),
  inaccuracy('Inaccuracy', '?!'),
  mistake('Mistake', '?'),
  miss('Miss', '✗'),
  blunder('Blunder', '??'),
  forced('Forced', '');

  const MoveClass(this.label, this.symbol);

  final String label;

  /// Annotation symbol (empty when the class has none).
  final String symbol;

  /// Symbol appended to SAN in notation (`24.Rxe5??`).
  String get notation => switch (this) {
    MoveClass.brilliant => '!!',
    MoveClass.great => '!',
    MoveClass.inaccuracy => '?!',
    MoveClass.mistake => '?',
    MoveClass.miss => '?',
    MoveClass.blunder => '??',
    _ => '',
  };

  /// "a blunder", "an inaccuracy", "the best move", "a book move".
  String get article => switch (this) {
    MoveClass.best => 'the best move',
    MoveClass.excellent => 'an excellent move',
    MoveClass.good => 'a good move',
    MoveClass.book => 'a book move',
    MoveClass.inaccuracy => 'an inaccuracy',
    MoveClass.mistake => 'a mistake',
    MoveClass.miss => 'a miss',
    MoveClass.blunder => 'a blunder',
    MoveClass.brilliant => 'brilliant',
    MoveClass.great => 'a great move',
    MoveClass.forced => 'forced',
  };

  bool get isError =>
      this == MoveClass.inaccuracy ||
      this == MoveClass.mistake ||
      this == MoveClass.miss ||
      this == MoveClass.blunder;

  /// Whether Retry is offered for this class.
  bool get canRetry => isError;

  /// Ranks for phase-grade comparisons (higher is better).
  int get quality => switch (this) {
    MoveClass.brilliant => 9,
    MoveClass.great => 8,
    MoveClass.best => 7,
    MoveClass.excellent => 6,
    MoveClass.book => 6,
    MoveClass.forced => 6,
    MoveClass.good => 5,
    MoveClass.inaccuracy => 4,
    MoveClass.miss => 3,
    MoveClass.mistake => 3,
    MoveClass.blunder => 1,
  };

  static MoveClass parse(String name) => MoveClass.values.byName(name);
}

/// Everything the classifier needs to know about one move. EP values are
/// expected points from the mover's point of view.
class MoveFacts {
  const MoveFacts({
    required this.before,
    required this.move,
    required this.after,
    required this.uci,
    required this.rating,
    required this.epBefore,
    required this.epAfter,
    required this.bestUci,
    required this.epAlternative,
    required this.epPreviousOwn,
    required this.opponentPrevious,
    required this.bookEligible,
    required this.inBook,
    required this.thematic,
    required this.isRecapture,
  });

  final Position before;
  final NormalMove move;
  final Position after;
  final String uci;

  /// The mover's rating used for rating-dependent thresholds.
  final int rating;

  /// EP of the position before the move (the best move's value).
  final double epBefore;

  /// EP of the position after the played move.
  final double epAfter;

  /// Engine's top move in the position before, or null if unknown.
  final String? bestUci;

  /// EP of the best move other than the played one (the second-best move
  /// when the played move is best), or null if the engine gave one line.
  final double? epAlternative;

  /// EP after the mover's previous move (or of the start position).
  final double epPreviousOwn;

  /// Classification of the opponent's previous move, if any.
  final MoveClass? opponentPrevious;

  /// True when every earlier move in the game was Book.
  final bool bookEligible;

  /// The position after the move passes the book's frequency threshold (or
  /// is a named line).
  final bool inBook;

  /// The game so far follows a thematic line from the allowlist.
  final bool thematic;
  final bool isRecapture;

  double get epLoss => (epBefore - epAfter) < 0 ? 0 : epBefore - epAfter;
  bool get playedBest => bestUci != null && uci == bestUci;
}

/// The classifier's verdict, with the facts that explanations reuse.
class ClassificationResult {
  const ClassificationResult(this.moveClass, {this.sacrifice, this.reason});
  final MoveClass moveClass;
  final Sacrifice? sacrifice;

  /// Which rule fired for Great ("only move" or "turning point").
  final String? reason;
}

/// Options from Advanced Settings that change classification.
class ClassificationOptions {
  const ClassificationOptions({
    this.strictness = 'standard',
    this.showBrilliantAndGreat = true,
  });

  final String strictness;
  final bool showBrilliantAndGreat;
}

/// Classifies one move: Book → Forced → Brilliant → Great → Miss → table.
ClassificationResult classifyMove(
  MoveFacts f,
  ClassificationConfig c,
  ClassificationOptions options,
) {
  final loss = f.epLoss;

  // Book.
  if (f.bookEligible && (f.thematic || (f.inBook && loss <= c.bookMaxLoss))) {
    return const ClassificationResult(MoveClass.book);
  }

  // Forced.
  final legalCount = _legalMoveCount(f.before);
  if (legalCount == 1) return const ClassificationResult(MoveClass.forced);

  if (options.showBrilliantAndGreat) {
    // Brilliant: a sound piece sacrifice.
    final b = c.brilliant;
    if (loss <= b.maxLoss && !f.isRecapture && f.epAfter >= b.minEpAfter &&
        (f.epAlternative == null || f.epAlternative! < b.maxSecondBestEp)) {
      final minLoss = f.rating < b.lowRatingBelow ? b.lowRatingMinSacrifice : b.minSacrifice;
      final sac = findSacrifice(f.before, f.move, f.after, minLoss: minLoss);
      if (sac != null) {
        return ClassificationResult(MoveClass.brilliant, sacrifice: sac);
      }
    }

    // Great: an only move or a turning point.
    final g = c.great;
    final checkEscape = f.before.isCheck && legalCount <= g.checkEscapeMaxLegal;
    final winningCapture = g.winningCaptureMinGain > 0 &&
        f.before.board.sideAt(f.move.to) == f.before.turn.opposite &&
        seeCapture(f.before.board, f.move.from, f.move.to) >= g.winningCaptureMinGain;
    if (loss <= g.maxLoss && !f.isRecapture && !checkEscape && !winningCapture) {
      int category(double ep) => ep < g.losingBelow ? 0 : (ep > g.winningAbove ? 2 : 1);
      final gap = f.rating < g.lowRatingBelow ? g.lowRatingOnlyMoveGap : g.onlyMoveGap;
      final alt = f.epAlternative;
      if (alt != null && f.playedBest && f.epBefore - alt >= gap) {
        return const ClassificationResult(MoveClass.great, reason: 'only');
      }
      final previous = category(f.epPreviousOwn);
      if (category(f.epAfter) > previous && alt != null && category(alt) <= previous) {
        return const ClassificationResult(MoveClass.great, reason: 'turn');
      }
    }
  }

  // Miss: failing to punish the opponent's error.
  final m = c.miss;
  final opp = f.opponentPrevious;
  if ((opp == MoveClass.mistake || opp == MoveClass.blunder) &&
      f.epBefore >= m.winningEp &&
      f.epAfter < m.winningEp &&
      loss >= m.minLoss) {
    if (loss >= m.blunderLoss && f.epAfter < m.blunderEpAfter) {
      return const ClassificationResult(MoveClass.blunder);
    }
    return const ClassificationResult(MoveClass.miss);
  }

  return ClassificationResult(thresholdClass(f, c, options.strictness));
}

/// The threshold table: Best, Excellent, Good, Inaccuracy, Mistake, Blunder.
MoveClass thresholdClass(MoveFacts f, ClassificationConfig c, String strictness) {
  final loss = f.epLoss;
  if (f.playedBest || loss < c.bestMaxLoss) return MoveClass.best;
  final s = c.strictnessFactor(strictness);
  // Upper limits are inclusive; the epsilon absorbs floating-point noise
  // (0.5 − 0.48 is 0.020000000000000018).
  bool within(double limit) => loss <= limit * s + _epsilon;
  if (within(c.excellent)) return MoveClass.excellent;
  if (within(c.good)) return MoveClass.good;
  if (within(c.inaccuracy)) return MoveClass.inaccuracy;
  if (within(c.mistake)) return MoveClass.mistake;
  return MoveClass.blunder;
}

const _epsilon = 1e-9;

int _legalMoveCount(Position p) {
  // dartchess encodes castling once, as king-takes-own-rook.
  var n = 0;
  for (final targets in p.legalMoves.values) {
    n += targets.size;
  }
  return n;
}

/// Number of legal moves (castling counted once).
int legalMoveCount(Position position) => _legalMoveCount(position);
