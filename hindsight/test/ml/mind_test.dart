import 'dart:io';
import 'dart:math' as math;

import 'package:dartchess/dartchess.dart' hide File;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/design/theme.dart';
import 'package:hindsight/memory/device_memory.dart';
import 'package:hindsight/memory/memory_governor.dart';
import 'package:hindsight/ml/mind_service.dart';
import 'package:hindsight/play/bot.dart';
import 'package:hindsight/play/human_bot.dart';
import 'package:hindsight/data/online_games.dart';
import 'package:hindsight/play/nemesis.dart';
import 'package:hindsight/play/rival.dart';
import 'package:hindsight/ui/play/rival_study.dart';
import 'package:hindsight/coach/repertoire.dart';
import 'package:hindsight/play/play_setup.dart';
import 'package:hindsight/play/shadow.dart';
import 'package:hindsight/play/time_control.dart';
import 'package:hindsight/ui/progress/fingerprint_group.dart';
import 'package:hindsight/ui/review/at_your_level.dart';
import 'package:hindsight/ui/settings/coach_brain_screen.dart';
import 'package:material_ui/material_ui.dart';
import 'package:review_core/review_core.dart' show GamePhase, ReviewConfig;

import '../coach/opening_trainer_test.dart' show move;

final _full = MindTier(
  id: 'maia3-23m',
  name: 'Full',
  file: 'maia3-23m.fp16.onnx',
  bytes: BigInt.from(45790054),
  params: 22673558,
  sha256: 'c0',
);
final _light = MindTier(
  id: 'maia3-5m',
  name: 'Light',
  file: 'maia3-5m.fp16.onnx',
  bytes: BigInt.from(10755531),
  params: 5164182,
  sha256: 'ca',
);

/// The coach brain without a model: answers from fixed values.
class _FakeMind extends MindService {
  _FakeMind({this.tier, this.saved, this.bench0 = const MindBench(singleMs: 44, batchMs: 23)})
    : super(Directory('/nonexistent'));

  MindTier? tier;
  MindFingerprint? saved;
  final MindBench bench0;
  int fingerprints = 0;
  final predictions = <(String, int, int)>[];

  @override
  Future<List<MindTier>> tiers() async => [_light, _full];
  @override
  Future<MindTier?> installed() async => tier;
  final personal = <bool>[];
  final rivalStyle = <bool>[];
  final lastMoves = <List<String>>[];
  List<MindTrap>? trapsFor;
  final trapQueries = <(List<String>, List<String>, int)>[];

  @override
  Future<List<MindTrap>?> traps({
    required List<String> fens,
    required List<String> phases,
    required int elo,
    bool lowClock = false,
  }) async {
    trapQueries.add((fens, phases, elo));
    return trapsFor;
  }

  @override
  Future<MindBench> bench() async => bench0;
  @override
  Future<MindFingerprint?> savedFingerprint() async => saved;
  @override
  Future<double> progress() async => 0.5;
  @override
  Future<MindFingerprint> fingerprint({int limit = 600}) async {
    fingerprints++;
    return saved!;
  }

  @override
  Future<MindPrediction> predict({
    required String fen,
    required int self,
    required int opponent,
    int top = 0,
    bool asYou = false,
    bool asRival = false,
    bool lowClock = false,
    List<String> lastMoves = const [],
    MemoryPriority priority = MemoryPriority.screen,
  }) async {
    predictions.add((fen, self, opponent));
    personal.add(asYou);
    rivalStyle.add(asRival);
    this.lastMoves.add(lastMoves);
    final black = fen.split(' ')[1] == 'b';
    return MindPrediction(
      moves: black
          ? const [MindMove(uci: 'e7e5', prob: 0.5), MindMove(uci: 'c7c5', prob: 0.3), MindMove(uci: 'e7e6', prob: 0.2)]
          : const [
              MindMove(uci: 'e2e4', prob: 0.6),
              MindMove(uci: 'd2d4', prob: 0.38),
              MindMove(uci: 'g2g4', prob: 0.02),
            ],
      win: 0.4,
      draw: 0.3,
      loss: 0.3,
    );
  }
}

