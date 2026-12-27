import 'dart:convert';
import 'dart:io' as io;
import 'dart:math' as math;

import 'package:dartchess/dartchess.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/coach/coach_service.dart';
import 'package:hindsight/coach/game_digest.dart';
import 'package:hindsight/coach/opening_trainer.dart';
import 'package:hindsight/coach/repertoire.dart';
import 'package:review_core/review_core.dart';

/// The position after [sans] from the start.
Position after(List<String> sans) {
  Position p = Chess.initial;
  for (final s in sans) {
    p = p.play(p.parseSan(s)!);
  }
  return p;
}

/// A repertoire move at the position after [line].
RepertoireMove move(
  List<String> line,
  String san, {
  bool mine = true,
  int games = 1,
  double loss = 0,
  bool book = false,
  String? best,
  List<String> accepted = const [],
  bool leak = false,
  OpeningMistakeKind? kind,
  List<String> reply = const [],
}) {
  final p = after(line);
  final m = p.parseSan(san)! as NormalMove;
  return RepertoireMove(
    fen: epdOf(p),
    uci: m.uci,
    san: san,
    mine: mine,
    games: games,
    avgLoss: loss,
    book: book,
    best: best,
    accepted: accepted,
    leak: leak,
    lastMs: 0,
    kind: kind?.name,
    reply: reply,
  );
}

NormalMove uci(String s) => NormalMove.fromUci(s);

