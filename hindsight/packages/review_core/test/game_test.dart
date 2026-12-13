import 'package:dartchess/dartchess.dart';
import 'package:review_core/review_core.dart';
import 'package:test/test.dart';

import 'helpers.dart';

void main() {
  test('imports a 60+ move PGN with comments, variations, NAGs and clocks', () {
    final game = importPgn(fixture('long_annotated.pgn'));
    expect(game.plies.length, greaterThanOrEqualTo(120));
    // Variations are ignored: the main line starts 3.d4, not the 3.d3 side line.
    expect(game.plies[4].san, 'd4');
    expect(game.plies.every((p) => p.clock != null), isTrue);
    expect(game.plies.first.clock, const Duration(minutes: 9, seconds: 52));
    expect(game.white.name, 'Tester A');
    expect(game.white.rating, 1650);
    expect(game.black.rating, 1720);
    expect(game.timeControlCategory, 'rapid');
    expect(game.timeControlLabel, '10+5');
    expect(game.positions.length, game.plies.length + 1);
  });

  test('reports the line and move of an illegal move', () {
    const pgn = '[Event "x"]\n[White "A"]\n[Black "B"]\n\n1. e4 e5 2. Nf3 Nc6\n3. Bb5 a6 4. Bxe8 Nf6 *\n';
    expect(
      () => importPgn(pgn),
      throwsA(isA<PgnImportException>()
          .having((e) => e.line, 'line', 6)
          .having((e) => e.moveText, 'move', '4.Bxe8')),
    );
  });

  test('reads SetUp/FEN starts', () {
    final game = importPgn('[SetUp "1"]\n[FEN "4k3/8/8/8/8/8/4P3/4K3 w - - 0 1"]\n\n1. e4 Kd7 *');
    expect(game.isStandardStart, isFalse);
    expect(game.plies.length, 2);
  });

  test('castling uses standard UCI for the engine', () {
    final game = importPgn('1. e4 e5 2. Nf3 Nc6 3. Bc4 Bc5 4. O-O Nf6 *');
    expect(game.plies[6].uci, 'e1g1');
    expect(game.plies[6].san, 'O-O');
  });

  test('lists games in a multi-game file', () {
    final games = listPgnGames('${fixture('deep_blue_kasparov_1997_g6.pgn')}\n\n${fixture('long_annotated.pgn')}');
    expect(games.length, 2);
    expect(games[0].white, 'Deep Blue (Computer)');
    expect(games[1].black, 'Tester B');
    expect(importPgn(games[1].pgn).plies.length, greaterThan(100));
  });

  test('EPD drops an en passant square that cannot be used', () {
    final p = Chess.initial.play(NormalMove.fromUci('e2e4'));
    expect(epdOf(p), 'rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR b KQkq -');
  });

  test('numbered SAN lines', () {
    final p = Chess.initial.play(NormalMove.fromUci('e2e4'));
    expect(numberedLine(p, ['e5', 'Nf3', 'Nc6']), '1...e5 2.Nf3 Nc6');
    expect(numberedLine(Chess.initial, ['e4', 'e5']), '1.e4 e5');
  });

  test('screen-reader labels', () {
    final game = importPgn('1. Nf3 d5 2. g3 Bg4 3. Bg2 Bxf3 4. O-O *');
    expect(spokenMove(game.plies[0], MoveClass.blunder), 'Knight to f3, blunder');
    expect(spokenMove(game.plies[5], null), 'Bishop takes f3');
    expect(spokenMove(game.plies[6], MoveClass.best), 'Castles kingside, best');
  });
}
