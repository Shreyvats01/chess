import 'dart:async';
import 'dart:math' as math;

import 'package:dartchess/dartchess.dart';
import 'package:stockfish_bridge/stockfish_bridge.dart';

/// What a bot sees when it is its turn.
class BotTurn {
  const BotTurn({
    required this.startFen,
    required this.ucis,
    required this.position,
    this.timeLeft,
    this.increment = Duration.zero,
  });

  /// The game so far: start position and moves, so repetitions are known.
  final String startFen;
  final List<String> ucis;
  final Position position;

  /// The bot's clock, or null in a game without one.
  final Duration? timeLeft;
  final Duration increment;

  int get ply => ucis.length;
}

/// A bot's move, with what it thinks of the position (its own point of
/// view, in centipawns or moves to mate) when it knows.
class BotMove {
  const BotMove(this.uci, {this.scoreCp, this.mate});

  final String uci;
  final int? scoreCp;
  final int? mate;

  /// Whether the bot thinks it is clearly worse, for draw offers.
  bool get worse => (mate != null && mate! < 0) || (scoreCp != null && scoreCp! <= -80);

  /// Whether the bot thinks the position is about level.
  bool get level => mate == null && scoreCp != null && scoreCp!.abs() <= 30;
}

/// An opponent. Phase 5 adds bots that play like people; this interface
/// is what the game asks of all of them.
abstract class Bot {
  /// "Coach bot", "Human 1500".
  String get name;

  /// Roughly how strong it plays.
  int get rating;

  /// The bot's move, or null when it has none (the game is over) or the
  /// turn was cancelled.
  Future<BotMove?> choose(BotTurn turn);

  /// Stops thinking about the current turn.
  void cancel();

  /// Whether it accepts a draw offered now, given its last move.
  bool acceptsDraw(BotTurn turn, BotMove? last) => last != null && (last.worse || (last.level && turn.ply >= 60));
}

/// How Stockfish is limited to play near a rating.
class BotStrength {
  const BotStrength(this.limit, {this.depth});

  final StrengthLimit limit;

  /// A depth cap for the weakest levels, where Skill Level alone is still
  /// too strong.
  final int? depth;

  /// From 1320 up, Stockfish's own Elo limit. Below it, Skill Level with a
  /// small depth: these levels are approximate and set by feel.
  static BotStrength forRating(int rating) {
    if (rating >= StrengthLimit.minElo) return BotStrength(StrengthLimit.elo(rating));
    if (rating <= 500) return const BotStrength(StrengthLimit.skill(0), depth: 1);
    if (rating <= 700) return const BotStrength(StrengthLimit.skill(1), depth: 2);
    if (rating <= 900) return const BotStrength(StrengthLimit.skill(3), depth: 3);
    if (rating <= 1100) return const BotStrength(StrengthLimit.skill(5), depth: 5);
    return const BotStrength(StrengthLimit.skill(8), depth: 8);
  }
}

/// How long a bot may think: a share of its clock plus most of the
/// increment, between 0.1 and 3 seconds; one second without a clock.
Duration thinkBudget(Duration? left, Duration increment) {
  if (left == null) return const Duration(seconds: 1);
  final ms = left.inMilliseconds / 40 + increment.inMilliseconds * 0.8;
  return Duration(milliseconds: ms.clamp(100, 3000).round());
}

/// A pause before a bot moves, so its replies do not land instantly: a
/// random 0.4 to 1.4 seconds, less when its clock is short.
Duration humanDelay(Duration? left, math.Random random) {
  final wanted = 400 + random.nextInt(1000);
  final cap = left == null ? wanted : left.inMilliseconds ~/ 30;
  return Duration(milliseconds: math.min(wanted, cap));
}

/// Stockfish playing near a rating.
class StockfishBot extends Bot {
  StockfishBot({required this.rating, required this.engine, math.Random? random, this.delays = true})
    : _random = random ?? math.Random();

  @override
  final int rating;

  /// The engine, started (and configured) on first use.
  final Future<StockfishEngine> Function() engine;

  /// Whether to pause before moving (off in tests).
  final bool delays;
  final math.Random _random;
  EngineSearch? _search;
  int _turn = 0;

  @override
  String get name => 'Coach bot';

  @override
  Future<BotMove?> choose(BotTurn turn) async {
    final id = ++_turn;
    if (turn.position.legalMoves.isEmpty) return null;
    final started = Stopwatch()..start();
    final strength = BotStrength.forRating(rating);
    final e = await engine();
    if (id != _turn) return null;
    final search = e.search(SearchRequest(
      fen: turn.startFen,
      moves: turn.ucis,
      depth: strength.depth,
      movetimeMs: thinkBudget(turn.timeLeft, turn.increment).inMilliseconds,
      strength: strength.limit,
    ));
    _search = search;
    final result = await search.result;
    if (identical(_search, search)) _search = null;
    if (id != _turn || result.bestMove == null) return null;
    if (delays) {
      final wait = humanDelay(turn.timeLeft, _random) - started.elapsed;
      if (wait > Duration.zero) await Future<void>.delayed(wait);
      if (id != _turn) return null;
    }
    final top = result.lines.isEmpty ? null : result.lines.first.score;
    return BotMove(result.bestMove!, scoreCp: top?.cp, mate: top?.mate);
  }

  @override
  void cancel() {
    _turn++;
    _search?.stop();
    _search = null;
  }
}