MindFingerprint _fingerprint({required int atMs, String model = 'maia3-23m'}) => MindFingerprint(
  model: model,
  atMs: atMs,
  moves: 320,
  scoredNow: 40,
  minMoves: 40,
  lowest: 600,
  highest: 2600,
  groups: const [
    MindEstimate(group: 'all', moves: 320, rating: 1650, low: 1500, high: 1800, top1: 0.47),
    MindEstimate(group: 'opening', moves: 90, rating: 1900, low: 1650, high: 2600, top1: 0.6),
    MindEstimate(group: 'middlegame', moves: 200, rating: 1550, low: 1350, high: 1750, top1: 0.4),
    MindEstimate(group: 'endgame', moves: 30, top1: 0),
    MindEstimate(group: 'low_clock', moves: 0, top1: 0),
  ],
  history: [
    MindPoint(atMs: atMs - 30 * 86400000, model: model, rating: 1450),
    MindPoint(atMs: atMs, model: model, rating: 1650),
  ],
);

Widget _app(Widget home, _FakeMind mind) => ProviderScope(
  overrides: [mindProvider.overrideWithValue(mind)],
  child: MaterialApp(
    theme: buildTheme(),
    home: Scaffold(body: ListView(children: [home])),
  ),
);

void main() {
  group('the Human bot', () {
    test('plays the likely moves and leaves the rarest out', () {
      const moves = [('e2e4', 0.6), ('d2d4', 0.36), ('g2g4', 0.04)];
      expect(pickHumanMove(moves, 0.0), 'e2e4');
      expect(pickHumanMove(moves, 0.59), 'e2e4');
      expect(pickHumanMove(moves, 0.7), 'd2d4');
      // g2g4 is in the last 5% of the probability: never played.
      expect(pickHumanMove(moves, 0.999), 'd2d4');
      final counts = <String, int>{};
      final r = math.Random(1);
      for (var i = 0; i < 4000; i++) {
        final m = pickHumanMove(moves, r.nextDouble());
        counts[m] = (counts[m] ?? 0) + 1;
      }
      expect(counts['e2e4']! / 4000, closeTo(0.6 / 0.96, 0.03));
      expect(counts['g2g4'], isNull);
    });

    test('reads the value head as a rough score for draw offers', () {
      expect(centipawnsOf(0.5, 0), 0);
      expect(centipawnsOf(0.2, 0.2), lessThan(-80));
      expect(centipawnsOf(0.99, 0.01), greaterThan(300));
    });

    test('asks the network at its rating and plays its pick', () async {
      final mind = _FakeMind(tier: _full);
      final bot = HumanBot(rating: 3000, mind: mind, opponentRating: 1400, random: math.Random(3), delays: false);
      expect((bot.rating, bot.name), (2600, 'Human'), reason: 'clamped to the ratings the network imitates');
      final move = await bot.choose(BotTurn(startFen: kInitialFEN, ucis: const [], position: Chess.initial));
      expect(['e2e4', 'd2d4'], contains(move!.uci));
      expect(mind.predictions.single, (kInitialFEN, 2600, 1400));
      expect(move.worse, isFalse);
    });

    test('the opponent survives a saved game', () {
      const setup = PlaySetup(
        botRating: 1500,
        side: Side.black,
        control: TimeControl.untimed(),
        opponent: Opponent.human,
      );
      expect(PlaySetup.fromJson(setup.toJson()).opponent, Opponent.human);
      expect(PlaySetup.fromJson({...setup.toJson()}..remove('opponent')).opponent, Opponent.coach);
    });
  });

  group('your Shadow', () {
    final phases = ReviewConfig.parse(File('assets/config/review_config.json').readAsStringSync()).phases;

    test('your own moves outweigh the network once you have played them a few times', () {
      const network = [('e2e4', 0.6), ('d2d4', 0.3), ('c2c4', 0.1)];
      expect(blendHabits(network, {}), network);
      final once = blendHabits(network, {'c2c4': 1});
      expect(once.first.$1, 'e2e4', reason: 'one game is a hint, not a habit');
      expect(once.firstWhere((m) => m.$1 == 'c2c4').$2, closeTo((1 + 4 * 0.1) / 5, 1e-9));
      final habit = blendHabits(network, {'c2c4': 6, 'h7h5': 50});
      expect(habit.first.$1, 'c2c4', reason: 'an illegal move in the record is ignored');
      expect(habit.fold<double>(0, (a, m) => a + m.$2), closeTo(1, 1e-9));
    });

    test('knows the phase of a game in progress', () {
      BotTurn turn(List<String> ucis) => BotTurn(startFen: kInitialFEN, ucis: ucis, position: Chess.initial);
      expect(livePhase(turn(const []), phases), GamePhase.opening);
      expect(livePhase(turn(const ['e2e4', 'e7e5', 'g1f3']), phases), GamePhase.opening);
      const kings = BotTurn(startFen: '8/8/4k3/8/8/4K3/4P3/8 w - - 0 1', ucis: [], position: Chess.initial);
      expect(livePhase(kings, phases), GamePhase.endgame);
    });

    test('plays each phase at your rating for it, and your openings', () async {
      final mind = _FakeMind(tier: _full);
      final f = _fingerprint(atMs: 0);
      final rep = Repertoire(Side.black, [
        move(const ['e4'], 'c5', games: 9),
      ]);
      final bot = shadowBot(
        mind: mind,
        fingerprint: f,
        phases: phases,
        control: const TimeControl(Duration(minutes: 10), Duration.zero),
        repertoire: () async => rep,
        random: math.Random(3),
      );
      expect((bot.name, bot.rating), ('Your shadow', 1650));
      final afterE4 = Chess.initial.play(Move.parse('e2e4')!);
      final opening = BotTurn(
        startFen: kInitialFEN,
        ucis: const ['e2e4'],
        position: afterE4,
        timeLeft: const Duration(minutes: 9),
      );
      expect(bot.ratingAt!(opening), 1900, reason: 'openings rating');
      final late = BotTurn(
        startFen: kInitialFEN,
        ucis: const ['e2e4'],
        position: afterE4,
        timeLeft: const Duration(seconds: 20),
      );
      expect(bot.ratingAt!(late), 1900, reason: 'short of time, with no rating for it: the phase\'s');
      final pressed = shadowBot(
        mind: mind,
        fingerprint: MindFingerprint(
          model: f.model,
          atMs: 0,
          moves: f.moves,
          scoredNow: 0,
          minMoves: 40,
          lowest: 600,
          highest: 2600,
          history: const [],
          groups: [
            ...f.groups.where((g) => g.group != 'low_clock'),
            const MindEstimate(group: 'low_clock', moves: 60, rating: 1300, low: 1100, high: 1500, top1: 0.3),
          ],
        ),
        phases: phases,
        control: const TimeControl(Duration(minutes: 10), Duration.zero),
        repertoire: () async => rep,
      );
      expect(pressed.ratingAt!(late), 1300);
      expect(pressed.ratingAt!(opening), 1900);
      const end = BotTurn(startFen: '8/8/4k3/8/8/4K3/4P3/8 w - - 0 1', ucis: [], position: Chess.initial);
      expect(bot.ratingAt!(end), 1650, reason: 'endgames have too few moves: overall');
      final reply = await bot.choose(opening);
      expect(reply!.uci, 'c7c5', reason: 'nine games of c5 outweigh the network');
      expect(mind.predictions.single.$2, 1900);
      expect(mind.personal.single, isTrue, reason: 'plays with your style model');
      expect(mind.lastMoves.single, ['e2e4'], reason: 'the style model reads the moves before');
    });

    test('Next-level you is your Shadow 200 points stronger in every phase', () {
      final bot = shadowBot(
        mind: _FakeMind(tier: _full),
        fingerprint: _fingerprint(atMs: 0),
        phases: phases,
        control: const TimeControl(Duration(minutes: 10), Duration.zero),
        repertoire: () async => Repertoire(Side.black, const []),
        boost: nextLevelBoost,
        name: Opponent.nextLevel.label,
      );
      expect((bot.name, bot.rating), ('Next-level you', 1850));
      final afterE4 = Chess.initial.play(Move.parse('e2e4')!);
      expect(bot.ratingAt!(BotTurn(startFen: kInitialFEN, ucis: const ['e2e4'], position: afterE4)), 2100);
    });
  });

  group('the Nemesis', () {
    final phases = ReviewConfig.parse(File('assets/config/review_config.json').readAsStringSync()).phases;
    const start = BotTurn(startFen: kInitialFEN, ucis: [], position: Chess.initial);

    test('sets the trap you are likeliest to fall for, if it stays sound', () {
      expect(
        pickTrap(['a', 'b', 'c'], [(slip: 0.1, yours: 0.45), (slip: 0.4, yours: 0.55), (slip: 0.9, yours: 0.7)]),
        'b',
        reason: 'c gives you 0.25 expected points more than a: too costly',
      );
      expect(pickTrap(const [], const []), isNull);
    });

    test('asks your slip model about each plausible move and plays the trap', () async {
      final mind = _FakeMind(tier: _full)
        ..trapsFor = const [MindTrap(slip: 0.1, sound: 0.45), MindTrap(slip: 0.4, sound: 0.5)];
      final bot = NemesisBot(
        rating: 1800,
        mind: mind,
        you: 1500,
        phases: phases,
        delays: false,
        random: math.Random(1),
      );
      final m = await bot.choose(start);
      expect(m!.uci, 'd2d4');
      final (fens, ph, elo) = mind.trapQueries.single;
      expect(fens.length, 2, reason: 'g4 is below 5%: not a candidate');
      expect((ph.first, elo), ('opening', 1500));
      expect(mind.predictions.single.$2, 1800);
    });

    test('without a slip model it plays like a person of its rating', () async {
      final mind = _FakeMind(tier: _full);
      final bot = NemesisBot(
        rating: 1800,
        mind: mind,
        you: 1500,
        phases: phases,
        delays: false,
        random: math.Random(1),
      );
      expect(['e2e4', 'd2d4'], contains((await bot.choose(start))!.uci));
    });
  });

  group('the Rival', () {
    final phases = ReviewConfig.parse(File('assets/config/review_config.json').readAsStringSync()).phases;
    OnlineGame game(String white, String black, String moves) => OnlineGame(
      pgn: '[White "$white"]\n[Black "$black"]\n\n$moves *',
      white: white,
      black: black,
      whiteRating: null,
      blackRating: null,
      endedAt: null,
      result: '*',
      timeControl: 'Blitz',
    );

    test('reads only their moves, with phases, and counts their openings once a game', () {
      final study = studyRival(
        [
          game('Rival', 'Someone', '1. e4 e5 2. Nf3 Nc6 3. Bc4 Nf6 4. O-O'),
          game('Other', 'RIVAL', '1. e4 c5 2. Nf3 d6'),
          game('Rival', 'Someone', '1. e4 e6 2. d4 d5'),
          game('A', 'B', '1. d4 d5'),
        ],
        'rival',
        phases,
      );
      expect(study.games, 3, reason: 'the game without them is skipped');
      expect(
        [for (final m in study.moves.where((m) => m.game == 'g0')) m.played],
        ['e2e4', 'g1f3', 'f1c4', 'e1g1'],
        reason: 'castling as the king\'s two-square move',
      );
      expect(study.moves.where((m) => m.game == 'g1').map((m) => m.played), ['c7c5', 'd7d6']);
      expect(study.moves.every((m) => m.phase == 'opening'), isTrue);
      final e4 = study.openings.where((h) => h.uci == 'e2e4').single;
      expect(e4.games, 2);
    });

    test('plays each phase at their rating, with their style and openings', () async {
      final mind = _FakeMind(tier: _full);
      const rival = MindRival(
        name: 'rival',
        site: 'Lichess',
        model: 'maia3-23m',
        atMs: 0,
        games: 25,
        moves: 700,
        groups: [
          MindEstimate(group: 'all', moves: 700, rating: 2100, low: 2000, high: 2200, top1: 0.5),
          MindEstimate(group: 'opening', moves: 200, rating: 2400, low: 2200, high: 2600, top1: 0.6),
        ],
        openings: [MindHabit(epd: 'rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq -', uci: 'd2d4', games: 20)],
      );
      final bot = rivalBot(mind: mind, rival: rival, phases: phases);
      expect((bot.name, bot.rating), ('rival', 2100));
      const start = BotTurn(startFen: kInitialFEN, ucis: [], position: Chess.initial);
      expect(bot.ratingAt!(start), 2400);
      final m = await HumanBot(
        rating: bot.rating,
        mind: mind,
        ratingAt: bot.ratingAt,
        habits: bot.habits,
        asRival: true,
        delays: false,
        random: math.Random(1),
      ).choose(start);
      expect(m!.uci, 'd2d4', reason: 'twenty games of d4 outweigh the network');
      expect(mind.rivalStyle.single, isTrue);
    });

    testWidgets('asks who to study, or shows the rival studied', (tester) async {
      final mind = _FakeMind(tier: _full);
      await tester.pumpWidget(_app(const RivalStudyCard(rival: null), mind));
      expect(find.text('Who is your rival?'), findsOneWidget);
      expect(find.text('Study their games'), findsOneWidget);
      const rival = MindRival(
        name: 'magnus',
        site: 'Lichess',
        model: 'maia3-23m',
        atMs: 0,
        games: 30,
        moves: 900,
        groups: [],
        openings: [],
      );
      await tester.pumpWidget(_app(const RivalStudyCard(rival: rival), mind));
      expect(find.text('magnus'), findsOneWidget);
      expect(find.text('Lichess · 30 games studied'), findsOneWidget);
    });
  });

  group('your style and slips in Progress', () {
    test('say what was found and how it did on new games', () {
      const style = MindStyle(
        train: 500,
        test: 60,
        baseLl: -2.1,
        ll: -1.9,
        baseTop1: 0.31,
        top1: 0.38,
        active: true,
        traits: [
          MindFactor(name: 'capture', size: 0.6),
          MindFactor(name: "answers the last move's threat", size: 0.5),
          MindFactor(name: 'retreat', size: -0.4),
        ],
        clockMoves: 0,
        clockWithoutLl: 0,
        clockWithLl: 0,
        historyMoves: 0,
        historyWithoutLl: 0,
        historyWithLl: 0,
      );
      expect(
        styleText(style),
        "More captures, answering your opponent's last threat, fewer retreats than players of your rating."
        ' On your newest 60 moves it '
        'picks your move first 38% of the time, against 31% without it. Your Shadow plays with it.',
      );
      const slips = MindSlips(
        train: 500,
        test: 60,
        testSlips: 9,
        auc: 0.68,
        ece: 0.04,
        logLoss: 0.4,
        baseLogLoss: 0.45,
        active: true,
        factors: [
          MindFactor(name: 'short of time', size: 2.14),
          MindFactor(name: 'in the opening', size: 0.7),
        ],
      );
      expect(
        slipsText(slips),
        'Likelier short of time (×2.1). Less likely in the opening. On your newest games it '
        'ranks a slip above a good move 68% of the time. The Nemesis uses it.',
      );
      expect(
        styleText(
          const MindStyle(
            train: 500,
            test: 60,
            baseLl: -2.1,
            ll: -2.1,
            baseTop1: 0.31,
            top1: 0.3,
            active: false,
            traits: [],
            clockMoves: 0,
            clockWithoutLl: 0,
            clockWithLl: 0,
            historyMoves: 0,
            historyWithoutLl: 0,
            historyWithLl: 0,
          ),
        ),
        startsWith('Your moves are not yet different enough'),
      );
    });
  });

  group('Coach brain', () {
    void tall(WidgetTester tester) {
      tester.view.physicalSize = const Size(1000, 2600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
    }

    testWidgets('without a model: what it is, which to add, how', (tester) async {
      tall(tester);
      final mind = _FakeMind();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            mindProvider.overrideWithValue(mind),
            deviceMemoryProvider.overrideWith(() => DeviceMemoryNotifier(const DeviceMemory(totalMb: 3000))),
          ],
          child: MaterialApp(theme: buildTheme(), home: const CoachBrainScreen()),
        ),
      );
      await tester.pump();
      expect(find.text('No coach brain yet'), findsOneWidget);
      expect(find.text('Light · recommended'), findsOneWidget, reason: 'under 4 GB of memory');
      expect(find.textContaining('This phone has 2.9 GB of memory'), findsOneWidget);
      expect(find.text('Use a model file I have'), findsOneWidget);
      expect(find.text('Download Light'), findsOneWidget, reason: 'the public release is the default source');
      expect(find.text('10.8 MB from github.com, checked against the published file.'), findsOneWidget);
      expect(find.text('Remove the coach brain'), findsNothing);
      expect(find.textContaining('comes with the app and is used with permission'), findsOneWidget);
    });

    testWidgets('with a model: its speed, and Light suggested when it is slow', (tester) async {
      tall(tester);
      final mind = _FakeMind(tier: _full, bench0: const MindBench(singleMs: 210, batchMs: 120));
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            mindProvider.overrideWithValue(mind),
            deviceMemoryProvider.overrideWith(() => DeviceMemoryNotifier(const DeviceMemory(totalMb: 8000))),
          ],
          child: MaterialApp(theme: buildTheme(), home: const CoachBrainScreen()),
        ),
      );
      await tester.pump();
      expect(find.text('Full model'), findsOneWidget);
      expect(find.text('Full · recommended'), findsOneWidget);
      await tester.tap(find.text('Measure its speed'));
      await tester.pump();
      await tester.pump();
      expect(find.text('210 ms a move'), findsOneWidget);
      expect(find.textContaining('The Light one will feel quicker'), findsOneWidget);
    });
  });

  group('The rating you play like', () {
    testWidgets('asks for the coach brain when there is none', (tester) async {
      await tester.pumpWidget(_app(const FingerprintGroup(), _FakeMind()));
      await tester.pump();
      expect(find.text('Add the coach brain'), findsOneWidget);
    });

    testWidgets('shows each phase with its range, and what is still unknown', (tester) async {
      final now = DateTime(2026, 6, 10);
      final mind = _FakeMind(
        tier: _full,
        saved: _fingerprint(atMs: now.millisecondsSinceEpoch),
      );
      await tester.pumpWidget(_app(FingerprintGroup(now: () => now), mind));
      await tester.pump();
      expect(find.text('1650'), findsOneWidget);
      expect(find.text('Likely 1500 to 1800. Its first choice for 47% of your moves.'), findsOneWidget);
      expect(find.text('Likely 1650 to 2600+ · 90 moves'), findsOneWidget);
      expect(find.text('Still learning: 30 of 40 moves'), findsOneWidget);
      expect(find.text('Short of time'), findsNothing, reason: 'no clock data at all: not shown');
      expect(find.textContaining('1450 → 1650'), findsOneWidget);
      expect(mind.fingerprints, 0, reason: 'fresh: not measured again on its own');
      await tester.tap(find.text('Measure again'));
      await tester.pump();
      expect(mind.fingerprints, 1);
    });

    testWidgets('a week-old fingerprint is measured again on its own', (tester) async {
      final now = DateTime(2026, 6, 10);
      final old = now.subtract(const Duration(days: 8));
      final mind = _FakeMind(
        tier: _full,
        saved: _fingerprint(atMs: old.millisecondsSinceEpoch),
      );
      await tester.pumpWidget(_app(FingerprintGroup(now: () => now), mind));
      await tester.pump();
      await tester.pump();
      expect(mind.fingerprints, 1);
    });

    testWidgets('a fingerprint from the other model is not shown as current', (tester) async {
      final now = DateTime(2026, 6, 10);
      final mind = _FakeMind(
        tier: _light,
        saved: _fingerprint(atMs: now.millisecondsSinceEpoch),
      );
      await tester.pumpWidget(_app(FingerprintGroup(now: () => now), mind));
      await tester.pump();
      expect(find.text('Measure the rating you play like'), findsOneWidget);
      expect(find.text('1650'), findsNothing);
    });
  });

  group('At your level', () {
    testWidgets('what people at the rating play, and how rare your move and the best are', (tester) async {
      final mind = _FakeMind(tier: _full);
      await tester.pumpWidget(
        _app(AtYourLevel(before: Chess.initial, played: 'g2g4', best: 'e2e4', rating: 1500), mind),
      );
      await tester.pump();
      await tester.pump();
      expect(
        find.text(
          'Players at 1500: e4 60%, d4 38%, g4 2%. Your g4: 2% of them. The best, e4: 60%, which most of them find.',
        ),
        findsOneWidget,
      );
      expect(mind.predictions.single.$2, 1500);
    });

    test('the realistic move is the likeliest of the nearly-best ones', () {
      final probs = {'e2e4': 0.03, 'g1f3': 0.41, 'd2d4': 0.5, 'b1c3': 0.2};
      double prob(String u) => probs[u] ?? 0;
      final r = realisticMove(const [('e2e4', 0.62), ('g1f3', 0.60), ('d2d4', 0.50), ('b1c3', 0.61)], prob)!;
      expect(r.$1, 'g1f3', reason: 'd4 is likelier but gives up 0.12');
      expect(r.$2, closeTo(0.02, 1e-9));
      expect(
        realisticMove(const [('e2e4', 0.62), ('g1f3', 0.61)], (u) => u == 'e2e4' ? 0.3 : 0.35),
        isNull,
        reason: 'the best is about as findable',
      );
      expect(realisticMove(const [('e2e4', 0.62)], prob), isNull);
    });

    testWidgets('names the realistic move when the best is a hard find', (tester) async {
      final mind = _FakeMind(tier: _full);
      await tester.pumpWidget(
        _app(
          AtYourLevel(
            before: Chess.initial,
            played: 'g2g4',
            best: 'g2g4',
            rating: 1500,
            candidates: const [('g2g4', 0.56), ('e2e4', 0.55), ('d2d4', 0.40)],
          ),
          mind,
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(
        find.textContaining(
          'Realistic at this level: e4, which 60% of them find, for only 1% of a point less than the best.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('says nothing without the coach brain', (tester) async {
      final mind = _FakeMind();
      await tester.pumpWidget(
        _app(AtYourLevel(before: Chess.initial, played: 'e2e4', best: 'e2e4', rating: 1500), mind),
      );
      await tester.pump();
      expect(find.text('At your level'), findsNothing);
      expect(mind.predictions, isEmpty);
    });
  });
}
