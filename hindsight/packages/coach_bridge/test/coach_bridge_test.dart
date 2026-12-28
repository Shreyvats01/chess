// Drives the real Rust coach through the generated bindings. Needs the
// host library: `cargo build -p coach_api` in hindsight/rust (or set
// COACH_API_LIB to the built libcoach_api). Skipped when it is missing.
import 'dart:io';

import 'package:coach_bridge/coach_bridge.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';

String? _library() {
  final env = Platform.environment['COACH_API_LIB'];
  if (env != null) return env;
  final name = Platform.isMacOS ? 'libcoach_api.dylib' : 'libcoach_api.so';
  for (final mode in ['debug', 'release']) {
    final f = File('../../rust/target/$mode/$name');
    if (f.existsSync()) return f.absolute.path;
  }
  return null;
}

// Lichess-format rows: the opponent's move, then a knight fork that
// wins the rook on a8.
final _csv = [
  'PuzzleId,FEN,Moves,Rating,RatingDeviation,Popularity,NbPlays,Themes,GameUrl,OpeningTags',
  for (final (i, rating) in const [1000, 1200, 1400, 1100, 1150, 1250].indexed)
    't000$i,r2k4/8/8/3N4/8/8/8/4K3 b - - 0 1,d8e8 d5c7 e8d7 c7a8,$rating,75,90,500,fork short,https://lichess.org/$i,',
  '',
].join('\n');

Clock _at(DateTime t) => Clock(nowMs: t.millisecondsSinceEpoch, utcOffsetMin: 0);

const _fork = 'r3k3/8/8/3N4/8/8/8/4K3 w - - 0 1';
const _beforeFork = 'r2k4/8/8/3N4/8/8/8/4K3 b - - 0 1';

/// A game in which the player missed that fork.
GameDigest _missedFork(String id, {String? opponent}) => GameDigest(
  id: id,
  site: 'test',
  side: 'white',
  opponent: opponent,
  result: 0,
  plies: 40,
  openingPlies: const [],
  moves: const [],
  moments: const [
    Moment(
      ply: 21,
      fen: _fork,
      prevFen: _beforeFork,
      prevMove: 'd8e8',
      played: 'e1e2',
      best: 'd5c7',
      bestLine: ['d5c7', 'e8d7', 'c7a8'],
      punishLine: [],
      accepted: [],
      epBefore: 0.5,
      epLoss: 0.35,
      onlyMoveGap: 0.3,
      class_: 'mistake',
      phase: 'middlegame',
      kind: 'mistake',
      note: 'You missed a fork.',
      extra: false,
    ),
  ],
);

