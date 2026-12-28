import 'package:dartchess/dartchess.dart';

import 'classification.dart';
import 'divider.dart';
import 'eval.dart';
import 'game.dart';
import 'game_rating.dart';
import 'openings.dart';
import 'review.dart';
import 'tactics.dart';

/// A phase verdict for one player.
class PhaseGrade {
  const PhaseGrade({
    this.icon,
    this.accuracy,
    this.performance,
    this.delta,
    this.scoringMoves = 0,
    this.allBook = false,
  });

  /// No moves in this phase (or the game never reached it).
  const PhaseGrade.none()
    : icon = null,
      accuracy = null,
      performance = null,
      delta = null,
      scoringMoves = 0,
      allBook = false;

  /// Classification icon for the phase; null shows "—".
  final MoveClass? icon;

  /// Phase accuracy, shown when the icon is tapped.
  final double? accuracy;

  /// Phase performance rating and its difference from the reference rating.
  final double? performance, delta;
  final int scoringMoves;
  final bool allBook;

  Map<String, Object?> toJson() => {
    'icon': icon?.name,
    'accuracy': accuracy,
    'performance': performance,
    'delta': delta,
    'moves': scoringMoves,
    'allBook': allBook,
  };

  static PhaseGrade fromJson(Map<String, Object?> j) => PhaseGrade(
    icon: j['icon'] == null ? null : MoveClass.parse(j['icon']! as String),
    accuracy: (j['accuracy'] as num?)?.toDouble(),
    performance: (j['performance'] as num?)?.toDouble(),
    delta: (j['delta'] as num?)?.toDouble(),
    scoringMoves: j['moves'] as int? ?? 0,
    allBook: j['allBook'] as bool? ?? false,
  );
}

/// One player's numbers.
class SideSummary {
  const SideSummary({required this.accuracy, required this.counts, required this.gameRating, required this.phases});

  final double? accuracy;
  final Map<MoveClass, int> counts;

  /// Stored as effectiveElo; null shows "—".
  final RatingEstimate? gameRating;
  final Map<GamePhase, PhaseGrade> phases;

  Map<String, Object?> toJson() => {
    'accuracy': accuracy,
    'counts': {for (final e in counts.entries) e.key.name: e.value},
    'effectiveElo': gameRating?.toJson(),
    'phases': {for (final e in phases.entries) e.key.name: e.value.toJson()},
  };

  static SideSummary fromJson(Map<String, Object?> j) => SideSummary(
    accuracy: (j['accuracy'] as num?)?.toDouble(),
    counts: {for (final e in (j['counts']! as Map).entries) MoveClass.parse(e.key as String): e.value as int},
    gameRating: j['effectiveElo'] == null ? null : RatingEstimate.fromJson((j['effectiveElo']! as Map).cast()),
    phases: {
      for (final e in (j['phases']! as Map).entries)
        GamePhase.values.byName(e.key as String): PhaseGrade.fromJson((e.value as Map).cast()),
    },
  );
}

/// The opening report card.
class OpeningReport {
  const OpeningReport({
    required this.opening,
    required this.transposition,
    required this.whiteBookMoves,
    required this.blackBookMoves,
    required this.lastBookPly,
    required this.firstNonBookPly,
    required this.firstNonBookSan,
    required this.firstNonBookClass,
    required this.leftBookFirst,
    required this.mostPlayed,
    required this.evalAtBookEnd,
    required this.evalWords,
  });

  final OpeningName? opening;
  final bool transposition;
  final int whiteBookMoves, blackBookMoves;
  final int? lastBookPly, firstNonBookPly;
  final String? firstNonBookSan;
  final MoveClass? firstNonBookClass;
  final Side? leftBookFirst;

  /// The most-played book move where the game left book.
  final BookMove? mostPlayed;
  final Eval evalAtBookEnd;

  /// "White is slightly better, +0.4".
  final String evalWords;

  String get title {
    final o = opening;
    if (o == null) return 'Unnamed opening';
    return transposition ? '${o.name} (by transposition)' : o.name;
  }

  Map<String, Object?> toJson() => {
    'opening': opening?.toJson(),
    'transposition': transposition,
    'whiteBook': whiteBookMoves,
    'blackBook': blackBookMoves,
    'lastBookPly': lastBookPly,
    'firstNonBookPly': firstNonBookPly,
    'firstNonBookSan': firstNonBookSan,
    'firstNonBookClass': firstNonBookClass?.name,
    'leftBookFirst': leftBookFirst?.name,
    'mostPlayed': mostPlayed?.toJson(),
    'evalAtBookEnd': evalAtBookEnd.toJson(),
    'evalWords': evalWords,
  };

