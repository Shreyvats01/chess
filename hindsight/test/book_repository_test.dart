import 'dart:io';

import 'package:dartchess/dartchess.dart' show Side;
import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/coach/opening_advice.dart' show positionAfter;
import 'package:hindsight/data/book_repository.dart';
import 'package:review_core/review_core.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// The bundled book, as the app opens it.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late BookRepository books;
  late Directory dir;
  String at(String sans) => epdOf(positionAfter(sans.split(' ')));

  setUpAll(() async {
    sqfliteFfiInit();
    dir = Directory.systemTemp.createTempSync('book');
    books = await BookRepository.open(databaseFactoryFfi, dir);
  });
  tearDownAll(() => dir.deleteSync(recursive: true));

  test('moves come with the main ones first', () async {
    final moves = await books.movesFrom(at('e4 c5'));
    expect(moves.first.san, 'Nf3');
    expect(moves.map((m) => m.san), contains('Qg4'));
    expect(mainMoves(moves).map((m) => m.san), ['Nf3', 'd4', 'Nc3']);
    expect(mainMoves(await books.movesFrom(at('e4 c5 a4 a5 h4'))), isEmpty);
  });

  test('names at positions, and the shortest line to an opening', () async {
    final names = await books.namesAt([at('e4 c5'), at('e4 c5 Nf3 d6'), at('a3 a6 h3 h6')]);
    expect(names, hasLength(2));
    expect(names[at('e4 c5 Nf3 d6')]!.name, startsWith('Sicilian Defense: '));
    expect(names[at('e4 c5')]!.name, 'Sicilian Defense');
    expect(await books.lineTo('Sicilian Defense'), ['e4', 'c5']);
    expect(await books.lineTo('Italian Game'), [
      'e4',
      'e5',
      'Nf3',
      'Nc6',
      'Bc4',
    ], reason: 'its own name before a variation');
    expect(await books.lineTo('Sicilian'), isNull);
    expect(await books.lineTo("King's Pawn Game"), ['e4']);
  });

  test('results by rating', () async {
    expect([800.0, 1200.0, 1599.9, 2400.0].map(resultBand), [0, 1200, 1200, 2000]);
    expect(resultBands.map(resultBandLabel), ['under 1200', '1200 to 1600', '1600 to 2000', 'over 2000']);
    const r = PositionResults(games: 200, white: 90, draws: 20);
    expect(r.score(Side.white), 0.5);
    expect(r.score(Side.black), 0.5);
    for (final band in resultBands) {
      final found = await books.resultsAt([at('e4'), at('e4 c5'), at('a3 a6 h3 h6 a4')], band);
      expect(found.keys, unorderedEquals([at('e4'), at('e4 c5')]), reason: 'in band $band');
      for (final x in found.values) {
        expect(x.games, greaterThanOrEqualTo(400));
        expect(x.score(Side.white), inInclusiveRange(0.45, 0.6));
      }
    }
  });
}
