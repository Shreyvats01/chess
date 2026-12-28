import 'package:dartchess/dartchess.dart';
import 'package:review_core/review_core.dart';
import 'package:test/test.dart';

import 'helpers.dart';

Reason? _why(String fen, String played, {List<String> reply = const [], required List<String> best}) {
  final p = Chess.fromSetup(Setup.parseFen(fen));
  return whyWorse(p, parseUciMove(p, played)!, reply, best);
}

void main() {
  test('each reason speaks where it applies', () {
    const italian = 'r1bqk2r/pppp1ppp/2n2n2/2b1p3/2B1P3/3P1N2/PPP2PPP/RNBQK2R w KQkq - 0 5';
    expect(_why(italian, 'e1e2', best: ['e1g1'])!.kind, 'castling');
    expect(
      _why(italian, 'd1e2', best: ['e1g1'])!.text,
      startsWith('The queen comes out early while 2 of the knights and bishops are still at home. O-O castles.'),
    );
    const castled = 'r2q1rk1/ppp2ppp/2n1bn2/3p4/3P4/2N1BN2/PPP2PPP/R2Q1RK1 w - - 0 10';
    expect(
      _why(castled, 'g2g4', reply: ['f6g4', 'h2h3', 'g4f6', 'd1d2'], best: ['d1d2', 'd8d7', 'a1e1', 'a8e8'])!.text,
      contains('loses a pawn: 10...Nxg4'),
    );
    expect(_why(castled, 'g2g4', reply: ['h7h6'], best: ['d1d2'])!.kind, 'king');
    expect(_why(castled, 'f3e1', best: ['d1d2'])!.kind, 'passive');
    const race = '4k3/8/8/2p5/3P4/8/8/4K3 w - - 0 1';
    expect(_why(race, 'd4d5', reply: ['c5c4', 'e1d2', 'c4c3'], best: ['d4c5'])!.kind, 'passed');
  });

  test('it is silent when the lines end alike, or the best move was played', () {
    const start = 'rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1';
    expect(_why(start, 'e2e4', best: ['e2e4']), isNull);
    expect(_why(start, 'e2e4', reply: ['e7e5'], best: ['d2d4', 'd7d5']), isNull);
    expect(_why(start, 'e2e4', best: []), isNull);
  });

  test('every serious error of the fixture games gets a reason', () {
    final reviewer = GameReviewer(config: loadConfig(), book: loadBook());
    var serious = 0;
    for (final name in ['beginner_500', 'deep_blue_kasparov_1997_g6', 'long_annotated']) {
      final (game, analysis) = loadAnalysedGame(name);
      for (final m in reviewer.review(game, analysis, const ReviewSettings()).moves) {
        if (!const {MoveClass.mistake, MoveClass.blunder, MoveClass.miss}.contains(m.moveClass)) continue;
        serious++;
        expect(m.comment, isNot(contains(' → ')), reason: '$name ${m.ply}: ${m.comment}');
      }
    }
    expect(serious, 10);
  });
}