  static OpeningReport fromJson(Map<String, Object?> j) => OpeningReport(
    opening: j['opening'] == null ? null : OpeningName.fromJson((j['opening']! as Map).cast()),
    transposition: j['transposition'] as bool? ?? false,
    whiteBookMoves: j['whiteBook'] as int? ?? 0,
    blackBookMoves: j['blackBook'] as int? ?? 0,
    lastBookPly: j['lastBookPly'] as int?,
    firstNonBookPly: j['firstNonBookPly'] as int?,
    firstNonBookSan: j['firstNonBookSan'] as String?,
    firstNonBookClass: j['firstNonBookClass'] == null ? null : MoveClass.parse(j['firstNonBookClass']! as String),
    leftBookFirst: j['leftBookFirst'] == null ? null : Side.values.byName(j['leftBookFirst']! as String),
    mostPlayed: j['mostPlayed'] == null ? null : BookMove.fromJson((j['mostPlayed']! as Map).cast()),
    evalAtBookEnd: Eval.fromJson((j['evalAtBookEnd']! as Map).cast()),
    evalWords: j['evalWords']! as String,
  );
}

/// Middlegame or endgame summary.
class PhaseSummary {
  const PhaseSummary({required this.phase, required this.counts, required this.biggestSwingPly, required this.lines});

  final GamePhase phase;
  final Map<Side, Map<MoveClass, int>> counts;
  final int? biggestSwingPly;

  /// One line per player: "Strong middlegame until 24.Rxe5?? gave up the
  /// exchange."
  final Map<Side, String> lines;

  Map<String, Object?> toJson() => {
    'phase': phase.name,
    'counts': {
      for (final s in counts.entries) s.key.name: {for (final e in s.value.entries) e.key.name: e.value},
    },
    'biggestSwingPly': biggestSwingPly,
    'lines': {for (final e in lines.entries) e.key.name: e.value},
  };

  static PhaseSummary fromJson(Map<String, Object?> j) => PhaseSummary(
    phase: GamePhase.values.byName(j['phase']! as String),
    counts: {
      for (final s in (j['counts']! as Map).entries)
        Side.values.byName(s.key as String): {
          for (final e in (s.value as Map).entries) MoveClass.parse(e.key as String): e.value as int,
        },
    },
    biggestSwingPly: j['biggestSwingPly'] as int?,
    lines: {for (final e in (j['lines']! as Map).entries) Side.values.byName(e.key as String): e.value as String},
  );
}

/// The complete review of a game.
class GameReview {
  const GameReview({
    required this.configVersion,
    required this.provisional,
    required this.moves,
    required this.evals,
    required this.white,
    required this.black,
    required this.split,
    required this.opening,
    required this.phaseSummaries,
    required this.keyMoments,
    required this.overview,
    required this.ratingsUsed,
    this.ratingMoves = const {},
  });

  final int configVersion;

  /// True while the full pass is still refining evaluations.
  final bool provisional;
  final List<MoveReview> moves;

  /// Evaluations of P0 … Pn, White's point of view (for the graph).
  final List<Eval> evals;
  final SideSummary white, black;
  final PhaseSplit split;
  final OpeningReport opening;
  final List<PhaseSummary> phaseSummaries;

  /// Plies of key moments, ascending (the last book move first, then the
  /// largest EP swings).
  final List<int> keyMoments;

  /// The 2–3 sentence coach overview.
  final String overview;

  /// Ratings the review used for each side (manual or from the PGN).
  final Map<Side, int?> ratingsUsed;

  /// The Game Rating decisions by ply (scoring moves only). Only freshly
  /// computed reviews carry them (they are not saved); the calibration
  /// exporter reads them.
  final Map<int, RatingMove> ratingMoves;

  SideSummary side(Side s) => s == Side.white ? white : black;

  /// First move of [cls] for [side] after ply [after] (cycling), for the
  /// summary table's tap-to-jump.
  int? nextOfClass(Side side, MoveClass cls, {int after = 0}) {
    final matching = [
      for (final m in moves)
        if (m.side == side && m.moveClass == cls) m.ply,
    ];
    if (matching.isEmpty) return null;
    return matching.firstWhere((p) => p > after, orElse: () => matching.first);
  }

