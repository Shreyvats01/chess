import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/session/batch_analyzer.dart';
import 'package:review_core/review_core.dart';

void main() {
  final game = importPgn('1. e4 e5 2. Nf3 Nc6 *');

  test('the quick pass fills only the positions still missing', () async {
    final start = GameAnalysis.empty(game.plies.length + 1);
    final quick = [...start.quick]..[0] = const PositionEval(eval: Eval.cp(20));
    final full = [...start.full]..[2] = const PositionEval(eval: Eval.cp(30));
    final asked = <int>[];
    final seen = <(int, int)>[];
    final out = await quickPass(
      game,
      GameAnalysis(quick: quick, full: full),
      (g, i) async {
        asked.add(i);
        return PositionEval(eval: Eval.cp(i * 10), depth: 12);
      },
      onPosition: (i, n) => seen.add((i, n)),
    );
    expect(asked, [1, 3, 4]);
    expect(seen, [(1, 5), (3, 5), (4, 5)]);
    expect(out!.quick[0]!.eval, const Eval.cp(20));
    expect(out.quick[2], isNull);
    expect(out.full[2]!.eval, const Eval.cp(30));
    expect(out.quick[4]!.eval, const Eval.cp(40));
    expect([for (var i = 0; i < out.length; i++) out.at(i) != null], everyElement(isTrue));
  });

  test('a stopped search is redone', () async {
    var calls = 0;
    final out = await quickPass(game, GameAnalysis.empty(game.plies.length + 1), (g, i) async {
      calls++;
      return calls == 2 ? null : const PositionEval(eval: Eval.cp(0));
    });
    expect(calls, game.plies.length + 2);
    expect(out!.quickComplete, isTrue);
  });

  test('cancelling stops the pass', () async {
    var calls = 0;
    final out = await quickPass(
      game,
      GameAnalysis.empty(game.plies.length + 1),
      (g, i) async {
        calls++;
        return const PositionEval(eval: Eval.cp(0));
      },
      cancelled: () => calls >= 2,
    );
    expect(out, isNull);
    expect(calls, 2);
  });
}
