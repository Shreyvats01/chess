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
}
