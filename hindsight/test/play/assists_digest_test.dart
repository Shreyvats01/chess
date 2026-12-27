import 'dart:convert';
import 'dart:io' as io;

import 'package:dartchess/dartchess.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/coach/coach_service.dart';
import 'package:hindsight/coach/game_digest.dart';
import 'package:hindsight/play/assists.dart';
import 'package:hindsight/play/game_record.dart';
import 'package:review_core/review_core.dart';
import 'package:shared_preferences/shared_preferences.dart';

String _fixture(String name) => io.File('packages/review_core/test/fixtures/$name').readAsStringSync();

void main() {
  final config = ReviewConfig.parse(io.File('assets/config/review_config.json').readAsStringSync());
  final book = MemoryOpeningBook.fromTsv(io.File('assets/openings/named_lines.tsv').readAsStringSync());
  final game = importPgn(_fixture('beginner_500.pgn'));
  final analysis = GameAnalysis.fromJson((jsonDecode(_fixture('beginner_500.analysis.json')) as Map).cast());
  final review = GameReviewer(config: config, book: book).review(game, analysis, const ReviewSettings());

  /// The side with a found moment, and that moment's ply.
  (Side, int) found() {
    for (final side in Side.values) {
      final m = trainingMoments(
        game,
        review,
        analysis,
        side,
        winProbability: config.winProbability,
      ).where((m) => m.kind == MomentKind.found).firstOrNull;
      if (m != null) return (side, m.ply);
    }
    fail('the fixture has no found moment');
  }

  CaughtBlunder caught(int ply) => CaughtBlunder(
    ply: ply,
    fen: game.plies[ply - 1].before.fen,
    prevFen: game.plies[ply - 2].before.fen,
    prevMove: game.plies[ply - 2].uci,
    played: 'a2a3',
    best: game.plies[ply - 1].uci,
    bestLine: [game.plies[ply - 1].uci],
    punishLine: const [],
    accepted: const [],
    epBefore: 0.6,
    epLoss: 0.3,
    onlyMoveGap: 0.2,
    moveClass: 'blunder',
    motif: 'hanging',
    clockMs: 61000,
    note: 'The blunder check stopped a3.',
  );

  GameDigest digest(Side side, GameAssists? assists) =>
      digestGame(id: 'g', game: game, review: review, analysis: analysis, side: side, config: config, assists: assists);

  test('a move found after help earns no credit; caught blunders are learned', () {
    final (side, ply) = found();
    final plain = digest(side, null);
    expect(plain.moments.any((m) => m.kind == 'found' && m.ply == ply), isTrue);
    expect(plain.moments.any((m) => m.kind == 'caught'), isFalse);

    final helped = digest(side, GameAssists(helped: {ply}, caught: [caught(ply)]));
    expect(helped.moments.any((m) => m.kind == 'found' && m.ply == ply), isFalse);
    final c = helped.moments.singleWhere((m) => m.kind == 'caught');
    expect(c.ply, ply);
    expect(c.played, 'a2a3');
    expect(c.class_, 'blunder');
    expect(c.phase, review.moves.firstWhere((m) => m.ply == ply).phase.name);
    expect(c.clockMs, 61000);
    // Everything else is unchanged.
    expect(
      helped.moments.where((m) => m.kind == 'mistake').length,
      plain.moments.where((m) => m.kind == 'mistake').length,
    );
  });

  test('think times come from the clocks and the increment', () {
    ImportedGame withClocks(String control) => importPgn(
      '[Event "x"]\n[UTCDate "2026.03.01"]\n[UTCTime "10:20:30"]\n[TimeControl "$control"]\n\n'
      '1. e4 { [%clk 0:05:01] } e5 { [%clk 0:04:50] } 2. Nf3 { [%clk 0:04:33] } Nc6 { [%clk 0:05:30] } '
      '3. Bb5 { [%clk 0:04:30] } a6 *',
    );
    final g = withClocks('300+3');
    expect(thinkTimes(g, Side.white), {1: 2000, 3: 31000, 5: 6000});
    // A clock that gained time says nothing; a missing one breaks the chain.
    expect(thinkTimes(g, Side.black), {2: 13000});
    expect(thinkTimes(withClocks('40/7200:3600'), Side.white), isEmpty);
    expect(thinkTimes(withClocks('?'), Side.white), isEmpty);
    expect(incrementMs('180+0'), 0);
    expect(incrementMs('600'), 0);
    expect(playedMs(g), DateTime.utc(2026, 3, 1, 10, 20, 30).millisecondsSinceEpoch);
    expect(playedMs(importPgn('[Date "2026.03.01"]\n\n1. e4 *')), DateTime.utc(2026, 3).millisecondsSinceEpoch);
    expect(playedMs(importPgn('[Date "2026.??.??"]\n\n1. e4 *')), isNull);
  });

  test('finds past the credited three are kept, unless help is unknown', () {
    final fixture = importPgn(_fixture('long_annotated.pgn'));
    final a = GameAnalysis.fromJson((jsonDecode(_fixture('long_annotated.analysis.json')) as Map).cast());
    final r = GameReviewer(config: config, book: book).review(fixture, a, const ReviewSettings());
    GameDigest of(Side side, {bool unknown = false}) =>
        digestGame(id: 'g', game: fixture, review: r, analysis: a, side: side, config: config, assistsUnknown: unknown);
    final side = Side.values.firstWhere((s) => of(s).moments.any((m) => m.extra), orElse: () => fail('no extras'));
    final all = of(side).moments;
    final known = of(side, unknown: true).moments;
    expect(known, hasLength(all.where((m) => !m.extra).length));
    expect(all.where((m) => m.extra).every((m) => m.kind == 'found'), isTrue);
  });

  test('a game against a bot says so, and whether it was played without help', () {
    expect((digest(Side.white, null).mode, digest(Side.white, null).unaided), ('own', null));
    final bot = ImportedGame(
      headers: {...game.headers, hindsightPlayerTag: 'White'},
      start: game.start,
      plies: game.plies,
      pgn: game.pgn,
    );
    GameDigest of(GameAssists? assists) => digestGame(
      id: 'g',
      game: bot,
      review: review,
      analysis: analysis,
      side: Side.white,
      config: config,
      assists: assists,
    );
    expect((of(null).mode, of(null).unaided), ('bot', null));
    expect(of(const GameAssists(unaided: true, strength: 1480)).unaided, isTrue);
    expect(of(const GameAssists(unaided: true, strength: 1480)).botStrength, 1480);
    expect(of(const GameAssists(unaided: false)).unaided, isFalse);
  });

  test('the help record round-trips and is kept per game', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    expect(GameAssists.load(prefs, 'x'), isNull);
    await const GameAssists().save(prefs, 'x');
    expect(GameAssists.load(prefs, 'x'), isNull, reason: 'nothing to keep');
    await const GameAssists(unaided: true).save(prefs, 'y');
    expect(GameAssists.load(prefs, 'y')!.unaided, isTrue, reason: 'no help at all is worth knowing');
    await GameAssists(helped: {3, 9}, caught: [caught(10)], hints: 2).save(prefs, 'x');
    final back = GameAssists.load(prefs, 'x')!;
    expect(back.helped, {3, 9});
    expect(back.hints, 2);
    expect(back.unaided, isNull);
    expect(back.caught.single.toJson(), caught(10).toJson());
    await GameAssists.clear(prefs, 'x');
    expect(GameAssists.load(prefs, 'x'), isNull);
  });
}
