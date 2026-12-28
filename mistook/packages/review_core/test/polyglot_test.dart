import 'dart:io' as io;
import 'dart:typed_data';

import 'package:dartchess/dartchess.dart';
import 'package:review_core/review_core.dart';
import 'package:test/test.dart';

import 'helpers.dart';

void main() {
  Position pos(String fen) => Chess.fromSetup(Setup.parseFen(fen));

  test('Polyglot keys match the reference implementation', () {
    // Reference values from python-chess's chess.polyglot.zobrist_hash.
    final cases = {
      kInitialFEN: 0x463b96181691fc9c,
      'rnbqkbnr/ppp1p1pp/8/3pPp2/8/8/PPPP1PPP/RNBQKBNR w KQkq f6 0 3': 0x22a48b5a8e47ff78,
      'rnbqkbnr/p1pppppp/8/8/PpP4P/8/1P1PPPP1/RNBQKBNR b KQkq c3 0 3': 0x3c8123ea7b067637,
      'rnbq1bnr/ppp1pkpp/8/3pPp2/8/8/PPPPKPPP/RNBQ1BNR w - - 0 4': 0x00fdd303c946bdd9,
    };
    cases.forEach((fen, key) => expect(polyglotKey(pos(fen)), key, reason: fen));
  });

  final book = PolyglotBook(ByteData.sublistView(io.File('test/fixtures/tiny_book.bin').readAsBytesSync()));

  test('reads moves for a position, best weight first', () {
    final moves = book.movesFor(Chess.initial);
    expect([for (final m in moves) m.uci], ['e2e4', 'd2d4']);
    expect(moves.first.weight, 10);
    expect(book.movesFor(pos('r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1')).single.uci, 'e1g1');
    expect(book.movesFor(pos('8/8/8/8/8/8/8/K6k w - - 0 1')), isEmpty);
  });

  test('builds a per-game book: listed moves are in book', () {
    final game = importPgn('1. e4 c5 2. Nf3 *');
    final names = loadBook();
    final subset = book.subsetForGame(game, names, minGames: 50);
    expect(subset.games(epdOf(game.positions[1])), greaterThanOrEqualTo(50));
    expect(subset.games(epdOf(game.positions[2])), greaterThanOrEqualTo(50));
    expect(subset.games(epdOf(game.positions[3])), 0);
    expect(subset.opening(epdOf(game.positions[2]))!.name, 'Sicilian Defense');
    expect(subset.movesFrom(epdOf(game.positions[0])).first.san, 'e4');
  });
}
