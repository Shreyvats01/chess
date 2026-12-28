import 'package:dartchess/dartchess.dart';
import 'package:review_core/review_core.dart';
import 'package:test/test.dart';

import 'helpers.dart';

void main() {
  final config = loadConfig();
  final reviewer = GameReviewer(config: config, book: loadBook());

  List<TrainingMoment> momentsOf(String name, Side side) {
    final (game, analysis) = loadAnalysedGame(name);
    final review = reviewer.review(game, analysis, const ReviewSettings());
    return trainingMoments(game, review, analysis, side, winProbability: config.winProbability);
  }

  test('Deep Blue – Kasparov: Black\'s errors become mistakes with lines', () {
    final (game, analysis) = loadAnalysedGame('deep_blue_kasparov_1997_g6');
    final review = reviewer.review(game, analysis, const ReviewSettings());
    final moments = trainingMoments(game, review, analysis, Side.black, winProbability: config.winProbability);
    final mistakes = moments.where((m) => m.kind == MomentKind.mistake).toList();
    expect(mistakes, isNotEmpty);
    // 7...h6 (ply 14) is the game's famous error.
    final h6 = mistakes.firstWhere((m) => m.ply == 14);
    expect(h6.played, 'h7h6');
    expect(h6.best, isNot('h7h6'));
    expect(h6.bestLine.first, h6.best);
    expect(h6.punishLine, isNotEmpty);
    expect(h6.prevMove, game.plies[12].uci);
    expect(h6.prevFen, game.plies[12].before.fen);
    expect(h6.fen, game.plies[13].before.fen);
    expect(h6.epLoss, greaterThanOrEqualTo(0.08));
    expect(h6.note, isNotEmpty);
    for (final m in moments) {
      expect(game.plies[m.ply - 1].side, Side.black);
      expect(m.moveClass, isNot(MoveClass.book));
      expect(m.accepted, isNot(contains(m.best)));
    }
  });

  test('every critical find is a moment, and the hardest three are credited', () {
    var extras = 0;
    for (final name in ['long_annotated', 'beginner_500', 'deep_blue_kasparov_1997_g6']) {
      for (final side in Side.values) {
        final moments = momentsOf(name, side);
        final plies = [for (final m in moments) m.ply];
        expect(plies, orderedEquals([...plies]..sort()));
        final found = moments.where((m) => m.kind == MomentKind.found).toList();
        final credited = found.where((m) => !m.extra).toList();
        final extra = found.where((m) => m.extra).toList();
        extras += extra.length;
        expect(credited.length, lessThanOrEqualTo(3));
        if (extra.isNotEmpty) {
          expect(credited, hasLength(3));
          final easiest = credited.map((m) => m.onlyMoveGap).reduce((a, b) => a < b ? a : b);
          expect(extra.every((m) => m.onlyMoveGap <= easiest), isTrue);
        }
        expect(moments.where((m) => m.kind == MomentKind.mistake && m.extra), isEmpty);
        for (final f in found) {
          expect(f.played, f.best);
          expect(f.onlyMoveGap, greaterThanOrEqualTo(0.15));
          expect(f.punishLine, isEmpty);
        }
      }
    }
    expect(extras, greaterThan(0), reason: 'a fixture must have more than three');
  });

  test('motifs survive the JSON round trip', () {
    final (game, analysis) = loadAnalysedGame('beginner_500');
    final review = reviewer.review(game, analysis, const ReviewSettings());
    expect(review.moves.any((m) => m.motif != null), isTrue);
    for (final m in review.moves) {
      expect(MoveReview.fromJson(m.toJson()).motif, m.motif);
    }
  });
}
