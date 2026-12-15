import 'package:dartchess/dartchess.dart' show Side;
import 'package:review_core/review_core.dart';

import '../data/online_games.dart';
import '../ml/mind_service.dart';
import 'bot.dart';
import 'human_bot.dart';
import 'shadow.dart';

/// Plies of each game whose moves count as the rival's openings.
const rivalOpeningPlies = 20;

/// Games fetched to study a rival; the plan's minimum for a personal model
/// from few games is 20 (Maia4All).
const rivalGames = 30;

/// What a rival's games teach: their moves (newest game first) with each
/// position's phase, and how often they chose each move in their openings.
class RivalStudy {
  RivalStudy(this.moves, this.openings, this.games);
  final List<MindGameMove> moves;
  final List<MindHabit> openings;
  final int games;
}

/// The moves [name] played in [games] (newest first), by the review's phase
/// divider. Games they did not play, or whose PGN does not read, are skipped.
RivalStudy studyRival(List<OnlineGame> games, String name, PhaseConfig phases) {
  final who = name.trim().toLowerCase();
  final moves = <MindGameMove>[];
  final counts = <String, Map<String, int>>{};
  var played = 0;
  for (final (i, g) in games.indexed) {
    final white = g.white.toLowerCase() == who;
    if (!white && g.black.toLowerCase() != who) continue;
    final ImportedGame game;
    try {
      game = importPgn(g.pgn);
    } on Object {
      continue;
    }
    played++;
    final boards = [game.plies.first.before.board, for (final p in game.plies) p.after.board];
    final d = divide(boards, phases);
    final seen = <String>{};
    for (final (k, p) in game.plies.indexed) {
      if ((p.before.turn == Side.white) != white) continue;
      final phase = d.end != null && k >= d.end!
          ? GamePhase.endgame
          : d.middle != null && k >= d.middle!
              ? GamePhase.middlegame
              : GamePhase.opening;
      moves.add(MindGameMove(game: 'g$i', fen: p.before.fen, played: p.uci, phase: phase.name));
      if (k < rivalOpeningPlies) {
        final epd = epdOf(p.before);
        if (seen.add('$epd ${p.uci}')) {
          final at = counts.putIfAbsent(epd, () => {});
          at[p.uci] = (at[p.uci] ?? 0) + 1;
        }
      }
    }
  }
  return RivalStudy(
    moves,
    [
      for (final e in counts.entries)
        for (final m in e.value.entries) MindHabit(epd: e.key, uci: m.key, games: m.value),
    ],
    played,
  );
}

/// The coach brain playing like the rival: each phase at the rating they
/// play it at, with their style model when it passed its test on their
/// newest games, and their own opening moves blended in.
HumanBot rivalBot({required MindService mind, required MindRival rival, required PhaseConfig phases, int? opponentRating}) {
  final ratings = {for (final g in rival.groups) if (g.rating != null) g.group: g.rating!};
  final overall = ratings['all'] ?? 1500;
  final habits = <String, Map<String, int>>{};
  for (final h in rival.openings) {
    habits.putIfAbsent(h.epd, () => {})[h.uci] = h.games;
  }
  return HumanBot(
    rating: overall,
    mind: mind,
    name: rival.name,
    opponentRating: opponentRating,
    asRival: true,
    ratingAt: (turn) => ratings[livePhase(turn, phases).name] ?? overall,
    habits: (BotTurn turn) async => habits[epdOf(turn.position)] ?? const {},
  );
}
