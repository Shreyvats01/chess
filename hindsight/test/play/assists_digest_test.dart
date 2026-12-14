import 'dart:convert';
import 'dart:io' as io;

import 'package:dartchess/dartchess.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/coach/coach_service.dart';
import 'package:hindsight/coach/game_digest.dart';
import 'package:hindsight/play/assists.dart';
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
      final m = trainingMoments(game, review, analysis, side, winProbability: config.winProbability)
          .where((m) => m.kind == MomentKind.found)
          .firstOrNull;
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

  GameDigest digest(Side side, GameAssists? assists) => digestGame(
    id: 'g',
    game: game,
    review: review,
    analysis: analysis,
    side: side,
    config: config,
    assists: assists,
  );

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
    expect(helped.moments.where((m) => m.kind == 'mistake').length, plain.moments.where((m) => m.kind == 'mistake').length);
  });

  test('the help record round-trips and is kept per game', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    expect(GameAssists.load(prefs, 'x'), isNull);
    await const GameAssists().save(prefs, 'x');
    expect(GameAssists.load(prefs, 'x'), isNull, reason: 'nothing to keep');
    await GameAssists(helped: {3, 9}, caught: [caught(10)], hints: 2).save(prefs, 'x');
    final back = GameAssists.load(prefs, 'x')!;
    expect(back.helped, {3, 9});
    expect(back.hints, 2);
    expect(back.caught.single.toJson(), caught(10).toJson());
    await GameAssists.clear(prefs, 'x');
    expect(GameAssists.load(prefs, 'x'), isNull);
  });
}
