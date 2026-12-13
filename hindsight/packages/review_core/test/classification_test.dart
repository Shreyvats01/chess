import 'package:dartchess/dartchess.dart';
import 'package:review_core/review_core.dart';
import 'package:test/test.dart';

import 'helpers.dart';

void main() {
  final config = loadConfig();
  final c = config.classification;
  final start = Chess.initial;
  final e4 = NormalMove.fromUci('e2e4');

  MoveFacts facts({
    double epBefore = 0.5,
    required double epAfter,
    String? best = 'd2d4',
    double? alt = 0.45,
    double previousOwn = 0.5,
    MoveClass? opponentPrevious,
    bool bookEligible = false,
    bool inBook = false,
    bool thematic = false,
    int rating = 1500,
    Position? before,
    NormalMove? move,
  }) {
    final b = before ?? start;
    final m = move ?? e4;
    return MoveFacts(
      before: b,
      move: m,
      after: b.play(m),
      uci: standardUci(b, m),
      rating: rating,
      epBefore: epBefore,
      epAfter: epAfter,
      bestUci: best,
      epAlternative: alt,
      epPreviousOwn: previousOwn,
      opponentPrevious: opponentPrevious,
      bookEligible: bookEligible,
      inBook: inBook,
      thematic: thematic,
      isRecapture: false,
    );
  }

  MoveClass classify(MoveFacts f, {String strictness = 'standard', bool special = true}) =>
      classifyMove(f, c, ClassificationOptions(strictness: strictness, showBrilliantAndGreat: special)).moveClass;

  group('threshold table (upper limits inclusive)', () {
    test('engine top move is Best even with some EP loss', () {
      expect(classify(facts(epAfter: 0.49, best: 'e2e4', alt: 0.48)), MoveClass.best);
    });
    test('loss under 0.001 is Best', () {
      expect(classify(facts(epAfter: 0.4995)), MoveClass.best);
    });
    final cases = <double, MoveClass>{
      0.02: MoveClass.excellent,
      0.021: MoveClass.good,
      0.05: MoveClass.good,
      0.0501: MoveClass.inaccuracy,
      0.10: MoveClass.inaccuracy,
      0.15: MoveClass.mistake,
      0.20: MoveClass.mistake,
      0.2001: MoveClass.blunder,
      0.45: MoveClass.blunder,
    };
    cases.forEach((loss, expected) {
      test('loss $loss → ${expected.label}', () {
        expect(classify(facts(epAfter: 0.5 - loss)), expected);
      });
    });
    test('strictness scales the thresholds', () {
      // 0.055 is an Inaccuracy normally, Good when lenient (0.05 × 1.25).
      expect(classify(facts(epAfter: 0.445)), MoveClass.inaccuracy);
      expect(classify(facts(epAfter: 0.445), strictness: 'lenient'), MoveClass.good);
      // 0.045 is Good normally, an Inaccuracy when strict (0.05 × 0.8).
      expect(classify(facts(epAfter: 0.455), strictness: 'strict'), MoveClass.inaccuracy);
    });
  });

  group('Book', () {
    test('in book, sound, and every earlier move was book', () {
      expect(classify(facts(epAfter: 0.48, bookEligible: true, inBook: true)), MoveClass.book);
    });
    test('unsound book move is not Book', () {
      expect(classify(facts(epAfter: 0.44, bookEligible: true, inBook: true)), isNot(MoveClass.book));
    });
    test('after leaving book no move is Book', () {
      expect(classify(facts(epAfter: 0.5, bookEligible: false, inBook: true)), isNot(MoveClass.book));
    });
    test('thematic lines are Book even when unsound', () {
      expect(classify(facts(epAfter: 0.3, bookEligible: true, thematic: true)), MoveClass.book);
    });
  });

  test('Forced: exactly one legal move', () {
    // Rook check along the first rank; Kg2 is the only legal move.
    final p = Chess.fromSetup(Setup.parseFen('k7/8/8/8/8/8/7P/r6K w - - 0 1'));
    expect(legalMoveCount(p), 1);
    final only = NormalMove.fromUci('h1g2');
    expect(classify(facts(before: p, move: only, epAfter: 0.0, epBefore: 0.0, best: 'h1g2')), MoveClass.forced);
    expect(legalMoveCount(Chess.initial), 20);
    // Castling counts once.
    final castle = Chess.fromSetup(Setup.parseFen('4k3/8/8/8/8/8/8/4K2R w K - 0 1'));
    expect(legalMoveCount(castle), 15);
  });

  group('Great', () {
    test('only move: second best at least 0.15 worse', () {
      expect(classify(facts(epAfter: 0.5, best: 'e2e4', alt: 0.34)), MoveClass.great);
      expect(classify(facts(epAfter: 0.5, best: 'e2e4', alt: 0.36)), MoveClass.best);
    });
    test('0.10 gap suffices below 1200', () {
      expect(classify(facts(epAfter: 0.5, best: 'e2e4', alt: 0.39, rating: 1000)), MoveClass.great);
      expect(classify(facts(epAfter: 0.5, best: 'e2e4', alt: 0.39, rating: 1500)), MoveClass.best);
    });
    test('turning point: lifts the category when the alternative would not', () {
      expect(
        classify(facts(epBefore: 0.70, epAfter: 0.70, best: 'e2e4', alt: 0.60, previousOwn: 0.50)),
        MoveClass.great,
      );
      expect(
        classify(facts(epBefore: 0.70, epAfter: 0.70, best: 'e2e4', alt: 0.68, previousOwn: 0.50)),
        MoveClass.best,
      );
    });
    test('hidden when Show Brilliant and Great is off', () {
      expect(classify(facts(epAfter: 0.5, best: 'e2e4', alt: 0.2), special: false), MoveClass.best);
    });
  });

  group('Miss', () {
    test('fails to punish a blunder, stays short of winning', () {
      expect(
        classify(facts(epBefore: 0.85, epAfter: 0.60, opponentPrevious: MoveClass.blunder)),
        MoveClass.miss,
      );
      // Replaces Inaccuracy too.
      expect(
        classify(facts(epBefore: 0.74, epAfter: 0.68, opponentPrevious: MoveClass.mistake)),
        MoveClass.miss,
      );
    });
    test('becomes a Blunder when it loses 0.20+ and leaves EP below 0.40', () {
      expect(
        classify(facts(epBefore: 0.85, epAfter: 0.35, opponentPrevious: MoveClass.blunder)),
        MoveClass.blunder,
      );
    });
    test('needs the opponent\'s previous move to be a Mistake or Blunder', () {
      expect(
        classify(facts(epBefore: 0.85, epAfter: 0.60, opponentPrevious: MoveClass.inaccuracy)),
        MoveClass.blunder,
      );
    });
    test('not a Miss if the mover is still winning', () {
      expect(
        classify(facts(epBefore: 0.95, epAfter: 0.80, opponentPrevious: MoveClass.blunder)),
        MoveClass.mistake,
      );
    });
  });

  test('MoveClass symbols and articles', () {
    expect(MoveClass.blunder.notation, '??');
    expect(MoveClass.inaccuracy.article, 'an inaccuracy');
    expect(MoveClass.values.length, 11);
  });
}
