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

/// An opponent: what the game asks of every bot.
abstract class Bot {
  /// "Coach bot", "Human 1500".
  String get name;

  /// The rating it is called by.
  int get rating;

  /// How strong it plays, on the scale of the Coach bot ([BotStrength]).
  int get strength => rating;

  /// The bot's move, or null when it has none (the game is over) or the
  /// turn was cancelled.
  Future<BotMove?> choose(BotTurn turn);

  /// Stops thinking about the current turn.
  void cancel();

  /// Whether it accepts a draw offered now, given its last move.
  bool acceptsDraw(BotTurn turn, BotMove? last) => last != null && (last.worse || (last.level && turn.ply >= 60));
}

/// How Stockfish is made to play at a rating.
///
/// A bot is a blend, move by move. From 1320 up, of two neighbouring Skill
/// Levels: Stockfish picks among its four best moves at depth `1 + level`,
/// and errs less the higher the level. Below that, of level 0 and careless
/// moves ([pickCareless]).
///
/// The scale starts at Stockfish's own figure for level 0, 1320, and goes up
/// and down by the results of the levels against each other, so that 100
/// points more score 64%. It is the bots' own scale: how a person of 1500
/// does against the bot of 1500 depends on where their rating is from.
/// `test/play/bot_levels_test.dart` plays the matches.
class BotStrength {
  const BotStrength({this.level = 0, this.careless = 0});

  /// The Skill Level, with fractions: 2.3 is level 3 in three moves of ten.
  final double level;

  /// The share of careless moves.
  final double careless;

  /// (rating, share of careless moves) and (rating, level), as measured.
  static const _careless = [
    (399, 0.8),
    (507, 0.7),
    (578, 0.6),
    (673, 0.5),
    (796, 0.4),
    (914, 0.3),
    (1035, 0.2),
    (1155, 0.1),
    (1320, 0.0),
  ];
  static const _levels = [
    (1320, 0.0),
    (1510, 1.0),
    (1650, 2.0),
    (1778, 3.0),
    (1900, 4.0),
    (2024, 5.0),
    (2130, 6.0),
    (2292, 7.0),
    (2436, 8.0),
    (2575, 9.0),
    (2684, 10.0),
    (2795, 11.0),
    (2863, 12.0),
  ];

  static BotStrength forRating(int rating) =>
      BotStrength(level: between(_levels, rating), careless: between(_careless, rating));

  /// The value at [x] in a [table] of points in order, on a straight line
  /// from one to the next.
  static double between(List<(int, double)> table, int x) {
    if (x <= table.first.$1) return table.first.$2;
    for (var i = 1; i < table.length; i++) {
      final (x0, y0) = table[i - 1];
      final (x1, y1) = table[i];
      if (x <= x1) return y0 + (y1 - y0) * (x - x0) / (x1 - x0);
    }
    return table.last.$2;
  }
}

/// A move of someone who is not looking: any of [lines] (every legal move,
/// judged at depth 1), the better ones more often. A move that costs three
/// pawns is played about a third as often as the best one. [r] is a random
/// number in [0, 1).
String pickCareless(List<UciLine> lines, double r) {
  // Beyond this a side is winning or losing, and by how much is all the same.
  const clamp = 1500, spread = 300.0;
  int cp(UciLine l) => switch (l.score.mate) {
    null => l.score.cp!.clamp(-clamp, clamp),
    > 0 => clamp,
    _ => -clamp,
  };
  final best = lines.map(cp).reduce(math.max);
  final weights = [for (final l in lines) math.exp((cp(l) - best) / spread)];
  var x = r * weights.fold<double>(0, (a, w) => a + w);
  for (var i = 0; i < lines.length; i++) {
    x -= weights[i];
    if (x < 0) return lines[i].pv.first;
  }
  return lines.last.pv.first;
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

/// Stockfish playing at a rating (see [BotStrength]).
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
    final careless = _random.nextDouble() < strength.careless;
    final level = strength.level.floor() + (_random.nextDouble() < strength.level % 1 ? 1 : 0);
    final e = await engine();
    if (id != _turn) return null;
    final search = e.search(
      SearchRequest(
        fen: turn.startFen,
        moves: turn.ucis,
        // Level n picks its move at depth 1 + n: more would change nothing.
        depth: careless ? 1 : 1 + level,
        multiPv: careless ? 250 : 1,
        movetimeMs: thinkBudget(turn.timeLeft, turn.increment).inMilliseconds,
        strength: careless ? null : StrengthLimit.skill(level),
      ),
    );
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
    final uci = careless && result.lines.isNotEmpty
        ? pickCareless(result.lines, _random.nextDouble())
        : result.bestMove!;
    return BotMove(uci, scoreCp: top?.cp, mate: top?.mate);
  }

  @override
  void cancel() {
    _turn++;
    _search?.stop();
    _search = null;
  }
}
