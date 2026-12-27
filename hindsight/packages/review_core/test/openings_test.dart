import 'package:dartchess/dartchess.dart';
import 'package:review_core/review_core.dart';
import 'package:test/test.dart';

import 'helpers.dart';

void main() {
  final book = loadBook();

  String epdAfter(String pgn) => epdOf(importPgn('$pgn *').positions.last);

  test('named lines put every position along them in book', () {
    expect(book.inNamedLine(epdAfter('1. e4 c6 2. d4 d5')), isTrue);
    expect(book.opening(epdAfter('1. e4 c6'))!.name, 'Caro-Kann Defense');
    expect(book.inNamedLine(epdAfter('1. e4 c6 2. Ke2 Qa5')), isFalse);
  });

  test('transpositions resolve to the same position', () {
    // Italian via 1.Nf3: same EPD as the main move order.
    expect(epdAfter('1. Nf3 Nc6 2. e4 e5 3. Bc4'), epdAfter('1. e4 e5 2. Nf3 Nc6 3. Bc4'));
    expect(book.opening(epdAfter('1. Nf3 Nc6 2. e4 e5 3. Bc4'))!.name, startsWith('Italian Game'));
  });

  test('continuations list book moves from a position', () {
    final moves = book.movesFrom(epdOf(Chess.initial));
    expect(moves.map((m) => m.san), containsAll(['e4', 'd4', 'Nf3', 'c4']));
  });

  test('thematic allowlist recognises the Bongcloud', () {
    final lines = loadConfig().classification.thematicLines;
    final t = ThematicLines(lines);
    expect(t.matches(['e4', 'e5', 'Ke2']), isTrue);
    expect(t.matches(['e4', 'e5', 'Nf3']), isFalse);
  });

  test('JSON round trip keeps the subset', () {
    final epd = epdAfter('1. e4 c6');
    final copy = MemoryOpeningBook.fromJson(book.toJson());
    expect(copy.opening(epd)!.eco, book.opening(epd)!.eco);
  });

  test('main moves leave out the odd ones that only have a name', () {
    Position at(String sans) => sans.split(' ').fold(Chess.initial, (p, m) => p.play(p.parseSan(m)!));
    final sicilian = book.movesFrom(epdOf(at('e4 c5')));
    expect(sicilian.first.san, 'Nf3', reason: 'the main line first');
    expect(sicilian.map((m) => m.san), contains('Qg4'));
    expect(mainMoves(sicilian).map((m) => m.san), ['Nf3', 'd4', 'Nc3']);
    // Games count for more than names, when there are any.
    const played = [
      BookMove(uci: 'a2a3', san: 'a3', games: 10, lines: 50),
      BookMove(uci: 'e2e4', san: 'e4', games: 1000, lines: 1),
      BookMove(uci: 'd2d4', san: 'd4', games: 900),
    ];
    expect(mainMoves(played).map((m) => m.san), ['e4', 'd4']);
    expect(mainMoves(const []), isEmpty);
    expect(BookMove.fromJson(sicilian.first.toJson()).lines, sicilian.first.lines);
    expect(
      BookMove.fromJson(const {'uci': 'e2e4', 'san': 'e4', 'games': 3}).lines,
      0,
      reason: 'saved by an earlier version',
    );
  });
}
