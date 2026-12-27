// How strong the bots are: levels 100 points apart play each other, and the
// coach brain's levels play the Coach bot. The scale in lib/play/bot.dart
// and HumanBot's table come from these matches; run them again after a
// change to either, or to Stockfish. The strong levels take an hour.
//
//   STOCKFISH_BRIDGE_LIBRARY=…/libstockfish_bridge.so STOCKFISH_NNUE=…/nn-….nnue \
//   COACH_API_LIB=…/libcoach_api.so MAIA3_DIR=… BOT_GAMES=200 \
//   flutter test test/play/bot_levels_test.dart
//
// BOT_FROM and BOT_TO keep it to some of the levels.
import 'dart:io';

import 'package:coach_bridge/coach_bridge.dart' as cb;
// It comes with coach_bridge, whose library this opens itself.
// ignore: depend_on_referenced_packages
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/memory/memory_governor.dart';
import 'package:hindsight/ml/mind_service.dart';
import 'package:hindsight/play/bot.dart';
import 'package:hindsight/play/human_bot.dart';
import 'package:hindsight/play/play_setup.dart';
import 'package:path/path.dart' as p;
import 'package:stockfish_bridge/stockfish_bridge.dart';

import 'bot_match.dart';

UciLine _line(String uci, int cp, {int? mate}) =>
    parseInfoLine('info depth 1 multipv 1 score ${mate == null ? 'cp $cp' : 'mate $mate'} nodes 1 pv $uci')!;

void main() {
  test('a higher rating is a higher level and fewer careless moves', () {
    for (var r = PlaySetup.minRating; r < PlaySetup.maxRating; r += 50) {
      final a = BotStrength.forRating(r), b = BotStrength.forRating(r + 50);
      expect(b.level - a.level + a.careless - b.careless, greaterThan(0), reason: '$r');
      expect(a.level == 0 || a.careless == 0, isTrue);
    }
    expect(BotStrength.forRating(PlaySetup.minRating).careless, lessThan(1));
    expect(BotStrength.forRating(9999).level, inInclusiveRange(BotStrength.forRating(PlaySetup.maxRating).level, 20));
  });

  test('a careless move is any move, the better ones more often', () {
    final lines = [_line('d1h5', 900), _line('e2e4', 600), _line('a2a3', -2000)];
    expect(pickCareless(lines, 0), 'd1h5');
    expect(pickCareless(lines, 0.75), 'e2e4');
    expect(pickCareless(lines, 0.9999), 'a2a3');
    final counts = <String, int>{};
    for (var i = 0; i < 1000; i++) {
      counts.update(pickCareless(lines, i / 1000), (n) => n + 1, ifAbsent: () => 1);
    }
    expect(counts['e2e4']! / counts['d1h5']!, closeTo(0.37, 0.02));
    // A mate counts as winning by a lot, not by everything.
    final mates = [_line('d8h4', 0, mate: 1), _line('d8d5', 1500), _line('e8e7', 0, mate: -2)];
    expect(
      [
        for (final r in [0.1, 0.9]) pickCareless(mates, r),
      ],
      ['d8h4', 'd8d5'],
    );
  });

  test('a person\'s level is lower on the Coach bot\'s scale, and still in order', () {
    for (var r = HumanBot.minRating; r < HumanBot.maxRating; r += 100) {
      expect(HumanBot.strengthOf(r + 100), greaterThan(HumanBot.strengthOf(r)));
    }
  });

  final env = Platform.environment;
  final lib = env['STOCKFISH_BRIDGE_LIBRARY'],
      net = env['STOCKFISH_NNUE'],
      coach = env['COACH_API_LIB'],
      models = env['MAIA3_DIR'];
  final games = int.tryParse(env['BOT_GAMES'] ?? '') ?? 0;
  final from = int.parse(env['BOT_FROM'] ?? '${PlaySetup.minRating}'),
      to = int.parse(env['BOT_TO'] ?? '${PlaySetup.maxRating}');
  final skip = games == 0 || lib == null || net == null
      ? 'set BOT_GAMES and the libraries (see the top of this file)'
      : null;

  group('with the real engine', skip: skip, () {
    late StockfishEngine engine;
    setUpAll(() async {
      engine = await StockfishEngine.spawn(libraryPath: lib);
      await engine.configure(EngineOptions(threads: 1, hashMb: 16, evalFile: net!));
      if (coach != null) await cb.RustLib.init(externalLibrary: ExternalLibrary.open(coach));
    });
    tearDownAll(() => engine.dispose());
    StockfishBot coachBot(int rating) => StockfishBot(rating: rating, engine: () async => engine, delays: false);

    for (var r = from; r + 100 <= to; r += 100) {
      test('${r + 100} beats $r', timeout: Timeout.none, () async {
        final m = await playMatch(coachBot(r + 100), coachBot(r), games, beforeGame: engine.newGame);
        // ignore: avoid_print
        print('LEVELS ${r + 100} against $r: $m');
        expect(m.score - m.margin, greaterThan(0.5));
      });
    }

    for (final tier in ['maia3-5m', 'maia3-23m']) {
      if (coach == null || models == null) continue;
      group(tier, () {
        late MindService mind;
        setUpAll(() async {
          final dir = Directory.systemTemp.createTempSync('bots');
          addTearDown(() => dir.deleteSync(recursive: true));
          Link(p.join(dir.path, '$tier.fp16.onnx')).createSync(p.join(models, '$tier.fp16.onnx'));
          mind = MindService(dir, memory: MemoryGovernor(budgetMb: 600));
        });
        for (var r = HumanBot.minRating; r <= HumanBot.maxRating; r += 400) {
          final level = HumanBot.strengthOf(r);
          if (level < from || level > to) continue;
          test('people of $r play like a bot of $level', timeout: Timeout.none, () async {
            final m = await playMatch(
              HumanBot(rating: r, mind: mind, delays: false),
              coachBot(level),
              games,
              beforeGame: engine.newGame,
            );
            // ignore: avoid_print
            print('LEVELS $tier at $r against $level: $m');
            // The two models differ by some, and share a table.
            expect(m.elo.abs(), lessThan(150));
          });
        }
      });
    }
  });
}
