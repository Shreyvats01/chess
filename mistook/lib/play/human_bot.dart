import 'dart:async';
import 'dart:math' as math;

import '../memory/memory_governor.dart';
import '../ml/mind_service.dart';
import 'bot.dart';

/// The coach brain (Maia-3) playing like a person of [rating]: it predicts
/// the moves people of that rating play here and picks one with their
/// probabilities. The rarest moves (the last 5% of the probability) are left
/// out, so a one-in-a-thousand slip does not decide a game.
class HumanBot extends Bot {
  HumanBot({
    required int rating,
    required this.mind,
    this.opponentRating,
    this.name = 'Human',
    this.ratingAt,
    this.habits,
    this.asYou = false,
    this.asRival = false,
    this.shortOfTime,
    math.Random? random,
    this.delays = true,
  }) : rating = rating.clamp(minRating, maxRating),
       _random = random ?? math.Random();

  /// The ratings the network was trained to imitate.
  static const minRating = 600;
  static const maxRating = 2600;

  @override
  final int rating;

  @override
  int get strength => strengthOf(rating);

  /// How strong it plays as people of [rating], on the scale of the Coach
  /// bot. It makes each move with the chance that one of them would, so it
  /// also makes all of their slips, one after another, and plays below them:
  /// the more so the better they are. Measured with both models
  /// (`test/play/bot_levels_test.dart`).
  static int strengthOf(int rating) => BotStrength.between(_strength, rating).round();
  static const _strength = [
    (600, 830.0),
    (1000, 1240.0),
    (1400, 1370.0),
    (1800, 1560.0),
    (2200, 1650.0),
    (2600, 1720.0),
  ];

  final MindService mind;

  /// The player's rating, which the network also takes into account; the
  /// bot's own when unknown.
  final int? opponentRating;
  final bool delays;
  final math.Random _random;
  int _turn = 0;

  @override
  final String name;

  /// The rating to play this move at, when it depends on the moment (the
  /// Shadow plays each phase at the rating you play it at).
  final int Function(BotTurn turn)? ratingAt;

  /// How often (games) each move was played here by the person imitated,
  /// blended into the network's probabilities ([blendHabits]).
  final Future<Map<String, int>> Function(BotTurn turn)? habits;

  /// Plays with the player's own style model (the Shadow), told when it is
  /// short of time.
  final bool asYou;

  /// Plays with the studied rival's style model.
  final bool asRival;
  final bool Function(BotTurn turn)? shortOfTime;

  @override
  Future<BotMove?> choose(BotTurn turn) async {
    final id = ++_turn;
    if (turn.position.legalMoves.isEmpty) return null;
    final started = Stopwatch()..start();
    final self = (ratingAt?.call(turn) ?? rating).clamp(minRating, maxRating);
    final p = await mind.predict(
      fen: turn.position.fen,
      self: self,
      opponent: opponentRating ?? self,
      asYou: asYou,
      asRival: asRival,
      lowClock: shortOfTime?.call(turn) ?? false,
      lastMoves: turn.ucis,
      priority: MemoryPriority.game,
    );
    if (id != _turn || p.moves.isEmpty) return null;
    var moves = [for (final m in p.moves) (m.uci, m.prob)];
    final counts = await habits?.call(turn);
    if (id != _turn) return null;
    if (counts != null && counts.isNotEmpty) moves = blendHabits(moves, counts);
    final uci = pickHumanMove(moves, _random.nextDouble());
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

/// A person's own moves blended into the network's: each move gets
/// (games with it + [strength] × network probability) / (games + [strength]),
/// a Dirichlet prior with the network as its mean. With four games of a move
/// it carries half the weight. Moves not in [network] (not legal) are ignored.
List<(String, double)> blendHabits(List<(String, double)> network, Map<String, int> games, {double strength = 4}) {
  final legal = {for (final (uci, _) in network) uci};
  final n = games.entries.where((e) => legal.contains(e.key)).fold<int>(0, (a, e) => a + e.value);
  if (n == 0) return network;
  final out = [for (final (uci, p) in network) (uci, ((games[uci] ?? 0) + strength * p) / (n + strength))];
  out.sort((a, b) => b.$2.compareTo(a.$2));
  return out;
}

/// The network's win and draw chances as a rough engine score, for the
/// draw-offer rules every bot shares (about −80 is "clearly worse").
int centipawnsOf(double win, double draw) {
  final e = (win + draw / 2).clamp(0.01, 0.99);
  return (400 * math.log(e / (1 - e)) / math.ln10).round();
}
