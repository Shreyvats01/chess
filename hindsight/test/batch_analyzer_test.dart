import 'dart:async';

import 'package:dartchess/dartchess.dart' show Side;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/coach/coach_providers.dart';
import 'package:hindsight/coach/coach_service.dart';
import 'package:hindsight/coach/game_learner.dart';
import 'package:hindsight/data/review_store.dart';
import 'package:hindsight/session/batch_analyzer.dart';
import 'package:hindsight/settings/settings_controller.dart';
import 'package:review_core/review_core.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final game = importPgn('1. e4 e5 2. Nf3 Nc6 *');

  test('the quick pass fills only the positions still missing', () async {
    final start = GameAnalysis.empty(game.plies.length + 1);
    final quick = [...start.quick]..[0] = const PositionEval(eval: Eval.cp(20));
    final full = [...start.full]..[2] = const PositionEval(eval: Eval.cp(30));
    final asked = <int>[];
    final seen = <(int, int)>[];
    final out = await quickPass(game, GameAnalysis(quick: quick, full: full), (g, i) async {
      asked.add(i);
      return PositionEval(eval: Eval.cp(i * 10), depth: 12);
    }, onPosition: (i, n) => seen.add((i, n)));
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
    final out = await quickPass(game, GameAnalysis.empty(game.plies.length + 1), (g, i) async {
      calls++;
      return const PositionEval(eval: Eval.cp(0));
    }, cancelled: () => calls >= 2);
    expect(out, isNull);
    expect(calls, 2);
  });

  test('closed before the end, the next start goes on with the games left', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final games = [
      for (final m in ['e4', 'd4', 'c4']) (game: importPgn('1. $m *'), side: Side.black),
    ];
    // The first is known already; the app is closed during the second.
    ProviderContainer app(Future<bool> Function(String id) known) {
      final c = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          learnedGameProvider.overrideWith((ref, id) => known(id)),
          coachProvider.overrideWithValue(_NoCoach()),
        ],
      );
      addTearDown(c.dispose);
      c.listen(batchAnalyzerProvider, (_, _) {});
      return c;
    }

    final first = ReviewStore.gameId(games.first.game);
    final asked = <String>[];
    final before = app((id) => id == first ? Future.value(true) : Completer<bool>().future);
    unawaited(before.read(batchAnalyzerProvider.notifier).run(games));
    await pumpEventQueue();
    expect(before.read(batchAnalyzerProvider)!.done, 1);

    final after = app((id) async {
      asked.add(id);
      return true;
    });
    final batch = after.read(batchAnalyzerProvider.notifier);
    await batch.resume();
    expect(asked, [for (final g in games.skip(1)) ReviewStore.gameId(g.game)]);
    final b = after.read(batchAnalyzerProvider)!;
    expect((b.done, b.total, b.running), (3, 3, false));
    asked.clear();
    await batch.resume();
    expect(asked, isEmpty, reason: 'nothing is left');
  });

  test('stopping it leaves nothing for the next start', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final c = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        learnedGameProvider.overrideWith((ref, id) => Completer<bool>().future),
      ],
    );
    addTearDown(c.dispose);
    final batch = c.read(batchAnalyzerProvider.notifier);
    unawaited(batch.run([(game: game, side: Side.white)]));
    await pumpEventQueue();
    expect(prefs.getKeys(), isNotEmpty);
    batch.cancel();
    await pumpEventQueue();
    expect(prefs.getKeys(), isEmpty);
  });
}

class _NoCoach implements CoachService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
