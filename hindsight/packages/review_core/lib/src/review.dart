import 'dart:math' as math;

import 'package:dartchess/dartchess.dart';

import 'accuracy.dart';
import 'analysis.dart';
import 'classification.dart';
import 'config.dart';
import 'divider.dart';
import 'eval.dart';
import 'explain.dart';
import 'game.dart';
import 'game_rating.dart';
import 'openings.dart';
import 'summary.dart';
import 'tactics.dart';

/// Settings that change the review (from Advanced Settings).
class ReviewSettings {
  const ReviewSettings({
    this.ratingAware = true,
    this.whiteRating,
    this.blackRating,
    this.classification = const ClassificationOptions(),
  });

  /// Bend the win-probability curve by the mover's rating.
  final bool ratingAware;

  /// Manual ratings ("Rate my moves as"); null uses the PGN rating.
  final int? whiteRating, blackRating;
  final ClassificationOptions classification;
}

/// The review of one move.
class MoveReview {
  const MoveReview({
    required this.ply,
    required this.side,
    required this.san,
    required this.uci,
    required this.moveClass,
    required this.epBefore,
    required this.epAfter,
    required this.evalBefore,
    required this.evalAfter,
    required this.bestUci,
    required this.bestSan,
    required this.bestLine,
    required this.accuracy,
    required this.headline,
    required this.comment,
    required this.phase,
    required this.scoring,
    this.phrase,
    this.motif,
    this.clockMs,
  });

  final int ply;
  final Side side;
  final String san, uci;
  final MoveClass moveClass;

  /// Mover's expected points before and after the move.
  final double epBefore, epAfter;

  /// White's point of view.
  final Eval evalBefore, evalAfter;
  final String? bestUci, bestSan;

  /// Best line in SAN with move numbers ("24.Nd5 Qe8 25.Nxc7").
  final String bestLine;

  /// Move accuracy; null for Forced moves.
  final double? accuracy;

  /// "Nf3 is a blunder" and the full coach comment.
  final String headline, comment;
  final String? phrase;
  final Motif? motif;
  final GamePhase phase;

  /// Counted in Game Rating.
  final bool scoring;
  final int? clockMs;

  double get epLoss => math.max(0, epBefore - epAfter);
  int get moveNumber => (ply + 1) ~/ 2;

  Map<String, Object?> toJson() => {
    'ply': ply,
    'side': side.name,
    'san': san,
    'uci': uci,
    'class': moveClass.name,
    'epBefore': epBefore,
    'epAfter': epAfter,
    'evalBefore': evalBefore.toJson(),
    'evalAfter': evalAfter.toJson(),
    'bestUci': bestUci,
    'bestSan': bestSan,
    'bestLine': bestLine,
    'accuracy': accuracy,
    'headline': headline,
    'comment': comment,
    'phrase': phrase,
    if (motif != null) 'motif': motif!.name,
    'phase': phase.name,
    'scoring': scoring,
    'clock': clockMs,
  };

  static MoveReview fromJson(Map<String, Object?> j) => MoveReview(
    ply: j['ply']! as int,
    side: Side.values.byName(j['side']! as String),
    san: j['san']! as String,
    uci: j['uci']! as String,
    moveClass: MoveClass.parse(j['class']! as String),
    epBefore: (j['epBefore']! as num).toDouble(),
    epAfter: (j['epAfter']! as num).toDouble(),
    evalBefore: Eval.fromJson((j['evalBefore']! as Map).cast()),
    evalAfter: Eval.fromJson((j['evalAfter']! as Map).cast()),
    bestUci: j['bestUci'] as String?,
    bestSan: j['bestSan'] as String?,
    bestLine: j['bestLine'] as String? ?? '',
    accuracy: (j['accuracy'] as num?)?.toDouble(),
    headline: j['headline']! as String,
    comment: j['comment']! as String,
    phrase: j['phrase'] as String?,
    motif: Motif.parse(j['motif'] as String?),
    phase: GamePhase.values.byName(j['phase']! as String),
    scoring: j['scoring'] as bool? ?? false,
    clockMs: j['clock'] as int?,
  );
}

