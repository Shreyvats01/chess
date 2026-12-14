import 'package:dartchess/dartchess.dart';
import 'package:review_core/review_core.dart';

import '../coach/repertoire.dart';
import '../ml/mind_service.dart';
import 'bot.dart';
import 'human_bot.dart';
import 'time_control.dart';

/// Your Shadow: the coach brain playing like you. Each phase is played at
/// the rating your fingerprint gives it (overall where a phase has too few
/// moves), short of time at your short-of-time rating, and your own moves
/// from your games are blended in wherever you have played the position.
HumanBot shadowBot({
  required MindService mind,
  required MindFingerprint fingerprint,
  required PhaseConfig phases,
  required TimeControl control,
  required Future<Repertoire> Function() repertoire,
  int? opponentRating,
}) {
  final ratings = {for (final g in fingerprint.groups) if (g.rating != null) g.group: g.rating!};
  final overall = ratings['all'] ?? 1500;
  Repertoire? loaded;
  return HumanBot(
    rating: overall,
    mind: mind,
    name: 'Your shadow',
    opponentRating: opponentRating,
    ratingAt: (turn) {
      final base = control.base;
      final left = turn.timeLeft;
      if (base != null && left != null && left < _lowClock(base)) {
        final r = ratings['low_clock'];
        if (r != null) return r;
      }
      return ratings[livePhase(turn, phases).name] ?? overall;
    },
    habits: (turn) async {
      loaded ??= await repertoire();
      return {for (final m in loaded!.mine(turn.position)) m.uci: m.games};
    },
  );
}

/// The coach's short-of-time line (`coach::facts::low_clock`): a tenth of the
/// base time or 30 seconds, whichever is more.
Duration _lowClock(Duration base) {
  final tenth = base ~/ 10;
  return tenth > const Duration(seconds: 30) ? tenth : const Duration(seconds: 30);
}

/// The phase of the game so far, by the review's own divider.
GamePhase livePhase(BotTurn turn, PhaseConfig phases) {
  Position pos = Chess.fromSetup(Setup.parseFen(turn.startFen));
  final boards = [pos.board];
  for (final uci in turn.ucis) {
    final move = Move.parse(uci);
    if (move == null || !pos.isLegal(move)) break;
    pos = pos.play(move);
    boards.add(pos.board);
  }
  final d = divide(boards, phases);
  final at = boards.length - 1;
  if (d.end != null && at >= d.end!) return GamePhase.endgame;
  if (d.middle != null && at >= d.middle!) return GamePhase.middlegame;
  return GamePhase.opening;
}