void main() {
  final lib = _library();
  late Directory dir;

  setUpAll(() async {
    if (lib == null) return;
    await RustLib.init(externalLibrary: ExternalLibrary.open(lib));
    dir = Directory.systemTemp.createTempSync('coach_bridge_test');
  });

  tearDownAll(() async {
    if (lib == null) return;
    await closeCoach();
    dir.deleteSync(recursive: true);
  });

  test('imports a library, trains and learns from a game', () async {
    final csv = File('${dir.path}/puzzles.csv')..writeAsStringSync(_csv);
    final pack = '${dir.path}/puzzles_full.sqlite';
    final updates = await importLibrary(
      input: csv.path,
      output: pack,
      size: LibrarySize.best,
      sourceName: 'test.csv',
      builtAt: '2026-01-01',
    ).toList();
    expect(updates.last.done, isTrue);
    expect(updates.last.kept, 6);

    await openCoach(dbPath: '${dir.path}/coach.sqlite', fullPack: pack, seed: 1);
    expect((await packs()).single.count, 6);
    expect((await trainThemes()).map((t) => t.key), contains('fork'));

    final now = DateTime.utc(2026, 3, 2, 12);
    final drill = await nextDrill(kind: TrainKind.adaptive, rushIndex: 0, clock: _at(now));
    expect(drill, isNotNull);
    expect(drill!.kind, DrillKind.puzzle);
    expect(drill.puzzle!.moves.first, 'd8e8');
    expect(drill.idea, isNotEmpty);

    final fb = await recordDrill(
      drillId: drill.id,
      result: const DrillResult(success: true, ms: 9000, hints: 0),
      clock: _at(now.add(const Duration(seconds: 10))),
    );
    expect(fb.xp, greaterThan(0));
    expect(fb.ratingAfter, greaterThan(fb.ratingBefore!));

    final report = await ingestGame(game: _missedFork('g1'), clock: _at(now.add(const Duration(hours: 1))));
    expect(report.mistakes, 1);
    expect(report.cardsCreated, 1);
    expect(report.costs.map((c) => c.skill), contains('forks'));

    final drills = await gameDrills(gameId: 'g1');
    expect(drills.single.kind, DrillKind.card);
    expect(drills.single.note, 'You missed a fork.');

    final t = await today(clock: _at(now.add(const Duration(hours: 2))));
    expect(t.xpToday, greaterThan(0));
    expect(t.games, 1);
    expect(t.coachLine, isNotEmpty);

    final p = await progress(clock: _at(now.add(const Duration(hours: 2))));
    expect(p.puzzles, 1);
    expect(p.cards, 1);
    expect(p.skills, isNotEmpty);
    expect(themeTexts(keys: ['fork', 'nope']).single.name, 'Fork');
  }, skip: lib == null ? 'libcoach_api not built' : false);

  test('endgames: the catalogue, a drill, its stars and the tablebase', () async {
    final now = DateTime.utc(2026, 3, 3, 12);
    final list = await endgames(clock: _at(now));
    expect(list.map((e) => e.id), contains('kqk-centre'));
    final e = list.firstWhere((e) => e.id == 'kqk-centre');
    expect((e.goal, e.judge, e.stars, e.due), (EndgameGoal.win, EndgameJudge.tablebase, 0, false));

    final drill = await endgameDrill(id: 'kqk-centre', clock: _at(now));
    expect(drill.kind, DrillKind.endgame);
    expect(drill.puzzle!.fen, e.fen);
    final fb = await recordDrill(
      drillId: drill.id,
      result: const DrillResult(success: true, ms: 60000, hints: 0),
      clock: _at(now.add(const Duration(minutes: 1))),
    );
    expect(fb.nextReviewDays, greaterThan(0));
    final after = (await endgames(
      clock: _at(now.add(const Duration(minutes: 2))),
    )).firstWhere((e) => e.id == 'kqk-centre');
    expect((after.stars, after.attempts), (3, 1));

    final p = (await tablebaseProbe(fen: e.fen))!;
    expect((p.ending, p.outcome, p.plies), (Ending.kqk, TbOutcome.win, 13));
    expect(p.moves.first.uci, 'h1c6');
    expect(await tablebaseProbe(fen: '8/8/8/3k4/8/8/8/R3K2R w - - 0 1'), isNull);
  }, skip: lib == null ? 'libcoach_api not built' : false);

  test('openings: a costly move joins the tree and becomes a card, once per game', () async {
    final now = DateTime.utc(2026, 3, 4, 12);
    const start = 'rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1';
    const e4 = 'rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR b KQkq - 0 1';
    const e5 = 'rnbqkbnr/pppp1ppp/8/4p3/4P3/8/PPPP1PPP/RNBQKBNR w KQkq - 0 2';
    GameDigest game(String id) => GameDigest(
      id: id,
      site: 'test',
      side: 'white',
      plies: 30,
      moments: const [],
      moves: const [
        MoveFact(
          ply: 3,
          fen: e5,
          played: 'd1h5',
          best: 'g1f3',
          epBefore: 0.52,
          epLoss: 0.09,
          class_: 'mistake',
          phase: 'opening',
        ),
      ],
      openingPlies: const [
        OpeningPly(
          ply: 1,
          fen: start,
          uci: 'e2e4',
          san: 'e4',
          mine: true,
          book: true,
          epLoss: 0,
          best: 'e2e4',
          accepted: [],
          reply: [],
        ),
        OpeningPly(ply: 2, fen: e4, uci: 'e7e5', san: 'e5', mine: false, book: true, accepted: [], reply: []),
        OpeningPly(
          ply: 3,
          fen: e5,
          uci: 'd1h5',
          san: 'Qh5',
          mine: true,
          book: false,
          epLoss: 0.09,
          best: 'g1f3',
          accepted: ['b1c3'],
          kind: 'queen',
          reply: ['b8c6', 'f1c4'],
        ),
      ],
    );
    expect(await backfillGame(game: game('o1'), clock: _at(now)), 1);
    expect(
      await backfillGame(game: game('o1'), clock: _at(now)),
      0,
      reason: 'each game counts once',
    );

    final tree = await openingTree(side: 'white');
    expect(
      tree.map((m) => (m.san, m.mine, m.games)),
      unorderedEquals([('e4', true, 1), ('e5', false, 1), ('Qh5', true, 1)]),
    );
    final qh5 = tree.firstWhere((m) => m.san == 'Qh5');
    expect((qh5.leak, qh5.best), (true, 'g1f3'));
    expect(qh5.accepted, ['b1c3']);
    expect((qh5.kind, qh5.game, qh5.ply), ('queen', 'o1', 3));
    expect(qh5.reply, ['b8c6', 'f1c4']);
    expect(qh5.avgLoss, closeTo(0.09, 1e-9));
    expect(qh5.fen, 'rnbqkbnr/pppp1ppp/8/4p3/4P3/8/PPPP1PPP/RNBQKBNR w KQkq -');
    expect(tree.firstWhere((m) => m.san == 'e4').leak, isFalse);
    expect(await openingTree(side: 'black'), isEmpty);

    final drill = (await openingDrill(side: 'white', fen: e5))!;
    expect(drill.puzzle!.fen, e4, reason: 'the card starts with the opponent\'s move');
    expect(drill.accepted, ['b1c3']);
    expect(await openingDrill(side: 'white', fen: e4), isNull);
    expect(await openingDrill(side: 'black', fen: e5), isNull);
    final fb = await recordDrill(
      drillId: drill.id,
      result: const DrillResult(success: true, ms: 8000, hints: 0),
      clock: _at(now.add(const Duration(minutes: 1))),
    );
    expect(fb.nextReviewDays, greaterThan(0));

    // The same mistake in a later game: counted twice, and the card is due again.
    expect(await backfillGame(game: game('o2'), clock: _at(now.add(const Duration(minutes: 2)))), 1);
    expect((await openingTree(side: 'white')).firstWhere((m) => m.san == 'Qh5').games, 2);

    // How the opening goes: these two games are not enough to say.
    for (final (id, result) in [('r1', 0.0), ('r2', 1.0)]) {
      await ingestGame(
        game: GameDigest(
          id: id,
          site: 'test',
          side: 'white',
          opening: 'Nimzowitsch-Larsen Attack: $id',
          result: result,
          opponent: 'Eve',
          plies: 30,
          moments: const [],
          moves: const [],
          openingPlies: const [],
        ),
        clock: _at(now),
      );
    }
    final larsen = (await openingRecords(
      side: 'white',
      clock: _at(now),
    )).firstWhere((r) => r.name == 'Nimzowitsch-Larsen Attack');
    expect((larsen.games, larsen.wins, larsen.losses, larsen.verdict), (2, 1, 1, OpeningVerdict.new_));
    expect(larsen.variations, hasLength(2));
    expect(larsen.latest.map((g) => g.opponent), ['Eve', 'Eve']);
    expect(await openingRecords(side: 'black', clock: _at(now)), isNot(contains(larsen)));

    // Each game's moves are on record once.
    final slips = (await progress(clock: _at(now.add(const Duration(minutes: 3))))).slips;
    expect((slips.moves, slips.needed), (2, 300));
    expect(slips.patterns, isEmpty);
    expect(slips.mistakeRate, 1.0);
  }, skip: lib == null ? 'libcoach_api not built' : false);

  // Runs after the openings test, so two moves are on record. The model part
  // needs MAIA3_DIR (a folder with the published Maia-3 files), as the Rust
  // golden tests do.
  test('the mind: refuses unknown files, predicts, and scores each move once', () async {
    final tiers = await mindTiers();
    expect(tiers.map((t) => t.id), ['maia3-5m', 'maia3-23m']);
    expect(await mindLoaded(), isNull);
    final junk = File('${dir.path}/junk.onnx')..writeAsStringSync('hello');
    await expectLater(
      mindIdentify(path: junk.path),
      throwsA(predicate((e) => '$e'.contains('not a known Maia-3 model'))),
    );
    await expectLater(mindLoad(path: junk.path, threads: 1), throwsA(anything));
    await expectLater(
      mindPredict(fen: 'k7/8/8/8/8/8/8/K7 w - - 0 1', eloSelf: 1500, eloOppo: 1500, top: 3),
      throwsA(anything),
    );
    expect(await mindSavedFingerprint(), isNull);

    final models = Platform.environment['MAIA3_DIR'];
    if (models == null) return;
    final tier = await mindLoad(path: '$models/maia3-5m.fp16.onnx', threads: 2);
    expect((tier.id, (await mindLoaded())?.id), ('maia3-5m', 'maia3-5m'));
    final p = await mindPredict(
      fen: 'rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1',
      eloSelf: 800,
      eloOppo: 800,
      top: 3,
    );
    expect(p.moves.first.uci, 'e2e4');
    expect(p.moves.length, 3);
    expect(p.win + p.draw + p.loss, closeTo(1, 1e-4));

    final now = DateTime.utc(2026, 3, 5).millisecondsSinceEpoch;
    final first = await mindFingerprint(limit: 500, nowMs: now);
    expect((first.moves, first.scoredNow, first.minMoves), (2, 2, 40));
    expect(first.groups.firstWhere((g) => g.group == 'all').rating, isNull, reason: 'too few moves to claim anything');
    expect(await mindProgress(), 1.0);
    final again = await mindFingerprint(limit: 500, nowMs: now + 1000);
    expect(again.scoredNow, 0, reason: 'scores are kept per model');
    expect((await mindSavedFingerprint())!.atMs, now + 1000);
    expect((again.style, again.slips), (null, null), reason: 'too few moves for personal models');
    final asYou = await mindPredictAsYou(
      fen: 'rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1',
      eloSelf: 800,
      eloOppo: 800,
      lowClock: false,
      lastMoves: const [],
      top: 3,
    );
    expect(
      [for (final m in asYou.moves) m.uci],
      [for (final m in p.moves) m.uci],
      reason: 'no style model: the network as is',
    );
    expect(
      await mindTraps(
        fens: const ['k7/8/8/8/8/8/8/K6R b - - 0 1'],
        phases: const ['endgame'],
        elo: 1500,
        lowClock: false,
      ),
      isNull,
      reason: 'no slip model in use',
    );
    final rival = await mindRival(
      name: 'rival',
      site: 'Lichess',
      moves: const [
        MindGameMove(
          game: 'g0',
          fen: 'rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1',
          played: 'e2e4',
          phase: 'opening',
        ),
        MindGameMove(game: 'g0', fen: 'not a position', played: 'e2e4', phase: 'opening'),
      ],
      openings: const [MindHabit(epd: 'rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq -', uci: 'e2e4', games: 1)],
      nowMs: now,
    );
    expect((rival.moves, rival.games, rival.style), (1, 1, null), reason: 'the unreadable move is left out');
    expect((await mindSavedRival())!.openings.single.uci, 'e2e4');
    final asRival = await mindPredictAsRival(
      fen: 'rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1',
      eloSelf: 800,
      eloOppo: 800,
      lastMoves: const ['d2d4', 'd7d5'],
      top: 3,
    );
    expect(asRival.moves.first.uci, 'e2e4');

    // The player's mistakes: read once each, then compared by how they look.
    Future<String?> known() => knownChance(
      fen: _fork,
      prevFen: _beforeFork,
      prevMove: 'd8e8',
      bestLine: const ['d5c7', 'e8d7', 'c7a8'],
      epBefore: 0.5,
      gap: 0.3,
    );
    expect(await known(), isNull, reason: 'nothing read yet');
    await ingestGame(
      game: _missedFork('g2', opponent: 'Ann'),
      clock: _at(DateTime.utc(2026, 3, 6)),
    );
    expect(await lookalikes(game: 'g2', ply: 21), isEmpty);
    expect(await mindReadMoments(limit: 1), 1);
    expect(await mindReadMoments(limit: 8), 1);
    expect(await mindReadMoments(limit: 8), 0);
    final alike = (await lookalikes(game: 'g2', ply: 21)).single;
    expect((alike.key, alike.game, alike.ply), ('missed:fork', 'g1', 21));
    expect(alike.similarity, closeTo(1, 1e-3), reason: 'the same position');
    expect(await known(), 'missed:fork');
    final again2 = (await mindDejaVu(fen: _fork, key: 'missed:fork'))!;
    expect((again2.game, again2.opponent, again2.best), ('g2', 'Ann', 'd5c7'), reason: 'the later of two as close');
    expect(await mindDejaVu(fen: _fork, key: 'missed:pin'), isNull);
    expect(
      await mindDejaVu(fen: 'rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1', key: 'missed:fork'),
      isNull,
    );

    // Practice for a habit starts with the puzzles most like the mistakes.
    await ingestGame(game: _missedFork('g3'), clock: _at(DateTime.utc(2026, 3, 7)));
    final clock = _at(DateTime.utc(2026, 8, 7)); // The puzzles may be served again.
    final habit = (await habits()).habits.firstWhere((h) => h.key == 'missed:fork');
    final session = await startHabit(key: habit.key, clock: clock);
    expect(await mindRankPractice(session: session.id, clock: clock), inInclusiveRange(2, 6));
    expect(
      await mindRankPractice(session: session.id, clock: clock),
      0,
      reason: 'done already',
    );
    await mindUnload();
    expect(await mindLoaded(), isNull);
  }, skip: lib == null ? 'libcoach_api not built' : false);

  test('play-outs: where a game turned, played on and due again', () async {
    final now = DateTime.utc(2026, 7, 26, 9);
    await openCoach(dbPath: '${dir.path}/playouts.sqlite', seed: 1);
    expect(await playouts(clock: _at(now)), isEmpty);
    await ingestGame(
      game: const GameDigest(
        id: 'thrown',
        site: 'test',
        side: 'white',
        opponent: 'Anna',
        result: 0,
        plies: 60,
        openingPlies: [],
        moments: [],
        moves: [
          MoveFact(
            ply: 41,
            fen: _fork,
            played: 'e1e2',
            best: 'd5c7',
            epBefore: 0.9,
            epLoss: 0.4,
            class_: 'blunder',
            phase: 'middlegame',
          ),
        ],
      ),
      clock: _at(now),
    );
    final p = (await playouts(clock: _at(now))).single;
    expect((p.id, p.goal, p.fen, p.played, p.opponent), ('playout:thrown:41', PlayoutGoal.win, _fork, 'e1e2', 'Anna'));
    expect((p.skill, p.attempts, p.due), ('conversion', 0, false));
    final drill = await playoutDrill(id: p.id, clock: _at(now));
    expect((drill.kind, drill.puzzle!.fen), (DrillKind.playout, _fork));
    final fb = await recordDrill(
      drillId: drill.id,
      result: const DrillResult(success: false, ms: 90000, hints: 1),
      clock: _at(now.add(const Duration(minutes: 2))),
    );
    expect(fb.nextReviewDays, isNotNull);
    final later = (await playouts(clock: _at(now.add(Duration(days: fb.nextReviewDays!.ceil()))))).single;
    expect((later.attempts, later.passed, later.due), (1, false, true));
    await expectLater(playoutDrill(id: 'playout:other:1', clock: _at(now)), throwsA(anything));
  }, skip: lib == null ? 'libcoach_api not built' : false);

  test('badges: a ladder each, news once, and the proof of a step', () async {
    final now = _at(DateTime.utc(2026, 7, 26, 9));
    await openCoach(dbPath: '${dir.path}/badges.sqlite', seed: 1);
    final before = await moments(clock: now);
    expect(before.first, isTrue);
    expect(before.news, isEmpty);
    final played = _missedFork('won', opponent: 'Anna');
    await ingestGame(
      game: GameDigest(
        id: 'won',
        site: 'lichess',
        side: 'white',
        opponent: 'Anna',
        result: 1,
        plies: 60,
        openingPlies: const [],
        moves: const [],
        moments: played.moments,
        mode: 'own',
      ),
      clock: now,
    );
    expect((await markReviewed(game: 'won', clock: now))?.xp, 15);
    expect(
      await markReviewed(game: 'won', clock: now),
      isNull,
      reason: 'one review of a game pays',
    );
    final all = await badges();
    expect(all, hasLength(13));
    expect(all.every((b) => b.ladder.length == 18), isTrue);
    final clean = all.firstWhere((b) => b.id == 'clean_game');
    expect((clean.value, clean.step, clean.rank?.piece, clean.rank?.thirds), (1, 1, Piece.pawn, 1));
    final news = await moments(clock: now);
    expect(news.first, isFalse);
    expect(news.news.map((n) => n.id), unorderedEquals(['clean_game', 'reviewer']));
    final day = await quests(clock: now);
    expect(day.quests.first.kind, QuestKind.session);
    expect((day.month.year, day.month.month, day.month.earned), (2026, 7, false));
    expect((day.envelope?.need, day.envelope?.opened), (1, false), reason: 'a day of one quest');
    expect(await openEnvelope(clock: now), isNull, reason: 'its quest comes first');
    expect((await album()).moves, isEmpty);
    final home = await today(clock: now);
    expect((home.level.xp, home.race.xp, home.week.length), (15, 15, 7));
    expect((home.trained, home.milestone, home.freezeIn), (false, 3, 7));
    await seeMoments(clock: now);
    expect((await moments(clock: now)).news, isEmpty);
    expect(await records(clock: now), isEmpty);
    expect(await badgesShown(), isTrue);
    await showBadges(shown: false);
    expect(await badgesShown(), isFalse);
    final proof = await badgeProof(id: 'clean_game', step: 1);
    expect((proof.single.title, proof.single.detail, proof.single.game), ('Anna', 'Won', 'won'));
  });

  test('a plan: asked for, seen first, started, changed and stopped', () async {
    final now = _at(DateTime.utc(2026, 11, 2, 9));
    await openCoach(dbPath: '${dir.path}/plan.sqlite', seed: 1);
    final asked = await planOptions(clock: now);
    expect(asked.wants.map((w) => w.want), unorderedEquals(Want.values));
    expect(asked.informed, isFalse);
    const intake = Intake(want: Want.endgames, days: 0x15, minutes: 20, weeks: 4, cue: 'After dinner', remindAt: 1170);
    final seen = await previewPlan(intake: intake, clock: now);
    expect(seen.weeks.map((w) => w.purpose), Purpose.values);
    expect((seen.goals.first.main, seen.check), (true, true));
    expect(await currentPlan(clock: now), isNull);

    final plan = await startPlan(intake: intake, clock: now);
    expect((plan.status, plan.week, plan.trainsToday, plan.checkDue), (PlanStatus.active, 1, true, false));
    expect(plan.weeks.first.tasks, isNotEmpty);
    expect(await checkWeek(feel: Feel.right, clock: now), isNull);
    // Monday, Wednesday and Friday, half past seven in the evening.
    final said = await reminders(clock: now);
    expect(said.length, 5);
    expect(said.map((r) => r.day - said.first.day), [0, 2, 4, 7, 9]);
    expect(said.every((r) => r.minute == 1170 && r.title.isNotEmpty && r.text.isNotEmpty), isTrue);
    expect((await setPlanDays(days: 0x1F, clock: now))!.intake.days, 0x1F);
    expect((await setPlanMinutes(minutes: 10, clock: now))!.intake.minutes, 10);
    final at = await setPlanTime(cue: 'Before bed', clock: now);
    expect((at!.intake.cue, at.intake.remindAt), ('Before bed', null));
    expect(await reminders(clock: now), isEmpty);
    expect((await movePlan(step: PlanStep.pause, clock: now))!.status, PlanStatus.paused);
    expect((await movePlan(step: PlanStep.resume, clock: now))!.status, PlanStatus.active);
    expect((await planReport(id: plan.id, clock: now)).trained, 0);
    expect(await movePlan(step: PlanStep.stop, clock: now), isNull);
    expect(await finishedPlans(), isEmpty);
  });

  test('a backup: the open coach copied, checked, and opened in its place', () async {
    final live = '${dir.path}/backup_live.sqlite', copy = '${dir.path}/backup_copy.sqlite';
    await openCoach(dbPath: live, seed: 1);
    await setGoalXp(xp: 100);
    await ingestGame(game: _missedFork('b1'), clock: _at(DateTime.utc(2026, 3, 1)));
    final info = await snapshotCoach(to: copy);
    expect(info.games, 1);
    expect(info.schema, greaterThan(6));
    await setGoalXp(xp: 20);

    // Checked while the coach stays open, then put in its place.
    expect((await checkSnapshot(path: copy)).games, 1);
    expect(await goalXp(), 20);
    await closeCoach();
    await openCoach(dbPath: copy, seed: 1);
    expect(await goalXp(), 100);
    expect((await habits()).games, 1);

    final other = File('${dir.path}/other')..writeAsStringSync('1. e4 e5 *');
    await expectLater(
      checkSnapshot(path: other.path),
      throwsA(predicate((e) => '$e'.contains('not a Hindsight backup'))),
    );
  }, skip: lib == null ? 'libcoach_api not built' : false);
}