/// Computes a [GameReview] from a game and its engine analysis.
class GameReviewer {
  GameReviewer({required this.config, required this.book})
    : _thematic = ThematicLines(config.classification.thematicLines);

  final ReviewConfig config;
  final OpeningBook book;
  final ThematicLines _thematic;

  GameReview review(ImportedGame game, GameAnalysis analysis, ReviewSettings settings) {
    final n = game.plies.length;
    if (analysis.length != n + 1) {
      throw ArgumentError('analysis has ${analysis.length} positions, game has ${n + 1}');
    }
    final wp = config.winProbability;
    final ratings = {
      Side.white: settings.whiteRating ?? game.white.rating,
      Side.black: settings.blackRating ?? game.black.rating,
    };
    double kOf(Side s) => wp.kFor(ratings[s], ratingAware: settings.ratingAware);
    int ratingOf(Side s) => ratings[s] ?? wp.unknownRating;

    // Evaluations, with terminal positions set from the rules.
    final evals = <Eval>[];
    final pe = <PositionEval>[];
    for (var i = 0; i <= n; i++) {
      final pos = game.positions[i];
      final a = analysis.at(i);
      Eval e;
      if (pos.isCheckmate) {
        e = Eval.checkmated(pos.turn);
      } else if (pos.isStalemate || pos.isInsufficientMaterial) {
        e = Eval.draw;
      } else if (a == null) {
        throw StateError('position $i has no evaluation');
      } else {
        e = a.eval;
      }
      evals.add(e);
      pe.add(a == null ? PositionEval(eval: e) : PositionEval(eval: e, lines: a.lines, depth: a.depth));
    }
    double ep(int i, Side side) => evals[i].expectedPoints(side, k: kOf(side), cpClamp: wp.cpClamp);

    // Classification, in game order.
    final sans = [for (final p in game.plies) p.san];
    final epds = [for (final p in game.positions) epdOf(p)];
    final results = <ClassificationResult>[];
    var bookChain = true;
    int? firstNonBook;
    int? lastBook;
    for (var k = 1; k <= n; k++) {
      final ply = game.plies[k - 1];
      final side = ply.side;
      final before = pe[k - 1];
      final lines = before.lines;
      final best = lines.isEmpty ? null : lines.first;
      final playedIsBest = best != null && best.uci == ply.uci;
      final altLine = playedIsBest ? (lines.length > 1 ? lines[1] : null) : best;
      final previous = k >= 2 ? game.plies[k - 2] : null;
      final facts = MoveFacts(
        before: ply.before,
        move: ply.move,
        after: ply.after,
        uci: ply.uci,
        rating: ratingOf(side),
        epBefore: ep(k - 1, side),
        epAfter: ep(k, side),
        bestUci: best?.uci,
        epAlternative: altLine?.eval.expectedPoints(side, k: kOf(side), cpClamp: wp.cpClamp),
        epPreviousOwn: ep(math.max(0, k - 2), side),
        opponentPrevious: k >= 2 ? results[k - 2].moveClass : null,
        bookEligible: bookChain,
        inBook: book.games(epds[k]) >= config.classification.bookMinGames || book.inNamedLine(epds[k]),
        thematic: _thematic.matches(sans.sublist(0, k)),
        isRecapture: isRecapture(ply.before, ply.move, previous?.move, previous?.before),
      );
      final r = classifyMove(facts, config.classification, settings.classification);
      results.add(r);
      if (r.moveClass == MoveClass.book) {
        lastBook = k;
      } else if (bookChain) {
        bookChain = false;
        firstNonBook = k;
      }
    }

    // Phases.
    final division = divide([for (final p in game.positions) p.board], config.phases);
    final split = PhaseSplit.extend(division, firstNonBookPly: firstNonBook);

    // Accuracy.
    final neutralWin = [
      for (final e in evals) 100 * e.expectedPoints(Side.white, k: wp.k, cpClamp: wp.cpClamp),
    ];
    final accMoves = <AccuracyMove>[];
    for (var k = 1; k <= n; k++) {
      final side = game.plies[k - 1].side;
      final cls = results[k - 1].moveClass;
      final acc = cls == MoveClass.book
          ? config.accuracy.bookAccuracy
          : moveAccuracy(100 * ep(k - 1, side), 100 * ep(k, side), config.accuracy);
      accMoves.add(AccuracyMove(white: side == Side.white, accuracy: acc, skip: cls == MoveClass.forced));
    }
    final weights = accuracyWeights(neutralWin, config.accuracy);

    // Game Rating.
    final grConfig = config.gameRating.forGame(scale: game.ratingScale, category: game.timeControlCategory);
    final estimator = GameRatingEstimator(grConfig);
    final seen = <String, int>{};
    final scoring = List<RatingMove?>.filled(n + 1, null);
    seen[epds[0]] = 1;
    for (var k = 1; k <= n; k++) {
      final ply = game.plies[k - 1];
      final side = ply.side;
      final cls = results[k - 1].moveClass;
      final repeated = seen.containsKey(epds[k]);
      seen[epds[k]] = (seen[epds[k]] ?? 0) + 1;
      if (cls == MoveClass.book || cls == MoveClass.forced || repeated) continue;
      final cap = grConfig.mateCapPawns;
      if (evals[k - 1].pawnsFor(side, mateCap: cap).abs() > grConfig.skipAbsEvalPawns) continue;
      final quick = analysis.quick[k - 1] ?? analysis.at(k - 1);
      final candidates = (quick?.lines ?? const <EngineLine>[]).take(grConfig.candidates).toList();
      if (candidates.isEmpty) continue;
      final idx = candidates.indexWhere((l) => l.uci == ply.uci);
      final afterEval = (analysis.quick[k] ?? analysis.at(k))?.eval ?? evals[k];
      final playedEval = game.positions[k].isCheckmate ? evals[k] : afterEval;
      scoring[k] = RatingMove.fromEvals(
        [for (final l in candidates) l.eval.pawnsFor(side, mateCap: cap)],
        playedEval.pawnsFor(side, mateCap: cap),
        playedIndex: idx < 0 ? null : idx,
      );
    }

    RatingEstimate? rate(Side side, {bool Function(int ply)? where, RatingPrior? prior, int? minMoves}) {
      final moves = [
        for (var k = 1; k <= n; k++)
          if (game.plies[k - 1].side == side && scoring[k] != null && (where == null || where(k)))
            scoring[k]!,
      ];
      return estimator.estimate(
        moves,
        prior ?? RatingPrior.fromRatings(grConfig, own: ratings[side], opponent: ratings[side.opposite]),
        minMoves: minMoves,
      );
    }

    final gameRatings = {Side.white: rate(Side.white), Side.black: rate(Side.black)};

    // Opening names at each book position.
    final openingAt = <int, OpeningName>{};
    OpeningName? current;
    final lastBookIndex = lastBook ?? 0;
    for (var i = 0; i <= n; i++) {
      final o = book.opening(epds[i]);
      if (o != null && i <= lastBookIndex) current = o;
      if (current != null) openingAt[i] = current;
    }

    // Moves with explanations.
    final moves = <MoveReview>[];
    for (var k = 1; k <= n; k++) {
      final ply = game.plies[k - 1];
      final side = ply.side;
      final r = results[k - 1];
      final before = pe[k - 1];
      final best = before.best;
      final explanation = explainMove(
        ExplainInput(
          ply: ply,
          moveClass: r.moveClass,
          before: before,
          after: pe[k],
          evalBefore: evals[k - 1],
          evalAfter: evals[k],
          epBefore: ep(k - 1, side),
          epAfter: ep(k, side),
          sacrifice: r.sacrifice,
          greatReason: r.reason,
          previous: k >= 2 ? game.plies[k - 2] : null,
          previousClass: k >= 2 ? results[k - 2].moveClass : null,
          openingName: openingAt[k]?.name,
        ),
      );
      moves.add(
        MoveReview(
          ply: k,
          side: side,
          san: ply.san,
          uci: ply.uci,
          moveClass: r.moveClass,
          epBefore: ep(k - 1, side),
          epAfter: ep(k, side),
          evalBefore: evals[k - 1],
          evalAfter: evals[k],
          bestUci: best?.uci,
          bestSan: best == null ? null : sanOfUci(ply.before, best.uci),
          bestLine: best == null ? '' : numberedLine(ply.before, sanLine(ply.before, best.pv, max: 8)),
          accuracy: accMoves[k - 1].skip ? null : accMoves[k - 1].accuracy,
          headline: explanation.headline,
          comment: explanation.text,
          phrase: explanation.phrase,
          motif: explanation.motif,
          phase: split.phaseOf(k),
          scoring: scoring[k] != null,
          clockMs: ply.clock?.inMilliseconds,
        ),
      );
    }

    // Per-side summaries and phase grades.
    SideSummary sideSummary(Side side) {
      final counts = {for (final c in MoveClass.values) c: 0};
      for (final m in moves) {
        if (m.side == side) counts[m.moveClass] = counts[m.moveClass]! + 1;
      }
      final grades = <GamePhase, PhaseGrade>{};
      for (final phase in GamePhase.values) {
        grades[phase] = _phaseGrade(
          side: side,
          phase: phase,
          split: split,
          moves: moves,
          accMoves: accMoves,
          weights: weights,
          gameRating: gameRatings[side],
          listedRating: ratings[side],
          rate: (where, prior) => rate(side, where: where, prior: prior, minMoves: config.phaseGrades.minScoringMoves),
          scoringCount: [
            for (var k = 1; k <= n; k++)
              if (game.plies[k - 1].side == side && scoring[k] != null && split.phaseOf(k) == phase) k,
          ].length,
        );
      }
      return SideSummary(
        accuracy: weightedAccuracy(accMoves, weights, white: side == Side.white),
        counts: counts,
        gameRating: gameRatings[side],
        phases: grades,
      );
    }

    final white = sideSummary(Side.white);
    final black = sideSummary(Side.black);
    final keyMoments = _keyMoments(moves, lastBook);
    final opening = _openingReport(game, moves, epds, openingAt, lastBook, firstNonBook, evals);
    final phaseSummaries = [
      for (final phase in [GamePhase.middlegame, GamePhase.endgame])
        if (split.has(phase)) buildPhaseSummary(phase, moves, game),
    ];
    final overview = buildOverview(
      game: game,
      moves: moves,
      white: white,
      black: black,
      opening: opening,
      split: split,
    );

    return GameReview(
      configVersion: config.version,
      provisional: !analysis.fullComplete,
      moves: moves,
      evals: evals,
      white: white,
      black: black,
      split: split,
      opening: opening,
      phaseSummaries: phaseSummaries,
      keyMoments: keyMoments,
      overview: overview,
      ratingsUsed: {
        for (final s in Side.values) s: ratings[s],
      },
      ratingMoves: {
        for (var k = 1; k <= n; k++)
          if (scoring[k] != null) k: scoring[k]!,
      },
    );
  }

