import 'package:dartchess/dartchess.dart';
import 'package:review_core/review_core.dart';

import '../play/assists.dart';
import '../play/game_record.dart';
import 'coach_service.dart';

/// What the coach learns from one reviewed game, for the player on [side]:
/// the result and accuracies, and each training moment with its lines.
///
/// For a game against a bot, [assists] is the help the player had: a move
/// found after a hint or a blunder warning earns no credit, and each move
/// the blunder check stopped is learned as a "caught" mistake. When that
/// record is gone ([assistsUnknown]), the finds past the credited few are
/// left out rather than taken for the player's own.
GameDigest digestGame({
  required String id,
  required ImportedGame game,
  required GameReview review,
  required GameAnalysis analysis,
  required Side side,
  required ReviewConfig config,
  GameAssists? assists,
  bool assistsUnknown = false,
}) {
  final summary = side == Side.white ? review.white : review.black;
  final opponent = side == Side.white ? game.black : game.white;
  final moments = trainingMoments(game, review, analysis, side, winProbability: config.winProbability);
  double? phase(GamePhase p) => summary.phases[p]?.accuracy;
  final helped = assists?.helped ?? const <int>{};
  final think = thinkTimes(game, side);
  final facts = moveFactsOf(game: game, review: review, side: side);
  String phaseAt(int ply) {
    for (final m in review.moves) {
      if (m.ply == ply) return m.phase.name;
    }
    return review.moves.isEmpty ? GamePhase.middlegame.name : review.moves.last.phase.name;
  }

  return GameDigest(
    id: id,
    site: game.ratingScale ?? 'pgn',
    playedMs: playedMs(game),
    side: side.name,
    result: _result(game.result, side),
    accuracy: summary.accuracy,
    opponent: opponent.name,
    opponentRating: opponent.rating,
    opening: review.opening.opening?.name,
    timeControl: game.timeControl,
    plies: game.plies.length,
    accuracyOpening: phase(GamePhase.opening),
    accuracyMiddlegame: phase(GamePhase.middlegame),
    accuracyEndgame: phase(GamePhase.endgame),
    baseMs: baseClockMs(game.timeControl),
    openingPlies: openingPliesOf(game: game, review: review, analysis: analysis, side: side, config: config),
    usualThinkMs: _median([for (final m in facts) ?think[m.ply]]),
    moves: facts,
    mode: hindsightPlayer(game) == null ? 'own' : 'bot',
    unaided: assists?.unaided,
    botStrength: assists?.strength,
    ownRating: hindsightPlayer(game) == null ? (side == Side.white ? game.white : game.black).rating : null,
    moments: [
      for (final m in moments)
        if (m.kind != MomentKind.found || (!helped.contains(m.ply) && !(m.extra && assistsUnknown)))
          Moment(
            ply: m.ply,
            fen: m.fen,
            prevFen: m.prevFen,
            prevMove: m.prevMove,
            played: m.played,
            best: m.best,
            bestLine: m.bestLine,
            punishLine: m.punishLine,
            accepted: m.accepted,
            epBefore: m.epBefore,
            epLoss: m.epLoss,
            onlyMoveGap: m.onlyMoveGap,
            class_: m.moveClass.name,
            phase: m.phase.name,
            motif: m.motif?.name,
            clockMs: m.clockMs,
            thinkMs: think[m.ply],
            kind: m.kind.name,
            note: m.note,
            extra: m.extra,
          ),
      for (final c in assists?.caught ?? const <CaughtBlunder>[])
        Moment(
          ply: c.ply,
          fen: c.fen,
          prevFen: c.prevFen,
          prevMove: c.prevMove,
          played: c.played,
          best: c.best,
          bestLine: c.bestLine,
          punishLine: c.punishLine,
          accepted: c.accepted,
          epBefore: c.epBefore,
          epLoss: c.epLoss,
          onlyMoveGap: c.onlyMoveGap,
          class_: c.moveClass,
          phase: phaseAt(c.ply),
          motif: c.motif,
          clockMs: c.clockMs,
          kind: 'caught',
          note: c.note,
          extra: false,
        ),
    ],
  );
}

/// Plies of each game kept for the opening repertoire (twelve moves each).
const openingPlyLimit = 24;

