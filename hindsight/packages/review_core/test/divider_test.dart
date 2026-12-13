import 'dart:convert';
import 'dart:io' as io;

import 'package:dartchess/dartchess.dart';
import 'package:review_core/review_core.dart';
import 'package:test/test.dart';

import 'helpers.dart';

void main() {
  final config = loadConfig();

  Board board(String fen) => Setup.parseFen(fen).board;

  test('start position: 14 majors and minors, no mixedness, full back ranks', () {
    final b = Board.standard;
    expect(majorsAndMinors(b), 14);
    expect(backrankSparse(b), isFalse);
    expect(mixedness(b), 0);
    // Cross-checked against an independent Python port of Divider.scala.
    expect(mixedness(board('r1bq1rk1/pp2bppp/2n1pn2/2pp4/3P4/2PBPN2/PP1N1PPP/R1BQ1RK1 w - - 0 9')), 93);
  });

  test('mixedness score table matches Lichess', () {
    expect(mixednessScore(0, 0, 0), 0);
    expect(mixednessScore(3, 1, 1), 6);
    expect(mixednessScore(6, 2, 2), 7);
    expect(mixednessScore(5, 4, 0), 7);
    expect(mixednessScore(1, 4, 0), 0);
    expect(mixednessScore(2, 0, 4), 8);
    expect(mixednessScore(7, 0, 4), 0);
  });

  test('back rank sparse when fewer than 4 pieces remain on it', () {
    expect(backrankSparse(board('4k3/pppppppp/8/8/8/8/PPPPPPPP/R3K2R w KQ - 0 1')), isTrue);
    expect(backrankSparse(board('r3k2r/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1')), isTrue);
    expect(backrankSparse(board('rn2k2r/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1')), isFalse);
  });

  test('a short game never leaves the opening', () {
    final game = importPgn('1. e4 e5 2. Nf3 Nc6 *');
    final d = divide([for (final p in game.positions) p.board], config.phases);
    expect(d.middle, isNull);
    expect(d.end, isNull);
    final split = PhaseSplit.extend(d, firstNonBookPly: null);
    expect(split.has(GamePhase.middlegame), isFalse);
    expect(split.has(GamePhase.endgame), isFalse);
    expect(split.phaseOf(3), GamePhase.opening);
  });

  test('Deep Blue – Kasparov 1997 game 6 reaches the middlegame, not the endgame', () {
    final game = importPgn(fixture('deep_blue_kasparov_1997_g6.pgn'));
    final d = divide([for (final p in game.positions) p.board], config.phases);
    expect(d.middle, isNotNull);
    expect(d.end, isNull);
    expect(d.plies, game.plies.length + 1);
  });

  test('extension: opening runs to the end of theory, capped at the endgame', () {
    const d = Division(middle: 20, end: 40, plies: 81);
    expect(PhaseSplit.extend(d, firstNonBookPly: 12).middle, 20);
    expect(PhaseSplit.extend(d, firstNonBookPly: 26).middle, 26);
    final capped = PhaseSplit.extend(d, firstNonBookPly: 50);
    expect(capped.middle, 40);
    expect(capped.has(GamePhase.middlegame), isFalse);
    expect(capped.phaseOf(39), GamePhase.opening);
    expect(capped.phaseOf(40), GamePhase.endgame);
    // Middlegame without an endgame, and an endgame straight from the opening.
    expect(PhaseSplit.extend(const Division(middle: 30, plies: 61), firstNonBookPly: 10).phaseOf(60), GamePhase.middlegame);
    final noMiddle = PhaseSplit.extend(const Division(end: 30, plies: 61), firstNonBookPly: 10);
    expect(noMiddle.has(GamePhase.middlegame), isFalse);
    expect(noMiddle.phaseOf(29), GamePhase.opening);
    expect(noMiddle.phaseOf(30), GamePhase.endgame);
  });

  test('the long annotated game passes through all three phases', () {
    final game = importPgn(fixture('long_annotated.pgn'));
    final d = divide([for (final p in game.positions) p.board], config.phases);
    expect(d.middle, isNotNull);
    expect(d.end, isNotNull);
    expect(d.middle!, lessThan(d.end!));
  });

  // Acceptance: matches Lichess's `division` on 50 games. The fixture is
  // produced by tool/fetch_lichess_divisions.py (needs network access to
  // lichess.org); the test is skipped when it is absent.
  final lichessFixture = io.File('test/fixtures/lichess_divisions.jsonl');
  test(
    'matches Lichess division on the recorded games',
    () {
      final lines = lichessFixture.readAsLinesSync().where((l) => l.trim().isNotEmpty).toList();
      expect(lines.length, greaterThanOrEqualTo(50));
      for (final line in lines) {
        final j = (jsonDecode(line) as Map).cast<String, Object?>();
        final game = importPgn(j['pgn']! as String);
        final d = divide([for (final p in game.positions) p.board], config.phases);
        final division = (j['division'] as Map?)?.cast<String, Object?>() ?? const {};
        expect(d.middle, division['middle'], reason: '${j['id']} middle');
        expect(d.end, division['end'], reason: '${j['id']} end');
      }
    },
    skip: lichessFixture.existsSync() ? false : 'run tool/fetch_lichess_divisions.py to record the fixture',
  );
}
