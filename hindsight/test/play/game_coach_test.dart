import 'dart:io' as io;

import 'package:dartchess/dartchess.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/play/game_coach.dart';
import 'package:review_core/review_core.dart';

Position _fen(String fen) => Chess.fromSetup(Setup.parseFen(fen));

Position _after(List<String> ucis) {
  Position p = Chess.initial;
  for (final u in ucis) {
    p = p.play(p.normalizeMove(Move.parse(u)! as NormalMove));
  }
  return p;
}

NormalMove _m(String uci) => Move.parse(uci)! as NormalMove;

/// A verdict from the side to move's point of view: [lines] as (uci, cp).
PositionEval _eval(Position p, List<(String, int)> lines, {int? mate}) {
  Eval e(int cp) => Eval.fromUci(cp: cp, mate: mate, sideToMove: p.turn);
  final out = [
    for (final (uci, cp) in lines) EngineLine(uci: uci, eval: e(cp), pv: [uci]),
  ];
  return PositionEval(eval: out.isEmpty ? e(0) : out.first.eval, lines: out, depth: 12);
}

void main() {
  final config = ReviewConfig.parse(io.File('assets/config/review_config.json').readAsStringSync());

  group('training wheels', () {
    test('strictest without fading or before the coach knows the skill', () {
      expect(const TrainingWheels().threshold(fade: true), TrainingWheels.strictest);
      expect(
        const TrainingWheels(skill: 2000, overall: 1500, provisional: false).threshold(fade: false),
        TrainingWheels.strictest,
      );
      expect(const TrainingWheels(skill: 2000, overall: 1500).threshold(fade: true), TrainingWheels.strictest);
    });

    test('ease off as the skill rises past the overall rating', () {
      double t(double skill) => TrainingWheels(skill: skill, overall: 1500, provisional: false).threshold(fade: true);
      expect(t(1300), TrainingWheels.strictest);
      expect(t(1400), TrainingWheels.strictest);
      expect(t(1550), closeTo(0.25, 1e-9));
      expect(t(1700), TrainingWheels.loosest);
      expect(t(2400), TrainingWheels.loosest);
    });
  });

  group('quick check without the engine', () {
    test('a move that allows mate in one', () {
      final before = _after(['f2f3', 'e7e5']);
      final t = staticThreat(before, _m('g2g4'))!;
      expect(t.$1, 'This allows mate in one.');
      expect(t.$2, 'd8h4');
      expect(t.$3, Motif.mate);
    });

    test('a piece left where it can be taken', () {
      final before = _after(['e2e4', 'e7e5']);
      final t = staticThreat(before, _m('f1a6'))!;
      expect(t.$1, 'Your bishop on a6 can be taken.');
      expect(t.$2, 'b7a6');
    });

    test('ordinary moves and fair trades pass', () {
      expect(staticThreat(Chess.initial, _m('e2e4')), isNull);
      // Bxc6 gives the bishop for the knight: no loss.
      final before = _after(['e2e4', 'e7e5', 'g1f3', 'b8c6', 'f1b5', 'a7a6']);
      expect(staticThreat(before, _m('b5c6')), isNull);
    });
  });

  group('verdicts', () {
    final before = _after(['e2e4', 'e7e5']);

    test('a move that hangs a piece is stopped, and the reply is shown', () {
      final after = before.play(_m('f1a6'));
      final v = assessMove(
        before: before,
        move: _m('f1a6'),
        evalBefore: _eval(before, [('g1f3', 30), ('b1c3', 20)]),
        evalAfter: _eval(after, [('b7a6', 300)]),
        config: config,
        ply: 3,
      );
      expect(v.san, 'Ba6');
      expect(v.engine, isTrue);
      expect(v.loss, greaterThan(0.25));
      expect(v.moveClass, MoveClass.blunder);
      expect(v.reason, 'Your bishop on a6 can be taken.');
      expect(v.threat, 'b7a6');
      expect(v.stops(TrainingWheels.strictest), isTrue);
      expect(v.comment, contains('Ba6 is a blunder'));
    });

    test('the best move loses nothing, whatever the second search says', () {
      final after = before.play(_m('g1f3'));
      final v = assessMove(
        before: before,
        move: _m('g1f3'),
        evalBefore: _eval(before, [('g1f3', 30), ('b1c3', 20)]),
        evalAfter: _eval(after, [('b8c6', 60)]),
        config: config,
        ply: 3,
      );
      expect(v.loss, 0);
      expect(v.moveClass, MoveClass.best);
      expect(v.stops(TrainingWheels.strictest), isFalse);
      expect(v.comment, startsWith('Nf3 is the best move'));
    });

    test('a move that allows mate', () {
      final b = _after(['f2f3', 'e7e5']);
      final after = b.play(_m('g2g4'));
      final v = assessMove(
        before: b,
        move: _m('g2g4'),
        evalBefore: _eval(b, [('e2e4', -40)]),
        evalAfter: _eval(after, [('d8h4', 0)], mate: 1),
        config: config,
        ply: 3,
      );
      expect(v.reason, 'This allows mate in one.');
      expect(v.threat, 'd8h4');
      expect(v.epAfter, 0);
    });

    test('a lost position is left alone', () {
      const v = MoveVerdict(san: 'Kh1', moveClass: MoveClass.blunder, epBefore: 0.05, epAfter: 0, reason: '');
      expect(v.stops(TrainingWheels.strictest), isFalse);
    });
  });

  group('hints', () {
    test('mate in one', () {
      final p = _fen('6k1/5ppp/8/8/8/8/8/R5K1 w - - 0 1');
      final h = hintFor(p, _eval(p, [('a1a8', 0)], mate: 1))!;
      expect(h.idea, 'There is mate in one.');
      expect(h.move, _m('a1a8'));
    });

    test('free material', () {
      final p = _fen('4k3/8/8/3n4/8/8/8/3QK3 w - - 0 1');
      final h = hintFor(p, _eval(p, [('d1d5', 900)]))!;
      expect(h.idea, 'You can win material.');
    });

    test('castling is written as the king move', () {
      final p = _after(['e2e4', 'e7e5', 'g1f3', 'b8c6', 'f1c4', 'f8c5']);
      final h = hintFor(p, _eval(p, [('e1g1', 30)]))!;
      expect(h.uci, 'e1g1');
      expect(h.idea, 'Get your king to safety.');
    });

    test('nothing without a legal best move', () {
      expect(hintFor(Chess.initial, _eval(Chess.initial, [])), isNull);
      expect(hintFor(Chess.initial, _eval(Chess.initial, [('e2e5', 0)])), isNull);
    });
  });
}
