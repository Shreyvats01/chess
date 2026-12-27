import 'dart:convert';

import 'package:dartchess/dartchess.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/ui/import/import_flow.dart';
import 'package:hindsight/ui/format.dart' show displayDate;
import 'package:review_core/review_core.dart';

void main() {
  group('displayDate', () {
    test('formats full and partial PGN dates', () {
      expect(displayDate('2024.03.17'), '2024-03-17');
      expect(displayDate('1997.05.??'), '1997-05');
      expect(displayDate('1997.??.??'), '1997');
      expect(displayDate('????.??.??'), isNull);
      expect(displayDate(null), isNull);
    });
  });
  group('PGN file decoding', () {
    test('decodes UTF-8 correctly', () {
      final bytes = utf8.encode('Hübner and García');

      expect(decodePgnBytes(bytes), 'Hübner and García');
    });

    test('removes UTF-8 BOM', () {
      final bytes = [0xEF, 0xBB, 0xBF, ...utf8.encode('Hübner')];

      expect(decodePgnBytes(bytes), 'Hübner');
    });

    test('falls back to Latin-1', () {
      final bytes = latin1.encode('Hübner and García');

      expect(decodePgnBytes(bytes), 'Hübner and García');
    });

    test('handles empty files', () {
      expect(decodePgnBytes([]), '');
    });
  });
  group('review side', () {
    final game = importPgn('[White "Alice"]\n[Black "Bob"]\n\n1. e4 e5 *');

    test('matches the fetched username, ignoring case', () {
      expect(sideFor(game, 'bob'), Side.black);
      expect(sideFor(game, ' ALICE '), Side.white);
    });

    test('falls back to White', () {
      expect(sideFor(game, null), Side.white);
      expect(sideFor(game, 'carol'), Side.white);
    });
  });
}
