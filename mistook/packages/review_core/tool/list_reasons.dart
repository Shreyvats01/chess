// Prints the comment on every error in the fixture games, to read them over:
//   dart run tool/list_reasons.dart
import 'dart:convert';
import 'dart:io' as io;

import 'package:review_core/review_core.dart';

void main() {
  final config = ReviewConfig.parse(io.File('../../assets/config/review_config.json').readAsStringSync());
  final book = MemoryOpeningBook.fromTsv(io.File('../../assets/openings/named_lines.tsv').readAsStringSync());
  for (final name in ['beginner_500', 'deep_blue_kasparov_1997_g6', 'long_annotated']) {
    final game = importPgn(io.File('test/fixtures/$name.pgn').readAsStringSync());
    final analysis = GameAnalysis.fromJson(
      (jsonDecode(io.File('test/fixtures/$name.analysis.json').readAsStringSync()) as Map).cast(),
    );
    final review = GameReviewer(config: config, book: book).review(game, analysis, const ReviewSettings());
    for (final m in review.moves.where((m) => m.moveClass.isError || m.moveClass == MoveClass.miss)) {
      io.stdout.writeln(
        '$name ${m.ply} ${m.epBefore.toStringAsFixed(2)}→${m.epAfter.toStringAsFixed(2)} ${game.plies[m.ply - 1].before.fen}\n    ${m.comment}',
      );
    }
  }
}
