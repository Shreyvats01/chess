// The strategy lessons: that they can be played, and, with the engine at
// hand, that their answers are right: every accepted move within 0.05
// expected points of the best, every move called wrong at least 0.10 worse.
//
//   STOCKFISH_BRIDGE_LIBRARY=…/libstockfish_bridge.so STOCKFISH_NNUE=…/nn-….nnue \
//   flutter test test/coach/strategy_test.dart
import 'dart:io' as io;

import 'package:dartchess/dartchess.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/coach/strategy.dart';
import 'package:hindsight/engine/engine_host.dart';
import 'package:hindsight/memory/memory_governor.dart';
import 'package:hindsight/play/position_judge.dart';
import 'package:review_core/review_core.dart';

void main() {
  final lessons = parseStrategy(io.File('assets/lessons/strategy.json').readAsStringSync());
  final env = io.Platform.environment;
  final lib = env['STOCKFISH_BRIDGE_LIBRARY'], net = env['STOCKFISH_NNUE'];

  test('twelve lessons, each to be shown and answered', () {
    expect(lessons, hasLength(12));
    expect({for (final l in lessons) l.id}, hasLength(12));
    for (final l in lessons) {
      expect(l.steps.where((s) => s.asks).length, greaterThanOrEqualTo(2), reason: l.id);
      for (final s in l.steps) {
        final p = Chess.fromSetup(Setup.parseFen(s.fen));
        for (final m in [...s.accepted, ...s.wrong.keys]) {
          expect(parseUciMove(p, m), isNotNull, reason: '${l.id}: $m in ${s.fen}');
        }
        for (final a in s.arrows) {
          expect(p.board.pieceAt(Square.fromName(a.substring(0, 2))), isNotNull, reason: '${l.id}: $a');
        }
        if (s.choices.isNotEmpty) expect(s.answer, inInclusiveRange(0, s.choices.length - 1));
      }
    }
  });

  test(
    'the engine agrees with every answer',
    () async {
      final host = EngineHost(
        io.Directory.systemTemp.createTempSync('strategy'),
        memory: MemoryGovernor(budgetMb: 600),
        libraryPath: lib,
        networkPath: net,
      );
      final judge = EngineJudge(() => host.configured(threads: 4, hashMb: 64));
      final curve = ReviewConfig.parse(io.File('assets/config/review_config.json').readAsStringSync()).winProbability;
      final wrong = <String>[];
      for (final l in lessons) {
        for (final s in l.steps.where((s) => s.accepted.isNotEmpty)) {
          final p = Chess.fromSetup(Setup.parseFen(s.fen));
          Future<double> after(Position at) async => (await judge.judge(
            startFen: at.fen,
            ucis: const [],
            position: at,
            depth: 18,
          ))!.eval.expectedPoints(p.turn, k: curve.k, cpClamp: curve.cpClamp);
          final e = (await judge.judge(startFen: s.fen, ucis: const [], position: p, depth: 18))!;
          final best = e.eval.expectedPoints(p.turn, k: curve.k, cpClamp: curve.cpClamp);
          for (final m in s.accepted) {
            final v = await after(p.play(parseUciMove(p, m)!));
            if (best - v > 0.05) wrong.add('${l.id}: $m keeps $v of $best; best is ${e.best?.uci}');
          }
          for (final m in s.wrong.keys) {
            final v = await after(p.play(parseUciMove(p, m)!));
            if (best - v < 0.10) wrong.add('${l.id}: $m is called wrong, but keeps $v of $best');
          }
        }
      }
      expect(wrong, isEmpty);
    },
    skip: lib == null || net == null ? 'needs the engine (see the top of this file)' : null,
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