  PhaseGrade _phaseGrade({
    required Side side,
    required GamePhase phase,
    required PhaseSplit split,
    required List<MoveReview> moves,
    required List<AccuracyMove> accMoves,
    required List<double> weights,
    required RatingEstimate? gameRating,
    required int? listedRating,
    required RatingEstimate? Function(bool Function(int ply) where, RatingPrior prior) rate,
    required int scoringCount,
  }) {
    final own = [for (final m in moves) if (m.side == side && m.phase == phase) m];
    if (!split.has(phase) || own.isEmpty) return const PhaseGrade.none();
    final accuracy = weightedAccuracy(
      accMoves,
      weights,
      white: side == Side.white,
      include: (i) => moves[i].phase == phase,
    );
    final allBook = own.every((m) => m.moveClass == MoveClass.book);
    if (phase == GamePhase.opening && allBook) {
      return PhaseGrade(icon: MoveClass.book, accuracy: accuracy, allBook: true, scoringMoves: 0);
    }
    final g = config.phaseGrades;
    if (scoringCount < g.minScoringMoves) {
      return PhaseGrade(accuracy: accuracy, scoringMoves: scoringCount);
    }
    final reference = gameRating?.mean ??
        listedRating?.toDouble() ??
        config.gameRating.noRatingMean;
    final perf = rate((k) => moves[k - 1].phase == phase, RatingPrior(reference, g.performancePriorSigma));
    if (perf == null) return PhaseGrade(accuracy: accuracy, scoringMoves: scoringCount);
    final base = listedRating?.toDouble() ?? gameRating?.mean ?? reference;
    final delta = perf.mean - base;
    final hasBrilliant = own.any((m) => m.moveClass == MoveClass.brilliant);
    var icon = g.bands.last.icon;
    for (final band in g.bands) {
      if (band.minDelta == null || delta >= band.minDelta!) {
        if (band.requiresBrilliant && !hasBrilliant) continue;
        icon = band.icon;
        break;
      }
    }
    final blunders = own.where((m) => m.moveClass == MoveClass.blunder);
    if (blunders.isNotEmpty && icon.quality > g.blunderCap.quality) icon = g.blunderCap;
    if (blunders.any((m) => m.epBefore >= g.collapseFrom && m.epAfter < g.collapseFrom)) {
      icon = MoveClass.blunder;
    }
    return PhaseGrade(
      icon: icon,
      accuracy: accuracy,
      performance: perf.mean,
      delta: delta,
      scoringMoves: scoringCount,
    );
  }

