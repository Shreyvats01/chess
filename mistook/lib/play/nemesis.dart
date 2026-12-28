import 'dart:async';
import 'dart:math' as math;

import 'package:dartchess/dartchess.dart';
import 'package:review_core/review_core.dart';

import '../memory/memory_governor.dart';
import '../ml/mind_service.dart';
import 'bot.dart';
import 'human_bot.dart';
import 'shadow.dart';

/// The coach brain at [rating], setting the traps you fall for: of the moves
/// players of its rating play here (at least [plausible] of them each), it
/// picks the one after which your slip model gives you the highest chance of
/// a slip, among those that cost it at most [maxCost] expected points by the
/// network at its strongest. Without a slip model it plays like [HumanBot].
class NemesisBot extends Bot {
  NemesisBot({
    required int rating,
    required this.mind,
    required int you,
    required this.phases,
    math.Random? random,
    this.delays = true,
  }) : rating = rating.clamp(HumanBot.minRating, HumanBot.maxRating),
       you = you.clamp(HumanBot.minRating, HumanBot.maxRating),
       _random = random ?? math.Random();

  /// Moves fewer players than this choose are never considered.
  static const plausible = 0.05;

  /// The most expected points a trap may give away.
  static const maxCost = 0.15;
  static const _candidates = 6;

  @override
  final int rating;

  @override
  int get strength => HumanBot.strengthOf(rating);

  /// Your rating (your fingerprint's), at which your replies are predicted.
  final int you;
  final MindService mind;
  final PhaseConfig phases;
  final bool delays;
  final math.Random _random;
  int _turn = 0;

  @override
  String get name => 'Nemesis';

  @override
  Future<BotMove?> choose(BotTurn turn) async {
    final id = ++_turn;
    if (turn.position.legalMoves.isEmpty) return null;
    final started = Stopwatch()..start();
    final p = await mind.predict(fen: turn.position.fen, self: rating, opponent: you, priority: MemoryPriority.game);
    if (id != _turn || p.moves.isEmpty) return null;
    final moves = [for (final m in p.moves) (m.uci, m.prob)];
    var uci = pickHumanMove(moves, _random.nextDouble());
    final candidates = <String>[];
    final afters = <Position>[];
    for (final (u, prob) in moves.take(_candidates)) {
      final m = prob >= plausible ? parseUciMove(turn.position, u) : null;
      if (m == null) continue;
      candidates.add(u);
      afters.add(turn.position.play(m));
    }
    if (candidates.length >= 2) {
      final phase = livePhase(turn, phases).name;
      final traps = await mind.traps(
        fens: [for (final a in afters) a.fen],
        phases: [for (final _ in afters) phase],
        elo: you,
      );
      if (id != _turn) return null;
      if (traps != null && traps.length == candidates.length) {
        uci = pickTrap(candidates, [for (final t in traps) (slip: t.slip, yours: t.sound)]) ?? uci;
      }
    }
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

/// Of [moves], the one leaving you the highest slip chance among those whose
/// cost to the bot (your expected score with best play after it, against
/// the lowest) is at most [NemesisBot.maxCost]; null when none qualifies.
String? pickTrap(List<String> moves, List<({double slip, double yours})> after) {
  if (moves.isEmpty || moves.length != after.length) return null;
  final soundest = after.map((a) => a.yours).reduce(math.min);
  String? best;
  var bestSlip = -1.0;
  for (var i = 0; i < moves.length; i++) {
    if (after[i].yours - soundest > NemesisBot.maxCost) continue;
    if (after[i].slip > bestSlip) {
      bestSlip = after[i].slip;
      best = moves[i];
    }
  }
  return best;
}
