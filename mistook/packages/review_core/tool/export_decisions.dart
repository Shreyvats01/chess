// Calibration helper (called by tool/calibrate.py; see the README).
//
// Reads analysed games as JSON lines on stdin, runs the app's own review on
// each, and writes one JSON line per player with everything the Python
// fitter needs: the Game Rating decisions (candidate losses δ and the
// played candidate), the phase of each decision, the phase-grade override
// flags, and the Game Rating this config produces (a parity check for the
// Python port of the model).
//
//   dart run tool/export_decisions.dart <review_config.json> <book.json> < analysed.jsonl > decisions.jsonl
//
// Input lines: {"id", "pgn", "analysis": GameAnalysis JSON, ...}; any other
// fields (e.g. "url", "source") are copied to the output.
// book.json: {"games": {epd: count}, "named": [epd, ...]} for the games'
// positions (calibrate.py extracts it from assets/book/book.sqlite).
import 'dart:convert';
import 'dart:io';

import 'package:dartchess/dartchess.dart' hide File;
import 'package:review_core/review_core.dart';

Future<void> main(List<String> args) async {
  if (args.length != 2) {
    stderr.writeln('usage: export_decisions.dart <review_config.json> <book.json> < analysed.jsonl');
    exit(64);
  }
  final config = ReviewConfig.parse(File(args[0]).readAsStringSync());
  final bookJson = jsonDecode(File(args[1]).readAsStringSync()) as Map<String, Object?>;
  final book = MemoryOpeningBook(
    games: (bookJson['games'] as Map? ?? const {}).cast<String, int>(),
    namedLinePositions: (bookJson['named'] as List? ?? const []).cast<String>().toSet(),
  );
  final reviewer = GameReviewer(config: config, book: book);
  var ok = 0, skipped = 0;
  await for (final line in stdin.transform(utf8.decoder).transform(const LineSplitter())) {
    if (line.trim().isEmpty) continue;
    final j = jsonDecode(line) as Map<String, Object?>;
    final GameReview review;
    final ImportedGame game;
    try {
      game = importPgn(j['pgn']! as String);
      review = reviewer.review(game, GameAnalysis.fromJson((j['analysis']! as Map).cast()), const ReviewSettings());
    } catch (e) {
      skipped++;
      stderr.writeln('skipping ${j['id']}: $e');
      continue;
    }
    final extra = {
      for (final e in j.entries)
        if (e.key != 'pgn' && e.key != 'analysis') e.key: e.value,
    };
    for (final side in Side.values) {
      final summary = review.side(side);
      final own = [
        for (final m in review.moves)
          if (m.side == side) m,
      ];
      stdout.writeln(
        jsonEncode({
          ...extra,
          'side': side.name,
          'rating': game.player(side).rating,
          'opponentRating': game.player(side.opposite).rating,
          'scale': game.ratingScale,
          'timeControl': game.timeControlCategory,
          'decisions': [
            for (final e in review.ratingMoves.entries)
              if (game.plies[e.key - 1].side == side)
                {
                  'ply': e.key,
                  'deltas': e.value.deltas,
                  'played': e.value.played,
                  'phase': review.moves[e.key - 1].phase.name,
                },
          ],
          'phases': {
            for (final phase in GamePhase.values)
              phase.name: {
                'present': review.split.has(phase),
                'allBook': summary.phases[phase]?.allBook ?? false,
                'blunder': own.any((m) => m.phase == phase && m.moveClass == MoveClass.blunder),
                'collapse': own.any(
                  (m) =>
                      m.phase == phase &&
                      m.moveClass == MoveClass.blunder &&
                      m.epBefore >= config.phaseGrades.collapseFrom &&
                      m.epAfter < config.phaseGrades.collapseFrom,
                ),
                'brilliant': own.any((m) => m.phase == phase && m.moveClass == MoveClass.brilliant),
                'icon': summary.phases[phase]?.icon?.name,
                'delta': summary.phases[phase]?.delta,
              },
          },
          'gameRating': summary.gameRating?.mean,
        }),
      );
    }
    ok++;
  }
  stderr.writeln('exported $ok games, skipped $skipped');
}
