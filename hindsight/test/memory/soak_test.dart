// The engine, the coach brain and the governor together, for real: they take
// turns and work at once for a minute, under each class of phone's budget,
// and what the process takes is measured. Needs the engine library, the
// coach library, the network and the models:
//
//   STOCKFISH_BRIDGE_LIBRARY=…/libstockfish_bridge.so STOCKFISH_NNUE=…/nn-….nnue \
//   COACH_API_LIB=…/libcoach_api.so MAIA3_DIR=… flutter test test/memory/soak_test.dart
import 'dart:async';
import 'dart:io';

import 'package:coach_bridge/coach_bridge.dart' as cb;
// It comes with coach_bridge, whose library this opens itself.
// ignore: depend_on_referenced_packages
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/engine/engine_host.dart';
import 'package:hindsight/memory/device_memory.dart';
import 'package:hindsight/memory/memory_governor.dart';
import 'package:hindsight/ml/mind_service.dart';
import 'package:path/path.dart' as p;
import 'package:stockfish_bridge/stockfish_bridge.dart';

const _fens = [
  'rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1',
  'r1bqkbnr/pppp1ppp/2n5/4p3/2B1P3/5N2/PPPP1PPP/RNBQK2R b KQkq - 3 3',
  'r1bq1rk1/pp2bppp/2n1pn2/2pp4/3P1B2/2PBPN2/PP1N1PPP/R2QK2R w KQ - 0 9',
  '8/5pk1/6p1/3R4/1p5P/1P3KP1/r7/8 w - - 0 40',
];

void main() {
  final env = Platform.environment;
  final lib = env['STOCKFISH_BRIDGE_LIBRARY'],
      net = env['STOCKFISH_NNUE'],
      coach = env['COACH_API_LIB'],
      models = env['MAIA3_DIR'];
  final skip = [lib, net, coach, models].contains(null)
      ? 'needs the libraries and the models (see the top of this file)'
      : null;
  final seconds = int.parse(env['SOAK_SECONDS'] ?? '15');

  /// Works for [seconds] with [tier] under [budget]; the most the process
  /// took above what it took before, and what was left after leaving the app.
  Future<({int most, int left, int searches, int predictions})> soak(String tier, int budget, int seconds) async {
    final dir = Directory.systemTemp.createTempSync('soak');
    addTearDown(() => dir.deleteSync(recursive: true));
    Link(p.join(dir.path, '$tier.fp16.onnx')).createSync(p.join(models!, '$tier.fp16.onnx'));
    final memory = MemoryGovernor(budgetMb: budget, grace: const Duration(milliseconds: 200));
    final host = EngineHost(dir, memory: memory, libraryPath: lib, networkPath: net);
    final mind = MindService(dir, memory: memory);
    addTearDown(memory.dispose);

    final before = DeviceMemory.usage().now;
    var most = 0;
    final watch = Timer.periodic(const Duration(milliseconds: 20), (_) {
      final now = DeviceMemory.usage().now - before;
      if (now > most) most = now;
    });
    var searches = 0, predictions = 0;
    final clock = Stopwatch()..start();
    bool working() => clock.elapsed.inSeconds < seconds;
    // A review going on...
    Future<void> review() async {
      while (working()) {
        final engine = await host.configured(threads: 4, hashMb: 64);
        final r = await engine.search(SearchRequest(fen: _fens[searches % _fens.length], depth: 13, multiPv: 2)).result;
        if (!r.stopped) searches++;
      }
    }

    // ...while the brain answers, with pauses in which it may be let go.
    Future<void> read() async {
      while (working()) {
        final answer = await mind.predict(fen: _fens[predictions % _fens.length], self: 1500, opponent: 1500, top: 3);
        expect(answer.moves, hasLength(3));
        predictions++;
        if (predictions % 10 == 0) await Future<void>.delayed(const Duration(milliseconds: 500));
      }
    }

    await Future.wait([review(), read()]);
    memory.hide();
    await Future<void>.delayed(const Duration(seconds: 1));
    watch.cancel();
    expect(memory.held, isEmpty);
    final left = DeviceMemory.usage().now - before;
    // ignore: avoid_print
    print(
      '$tier within $budget MB: most $most MB, $left MB left after leaving; $searches searches, $predictions predictions',
    );
    return (most: most, left: left, searches: searches, predictions: predictions);
  }

  setUpAll(() async {
    if (skip != null) return;
    await cb.RustLib.init(externalLibrary: ExternalLibrary.open(coach!));
    // What the libraries and the test itself take once is not the parts'.
    await soak('maia3-23m', 600, 3);
  });

  // The budget is for estimates of the parts, and a part may be loading while
  // another is still shrinking: a little more than it is allowed for.
  const besides = 40;

  for (final (tier, budget) in [('maia3-5m', 260), ('maia3-23m', 400), ('maia3-23m', 600)]) {
    test(
      '$tier and the engine stay within $budget MB',
      skip: skip,
      timeout: const Timeout(Duration(minutes: 3)),
      () async {
        final r = await soak(tier, budget, seconds);
        expect(r.searches, greaterThan(0));
        expect(r.predictions, greaterThan(0));
        expect(r.most, lessThan(budget + besides));
        expect(r.left, lessThan(80), reason: 'leaving the app frees them');
      },
    );
  }
}
