// Screens opening positions for Miss examples: the side to move hangs a piece
// (a Mistake/Blunder), and the reply is a quiet move that classifies as Miss.
//
//   dart run tool/find_misses.dart <stockfish> <nnue> <openings.tsv>...
import 'dart:io';

import 'package:dartchess/dartchess.dart' hide File;
import 'package:review_core/review_core.dart';

import 'uci_process.dart';

Future<void> main(List<String> args) async {
  final config = ReviewConfig.parse(File('../../assets/config/review_config.json').readAsStringSync());
  final engine = await UciProcess.start(args[0], nnue: args[1]);
  final k = config.winProbability.kFor(1500, ratingAware: true);
  final lines = <String>[];
  for (final f in args.skip(2)) {
    lines.addAll(File(f).readAsLinesSync().skip(1).where((l) => l.split('\t').length == 3));
  }
  // Pick lines of 8–14 plies, every 40th, for variety.
  final picked = <String>[];
  for (var i = 0; i < lines.length; i += 37) {
    final n = sanTokens(lines[i].split('\t')[2]).length;
    if (n >= 8 && n <= 14) picked.add(lines[i]);
  }
  var found = 0;
  for (final line in picked) {
    if (found >= 8) break;
    var done = false;
    final sans = sanTokens(line.split('\t')[2]);
    Position p = Chess.initial;
    final ucis = <String>[];
    for (final s in sans) {
      final m = p.parseSan(s)! as NormalMove;
      ucis.add(standardUci(p, m));
      p = p.play(m);
    }
    final base = await engine.analyse(Chess.initial.fen, moves: ucis, depth: 10, multiPv: 1);
    final side = p.turn;
    double ep(Eval e, Side s) => e.expectedPoints(s, k: k, cpClamp: 1000);
    if ((ep(base.eval, side) - 0.5).abs() > 0.15) continue;
    for (final entry in p.legalMoves.entries) {
      if (done) break;
      for (final to in entry.value.squares) {
        if (done) break;
        final m1 = NormalMove(from: entry.key, to: to);
        if (p.board.pieceAt(to)?.color == side) continue;
        final u1 = standardUci(p, m1);
        final p1 = p.play(m1);
        final hang = hangingPieces(p1, side, minValue: 3);
        if (hang.isEmpty) continue;
        final e1 = await engine.analyse(Chess.initial.fen, moves: [...ucis, u1], depth: 10, multiPv: 1);
        final loss1 = ep(base.eval, side) - ep(e1.eval, side);
        if (loss1 < 0.20 || e1.eval.isMate) continue;
        // Mover (opponent of `side`) replies with a quiet move.
        final mover = side.opposite;
        if (ep(e1.eval, mover) < 0.72) continue;
        for (final r in p1.legalMoves.entries) {
          if (done) break;
          var tried = 0;
          for (final rt in r.value.squares) {
            final m2 = NormalMove(from: r.key, to: rt);
            if (p1.board.pieceAt(rt) != null) continue; // quiet only
            if (++tried > 3) break;
            final u2 = standardUci(p1, m2);
            final e2 = await engine.analyse(Chess.initial.fen, moves: [...ucis, u1, u2], depth: 10, multiPv: 1);
            final epA = ep(e2.eval, mover);
            final loss2 = ep(e1.eval, mover) - epA;
            if (epA < 0.70 && epA >= 0.45 && loss2 >= 0.10) {
              stdout.writeln(
                '${line.split('\t')[1]} | ${sans.join(' ')} | ${p.makeSan(m1).$2} | ${p1.makeSan(m2).$2} | '
                'opp ${ep(base.eval, side).toStringAsFixed(2)}->${ep(e1.eval, side).toStringAsFixed(2)} '
                'mover ${ep(e1.eval, mover).toStringAsFixed(2)}->${epA.toStringAsFixed(2)} hang ${roleName(hang.first.role)}',
              );
              found++;
              done = true;
              break;
            }
          }
        }
        break;
      }
    }
  }
  engine.quit();
  exit(0);
}
