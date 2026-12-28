import 'dart:convert';

import 'package:dartchess/dartchess.dart';
import 'package:review_core/review_core.dart';
import 'package:test/test.dart';

import 'helpers.dart';

void main() {
  final config = loadConfig();
  final reviewer = GameReviewer(config: config, book: loadBook());

  for (final name in ['deep_blue_kasparov_1997_g6', 'long_annotated', 'beginner_500']) {
    group(name, () {
      final (game, analysis) = loadAnalysedGame(name);
      final review = reviewer.review(game, analysis, const ReviewSettings());

      test('every move gets exactly one classification, and the counts add up', () {
        expect(review.moves.length, game.plies.length);
        for (final side in Side.values) {
          final own = review.moves.where((m) => m.side == side).length;
          final counts = review.side(side).counts;
          expect(counts.values.fold<int>(0, (a, b) => a + b), own);
        }
      });

      test('accuracy is within 0–100 and every move has a comment', () {
        for (final s in [review.white, review.black]) {
          expect(s.accuracy, inInclusiveRange(0, 100));
        }
        for (final m in review.moves) {
          expect(m.comment, isNotEmpty, reason: 'ply ${m.ply}');
          expect(m.headline, startsWith(m.san));
          expect(m.epLoss, greaterThanOrEqualTo(0));
          if (m.moveClass == MoveClass.book) expect(m.accuracy, 100);
        }
      });

      test('book moves form an unbroken run from move 1', () {
        final firstNonBook = review.moves.indexWhere((m) => m.moveClass != MoveClass.book);
        if (firstNonBook >= 0) {
          expect(review.moves.skip(firstNonBook).where((m) => m.moveClass == MoveClass.book), isEmpty);
        }
      });

      test('key moments: last book move first, then the biggest swings', () {
        final lastBook = review.moves.lastWhere((m) => m.moveClass == MoveClass.book).ply;
        expect(review.keyMoments.first, lastBook);
        expect(review.keyMoments.length, lessThanOrEqualTo(config.keyMoments.count + 1));
        expect(review.keyMoments, orderedEquals([...review.keyMoments]..sort()));
      });

      test('overview has 1–3 sentences', () {
        final sentences = review.overview.split(RegExp(r'(?<=[.!?])\s+(?=[A-Z])'));
        expect(sentences.length, inInclusiveRange(1, 3));
      });

      test('tap-to-cycle walks through moves of one class', () {
        for (final side in Side.values) {
          for (final cls in MoveClass.values) {
            final first = review.nextOfClass(side, cls);
            final count = review.side(side).counts[cls] ?? 0;
            if (count == 0) {
              expect(first, isNull);
              continue;
            }
            var ply = first!;
            final seen = {ply};
            for (var i = 1; i < count; i++) {
              ply = review.nextOfClass(side, cls, after: ply)!;
              seen.add(ply);
            }
            expect(seen.length, count);
            expect(review.nextOfClass(side, cls, after: ply), first);
          }
        }
      });

      test('JSON round trip', () {
        final copy = GameReview.fromJson((jsonDecode(jsonEncode(review.toJson())) as Map).cast());
        expect(jsonEncode(copy.toJson()), jsonEncode(review.toJson()));
      });
    });
  }

  test('Deep Blue – Kasparov: opening named, 7...h6 and 8...Qe7 flagged', () {
    final (game, analysis) = loadAnalysedGame('deep_blue_kasparov_1997_g6');
    final review = reviewer.review(game, analysis, const ReviewSettings());
    expect(review.opening.opening!.name, startsWith('Caro-Kann Defense'));
    expect(review.moves[13].san, 'h6');
    expect(review.moves[13].moveClass.isError, isTrue);
    expect(review.moves[15].san, 'Qe7');
    expect(review.moves[15].moveClass.isError, isTrue);
    expect(review.white.accuracy!, greaterThan(review.black.accuracy!));
    expect(review.white.gameRating!.rating, greaterThanOrEqualTo(2200));
  });

  test('a 12-move game between two 500-rated players rates at most 1200', () {
    final (game, analysis) = loadAnalysedGame('beginner_500');
    expect(game.plies.length, 24);
    final review = reviewer.review(game, analysis, const ReviewSettings());
    for (final side in Side.values) {
      final r = review.side(side).gameRating;
      expect(r, isNotNull);
      expect(r!.rating, lessThanOrEqualTo(1200), reason: side.name);
    }
  });

  test('Game Rating ignores the opponent\'s move scores', () {
    final (game, analysis) = loadAnalysedGame('long_annotated');
    final base = reviewer.review(game, analysis, const ReviewSettings());

    // Rewrite the quick-pass candidates of every position with Black to move
    // so that each alternative to the engine's top move looks far worse.
    // Black's decisions change; White's inputs do not.
    final quick = [
      for (var i = 0; i < analysis.length; i++)
        () {
          final q = analysis.quick[i];
          if (q == null || game.positions[i].turn == Side.white || q.lines.length < 2) return q;
          final lines = [
            q.lines.first,
            for (final l in q.lines.skip(1)) EngineLine(uci: l.uci, eval: const Eval.cp(900), pv: l.pv),
          ];
          return PositionEval(eval: q.eval, lines: lines, depth: q.depth);
        }(),
    ];
    final changed = reviewer.review(game, GameAnalysis(quick: quick, full: analysis.full), const ReviewSettings());
    expect(changed.black.gameRating!.mean, isNot(closeTo(base.black.gameRating!.mean, 1)));
    expect(changed.white.gameRating!.mean, base.white.gameRating!.mean);
    expect(changed.white.gameRating!.low, base.white.gameRating!.low);
  });

  test('manual ratings change the prior and the rating-aware curve', () {
    final (game, analysis) = loadAnalysedGame('long_annotated');
    final low = reviewer.review(game, analysis, const ReviewSettings(whiteRating: 800, blackRating: 800));
    final high = reviewer.review(game, analysis, const ReviewSettings(whiteRating: 2400, blackRating: 2400));
    expect(low.white.gameRating!.mean, lessThan(high.white.gameRating!.mean));
    expect(low.ratingsUsed[Side.white], 800);
  });

  test('strictness changes the counts in the expected direction', () {
    final (game, analysis) = loadAnalysedGame('long_annotated');
    int errors(GameReview r) => r.moves.where((m) => m.moveClass.isError).length;
    final lenient = reviewer.review(
      game,
      analysis,
      const ReviewSettings(classification: ClassificationOptions(strictness: 'lenient')),
    );
    final strict = reviewer.review(
      game,
      analysis,
      const ReviewSettings(classification: ClassificationOptions(strictness: 'strict')),
    );
    expect(errors(lenient), lessThanOrEqualTo(errors(strict)));
  });

  test('turning Brilliant and Great off removes them', () {
    final (game, analysis) = loadAnalysedGame('deep_blue_kasparov_1997_g6');
    final r = reviewer.review(
      game,
      analysis,
      const ReviewSettings(classification: ClassificationOptions(showBrilliantAndGreat: false)),
    );
    expect(r.moves.where((m) => m.moveClass == MoveClass.great || m.moveClass == MoveClass.brilliant), isEmpty);
  });
}