  Map<String, Object?> toJson() => {
    'configVersion': configVersion,
    'provisional': provisional,
    'moves': [for (final m in moves) m.toJson()],
    'evals': [for (final e in evals) e.toJson()],
    'white': white.toJson(),
    'black': black.toJson(),
    'split': split.toJson(),
    'opening': opening.toJson(),
    'phaseSummaries': [for (final p in phaseSummaries) p.toJson()],
    'keyMoments': keyMoments,
    'overview': overview,
    'ratingsUsed': {for (final e in ratingsUsed.entries) e.key.name: e.value},
  };

  static GameReview fromJson(Map<String, Object?> j) => GameReview(
    configVersion: j['configVersion']! as int,
    provisional: j['provisional'] as bool? ?? false,
    moves: [for (final m in j['moves']! as List) MoveReview.fromJson((m as Map).cast())],
    evals: [for (final e in j['evals']! as List) Eval.fromJson((e as Map).cast())],
    white: SideSummary.fromJson((j['white']! as Map).cast()),
    black: SideSummary.fromJson((j['black']! as Map).cast()),
    split: PhaseSplit.fromJson((j['split']! as Map).cast()),
    opening: OpeningReport.fromJson((j['opening']! as Map).cast()),
    phaseSummaries: [for (final p in j['phaseSummaries']! as List) PhaseSummary.fromJson((p as Map).cast())],
    keyMoments: (j['keyMoments']! as List).cast<int>(),
    overview: j['overview']! as String,
    ratingsUsed: {
      for (final e in ((j['ratingsUsed'] as Map?) ?? const {}).entries)
        Side.values.byName(e.key as String): e.value as int?,
    },
  );
}

String _numbered(MoveReview m) {
  final number = m.moveNumber;
  return m.side == Side.white ? '$number.${m.san}${m.moveClass.notation}' : '$number...${m.san}${m.moveClass.notation}';
}

/// Builds the middlegame/endgame summary.
PhaseSummary buildPhaseSummary(GamePhase phase, List<MoveReview> moves, ImportedGame game) {
  final inPhase = [
    for (final m in moves)
      if (m.phase == phase) m,
  ];
  final counts = <Side, Map<MoveClass, int>>{};
  final lines = <Side, String>{};
  for (final side in Side.values) {
    final own = [
      for (final m in inPhase)
        if (m.side == side) m,
    ];
    counts[side] = {for (final c in MoveClass.values) c: own.where((m) => m.moveClass == c).length};
    lines[side] = _phaseLine(phase, own);
  }
  MoveReview? biggest;
  for (final m in inPhase) {
    if (biggest == null || m.epLoss > biggest.epLoss) biggest = m;
  }
  return PhaseSummary(
    phase: phase,
    counts: counts,
    biggestSwingPly: (biggest != null && biggest.epLoss >= 0.05) ? biggest.ply : null,
    lines: lines,
  );
}

String _phaseLine(GamePhase phase, List<MoveReview> own) {
  final name = phase.label.toLowerCase();
  if (own.isEmpty) return 'No moves in the $name.';
  final errors = own
      .where(
        (m) => m.moveClass == MoveClass.blunder || m.moveClass == MoveClass.mistake || m.moveClass == MoveClass.miss,
      )
      .toList();
  final brilliant = own.where((m) => m.moveClass == MoveClass.brilliant).toList();
  final accs = [
    for (final m in own)
      if (m.accuracy != null) m.accuracy!,
  ];
  final acc = accs.isEmpty ? null : accs.reduce((a, b) => a + b) / accs.length;
  if (errors.isEmpty) {
    if (brilliant.isNotEmpty) {
      return 'Brilliant $name, highlighted by ${_numbered(brilliant.first)}.';
    }
    final pct = acc == null ? '' : ', ${_pct(acc)}% accuracy';
    return 'Clean $name: no mistakes$pct.';
  }
  final worst = errors.reduce((a, b) => a.epLoss >= b.epLoss ? a : b);
  final beforeWorst = [
    for (final m in own)
      if (m.ply < worst.ply && m.accuracy != null) m.accuracy!,
  ];
  final accBefore = beforeWorst.isEmpty ? null : beforeWorst.reduce((a, b) => a + b) / beforeWorst.length;
  final adjective = accBefore == null
      ? 'Shaky'
      : accBefore >= 85
      ? 'Strong'
      : accBefore >= 70
      ? 'Solid'
      : 'Shaky';
  final what = worst.phrase ?? (worst.moveClass == MoveClass.miss ? 'missed a chance' : 'went wrong');
  if (beforeWorst.isEmpty) {
    return '${_capitalize(name)} began with ${_numbered(worst)}, which $what.';
  }
  return '$adjective $name until ${_numbered(worst)} $what.';
}

