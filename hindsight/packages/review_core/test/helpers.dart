import 'dart:convert';
import 'dart:io' as io;

import 'package:review_core/review_core.dart';

/// The app's config file, the single source of every threshold.
ReviewConfig loadConfig() =>
    ReviewConfig.parse(io.File('../../assets/config/review_config.json').readAsStringSync());

String fixture(String name) => io.File('test/fixtures/$name').readAsStringSync();

/// The bundled named-line opening book.
MemoryOpeningBook loadBook() =>
    MemoryOpeningBook.fromTsv(io.File('../../assets/openings/named_lines.tsv').readAsStringSync());

/// A game and its stored two-pass analysis.
(ImportedGame, GameAnalysis) loadAnalysedGame(String name) {
  final game = importPgn(fixture('$name.pgn'));
  final analysis = GameAnalysis.fromJson((jsonDecode(fixture('$name.analysis.json')) as Map).cast());
  return (game, analysis);
}
