import 'package:dartchess/dartchess.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mistook/play/game_record.dart';
import 'package:mistook/play/time_control.dart';
import 'package:review_core/review_core.dart';

GameRecord _from(String fen) => GameRecord(Chess.fromSetup(Setup.parseFen(fen)));

void main() {
  test('plays moves, with castling in either notation', () {
    final r = GameRecord(Chess.initial);
    for (final m in ['e2e4', 'e7e5', 'g1f3', 'b8c6', 'f1c4', 'g8f6']) {
      r.playUci(m);
    }
    // The board gives castling as king takes rook; engines say e1g1.
    final castle = r.play(const NormalMove(from: Square.e1, to: Square.h1));
    expect(castle.san, 'O-O');
    expect(castle.uci, 'e1g1');
    expect(r.ucis.last, 'e1g1');
    expect(r.length, 7);
    expect(r.turn, Side.black);
    expect(() => r.playUci('a2a4'), throwsArgumentError, reason: 'not black\'s pawn');
    r.undo(2);
    expect(r.length, 5);
    expect(r.position.fen, startsWith('r1bqkbnr/pppp1ppp/2n5/4p3/2B1P3/5N2/PPPP1PPP/RNBQK2R b KQkq'));
  });

  test('checkmate, stalemate and insufficient material end the game', () {
    final mate = GameRecord(Chess.initial);
    for (final m in ['f2f3', 'e7e5', 'g2g4', 'd8h4']) {
      mate.playUci(m);
    }
    expect(mate.automaticOutcome(), const GameResult(GameEnd.checkmate, winner: Side.black));

    final stale = _from('7k/5Q2/6K1/8/8/8/8/8 w - - 0 1')..playUci('f7f6');
    expect(stale.automaticOutcome(), isNull, reason: 'black still has g8');
    final stalemate = _from('7k/8/6K1/8/8/8/8/5Q2 w - - 0 1')..playUci('f1f7');
    expect(stalemate.automaticOutcome(), const GameResult(GameEnd.stalemate));

    final bare = _from('8/8/8/8/8/6k1/4r3/4K3 w - - 0 1')..playUci('e1e2');
    expect(bare.automaticOutcome(), const GameResult(GameEnd.insufficientMaterial));
  });

  test('threefold repetition and the fifty-move rule draw', () {
    final r = GameRecord(Chess.initial);
    for (var i = 0; i < 2; i++) {
      for (final m in ['g1f3', 'g8f6', 'f3g1', 'f6g8']) {
        r.playUci(m);
        if (i == 0 || m != 'f6g8') expect(r.automaticOutcome(), isNull);
      }
    }
    expect(r.automaticOutcome(), const GameResult(GameEnd.threefold));

    final fifty = _from('8/8/4k3/8/8/4K3/8/R7 w - - 99 80')..playUci('a1a2');
    expect(fifty.automaticOutcome(), const GameResult(GameEnd.fiftyMoves));
  });

  test('running out of time against a bare king is a draw', () {
    final r = _from('8/8/4k3/8/8/4K3/8/R7 w - - 0 1');
    expect(r.timeoutOutcome(Side.black), const GameResult(GameEnd.timeout, winner: Side.white));
    expect(r.timeoutOutcome(Side.white), const GameResult(GameEnd.timeoutVsInsufficient));
  });

  test('writes PGN that imports with its clocks and result', () {
    final r = GameRecord(Chess.initial);
    final clocks = [const Duration(minutes: 5), const Duration(minutes: 4, seconds: 58)];
    for (final (i, m) in ['e2e4', 'e7e5', 'g1f3'].indexed) {
      r.playUci(m, clock: i < clocks.length ? clocks[i] : const Duration(seconds: 3, milliseconds: 900));
    }
    const outcome = GameResult(GameEnd.resignation, winner: Side.white);
    final pgn = r.toPgn(
      headers: playedGameHeaders(
        date: DateTime.utc(2026, 12, 14, 9, 5),
        white: 'You',
        black: 'Coach bot "1500"',
        control: const TimeControl(Duration(minutes: 5), Duration(seconds: 3)),
        player: Side.white,
        blackElo: 1500,
      ),
      outcome: outcome,
    );
    expect(pgn, contains('[%clk 0:04:58]'));
    expect(pgn, contains('[TimeControl "300+3"]'));
    expect(pgn, contains('[Termination "Normal"]'));
    final game = importPgn(pgn);
    expect(game.plies.map((p) => p.uci), ['e2e4', 'e7e5', 'g1f3']);
    expect(game.plies[1].clock, const Duration(minutes: 4, seconds: 58));
    expect(game.plies[2].clock, const Duration(seconds: 3));
    expect(game.result, '1-0');
    expect(game.black.name, 'Coach bot "1500"');
    expect(mistookPlayer(game), Side.white);
    expect(outcome.describe(Side.black), 'You lost by resignation');
  });

  test('a game saved under the app\'s old name still says who played', () {
    Side? player(String tags) => mistookPlayer(importPgn('$tags\n\n1. e4 e5 *'));
    expect(player('[Site "Hindsight"]\n[HindsightPlayer "Black"]'), Side.black);
    expect(player('[Site "Hindsight"]\n[HindsightPlayer "White"]'), Side.white);
    expect(player('[Site "Mistook"]\n[MistookPlayer "Black"]'), Side.black);
    expect(player('[Site "https://lichess.org"]'), isNull);
  });

  test('PGN from a position with black to move', () {
    final r = _from('4k3/8/8/8/8/8/4P3/4K3 b - - 0 12')
      ..playUci('e8d7')
      ..playUci('e2e4');
    final pgn = r.toPgn(headers: const {'White': 'A', 'Black': 'B'});
    expect(pgn, contains('[FEN "4k3/8/8/8/8/8/4P3/4K3 b - - 0 12"]'));
    expect(pgn, contains('12... Kd7 13. e4 *'));
    expect(importPgn(pgn).plies.length, 2);
  });

  test('clock formats', () {
    expect(formatPgnClock(const Duration(hours: 1, minutes: 2, seconds: 3)), '1:02:03');
    expect(formatClock(const Duration(minutes: 4, seconds: 59, milliseconds: 999)), '4:59');
    expect(formatClock(const Duration(seconds: 9, milliseconds: 450)), '0:09.4');
    expect(formatClock(const Duration(hours: 1, minutes: 5)), '1:05:00');
    expect(formatClock(const Duration(seconds: -1)), '0:00.0');
  });
}
