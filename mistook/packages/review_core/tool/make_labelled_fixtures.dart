// Builds test/fixtures/labelled_positions.json: 20 hand-labelled moves
// (5 Brilliant sacrifices, 5 Great only-moves, 5 Misses, 5 Blunders) with
// Stockfish evaluations of every position in each sequence, so the unit
// test can classify them without an engine.
//
//   dart run tool/make_labelled_fixtures.dart <stockfish> <nnue>
import 'dart:convert';
import 'dart:io';

import 'package:dartchess/dartchess.dart' hide File;
import 'package:review_core/review_core.dart';

import 'uci_process.dart';

const _start = 'rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1';

/// (id, expected class of the last move, description, start FEN, SAN moves)
const specs = <(String, String, String, String, List<String>)>[
  // Brilliant: sound piece sacrifices that are the engine's choice.
  (
    'brilliant-1',
    'brilliant',
    'LCT II: Rxh7+!! gives the rook for a pawn to strip the king.',
    '2r2r2/3qbpkp/p3n1p1/2ppP3/6Q1/1P1B3R/PBP3PP/5R1K w - - 0 1',
    ['Rxh7+'],
  ),
  (
    'brilliant-2',
    'brilliant',
    'Bratko-Kopec: Qxg7+!! gives the queen for a pawn to break open the king.',
    '2r3k1/1p2q1pp/2b1pr2/p1pp4/6Q1/1P1PP1R1/P1PN2PP/5RK1 w - - 0 1',
    ['Qxg7+'],
  ),
  (
    'brilliant-3',
    'brilliant',
    'Bratko-Kopec: Ne4!! puts the knight where dxe4 wins it.',
    'r1bqkb1r/4npp1/p1p4p/1p1pP1B1/8/1B6/PPPN1PPP/R2Q1RK1 w kq - 0 1',
    ['Ne4'],
  ),
  (
    'brilliant-4',
    'brilliant',
    'Bratko-Kopec: ...Rxe4!! gives the rook for a pawn.',
    '3rr3/2pq2pk/p2p1pnp/8/2QBPP2/1P6/P5PP/4RRK1 b - - 0 1',
    ['Rxe4'],
  ),
  (
    'brilliant-5',
    'brilliant',
    'Ed. Lasker - Thomas, London 1912: Qxh7+!! starts the king hunt.',
    'rn3rk1/pbppq1pp/1p2pb2/4N2Q/3PN3/3B4/PPP2PPP/R3K2R w KQ - 0 1',
    ['Qxh7+'],
  ),
  // Great: only moves (no sacrifice, not a recapture).
  (
    'great-1',
    'great',
    'Only ...Bf5 parries the mate threat on h7.',
    'r3r1k1/ppqb1ppp/8/4p1NQ/8/2P5/PP3PPP/R3R1K1 b - - 0 1',
    ['Bf5'],
  ),
  (
    'great-2',
    'great',
    'Bratko-Kopec 2: e6! (a pawn sacrifice, so not Brilliant) is the only good move.',
    'rnbqkb1r/p3pppp/1p6/2ppP3/3N4/2P5/PPP1QPPP/R1B1KB1R w KQkq - 0 1',
    ['e6'],
  ),
  ('great-3', 'great', 'Pawn ending: only f6! breaks through.', '8/1p3pp1/7p/5P1P/2k3P1/8/2K2P2/8 w - - 0 1', ['f6']),
  (
    'great-4',
    'great',
    'Only ...Nh6 saves the attacked knight without losing material.',
    'r1bqk2r/ppp2ppp/2n5/4P3/2Bp2n1/5N1P/PP1N1PP1/R2Q1RK1 b kq - 0 1',
    ['Nh6'],
  ),
  (
    'great-5',
    'great',
    'Rook ending: only f5! keeps the winning chances.',
    '8/pp2r1k1/2p1p3/3pP2p/1P1P1P1P/P5KR/8/8 w - - 0 1',
    ['f5'],
  ),
  // Miss: the opponent just erred and the reply fails to punish it.
  (
    'miss-1',
    'miss',
    '5.Qd4?? hangs the queen to ...Nxd4; 5...Nf6 develops instead.',
    _start,
    ['e4', 'Nc6', 'd4', 'e5', 'dxe5', 'Nxe5', 'f4', 'Nc6', 'Qd4', 'Nf6'],
  ),
  (
    'miss-2',
    'miss',
    '7.Bh6?? hangs the bishop to ...gxh6; 7...d5 ignores it.',
    _start,
    ['e4', 'e6', 'd4', 'a6', 'Nf3', 'b5', 'Bd3', 'c5', 'c3', 'Bb7', 'O-O', 'Nf6', 'Bh6', 'd5'],
  ),
  (
    'miss-3',
    'miss',
    '5.Ba6?? hangs the bishop to ...bxa6 (or ...Nxa6); 5...Ng4 misses it.',
    _start,
    ['e4', 'e5', 'f4', 'exf4', 'Nf3', 'Be7', 'Bc4', 'Nf6', 'Ba6', 'Ng4'],
  ),
  (
    'miss-4',
    'miss',
    '3...Qg5?? hangs the queen to the knight; 4.O-O ignores it.',
    _start,
    ['e4', 'e5', 'Nf3', 'Nc6', 'Bb5', 'Qg5', 'O-O'],
  ),
  (
    'miss-5',
    'miss',
    '7...Qd6?? hangs the queen to exd6; 8.Rb1 misses it.',
    _start,
    ['e4', 'e6', 'd4', 'd5', 'Nc3', 'Bb4', 'e5', 'c5', 'a3', 'Bxc3+', 'bxc3', 'Ne7', 'Bd3', 'Qd6', 'Rb1'],
  ),
  // Blunder.
  ('blunder-1', 'blunder', "2.g4?? allows Fool's mate.", _start, ['f3', 'e5', 'g4']),
  ('blunder-2', 'blunder', '3...Nf6?? allows Qxf7#.', _start, ['e4', 'e5', 'Bc4', 'Nc6', 'Qh5', 'Nf6']),
  (
    'blunder-3',
    'blunder',
    "Legal's trap: 5...Bxd1?? allows Bxf7+ and Nd5#.",
    _start,
    ['e4', 'e5', 'Nf3', 'd6', 'Bc4', 'Bg4', 'Nc3', 'g6', 'Nxe5', 'Bxd1'],
  ),
  ('blunder-4', 'blunder', '3...Qg5?? hangs the queen to Nxg5.', _start, ['e4', 'e5', 'Nf3', 'Nc6', 'Bb5', 'Qg5']),
  (
    'blunder-5',
    'blunder',
    '1.Re3?? allows the back-rank mate ...Rd1#.',
    '3r2k1/5ppp/8/8/8/8/5PPP/4R1K1 w - - 0 1',
    ['Re3'],
  ),
];

Future<void> main(List<String> args) async {
  final engine = await UciProcess.start(args[0], nnue: args[1]);
  final out = <Map<String, Object?>>[];
  for (final (id, label, description, fen, sans) in specs) {
    Position p = Chess.fromSetup(Setup.parseFen(fen));
    final ucis = <String>[];
    for (final san in sans) {
      final m = p.parseSan(san);
      if (m is! NormalMove) throw StateError('$id: illegal $san');
      ucis.add(standardUci(p, m));
      p = p.play(m);
    }
    // Evaluate the last three positions (enough for Miss context).
    final from = ucis.length >= 2 ? ucis.length - 2 : 0;
    final evals = <Map<String, Object?>>[];
    for (var i = from; i <= ucis.length; i++) {
      final e = await engine.analyse(fen, moves: ucis.sublist(0, i), depth: 22, multiPv: 2);
      evals.add({'index': i, ...e.toJson()});
    }
    out.add({'id': id, 'label': label, 'description': description, 'fen': fen, 'moves': ucis, 'evals': evals});
    stderr.writeln('$id done');
  }
  engine.quit();
  File('test/fixtures/labelled_positions.json').writeAsStringSync(const JsonEncoder.withIndent(' ').convert(out));
  exit(0);
}
