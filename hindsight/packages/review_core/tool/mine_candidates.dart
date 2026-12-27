// Finds Brilliant / Great candidates in EPD test suites (positions with a
// `bm` best move), using the real classifier and a Stockfish process.
//
//   dart run tool/mine_candidates.dart <stockfish> <nnue> <file.epd>...
import 'dart:io';

import 'package:dartchess/dartchess.dart' hide File;
import 'package:review_core/review_core.dart';

import 'uci_process.dart';

Future<void> main(List<String> args) async {
  final config = ReviewConfig.parse(File('../../assets/config/review_config.json').readAsStringSync());
  final engine = await UciProcess.start(args[0], nnue: args[1]);
  for (final file in args.skip(2)) {
    for (final raw in File(file).readAsLinesSync()) {
      final line = raw.trim();
      final bmAt = line.indexOf(' bm ');
      if (bmAt < 0) continue;
      final fields = line.substring(0, bmAt).trim().split(' ');
      if (fields.length < 4) continue;
      final fen = '${fields.take(4).join(' ')} 0 1';
      final bm = line.substring(bmAt + 4).split(';').first.trim().split(' ').first;
      Position pos;
      try {
        pos = Chess.fromSetup(Setup.parseFen(fen));
      } catch (_) {
        continue;
      }
      final move = pos.parseSan(bm);
      if (move is! NormalMove) continue;
      final uci = standardUci(pos, move);
      final before = await engine.analyse(fen, depth: 18);
      final after = await engine.analyse(fen, moves: [uci], depth: 18);
      final side = pos.turn;
      final k = config.winProbability.kFor(1500, ratingAware: true);
      double ep(Eval e) => e.expectedPoints(side, k: k, cpClamp: 1000);
      final best = before.lines.first;
      final alt = best.uci == uci ? (before.lines.length > 1 ? before.lines[1] : null) : best;
      final facts = MoveFacts(
        before: pos,
        move: move,
        after: pos.play(move),
        uci: uci,
        rating: 1500,
        epBefore: ep(before.eval),
        epAfter: ep(after.eval),
        bestUci: best.uci,
        epAlternative: alt == null ? null : ep(alt.eval),
        epPreviousOwn: ep(before.eval),
        opponentPrevious: null,
        bookEligible: false,
        inBook: false,
        thematic: false,
        isRecapture: false,
      );
      final r = classifyMove(facts, config.classification, const ClassificationOptions());
      stdout.writeln(
        [
          r.moveClass.name,
          r.reason ?? (r.sacrifice == null ? '' : 'sac ${r.sacrifice!.netLoss}'),
          bm,
          'epB=${facts.epBefore.toStringAsFixed(3)}',
          'epA=${facts.epAfter.toStringAsFixed(3)}',
          'alt=${facts.epAlternative?.toStringAsFixed(3)}',
          fen,
          file.split('/').last,
        ].join(' | '),
      );
    }
  }
  engine.quit();
  exit(0);
}
