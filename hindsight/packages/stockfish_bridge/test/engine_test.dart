// Host-side test of the real engine. Build the library for the host first:
//   cmake -S src -B build/host -DCMAKE_BUILD_TYPE=Release && cmake --build build/host -j
// then run with
//   STOCKFISH_BRIDGE_LIBRARY=build/host/libstockfish_bridge.so \
//   STOCKFISH_NNUE=/path/to/nn-xxxxxxxxxxxx.nnue flutter test
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:stockfish_bridge/stockfish_bridge.dart';

void main() {
  test('parses info lines', () {
    final line = parseInfoLine(
      'info depth 18 seldepth 38 multipv 2 score cp -39 nodes 1735033 '
      'nps 2416480 hashfull 503 tbhits 0 time 718 pv g8f6 f3e5 d7d6',
    )!;
    expect(line.multipv, 2);
    expect(line.depth, 18);
    expect(line.score.cp, -39);
    expect(line.pv, ['g8f6', 'f3e5', 'd7d6']);
    expect(line.bound, isFalse);

    final mate = parseInfoLine(
      'info depth 5 seldepth 3 multipv 1 score mate -2 lowerbound nodes 9 pv a1a2',
    )!;
    expect(mate.score.mate, -2);
    expect(mate.bound, isTrue);
    expect(parseInfoLine('info string NNUE evaluation using x'), isNull);
    expect(parseInfoLine('info depth 0 score mate 0')!.score.mate, 0);
    expect(parseBestMove('bestmove e2e4 ponder e7e5'), 'e2e4');
    expect(parseBestMove('bestmove (none)'), isNull);
  });

  test('strength limits clamp and map to UCI options', () {
    expect(const StrengthLimit.elo(900).elo, StrengthLimit.minElo);
    expect(const StrengthLimit.elo(4000).elo, StrengthLimit.maxElo);
    expect(const StrengthLimit.skill(-3).skill, 0);
    expect(const StrengthLimit.elo(1500), const StrengthLimit.elo(1500));
    expect(strengthCommands(elo: 1500), [
      'setoption name UCI_LimitStrength value true',
      'setoption name UCI_Elo value 1500',
      'setoption name Skill Level value 20',
    ]);
    expect(strengthCommands(skill: 3), [
      'setoption name UCI_LimitStrength value false',
      'setoption name Skill Level value 3',
    ]);
    // Full strength resets both.
    expect(strengthCommands(), [
      'setoption name UCI_LimitStrength value false',
      'setoption name Skill Level value 20',
    ]);
    expect(const SearchRequest(fen: 'startpos', nodes: 1000).toJson()['nodes'], 1000);
  });

  final lib = Platform.environment['STOCKFISH_BRIDGE_LIBRARY'];
  final nnue = Platform.environment['STOCKFISH_NNUE'];
  final skip = lib == null || nnue == null
      ? 'set STOCKFISH_BRIDGE_LIBRARY and STOCKFISH_NNUE to run'
      : null;

  group('engine', skip: skip, () {
    late StockfishEngine engine;

    setUpAll(() async {
      engine = await StockfishEngine.spawn();
      await engine.configure(EngineOptions(evalFile: nnue!, threads: 2));
    });

    tearDownAll(() => engine.dispose());

    test('finds mate in one with MultiPV', () async {
      // Scholar's mate pattern: Qxf7#.
      final result = await engine
          .search(
            const SearchRequest(
              fen: 'r1bqkbnr/pppp1ppp/2n5/4p3/2B1P3/5Q2/PPPP1PPP/RNB1K1NR w KQkq - 4 4',
              depth: 10,
              multiPv: 2,
            ),
          )
          .result;
      expect(result.bestMove, 'f3f7');
      expect(result.lines.first.score.mate, 1);
      expect(result.lines, hasLength(2));
    });

    test('reports mated and stalemated positions', () async {
      final mated = await engine
          .search(
            const SearchRequest(
              fen: 'startpos',
              moves: ['f2f3', 'e7e5', 'g2g4', 'd8h4'],
              depth: 5,
            ),
          )
          .result;
      expect(mated.bestMove, isNull);
      expect(mated.lines.first.score.mate, 0);
    });

    test('streams updates and stops an infinite search', () async {
      final search = engine.search(
        const SearchRequest(fen: 'startpos', infinite: true, multiPv: 3, streamUpdates: true),
      );
      final first = await search.updates.first;
      expect(first, isNotEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      search.stop();
      final result = await search.result;
      expect(result.stopped, isTrue);
      expect(result.bestMove, isNotNull);
      expect(result.lines.length, 3);
    });

    test('runs queued searches in order', () async {
      final a = engine.search(const SearchRequest(fen: 'startpos', depth: 8));
      final b = engine.search(
        const SearchRequest(fen: 'startpos', moves: ['e2e4'], depth: 8),
      );
      final ra = await a.result;
      final rb = await b.result;
      expect(ra.bestMove, isNotNull);
      expect(rb.bestMove, isNotNull);
      expect(rb.lines.first.pv.first, isNot(ra.bestMove));
    });
  });

  test('disposing frees the memory, and a new engine works', skip: skip, () async {
    int mb() => ProcessInfo.currentRss ~/ (1024 * 1024);
    final before = mb();
    for (var round = 0; round < 3; round++) {
      final engine = await StockfishEngine.spawn();
      final searching = <bool>[];
      engine.onSearching = searching.add;
      await engine.configure(EngineOptions(evalFile: nnue!, threads: 2, hashMb: 32));
      final done = await engine.search(const SearchRequest(fen: 'startpos', depth: 8)).result;
      expect(done.bestMove, isNotNull);
      final loaded = mb();
      expect(loaded - before, greaterThan(150), reason: 'the network, the hash and two threads');
      // Smaller and larger again, without loading the network again.
      final clock = Stopwatch()..start();
      await engine.configure(EngineOptions(evalFile: nnue, threads: 1, hashMb: 16));
      expect(mb(), lessThan(loaded - 20));
      await engine.configure(EngineOptions(evalFile: nnue, threads: 2, hashMb: 32));
      printOnFailure('resized twice in ${clock.elapsedMilliseconds} ms');

      // Closed in the middle of a search with another one waiting.
      final running = engine.search(const SearchRequest(fen: 'startpos', infinite: true));
      final queued = engine.search(const SearchRequest(fen: 'startpos', depth: 30));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(engine.searching, isTrue);
      final closed = engine.dispose();
      final late = engine.search(const SearchRequest(fen: 'startpos', depth: 30));
      await closed;
      expect((await running.result).stopped, isTrue);
      expect((await queued.result).stopped, isTrue);
      expect((await late.result).stopped, isTrue);
      expect(await late.updates.isEmpty, isTrue);
      expect(searching, [true, false, true, false]);
      await expectLater(engine.newGame(), throwsStateError);
      expect(mb() - before, lessThan(60), reason: 'round $round');
    }
  });
}
