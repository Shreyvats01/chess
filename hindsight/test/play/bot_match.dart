// Bots playing each other, to see how strong they are. Used by
// bot_levels_test.dart.
import 'dart:math' as math;

import 'package:dartchess/dartchess.dart';
import 'package:hindsight/play/bot.dart';
import 'package:hindsight/play/game_record.dart';

/// Wins, draws and losses of the first of two bots.
class MatchScore {
  int wins = 0, draws = 0, losses = 0;

  int get games => wins + draws + losses;
  double get score => (wins + draws / 2) / games;

  /// Half of the 95% range of [score].
  double get margin {
    final s = score;
    final v = (wins * math.pow(1 - s, 2) + draws * math.pow(0.5 - s, 2) + losses * s * s) / games;
    return 1.96 * math.sqrt(v / games);
  }

  /// How much stronger the first is, from its score. A clean sweep counts
  /// as half a point short of one.
  double get elo => eloOf(score.clamp(0.5 / games, 1 - 0.5 / games));

  static double eloOf(double score) => 400 * math.log(score / (1 - score)) / math.ln10;

  @override
  String toString() {
    final low = eloOf((score - margin).clamp(0.002, 0.998)), high = eloOf((score + margin).clamp(0.002, 0.998));
    return '+$wins =$draws -$losses, ${(score * 100).toStringAsFixed(1)}% '
        '(${elo.round()} Elo, ${low.round()} to ${high.round()})';
  }
}

/// One game from the start position. A game of 200 moves is a draw.
Future<double> playGame(Bot white, Bot black) async {
  final game = GameRecord(Chess.initial);
  while (game.length < 400) {
    final over = game.automaticOutcome();
    if (over != null) return over.scoreFor(Side.white);
    final bot = game.turn == Side.white ? white : black;
    final move = await bot.choose(BotTurn(startFen: game.start.fen, ucis: game.ucis, position: game.position));
    game.playUci(move!.uci);
  }
  return 0.5;
}

/// [games] between [a] and [b], who take turns with the white pieces.
///
/// [beforeGame] is where the engine they share forgets the last game.
Future<MatchScore> playMatch(Bot a, Bot b, int games, {Future<void> Function()? beforeGame}) async {
  final out = MatchScore();
  for (var i = 0; i < games; i++) {
    await beforeGame?.call();
    final score = i.isEven ? await playGame(a, b) : 1 - await playGame(b, a);
    if (score == 1) {
      out.wins++;
    } else if (score == 0) {
      out.losses++;
    } else {
      out.draws++;
    }
  }
  return out;
}
