import 'package:dartchess/dartchess.dart';
import 'package:review_core/review_core.dart';
import 'package:test/test.dart';

Position fen(String f) => Chess.fromSetup(Setup.parseFen(f));

void main() {
  group('SEE', () {
    test('free piece', () {
      // White rook takes an undefended knight.
      final p = fen('4k3/8/8/3n4/8/8/8/3RK3 w - - 0 1');
      expect(see(p.board, Square.d5, Side.white), 3);
    });
    test('defended piece: rook for knight loses', () {
      final p = fen('4k3/8/4p3/3n4/8/8/8/3RK3 w - - 0 1');
      expect(seeCapture(p.board, Square.d1, Square.d5), 3 - 5);
      expect(see(p.board, Square.d5, Side.white), -2);
    });
    test('x-ray recapture through the queen', () {
      // Pawn takes pawn, queen recaptures, rook behind backs it up.
      final p = fen('3rk3/8/8/3p4/4P3/8/3Q4/3RK3 w - - 0 1');
      expect(seeCapture(p.board, Square.e4, Square.d5), 1);
    });
    test('pawn takes defended queen', () {
      final p = fen('4k3/8/2p5/3q4/4P3/8/8/4K3 w - - 0 1');
      expect(seeCapture(p.board, Square.e4, Square.d5), 9 - 1);
    });
  });

  test('hanging pieces', () {
    // The bishop pins the undefended knight to the king: ...Bxc3+ wins it.
    final pinned = fen('4k3/8/8/8/1b6/2N5/8/4K3 w - - 0 1');
    expect(hangingPieces(pinned, Side.white).single.role, Role.knight);
    // Defended by a pawn: not hanging.
    final defended = fen('4k3/8/8/8/1b6/2N5/1P6/4K3 w - - 0 1');
    expect(hangingPieces(defended, Side.white), isEmpty);
  });

  test('finds a knight sacrifice', () {
    // Bratko-Kopec: Ne4 can be taken by ...dxe4 for nothing.
    final p = fen('r1bqkb1r/4npp1/p1p4p/1p1pP1B1/8/1B6/PPPN1PPP/R2Q1RK1 w kq - 0 1');
    final m = NormalMove.fromUci('d2e4');
    final sac = findSacrifice(p, m, p.play(m), minLoss: 3);
    expect(sac, isNotNull);
    expect(sac!.role, Role.knight);
    expect(sac.netLoss, 3);
  });

  test('knight for a pawn nets 2 points (below the 1200+ threshold)', () {
    // Bratko-Kopec 3: Nd5 exd5 exd5 leaves White a knight for a pawn down.
    final p = fen('r1b2rk1/2q1b1pp/p2ppn2/1p6/3QP3/1BN1B3/PPP3PP/R4RK1 w - - 0 1');
    final m = NormalMove.fromUci('c3d5');
    expect(findSacrifice(p, m, p.play(m), minLoss: 3), isNull);
    expect(findSacrifice(p, m, p.play(m), minLoss: 2)!.netLoss, 2);
  });

  test('a pawn capture of a defended pawn is not a sacrifice', () {
    final p = Chess.initial
        .play(NormalMove.fromUci('e2e4'))
        .play(NormalMove.fromUci('d7d5'));
    final m = NormalMove.fromUci('e4d5');
    expect(findSacrifice(p, m, p.play(m), minLoss: 2), isNull);
  });

  test('fork detection', () {
    // Knight on c7 forks king e8 and rook a8.
    final p = fen('r3k3/2N5/8/8/8/8/8/4K3 b - - 0 1');
    final t = forkTargets(p, Square.c7);
    expect(t.map((x) => x.$2), containsAll([Role.king, Role.rook]));
  });

  test('pin and skewer detection', () {
    final pin = lineTactic(fen('4k3/8/2n5/1B6/8/8/8/4K3 b - - 0 1'), Square.b5);
    expect(pin!.isPin, isTrue);
    expect(pin.frontRole, Role.knight);
    expect(pin.backRole, Role.king);
    final s3 = lineTactic(fen('7r/8/8/4k3/8/8/1B6/4K3 b - - 0 1'), Square.b2);
    expect(s3!.isPin, isFalse);
    expect(s3.frontRole, Role.king);
    expect(s3.backRole, Role.rook);
  });

  test('back-rank mate detection', () {
    final p = fen('3R2k1/5ppp/8/8/8/8/8/6K1 b - - 0 1');
    expect(isBackRankMate(p), isTrue);
  });
}