  List<int> _keyMoments(List<MoveReview> moves, int? lastBook) {
    final c = config.keyMoments;
    final candidates = moves
        .where((m) => m.moveClass != MoveClass.book && m.epLoss >= c.minSwing)
        .toList()
      ..sort((a, b) => b.epLoss.compareTo(a.epLoss));
    final plies = {
      ?lastBook,
      for (final m in candidates.take(c.count)) m.ply,
    }.toList()
      ..sort();
    return plies;
  }

  OpeningReport _openingReport(
    ImportedGame game,
    List<MoveReview> moves,
    List<String> epds,
    Map<int, OpeningName> openingAt,
    int? lastBook,
    int? firstNonBook,
    List<Eval> evals,
  ) {
    final bookPlies = lastBook ?? 0;
    var whiteBook = 0, blackBook = 0;
    for (final m in moves) {
      if (m.moveClass != MoveClass.book) break;
      if (m.side == Side.white) {
        whiteBook++;
      } else {
        blackBook++;
      }
    }
    // Deepest named position during the book phase.
    OpeningName? name;
    var nameAt = -1;
    for (var i = 0; i <= bookPlies; i++) {
      final o = book.opening(epds[i]);
      if (o != null) {
        name = o;
        nameAt = i;
      }
    }
    final transposition = name != null &&
        nameAt > 0 &&
        !followsLineOrder([for (final p in game.plies.take(nameAt)) p.san], name);
    MoveReview? first;
    BookMove? mostPlayed;
    if (firstNonBook != null) {
      first = moves[firstNonBook - 1];
      final options = book.movesFrom(epds[firstNonBook - 1]);
      if (options.isNotEmpty) mostPlayed = options.first;
    }
    final evalAtEnd = evals[bookPlies];
    return OpeningReport(
      opening: name,
      transposition: transposition,
      whiteBookMoves: whiteBook,
      blackBookMoves: blackBook,
      lastBookPly: lastBook,
      firstNonBookPly: firstNonBook,
      firstNonBookSan: first == null ? null : game.plies[first.ply - 1].numberedSan,
      firstNonBookClass: first?.moveClass,
      leftBookFirst: first?.side,
      mostPlayed: mostPlayed,
      evalAtBookEnd: evalAtEnd,
      evalWords: describeEval(evalAtEnd),
    );
  }
}
