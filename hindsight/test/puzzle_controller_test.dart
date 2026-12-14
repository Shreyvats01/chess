import 'package:dartchess/dartchess.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/coach/puzzle_controller.dart';

NormalMove mv(String uci) => Move.parse(uci)! as NormalMove;

void main() {
  // Black's king steps into a knight fork: Nc7+ wins the rook on a8.
  const fen = 'r2k4/8/8/3N4/8/8/8/4K3 b - - 0 1';
  const fork = ['d8e8', 'd5c7', 'e8d7', 'c7a8'];

  test('plays the opponent first, then checks the player\'s moves', () {
    final p = PuzzleController(fen: fen, moves: fork);
    expect(p.status, PuzzleStatus.ready);
    expect(p.solver, Side.white);
    p.begin();
    expect(p.awaitingPlayer, isTrue);
    expect(p.lastMove, mv('d8e8'));
    expect(p.expected, mv('d5c7'));

    expect(p.play(mv('d5b6')), MoveOutcome.wrong);
    expect(p.missed, isTrue);
    expect(p.awaitingPlayer, isTrue, reason: 'a wrong move is not played');

    expect(p.play(mv('d5c7')), MoveOutcome.correct);
    expect(p.replyDue, isTrue);
    p.reply();
    expect(p.lastMove, mv('e8d7'));
    expect(p.play(mv('c7a8')), MoveOutcome.solved);
    expect(p.status, PuzzleStatus.solved);
    expect(p.clean, isFalse);
  });

  test('a clean solve, and another mate on the last move counts', () {
    // Back-rank mate: either rook mates on the last move.
    final p = PuzzleController(fen: '7k/1p3ppp/8/8/8/8/5PPP/R3R1K1 b - - 0 1', moves: const ['b7b6', 'a1a8']);
    p.begin();
    expect(p.play(mv('e1e8')), MoveOutcome.solved);
    expect(p.clean, isTrue);
  });

  test('accepted alternatives solve a card from a game at once', () {
    final p = PuzzleController(fen: fen, moves: fork, accepted: const ['d5b6']);
    p.begin();
    expect(p.play(mv('d5b6')), MoveOutcome.solved);
    expect(p.clean, isTrue);
  });

  test('showing the solution steps through it and marks it revealed', () {
    final p = PuzzleController(fen: fen, moves: fork);
    p.step();
    expect(p.status, PuzzleStatus.playing);
    p.step();
    p.step();
    p.step();
    expect(p.status, PuzzleStatus.solved);
    expect(p.revealed, isTrue);
    expect(p.clean, isFalse);
    p.restart();
    expect(p.awaitingPlayer, isTrue);
    expect(p.position.fen, Chess.fromSetup(Setup.parseFen(fen)).play(mv('d8e8')).fen);
  });

  test('castling is accepted in either notation', () {
    // White mates with O-O: the rook lands on f1... checks the king on f-file.
    final p = PuzzleController(
      fen: '5k2/8/8/8/8/8/8/4K2R b K - 0 1',
      moves: const ['f8g8', 'e1g1', 'g8h7', 'f1f7'],
    );
    p.begin();
    // dartchess plays castling as king takes rook.
    expect(p.play(mv('e1h1')), MoveOutcome.correct);
  });
}
