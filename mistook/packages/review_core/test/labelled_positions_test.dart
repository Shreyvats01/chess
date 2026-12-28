// The 20 hand-labelled moves from the acceptance criteria: 5 Brilliant
// sacrifices, 5 Great only-moves, 5 Misses and 5 Blunders, classified from
// stored Stockfish evaluations (see tool/make_labelled_fixtures.dart).
import 'dart:convert';

import 'package:dartchess/dartchess.dart';
import 'package:review_core/review_core.dart';
import 'package:test/test.dart';

import 'helpers.dart';

void main() {
  final config = loadConfig();
  final cases = (jsonDecode(fixture('labelled_positions.json')) as List).cast<Map<String, Object?>>();

  test('fixture has 5 of each label', () {
    final counts = <String, int>{};
    for (final c in cases) {
      counts[c['label']! as String] = (counts[c['label']! as String] ?? 0) + 1;
    }
    expect(counts, {'brilliant': 5, 'great': 5, 'miss': 5, 'blunder': 5});
  });

  for (final c in cases) {
    test('${c['id']}: ${c['description']}', () {
      final fen = c['fen']! as String;
      final moves = (c['moves']! as List).cast<String>();
      final evals = {
        for (final e in (c['evals']! as List).cast<Map<String, Object?>>())
          e['index']! as int: PositionEval.fromJson(e),
      };
      final positions = <Position>[Chess.fromSetup(Setup.parseFen(fen))];
      for (final u in moves) {
        positions.add(positions.last.play(parseUciMove(positions.last, u)!));
      }
      final n = moves.length;
      MoveClass? previousClass;

      ClassificationResult classify(int k, MoveClass? opponentPrevious) {
        final before = positions[k - 1];
        final side = before.turn;
        final kk = config.winProbability.kFor(1500, ratingAware: true);
        double ep(Eval e) => e.expectedPoints(side, k: kk, cpClamp: config.winProbability.cpClamp);
        final pe = evals[k - 1]!;
        final best = pe.lines.first;
        final alt = best.uci == moves[k - 1] ? (pe.lines.length > 1 ? pe.lines[1] : null) : best;
        final facts = MoveFacts(
          before: before,
          move: parseUciMove(before, moves[k - 1])!,
          after: positions[k],
          uci: moves[k - 1],
          rating: 1500,
          epBefore: ep(pe.eval),
          epAfter: ep(evals[k]!.eval),
          bestUci: best.uci,
          epAlternative: alt == null ? null : ep(alt.eval),
          epPreviousOwn: ep((evals[k - 2] ?? pe).eval),
          opponentPrevious: opponentPrevious,
          bookEligible: false,
          inBook: false,
          thematic: false,
          isRecapture: false,
        );
        return classifyMove(facts, config.classification, const ClassificationOptions());
      }

      if (c['label'] == 'miss') {
        previousClass = classify(n - 1, null).moveClass;
        expect(
          previousClass,
          anyOf(MoveClass.mistake, MoveClass.blunder),
          reason: 'the opponent\'s previous move must be a mistake or blunder',
        );
      }
      final result = classify(n, previousClass);
      expect(result.moveClass.name, c['label']);
    });
  }
}