String _capitalize(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

/// The 2–3 sentence overview at the top of the summary.
String buildOverview({
  required ImportedGame game,
  required List<MoveReview> moves,
  required SideSummary white,
  required SideSummary black,
  required OpeningReport opening,
  required PhaseSplit split,
}) {
  final sentences = <String>[];

  // Opening.
  final bookEnd = opening.evalAtBookEnd;
  final edge = bookEnd.isMate ? 1000 : bookEnd.cp!;
  final openingName = opening.opening?.name;
  final inOpening = openingName == null ? 'the opening' : 'the $openingName';
  final openingErrors = moves
      .where(
        (m) => m.phase == GamePhase.opening && (m.moveClass == MoveClass.mistake || m.moveClass == MoveClass.blunder),
      )
      .toList();
  if (openingErrors.isEmpty) {
    if (edge.abs() < 50) {
      sentences.add('Both sides handled $inOpening well.');
    } else {
      sentences.add(
        '${edge > 0 ? 'White' : 'Black'} came out of $inOpening with ${edge.abs() < 150 ? 'a small edge' : 'a clear advantage'}.',
      );
    }
  }

  // The decisive error.
  final errors = moves.where((m) => m.moveClass.isError).toList()..sort((a, b) => b.epLoss.compareTo(a.epLoss));
  if (errors.isNotEmpty && errors.first.epLoss >= 0.10) {
    final e = errors.first;
    final who = sideName(e.side);
    final what = switch (e.phrase) {
      'hung the knight' || 'hung the bishop' => 'blundered a piece',
      'hung the rook' => 'blundered a rook',
      'hung the queen' => 'blundered the queen',
      'gave up the exchange' => 'gave up the exchange',
      'allowed mate' => 'allowed a mating attack',
      'missed mate' => 'missed a forced mate',
      _ => switch (e.moveClass) {
        MoveClass.blunder => 'blundered',
        MoveClass.miss => 'missed a winning chance',
        MoveClass.mistake => 'made a costly mistake',
        _ => 'slipped',
      },
    };
    sentences.add('$who $what on move ${e.moveNumber} (${_numbered(e)}).');
  }

  // Conversion / result.
  final result = game.result;
  final winner = result == '1-0' ? Side.white : (result == '0-1' ? Side.black : null);
  if (winner != null) {
    final s = winner == Side.white ? white : black;
    final acc = s.accuracy;
    final phase = split.has(GamePhase.endgame)
        ? 'converted the endgame'
        : split.has(GamePhase.middlegame)
        ? 'took control in the middlegame'
        : 'won quickly';
    sentences.add('${sideName(winner)} $phase${acc == null ? '' : ' with ${_pct(acc)}% accuracy'}.');
  } else if (result == '1/2-1/2') {
    final wa = white.accuracy, ba = black.accuracy;
    sentences.add(
      'The game ended in a draw${wa != null && ba != null ? ' (accuracy ${_pct(wa)}% vs ${_pct(ba)}%)' : ''}.',
    );
  } else {
    final wa = white.accuracy, ba = black.accuracy;
    if (wa != null && ba != null) {
      if (wa.round() == ba.round()) {
        sentences.add('Both sides played with ${_pct(wa)}% accuracy.');
      } else {
        final whiteBetter = wa > ba;
        final (hi, lo) = whiteBetter ? (wa, ba) : (ba, wa);
        sentences.add('${whiteBetter ? 'White' : 'Black'} played more accurately (${_pct(hi)}% vs ${_pct(lo)}%).');
      }
    }
  }
  return sentences.take(3).join(' ');
}

/// Whole-number percentage, except that nothing short of perfect shows as
/// 100 ("99.6", not "100").
String _pct(double v) {
  final r = v.round();
  if (r == 100 && v < 100) return v.toStringAsFixed(1) == '100.0' ? '99.9' : v.toStringAsFixed(1);
  return '$r';
}