void main() {
  /// As White: 1.e4 three times; 1...e5 twice and 1...c5 once; 2.Nf3 after
  /// e5 (book), 2.Bc4 after c5 (costly; Nf3 was better).
  Repertoire white() => Repertoire(Side.white, [
    move([], 'e4', games: 3, book: true, best: 'e2e4'),
    move(['e4'], 'c5', mine: false),
    move(['e4'], 'e5', mine: false, games: 2),
    move(['e4', 'e5'], 'Nf3', games: 2, book: true, best: 'g1f3', accepted: ['f1c4']),
    move(['e4', 'c5'], 'Bc4', loss: 0.12, best: 'g1f3', leak: true),
  ]);

  group('Repertoire', () {
    test('counts games and positions, and splits your moves from theirs', () {
      final r = white();
      expect(r.isEmpty, isFalse);
      expect(r.games, 3);
      expect(r.positions, 4);
      expect(r.mine(Chess.initial).map((m) => m.san), ['e4']);
      expect(r.theirs(Chess.initial), isEmpty);
      expect(r.theirs(after(['e4'])).map((m) => m.san), ['e5', 'c5'], reason: 'most played first');
      expect(r.mine(after(['e4'])), isEmpty);
      expect(r.mine(after(['d4'])), isEmpty);
    });

    test('a leak carries the line that reaches it and the better move', () {
      final leaks = white().leaks;
      expect(leaks, hasLength(1));
      final l = leaks.single;
      expect(l.text, '1.e4 c5 2.Bc4');
      expect(l.line, ['e4', 'c5']);
      expect(l.bestSan, 'Nf3');
      expect(epdOf(l.position), epdOf(after(['e4', 'c5'])));
    });

    test('leaks are ordered by points lost over all games', () {
      final r = Repertoire(Side.white, [
        move([], 'e4', games: 4),
        move(['e4'], 'e5', mine: false, games: 3),
        move(['e4'], 'c5', mine: false),
        // 0.06 × 3 = 0.18 beats 0.15 × 1.
        move(['e4', 'e5'], 'Qh5', games: 3, loss: 0.06, best: 'g1f3', leak: true),
        move(['e4', 'c5'], 'Qh5', loss: 0.15, best: 'g1f3', leak: true),
      ]);
      expect(r.leaks.map((l) => l.text), ['1.e4 e5 2.Qh5', '1.e4 c5 2.Qh5']);
    });

    test('a leak in a position the walk cannot reach is left out', () {
      final r = Repertoire(Side.white, [
        move([], 'e4'),
        move(['d4', 'd5'], 'Bf4', loss: 0.2, leak: true),
      ]);
      expect(r.leaks, isEmpty);
    });

    test('an empty repertoire', () {
      final r = Repertoire(Side.black, const []);
      expect(r.isEmpty, isTrue);
      expect(r.games, 0);
      expect(r.leaks, isEmpty);
    });
  });

  test('formatLine numbers the moves', () {
    expect(formatLine(const []), '');
    expect(formatLine(['e4']), '1.e4');
    expect(formatLine(['e4', 'e5', 'Nf3']), '1.e4 e5 2.Nf3');
  });

  group('OpeningLineTrainer', () {
    /// A book that answers d6 for Black and d4 for White.
    final asked = <String>[];
    Future<List<BookMove>> book(Position p) async {
      asked.add(epdOf(p));
      return p.turn == Side.black
          ? const [BookMove(uci: 'd7d6', san: 'd6', games: 100)]
          : const [BookMove(uci: 'd2d4', san: 'd4', games: 50)];
    }

    setUp(asked.clear);

    test('replies with your opponents\' moves, catches your leak and asks for the better move', () async {
      final judged = <(String, bool)>[];
      // Only c5 as the reply, so the line is fixed.
      final r = Repertoire(Side.white, [
        move([], 'e4', games: 3, book: true, best: 'e2e4'),
        move(['e4'], 'c5', mine: false),
        move(['e4', 'c5'], 'Bc4', loss: 0.12, best: 'g1f3', leak: true),
      ]);
      final t = OpeningLineTrainer(
        repertoire: r,
        book: book,
        maxMoves: 3,
        random: math.Random(1),
        onJudged: (p, right) async => judged.add((epdOf(p), right)),
      );
      await t.begin();
      expect(t.status, LineStatus.yourTurn);
      expect(t.message, 'Play your usual first move.');

      await t.play(uci('e2e4'));
      expect(t.sans, ['e4', 'c5']);
      expect(t.status, LineStatus.yourTurn);
      expect(t.tone, LineTone.good);
      expect((t.asked, t.right), (1, 1));

      await t.play(uci('f1c4'));
      expect(t.status, LineStatus.retry);
      expect(t.tone, LineTone.bad);
      expect(t.message, contains('cost you'));
      expect(t.message, contains('12%'));
      expect(t.shown?.uci, 'g1f3');
      expect(t.sans, ['e4', 'c5'], reason: 'a miss is not played');
      expect((t.asked, t.right), (2, 1));

      // Anything but a good move keeps you here, and does not count again.
      await t.play(uci('d2d4'));
      expect(t.status, LineStatus.retry);
      expect(t.message, 'Play Nf3 to go on.');
      expect(t.asked, 2);

      await t.play(uci('g1f3'));
      // Out of your games: the book answers d6, then the book's d4 is right.
      expect(t.sans, ['e4', 'c5', 'Nf3', 'd6']);
      expect(t.status, LineStatus.yourTurn);
      expect(t.shown, isNull);

      await t.play(uci('d2d4'));
      expect(t.status, LineStatus.done);
      expect(t.message, '2 of 3 right first time.');
      expect(t.yourTurn, isFalse);

      expect(judged.map((j) => j.$2), [true, false, true]);
      expect(judged[1].$1, epdOf(after(['e4', 'c5'])));
      t.dispose();
    });

    test('accepted moves and your sound moves count as right', () async {
      final r = Repertoire(Side.white, [move([], 'd4', games: 2, best: 'e2e4', loss: 0.01)]);
      final t = OpeningLineTrainer(repertoire: r, book: book, maxMoves: 1, random: math.Random(1));
      await t.begin();
      await t.play(uci('d2d4'));
      expect((t.asked, t.right), (1, 1));
      expect(t.status, LineStatus.done);
    });

    test('as Black the opponent moves first', () async {
      final r = Repertoire(Side.black, [
        move([], 'e4', mine: false, games: 5),
        move(['e4'], 'c5', games: 5, best: 'c7c5'),
      ]);
      final t = OpeningLineTrainer(repertoire: r, book: book, maxMoves: 1, random: math.Random(1));
      await t.begin();
      expect(t.sans, ['e4']);
      expect(t.status, LineStatus.yourTurn);
      expect(asked, isEmpty, reason: 'your games cover this position');
      await t.play(uci('c7c5'));
      expect(t.message, '1 of 1 right first time.');
    });

    test('the opponent picks its moves as often as they were played', () async {
      final r = Repertoire(Side.white, [
        move([], 'e4'),
        move(['e4'], 'e5', mine: false, games: 9),
        move(['e4'], 'c5', mine: false, games: 1),
      ]);
      final replies = <String, int>{};
      final random = math.Random(7);
      for (var i = 0; i < 400; i++) {
        final t = OpeningLineTrainer(repertoire: r, book: book, random: random);
        await t.begin();
        await t.play(uci('e2e4'));
        replies.update(t.sans[1], (n) => n + 1, ifAbsent: () => 1);
        t.dispose();
      }
      expect(replies['e5']! / 400, closeTo(0.9, 0.05));
      expect(replies['c5']! / 400, closeTo(0.1, 0.05));
    });

    test('practice of one opening starts after its moves', () async {
      final asked = <Position>[];
      final t = OpeningLineTrainer(
        repertoire: white(),
        start: const ['e4', 'c5'],
        book: (_) async => const [],
        onJudged: (p, _) async => asked.add(p),
      );
      await t.begin();
      expect(t.sans, ['e4', 'c5']);
      expect(t.yourTurn, isTrue);
      await t.play(uci('g1f3'));
      expect(asked.map(epdOf), [
        epdOf(after(['e4', 'c5'])),
      ], reason: 'the moves to it are not asked');

      // When the opening ends with your move, the opponent answers first.
      final reply = OpeningLineTrainer(repertoire: white(), start: const ['e4'], book: (_) async => const []);
      await reply.begin();
      expect(reply.sans, hasLength(2));
      expect(reply.yourTurn, isTrue);
    });

    test('a line with no games and no book ends at once', () async {
      final t = OpeningLineTrainer(
        repertoire: Repertoire(Side.white, const []),
        book: (_) async => const [],
        random: math.Random(1),
      );
      await t.begin();
      expect(t.status, LineStatus.done);
      expect(t.message, contains('as far as'));
    });
  });

  group('opening plies in the digest', () {
    String fixture(String name) => io.File('packages/review_core/test/fixtures/$name').readAsStringSync();
    final config = ReviewConfig.parse(io.File('assets/config/review_config.json').readAsStringSync());
    final book = MemoryOpeningBook.fromTsv(io.File('assets/openings/named_lines.tsv').readAsStringSync());
    final game = importPgn(fixture('beginner_500.pgn'));
    final analysis = GameAnalysis.fromJson((jsonDecode(fixture('beginner_500.analysis.json')) as Map).cast());
    final review = GameReviewer(config: config, book: book).review(game, analysis, const ReviewSettings());

    for (final side in Side.values) {
      test('as ${side.name}: both sides\' moves up to ply $openingPlyLimit, judged only for yours', () {
        final plies = openingPliesOf(game: game, review: review, analysis: analysis, side: side, config: config);
        expect(plies.map((p) => p.ply), [for (var i = 1; i <= math.min(openingPlyLimit, game.plies.length); i++) i]);
        for (final p in plies) {
          final ply = game.plies[p.ply - 1];
          expect(p.fen, ply.before.fen);
          expect(p.uci, ply.uci);
          expect(p.mine, ply.before.turn == side);
          if (p.mine) {
            expect(p.epLoss, isNotNull);
            expect(p.best, isNotNull);
            expect(p.accepted, isNot(contains(p.best)));
          } else {
            expect(p.epLoss, isNull);
            expect(p.best, isNull);
            expect(p.accepted, isEmpty);
          }
        }
      });

      test('as ${side.name}: every judged move of yours is a fact', () {
        final facts = moveFactsOf(game: game, review: review, side: side);
        final judged = review.moves.where(
          (m) => m.side == side && m.moveClass != MoveClass.book && m.moveClass != MoveClass.forced,
        );
        expect(facts.map((f) => f.ply), judged.map((m) => m.ply));
        expect(facts, isNotEmpty);
        for (final f in facts) {
          final m = review.moves.firstWhere((m) => m.ply == f.ply);
          expect(f.fen, game.plies[f.ply - 1].before.fen);
          expect((f.played, f.class_, f.phase, f.epLoss), (m.uci, m.moveClass.name, m.phase.name, m.epLoss));
          expect(Chess.fromSetup(Setup.parseFen(f.fen)).turn, side);
        }
      });
    }
  });
}
