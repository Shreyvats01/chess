import 'package:dartchess/dartchess.dart';
import 'package:review_core/review_core.dart';
import 'package:test/test.dart';

import 'helpers.dart';

Position _after(String sans) => sanTokens(sans).fold<Position>(Chess.initial, (p, s) => p.play(p.parseSan(s)!));

OpeningMistakeKind _kind(String line, String played, String best, {List<String> reply = const []}) {
  final p = _after(line);
  final b = (p.parseSan(best)! as NormalMove);
  return openingMistakeKind(p, p.parseSan(played)! as NormalMove, reply: reply, best: [standardUci(p, b)]);
}

void main() {
  test('each kind is told from the position', () {
    expect(_kind('1. e4 e5', 'Qh5', 'Nf3'), OpeningMistakeKind.queen);
    expect(_kind('1. e4 e5 2. Nf3 Nc6 3. Bc4 Nf6', 'Ke2', 'd3'), OpeningMistakeKind.king);
    expect(_kind('1. e4 e5 2. Nf3 Nc6 3. Bc4 Bc5', 'Bd5', 'c3'), OpeningMistakeKind.repeat);
    expect(_kind('1. e4 e5 2. Nf3', 'a6', 'Nc6'), OpeningMistakeKind.material, reason: 'the e5 pawn hangs');
    expect(_kind('1. e4 e5 2. Nf3 Nc6', 'h3', 'Bb5'), OpeningMistakeKind.development);
    expect(_kind('1. d4 Nf6 2. c4 e6', 'a3', 'e4'), OpeningMistakeKind.centre);
    expect(_kind('1. e4 e5 2. Nf3 Nc6 3. Bc4 Bc5', 'Bxf7+', 'O-O'), OpeningMistakeKind.material);
    expect(_kind('1. e4 e5', 'd3', 'Nf3'), isNot(OpeningMistakeKind.material));
  });

  test('walking into mate is about the king', () {
    expect(_kind('1. f3 e5', 'g4', 'e4', reply: ['d8h4']), OpeningMistakeKind.king);
  });

  test('a stored kind reads back, and an unknown one is not an error', () {
    for (final k in OpeningMistakeKind.values) {
      expect(OpeningMistakeKind.parse(k.name), k);
    }
    expect(OpeningMistakeKind.parse('from a later version'), OpeningMistakeKind.other);
    expect(OpeningMistakeKind.parse(null), OpeningMistakeKind.other);
  });

  test('options: the best, those about as good, then theory; never the move played', () {
    final p = _after('1. e4 e5');
    EngineLine line(String uci, int cp) => EngineLine(uci: uci, eval: Eval.cp(cp));
    final options = openingOptions(
      p,
      played: 'd1h5',
      analysis: [
        PositionEval(eval: Eval.cp(40), lines: [line('g1f3', 40), line('b1c3', 25)]),
        // A quicker look, on its own scale: the same best move, and more of them.
        PositionEval(
          eval: Eval.cp(60),
          lines: [line('g1f3', 60), line('f1c4', 50), line('d1h5', 55), line('a2a4', -90)],
        ),
      ],
      book: const [
        BookMove(uci: 'g1f3', san: 'Nf3', games: 0, lines: 692),
        BookMove(uci: 'f2f4', san: 'f4', games: 0, lines: 190),
        BookMove(uci: 'a2a4', san: 'a4', games: 0, lines: 40),
        BookMove(uci: 'c2c3', san: 'c3', games: 0, lines: 3),
      ],
      winProbability: loadConfig().winProbability,
    );
    expect(options.map((o) => o.san), ['Nf3', 'Bc4', 'Nc3', 'f4']);
    expect(options.map((o) => o.book), [true, false, false, true]);
    expect(options.first.loss, 0);
    expect(options.last.loss, isNull, reason: 'the engine has not looked at it');
  });

  test('a beginner\'s game: every opening mistake has a kind, a reason and a better move', () {
    final (game, analysis) = loadAnalysedGame('beginner_500');
    final config = loadConfig();
    final book = loadBook();
    final review = GameReviewer(config: config, book: book).review(game, analysis, const ReviewSettings());
    var n = 0;
    for (final side in Side.values) {
      for (final m in openingMistakes(
        game,
        review,
        analysis,
        side,
        winProbability: config.winProbability,
        book: book,
      )) {
        n++;
        expect(m.loss, greaterThanOrEqualTo(openingMistakeLoss));
        expect(m.text, isNotEmpty);
        expect(m.options, isNotEmpty);
        expect(m.options.map((o) => o.uci), isNot(contains(m.uci)));
        expect(game.plies[m.ply - 1].side, side);
      }
    }
    expect(n, greaterThan(0));
  });
}
