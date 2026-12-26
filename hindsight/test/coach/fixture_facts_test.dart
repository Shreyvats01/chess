// The moves of the fixture games as the coach keeps them, for both sides.
// `rust/coach_core/tests/playouts.rs` reads the same file and looks for the
// positions worth playing out in it. After a change to the review, write it
// anew with `UPDATE_FACTS=1 flutter test test/coach/fixture_facts_test.dart`
// and look at what changed.
import 'dart:convert';
import 'dart:io' as io;

import 'package:dartchess/dartchess.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/coach/game_digest.dart';
import 'package:review_core/review_core.dart';

const _file = 'rust/coach_core/tests/fixtures/game_facts.json';

void main() {
  test('the stored facts are those of the reviews', () {
    String fixture(String name) => io.File('packages/review_core/test/fixtures/$name').readAsStringSync();
    final config = ReviewConfig.parse(io.File('assets/config/review_config.json').readAsStringSync());
    final book = MemoryOpeningBook.fromTsv(io.File('assets/openings/named_lines.tsv').readAsStringSync());
    double short(double v) => double.parse(v.toStringAsFixed(3));
    final games = [
      for (final name in ['beginner_500', 'deep_blue_kasparov_1997_g6', 'long_annotated'])
        for (final side in Side.values)
          () {
            final game = importPgn(fixture('$name.pgn'));
            final analysis = GameAnalysis.fromJson((jsonDecode(fixture('$name.analysis.json')) as Map).cast());
            final review = GameReviewer(config: config, book: book).review(game, analysis, const ReviewSettings());
            return {
              'game': name,
              'side': side.name,
              'moves': [
                for (final m in moveFactsOf(game: game, review: review, side: side))
                  {
                    'ply': m.ply,
                    'fen': m.fen,
                    'played': m.played,
                    'best': m.best,
                    'ep_before': short(m.epBefore),
                    'ep_loss': short(m.epLoss),
                    'class': m.class_,
                    'phase': m.phase,
                    'clock_ms': null,
                  },
              ],
            };
          }(),
    ];
    final now = '${const JsonEncoder.withIndent(' ').convert(games)}\n';
    if (io.Platform.environment['UPDATE_FACTS'] == '1') {
      io.File(_file)
        ..createSync(recursive: true)
        ..writeAsStringSync(now);
    }
    expect(jsonDecode(io.File(_file).readAsStringSync()), jsonDecode(now));
  });
}
