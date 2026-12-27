// What is said about wrong answers, checked on many puzzles with the real
// engine: each sentence against a much longer look, and that none gives the
// solution away. Needs the engine, the network and a puzzle file in the
// Lichess format (plain CSV, a part of it is enough):
//
//   STOCKFISH_BRIDGE_LIBRARY=…/libstockfish_bridge.so STOCKFISH_NNUE=…/nn-….nnue \
//   PUZZLE_CSV=… [PUZZLES=200] [SEED=1] flutter test test/coach/punishment_sample_test.dart
import 'dart:io';
import 'dart:math' as math;

import 'package:dartchess/dartchess.dart' hide File;
import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/coach/puzzle_controller.dart';
import 'package:hindsight/coach/refuter.dart';
import 'package:hindsight/engine/engine_host.dart';
import 'package:hindsight/engine/position_analysis.dart';
import 'package:hindsight/memory/memory_governor.dart';
import 'package:hindsight/play/position_judge.dart';
import 'package:review_core/review_core.dart';

void main() {
  final env = Platform.environment;
  final lib = env['STOCKFISH_BRIDGE_LIBRARY'], net = env['STOCKFISH_NNUE'], csv = env['PUZZLE_CSV'];
  final skip = [lib, net, csv].contains(null) ? 'needs the engine and a puzzle file (see the top of this file)' : null;
  final count = int.parse(env['PUZZLES'] ?? '200');
  final random = math.Random(int.parse(env['SEED'] ?? '1'));

  test('no wrong sentence, and no solution given away, in $count puzzles', skip: skip, timeout: Timeout.none, () async {
    final memory = MemoryGovernor(budgetMb: 1000);
    addTearDown(memory.dispose);
    final host = EngineHost(
      Directory.systemTemp.createTempSync('punish'),
      memory: memory,
      libraryPath: lib,
      networkPath: net,
    );
    final engine = await host.configured(threads: 1, hashMb: 64);
    final judge = EngineJudge(() async => engine);

    Future<PositionEval> look(Position p, {required int depth, int multiPv = 1}) async =>
        (await analysePosition(engine, p, startFen: p.fen, moves: const [], depth: depth, multiPv: multiPv)).$1!;

    final rows = File(csv!).readAsLinesSync().where((l) => l.contains(' ')).toList()..shuffle(random);
    final problems = <String>[];
    final times = <int>[];
    var done = 0, silent = 0, hidden = 0;
    for (final row in rows) {
      if (done >= count) break;
      final cells = row.split(',');
      if (parseUciMove(Chess.fromSetup(Setup.parseFen(cells[1])), cells[2].split(' ').first) == null) continue;
      final puzzle = PuzzleController(fen: cells[1], moves: cells[2].split(' '))..begin();
      final before = puzzle.position, you = before.turn;

      // A wrong move somebody could play: a capture or check, or one of the
      // engine's own next choices.
      final legal = [
        for (final e in before.legalMoves.entries)
          for (final to in e.value.squares) before.normalizeMove(NormalMove(from: e.key, to: to)) as NormalMove,
      ].where(before.isLegal).toList();
      final forcing = legal.where((m) => capturedValue(before, m) > 0 || before.play(m).isCheck).toList();
      final near = [for (final l in (await look(before, depth: 8, multiPv: 5)).lines) parseUciMove(before, l.uci)!];
      final pool = done.isEven && forcing.isNotEmpty ? forcing : near;
      final solutions = puzzle.solutions;
      final wrong = pool.where((m) => !solutions.contains(m) && !before.play(m).isCheckmate).toList();
      if (wrong.isEmpty) continue;
      final played = wrong[random.nextInt(wrong.length)];
      if (puzzle.play(played) != MoveOutcome.wrong) continue;
      done++;

      final clock = Stopwatch()..start();
      final after = before.play(played);
      final verdict = await judge.judge(
        startFen: before.fen,
        ucis: [standardUci(before, played)],
        position: after,
        depth: Refuter.searchDepth,
        movetimeMs: Refuter.searchMs,
      );
      final p = punish(before: before, played: played, after: verdict!, solutions: solutions);
      times.add(clock.elapsedMilliseconds);
      if (p == null) {
        silent++;
        continue;
      }
      if (p.reply == null) hidden++;

      final deep = await look(after, depth: 18);
      final cp = deep.eval.cpFor(you, mateCp: 10000);
      final trouble = <String>[];
      final san = before.makeSan(played).$2;
      final rest = p.text.substring(san.length);
      final solution = solutions.first;
      if (rest.contains(solution.to.name)) trouble.add('names the solution\'s square');
      if (p.reply case final r?) {
        if (r.from == solution.to || r.to == solution.to || (r.to == solution.from && played.from != solution.from)) {
          trouble.add('shows the solution');
        }
      }
      if (rest.contains('stalemate') || rest.contains('too little')) {
        if (!after.isStalemate && !after.isInsufficientMaterial) trouble.add('not a draw');
      } else if (rest.contains('still forces mate')) {
        if (deep.eval.matingSide != you) trouble.add('does not force mate');
      } else if (RegExp(r'\bmate\b').hasMatch(rest)) {
        final n = int.tryParse(RegExp(r'mate in (\d+)').firstMatch(rest)?.group(1) ?? '1')!;
        if (deep.eval.matingSide != you.opposite || deep.eval.mate!.abs() > n) trouble.add('no mate in $n');
      } else if (rest.contains('loses') || rest.contains('gives up')) {
        // Play it out: the material must stay lost.
        int balance(Position x) => materialBalance(x.board) * (you == Side.white ? 1 : -1);
        final had = balance(before);
        Future<(int, bool)> playOut(int depth) async {
          var q = after;
          if (p.reply case final r?) q = q.play(r);
          var least = 99;
          for (var i = 0; i < 8 && !q.isGameOver; i++) {
            q = q.play(parseUciMove(q, (await look(q, depth: depth)).best!.uci)!);
            if (i >= 5) least = math.min(least, had - balance(q));
          }
          return (least, q.isGameOver);
        }

        final claimed = switch (rest) {
          _ when rest.contains(' for ') => 1,
          _ when rest.contains('queen') => 7,
          _ when rest.contains('rook') => 4,
          _ when rest.contains('knight') || rest.contains('bishop') => 2,
          _ => 1,
        };
        // A quick look first, a long one before calling the sentence wrong.
        for (final depth in [11, 17]) {
          final (least, over) = await playOut(depth);
          if (over || least >= claimed || cp <= -1000) break;
          if (depth == 17) trouble.add('only $least points down when played out');
        }
      } else {
        // The words' own limits, and a pawn either way for the short look.
        const bands = {
          'keeps an advantage': (50, 20000),
          'a small edge': (-50, 250),
          'the position level': (-150, 150),
          'slightly worse': (-250, 50),
          'you worse': (-500, -50),
          'losing': (-20000, -300),
        };
        final (low, high) = bands.entries.firstWhere((b) => rest.contains(b.key)).value;
        if (cp < low || cp > high) trouble.add('it is worth $cp');
      }
      final line =
          '${before.fen} | ${sanOfUci(before, standardUci(before, solution))} | $cp | ${p.text}${p.reply == null ? ' [no reply]' : ''}';
      // ignore: avoid_print
      print('${trouble.isEmpty ? 'ok ' : 'BAD'} $line ${trouble.join(', ')}');
      if (trouble.isNotEmpty) problems.add('$line: ${trouble.join(', ')}');
    }
    times.sort();
    // ignore: avoid_print
    print(
      '$done puzzles, $silent without a sentence, $hidden without the reply, '
      'half within ${times[times.length ~/ 2]} ms, 95% within ${times[times.length * 95 ~/ 100]} ms',
    );
    expect(problems, isEmpty);
  });
}
