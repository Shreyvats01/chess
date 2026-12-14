import 'dart:async';
import 'dart:math' as math;

import '../ml/mind_service.dart';
import 'bot.dart';

/// The coach brain (Maia-3) playing like a person of [rating]: it predicts
/// the moves people of that rating play here and picks one with their
/// probabilities. The rarest moves (the last 5% of the probability) are left
/// out, so a one-in-a-thousand slip does not decide a game.
class HumanBot extends Bot {
  HumanBot({required int rating, required this.mind, this.opponentRating, math.Random? random, this.delays = true})
    : rating = rating.clamp(minRating, maxRating),
      _random = random ?? math.Random();

  /// The ratings the network was trained to imitate.
  static const minRating = 600;
  static const maxRating = 2600;

  @override
  final int rating;

  final MindService mind;

  /// The player's rating, which the network also takes into account; the
  /// bot's own when unknown.
  final int? opponentRating;
  final bool delays;
  final math.Random _random;
  int _turn = 0;

  @override
  String get name => 'Human';

  @override
  Future<BotMove?> choose(BotTurn turn) async {
    final id = ++_turn;
    if (turn.position.legalMoves.isEmpty) return null;
    final started = Stopwatch()..start();
    final p = await mind.predict(fen: turn.position.fen, self: rating, opponent: opponentRating ?? rating);
    if (id != _turn || p.moves.isEmpty) return null;
    final uci = pickHumanMove([for (final m in p.moves) (m.uci, m.prob)], _random.nextDouble());
    if (delays) {
      final wait = humanDelay(turn.timeLeft, _random) - started.elapsed;
      if (wait > Duration.zero) await Future<void>.delayed(wait);
      if (id != _turn) return null;
    }
    return BotMove(uci, scoreCp: centipawnsOf(p.win, p.draw));
  }

  @override
  void cancel() => _turn++;
}

/// Picks from [moves] (most likely first, probabilities summing to about 1)
/// with [r] in [0, 1): only the most likely moves that together cover
/// [nucleus] of the probability are kept, renormalised.
String pickHumanMove(List<(String, double)> moves, double r, {double nucleus = 0.95}) {
  final kept = <(String, double)>[];
  var mass = 0.0;
  for (final m in moves) {
    kept.add(m);
    mass += m.$2;
    if (mass >= nucleus) break;
  }
  var x = r * mass;
  for (final (uci, p) in kept) {
    x -= p;
    if (x < 0) return uci;
  }
  return kept.last.$1;
}

/// The network's win and draw chances as a rough engine score, for the
/// draw-offer rules every bot shares (about −80 is "clearly worse").
int centipawnsOf(double win, double draw) {
  final e = (win + draw / 2).clamp(0.01, 0.99);
  return (400 * math.log(e / (1 - e)) / math.ln10).round();
}
