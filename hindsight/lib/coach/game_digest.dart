import 'package:dartchess/dartchess.dart';
import 'package:review_core/review_core.dart';

import '../play/game_record.dart';
import 'coach_service.dart';

/// What the coach learns from one reviewed game, for the player on [side]:
/// the result and accuracies, and each training moment with its lines.
GameDigest digestGame({
  required String id,
  required ImportedGame game,
  required GameReview review,
  required GameAnalysis analysis,
  required Side side,
  required ReviewConfig config,
}) {
  final summary = side == Side.white ? review.white : review.black;
  final opponent = side == Side.white ? game.black : game.white;
  final moments = trainingMoments(game, review, analysis, side, winProbability: config.winProbability);
  double? phase(GamePhase p) => summary.phases[p]?.accuracy;
  return GameDigest(
    id: id,
    site: game.ratingScale ?? 'pgn',
    playedMs: _playedMs(game.date),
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
    moments: [
      for (final m in moments)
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
          kind: m.kind.name,
          note: m.note,
        ),
    ],
  );
}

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

/// "2024.03.01" (PGN dates may have ?? parts) as milliseconds, UTC.
int? _playedMs(String? date) {
  final m = RegExp(r'^(\d{4})\.(\d{2})\.(\d{2})').firstMatch(date ?? '');
  if (m == null) return null;
  return DateTime.utc(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!)).millisecondsSinceEpoch;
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
