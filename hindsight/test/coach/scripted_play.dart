// A play-out to test with: the position, a scripted engine and a scripted bot.
import 'dart:io' as io;

import 'package:dartchess/dartchess.dart';
import 'package:hindsight/coach/coach_service.dart';
import 'package:hindsight/play/bot.dart';
import 'package:hindsight/play/position_judge.dart';
import 'package:review_core/review_core.dart';

final reviewConfig = ReviewConfig.parse(io.File('assets/config/review_config.json').readAsStringSync());

const startFen = 'rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1';

PlayoutView playout({PlayoutGoal goal = PlayoutGoal.win, String fen = startFen, String played = 'g2g4'}) => PlayoutView(
  id: 'playout:g:41',
  goal: goal,
  fen: fen,
  ply: 41,
  played: played,
  game: 'g',
  opponent: 'Rival',
  atMs: 0,
  keep: goal == PlayoutGoal.win ? 0.8 : 0.25,
  moves: 12,
  slip: 0.15,
  skill: 'conversion',
  skillName: 'Converting a win',
  attempts: 0,
  passed: false,
  due: false,
);

/// Gives every position the score the script has for its moves, or the last
/// one above it. Scores are White's.
class ScriptedJudge implements PositionJudge {
  ScriptedJudge(this.cp, [this.after = const {}]);
  final int cp;
  final Map<String, int> after;

  @override
  Future<PositionEval?> judge({
    required String startFen,
    required List<String> ucis,
    required Position position,
    required int depth,
    int multiPv = 1,
    int? movetimeMs,
  }) async {
    var score = cp;
    for (var n = 0; n <= ucis.length; n++) {
      score = after[ucis.take(n).join(' ')] ?? score;
    }
    final MapEntry(key: from, value: to) = position.legalMoves.entries.firstWhere((e) => e.value.isNotEmpty);
    final best = '${from.name}${to.first!.name}';
    return PositionEval(
      eval: Eval.cp(score),
      lines: [EngineLine(uci: best, eval: Eval.cp(score))],
    );
  }

  @override
  void cancel() {}
}

/// Pushes its pawns, one after the other.
class PawnBot extends Bot {
  @override
  String get name => 'Coach bot';
  @override
  int get rating => 1200;
  @override
  Future<BotMove?> choose(BotTurn turn) async {
    final n = turn.position.fullmoves - 1;
    final file = 'abcdefgh'[n % 8];
    return BotMove(n < 8 ? '${file}7${file}6' : '${file}6${file}5');
  }

  @override
  void cancel() {}
}

/// The player's twelve moves.
final pushes = [
  for (var n = 0; n < 12; n++) '${'abcdefgh'[n % 8]}${n < 8 ? 2 : 3}${'abcdefgh'[n % 8]}${n < 8 ? 3 : 4}',
];
