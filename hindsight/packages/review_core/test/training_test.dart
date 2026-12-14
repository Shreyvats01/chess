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

  test('moments are in game order and found moves are capped', () {
    for (final name in ['long_annotated', 'beginner_500', 'deep_blue_kasparov_1997_g6']) {
      for (final side in Side.values) {
        final moments = momentsOf(name, side);
        final plies = [for (final m in moments) m.ply];
        expect(plies, orderedEquals([...plies]..sort()));
        final found = moments.where((m) => m.kind == MomentKind.found).toList();
        expect(found.length, lessThanOrEqualTo(3));
        for (final f in found) {
          expect(f.played, f.best);
          expect(f.onlyMoveGap, greaterThanOrEqualTo(0.15));
          expect(f.punishLine, isEmpty);
        }
      }
    }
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
