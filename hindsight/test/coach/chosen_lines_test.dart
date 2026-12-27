// The openings to choose from. With the engine at hand, that no move they
// teach costs 0.08 expected points or more, what a review calls a mistake:
//
//   STOCKFISH_BRIDGE_LIBRARY=…/libstockfish_bridge.so STOCKFISH_NNUE=…/nn-….nnue \
//   flutter test test/coach/chosen_lines_test.dart
import 'dart:io' as io;

import 'package:dartchess/dartchess.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/coach/chosen_lines.dart';
import 'package:hindsight/engine/engine_host.dart';
import 'package:hindsight/memory/memory_governor.dart';
import 'package:hindsight/play/position_judge.dart';
import 'package:review_core/review_core.dart';

void main() {
  final systems = parseSystems(io.File('assets/openings/systems.json').readAsStringSync());
  final env = io.Platform.environment;
  final lib = env['STOCKFISH_BRIDGE_LIBRARY'], net = env['STOCKFISH_NNUE'];

  test('at least four openings for each slot, in legal lines that end with your move', () {
    for (final slot in LineSlot.values) {
      expect(systems.where((s) => s.slot == slot).length, greaterThanOrEqualTo(4));
    }
    for (final s in systems) {
      for (final line in s.lines) {
        Position p = Chess.initial;
        for (final san in line) {
          final m = p.parseSan(san);
          expect(m, isNotNull, reason: '${s.id}: $san in $line');
          expect(p.makeSan(m!).$2, san, reason: s.id);
          p = p.play(m);
        }
        expect(p.turn, s.slot.side.opposite, reason: '${s.id}: $line');
        if (s.slot != LineSlot.white) expect(line.first, s.slot.name);
      }
    }
  });

  test('a PGN with variations gives its lines; one without a start does not', () {
    expect(linesFromPgn('1. e4 e5 (1... c5 2. Nf3 (2. c3)) 2. Nf3 Nc6 *'), [
      ['e4', 'e5', 'Nf3', 'Nc6'],
      ['e4', 'c5', 'Nf3'],
      ['e4', 'c5', 'c3'],
    ]);
    expect(() => linesFromPgn('hello'), throwsFormatException);
  });

  test('transpositions meet, and each of your positions counts once', () {
    final b = LineBook(Side.white, [
      ['d4', 'd5', 'Nf3', 'Nf6', 'c4'],
      ['Nf3', 'd5', 'd4', 'Nf6', 'Bf4'],
    ]);
    final p = ['d4', 'd5', 'Nf3', 'Nf6'].fold<Position>(Chess.initial, (p, s) => p.play(p.parseSan(s)!));
    expect(b.at(p), ['c2c4', 'c1f4']);
    expect(b.yours, 4);
  });

  test(
    'the engine finds no mistake in them',
    () async {
      final host = EngineHost(
        io.Directory.systemTemp.createTempSync('lines'),
        memory: MemoryGovernor(budgetMb: 600),
        libraryPath: lib,
        networkPath: net,
      );
      final judge = EngineJudge(() => host.configured(threads: 4, hashMb: 64));
      final curve = ReviewConfig.parse(io.File('assets/config/review_config.json').readAsStringSync()).winProbability;
      final known = <String, (double, String?)>{};
      Future<(double, String?)> white(Position p) async {
        if (known[epdOf(p)] case final v?) return v;
        final e = (await judge.judge(startFen: p.fen, ucis: const [], position: p, depth: 15))!;
        return known[epdOf(p)] = (e.eval.expectedPoints(Side.white, k: curve.k, cpClamp: curve.cpClamp), e.best?.uci);
      }

      final wrong = <String>{};
      for (final s in systems) {
        for (final line in s.lines) {
          Position p = Chess.initial;
          for (final san in line) {
            final next = p.play(p.parseSan(san)!);
            if (p.turn == s.slot.side) {
              final (before, best) = await white(p);
              final loss = (before - (await white(next)).$1) * (p.turn == Side.white ? 1 : -1);
              if (loss >= 0.08) wrong.add('${s.id}: $san costs ${loss.toStringAsFixed(2)} in ${p.fen}, best $best');
            }
            p = next;
          }
        }
      }
      // ignore: avoid_print
      print('${known.length} positions');
      expect(wrong, isEmpty);
    },
    skip: lib == null || net == null ? 'needs the engine (see the top of this file)' : null,
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