/// The first moves of [game], both sides', for the coach's repertoire. The
/// player's own moves carry what they cost, the engine's choice, and the
/// other moves about as good. A costly one also has its kind of mistake and
/// the engine's line after it.
List<OpeningPly> openingPliesOf({
  required ImportedGame game,
  required GameReview review,
  required GameAnalysis analysis,
  required Side side,
  required ReviewConfig config,
  double acceptMargin = 0.03,
}) {
  final wp = config.winProbability;
  double ep(EngineLine l) => l.eval.expectedPoints(side, k: wp.k, cpClamp: wp.cpClamp);
  final out = <OpeningPly>[];
  final mistakes = {for (final x in openingMistakes(game, review, analysis, side, winProbability: wp)) x.ply: x};
  for (final m in review.moves) {
    if (m.ply > openingPlyLimit || m.ply < 1 || m.ply > game.plies.length) continue;
    final mine = m.side == side;
    final before = mine && m.ply - 1 < analysis.length ? analysis.at(m.ply - 1) : null;
    final best = before?.best;
    final bestEp = best == null ? null : ep(best);
    out.add(
      OpeningPly(
        ply: m.ply,
        fen: game.plies[m.ply - 1].before.fen,
        uci: m.uci,
        san: m.san,
        mine: mine,
        book: m.moveClass == MoveClass.book,
        epLoss: mine ? m.epLoss : null,
        best: mine ? (best?.uci ?? m.bestUci) : null,
        accepted: [
          if (before != null && bestEp != null)
            for (final l in before.lines.skip(1))
              if (ep(l) >= bestEp - acceptMargin) l.uci,
        ],
        kind: mistakes[m.ply]?.kind.name,
        reply: mistakes[m.ply]?.reply.take(6).toList() ?? const [],
      ),
    );
  }
  return out;
}

/// Every judged move of [side]'s: not book moves, not forced ones.
List<MoveFact> moveFactsOf({required ImportedGame game, required GameReview review, required Side side}) => [
  for (final m in review.moves)
    if (m.side == side &&
        m.ply >= 1 &&
        m.ply <= game.plies.length &&
        m.moveClass != MoveClass.book &&
        m.moveClass != MoveClass.forced)
      MoveFact(
        ply: m.ply,
        fen: game.plies[m.ply - 1].before.fen,
        played: m.uci,
        best: m.bestUci,
        epBefore: m.epBefore,
        epLoss: m.epLoss,
        class_: m.moveClass.name,
        phase: m.phase.name,
        clockMs: m.clockMs,
      ),
];

/// 1, ½ or 0 for [side], or null for an unfinished game.
double? _result(String result, Side side) => switch (result) {
  '1-0' => side == Side.white ? 1 : 0,
  '0-1' => side == Side.black ? 1 : 0,
  '1/2-1/2' => 0.5,
  _ => null,
};

/// The clock each player started with, from a TimeControl like "600+5".
int? baseClockMs(String? timeControl) {
  if (timeControl == null || timeControl.contains('/')) return null;
  final base = int.tryParse(timeControl.split('+').first);
  return base == null ? null : base * 1000;
}

/// The seconds each move adds, from a TimeControl like "600+5" (0 for
/// "600"), or null when it is not a clock with a fixed increment.
int? incrementMs(String? timeControl) {
  if (baseClockMs(timeControl) == null) return null;
  final parts = timeControl!.split('+');
  if (parts.length == 1) return 0;
  final inc = double.tryParse(parts[1]);
  return inc == null ? null : (inc * 1000).round();
}

/// How long [side] thought over each of their moves, in milliseconds by ply:
/// the clock before it, less the clock after it, plus the increment. Empty
/// without clocks or a known time control.
Map<int, int> thinkTimes(ImportedGame game, Side side) {
  final increment = incrementMs(game.timeControl);
  if (increment == null) return const {};
  final out = <int, int>{};
  int? before = baseClockMs(game.timeControl);
  for (final p in game.plies) {
    if (p.side != side) continue;
    final after = p.clock?.inMilliseconds;
    if (before != null && after != null) {
      final spent = before - after + increment;
      // A clock can gain (time given by the opponent): then it says nothing.
      if (spent >= 0) out[p.ply] = spent;
    }
    before = after;
  }
  return out;
}

int? _median(List<int> values) {
  if (values.isEmpty) return null;
  final sorted = [...values]..sort();
  return sorted[sorted.length ~/ 2];
}

/// When the game was played, in milliseconds UTC: "2024.03.01" (PGN dates may
/// have ?? parts), with the UTCTime when there is one, so games of one day
/// keep their order.
int? playedMs(ImportedGame game) {
  final m = RegExp(r'^(\d{4})\.(\d{2})\.(\d{2})').firstMatch(game.date ?? '');
  if (m == null) return null;
  final day = DateTime.utc(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
  final t = game.headers['UTCDate'] == null
      ? null
      : RegExp(r'^(\d{2}):(\d{2}):(\d{2})').firstMatch(game.headers['UTCTime'] ?? '');
  final time = t == null
      ? Duration.zero
      : Duration(hours: int.parse(t[1]!), minutes: int.parse(t[2]!), seconds: int.parse(t[3]!));
  return day.add(time).millisecondsSinceEpoch;
}

/// Whether [game] is the player's own: the side's name matches one of the
/// usernames they fetched games for.
bool isOwnGame(ImportedGame game, Side side, Iterable<String> usernames) {
  // Games played in the app say which side the user had.
  final played = hindsightPlayer(game);
  if (played != null) return played == side;
  final name = (side == Side.white ? game.white : game.black).name.trim().toLowerCase();
  return usernames.any((u) => u.trim().isNotEmpty && u.trim().toLowerCase() == name);
}
