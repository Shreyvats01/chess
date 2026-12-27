import 'package:dartchess/dartchess.dart';
import 'package:review_core/review_core.dart';
import 'package:test/test.dart';

import 'helpers.dart';

/// The sentence for [played] in [fen], answered by [line] with [cp] (from
/// the player's side) or [mate] (negative: the player is mated).
Punishment? say(String fen, String played, String line, {int cp = 0, int? mate, List<String> solutions = const []}) {
  final before = Chess.fromSetup(Setup.parseFen(fen));
  final sign = before.turn == Side.white ? 1 : -1;
  final eval = mate == null ? Eval.cp(cp * sign) : Eval.mate(mate * sign);
  final pv = line.isEmpty ? const <String>[] : line.split(' ');
  return punish(
    before: before,
    played: parseUciMove(before, played)!,
    after: PositionEval(
      eval: eval,
      lines: [if (pv.isNotEmpty) EngineLine(uci: pv.first, eval: eval, pv: pv)],
    ),
    solutions: [for (final s in solutions) parseUciMove(before, s)!],
  );
}

void main() {
  test('a piece lost outright, with the move that wins it', () {
    // The queen steps onto a square the rook covers.
    final p = say('3rk3/8/8/8/8/8/8/Q3K3 w - - 0 1', 'a1d4', 'd8d4', cp: -500)!;
    expect(p.text, 'Qd4 loses the queen to Rxd4.');
    expect(p.reply, isNotNull);
    // Two rooks: "a rook", not "the rook". And one that falls a move later.
    expect(say('4k3/8/8/8/1b6/8/3R4/R3K3 w - - 0 1', 'e1f1', 'b4d2', cp: 250)!.text, 'Kf1 loses a rook to Bxd2.');
    expect(say('4k3/8/8/8/8/2b5/8/R3K3 w - - 0 1', 'e1e2', 'c3a1', cp: -350)!.text, 'Ke2 loses the rook to Bxa1.');
  });

  test('what was given for it, trades left out', () {
    const f = '4k3/8/4p3/3p4/8/4N3/8/4K3 w - - 0 1';
    expect(say(f, 'e3d5', 'e6d5', cp: -500)!.text, 'Nxd5 gives up the knight for a pawn after exd5.');
    // Rook for bishop.
    expect(
      say('4k3/8/5n2/3b4/8/8/8/3RK3 w - - 0 1', 'd1d5', 'f6d5', cp: -330)!.text,
      'Rxd5 loses the exchange to Nxd5.',
    );
    expect(
      say('3rk3/8/8/8/8/8/P7/3QK3 w - - 0 1', 'd1d8', 'e8d8', cp: 100)!.text,
      'Qxd8+ gives up the queen for a rook after Kxd8.',
    );
    // An even trade first, then a pawn: the trade is not mentioned.
    expect(say('3rk3/8/8/8/8/8/3P4/3RK3 w - - 0 1', 'e1f1', 'd8d2 d1d2', cp: 450)?.text, isNot(contains('loses')));
  });

  test('nothing is lost when it is won back, or made up for', () {
    // The rook takes a pawn and is taken: no loss at the end of the line.
    final back = say('4k3/8/8/8/8/5b2/8/R3K1NR w - - 0 1', 'a1b1', 'f3h1 b1b8 e8e7 b8b7 e7e6 b7b6', cp: 40)!;
    expect(back.text, startsWith('Rb1 loses a rook to Bxh1'));
    // A pawn down in the line, level in the engine's eyes.
    expect(
      say('4k3/pp6/8/8/8/1b6/P7/4K3 w - - 0 1', 'e1d2', 'b3a2', cp: -90)!.text,
      'Kd2 is met by Bxa2, which leaves you slightly worse.',
    );
  });

  test('a pawn that falls much later is not blamed on the move', () {
    const f = '4k3/pp6/8/8/8/1b6/P7/4K3 w - - 0 1';
    expect(say(f, 'e1d2', 'b3a2', cp: -550)!.text, 'Kd2 loses a pawn to Bxa2.');
    expect(say(f, 'e1d2', 'e8e7 d2d3 e7e6 d3d2 b3a2', cp: -400)!.text, 'Kd2 is met by Ke7, which leaves you losing.');
  });

  test('a piece is named when it falls at once, not from deep in a line', () {
    // The fork first, then the rook.
    const f = 'r3k3/8/8/3N4/8/8/8/4K3 b - - 0 1';
    expect(say(f, 'e8f8', 'd5c7 f8e7 c7a8', cp: -300)!.text, 'Kf8 loses the rook to Nc7.');
    expect(say(f, 'e8f8', 'd5b6 f8e7 e1e2 e7e6 b6a8', cp: -300)!.text, 'Kf8 loses material to Nb6.');
  });

  test('mate, and mate missed', () {
    const f = '6k1/5ppp/8/8/8/8/5PPP/3r2K1 w - - 0 1';
    expect(() => Chess.fromSetup(Setup.parseFen(f)), returnsNormally);
    const back = '3r2k1/5ppp/8/8/8/8/R4PPP/6K1 w - - 0 1';
    expect(say(back, 'a2a7', 'd8d1', mate: -1)!.text, 'Ra7 allows Rd1, mate.');
    expect(say(back, 'a2b2', 'd8d1 b2b1 d1b1', mate: -2)!.text, 'Rb2 allows mate in 2, starting with Rd1.');
    expect(
      say('7k/8/5K2/8/8/8/8/6Q1 w - - 0 1', 'g1g2', 'h8h7', mate: 2)!.text,
      'Qg2 still forces mate, but there is a faster one.',
    );
  });

  test('games thrown away as draws', () {
    expect(say('7k/8/5K2/8/8/8/8/6Q1 w - - 0 1', 'g1g6', '')!.text, 'Qg6 is stalemate, so the game is a draw.');
    expect(
      say('7k/8/8/8/8/1p6/2K5/3B4 w - - 0 1', 'c2b3', '')!.text,
      'Kxb3 leaves too little to mate with, so the game is a draw.',
    );
  });

  test('quiet answers say where they leave you', () {
    const start = kInitialFEN;
    String at(int cp) => say(start, 'a2a3', 'e7e5', cp: cp)!.text;
    expect(at(300), 'a3 keeps an advantage, but there is something better.');
    expect(at(80), 'a3 is met by e5, which leaves you only a small edge.');
    expect(at(0), 'a3 is met by e5, which leaves the position level.');
    expect(at(-100), 'a3 is met by e5, which leaves you slightly worse.');
    expect(at(-250), 'a3 is met by e5, which leaves you worse.');
    expect(at(-600), 'a3 is met by e5, which leaves you losing.');
  });

  group('the solution is not given away', () {
    test('by the target running from its square', () {
      const f = '3qk3/8/8/3r4/8/1B6/3Q4/4K3 w - - 0 1';
      final p = say(f, 'e1f1', 'd5d2', cp: -1400, solutions: ['b3d5'])!;
      expect(p.text, 'Kf1 loses the queen.');
      expect(p.reply, isNull);
    });

    test('by the piece to move being taken: not even which one', () {
      const f = '4k3/8/8/2b5/8/4N3/8/4K3 w - - 0 1';
      final p = say(f, 'e1e2', 'c5e3 e2e3', cp: 0, solutions: ['e3f5'])!;
      expect(p.reply, isNull);
      expect(p.text, 'Ke2 leaves the position level.');
      final q = say('4k3/8/8/2b5/8/4N3/8/4K3 w - - 0 1', 'e1d1', 'c5e3', cp: -330, solutions: ['e3f5'])!;
      expect((q.text, q.reply == null), ('Kd1 loses material.', true));
    });

    test('but a wrong move by the right piece is answered', () {
      final p = say('3rk3/8/8/8/8/8/8/Q3K3 w - - 0 1', 'a1d4', 'd8d4', cp: -500, solutions: ['a1a4'])!;
      expect((p.text, p.reply != null), ('Qd4 loses the queen to Rxd4.', true));
    });
  });

  test('no engine line, no sentence', () {
    expect(say(kInitialFEN, 'a2a3', ''), isNull);
  });

  test('every move of the fixture games gets a sentence that fits its line', () {
    var said = 0, hidden = 0;
    for (final name in ['beginner_500', 'deep_blue_kasparov_1997_g6', 'long_annotated']) {
      final (game, analysis) = loadAnalysedGame(name);
      for (final ply in game.plies) {
        final after = analysis.at(ply.ply), best = analysis.at(ply.ply - 1)?.best;
        if (after == null || best == null || best.uci == ply.uci) continue;
        final solution = parseUciMove(ply.before, best.uci)!;
        final p = punish(before: ply.before, played: ply.move, after: after, solutions: [solution]);
        if (p == null) continue;
        said++;
        expect(p.text, startsWith(ply.san));
        expect(p.text, endsWith('.'));
        final rest = p.text.substring(ply.san.length);
        if (p.reply == null) {
          hidden++;
          expect(rest, isNot(matches(r'[a-h][1-8]')), reason: p.text);
        } else {
          expect(rest, isNot(contains(solution.to.name)), reason: '${p.text} · ${best.uci}');
        }
      }
    }
    expect(said, greaterThan(40));
    expect(hidden, greaterThan(0));
  });
}
