// Runs the app's two passes on a PGN with a Stockfish process and writes a
// GameAnalysis JSON fixture: quick pass (depth 12, MultiPV 5) and full pass
// (depth [fullDepth], MultiPV 2).
//
//   dart run tool/analyse_game.dart <stockfish> <nnue> <game.pgn> <out.json> [fullDepth]
import 'dart:convert';
import 'dart:io';

import 'package:review_core/review_core.dart';

import 'uci_process.dart';

Future<void> main(List<String> args) async {
  final game = importPgn(File(args[2]).readAsStringSync());
  final fullDepth = args.length > 4 ? int.parse(args[4]) : 16;
  final engine = await UciProcess.start(args[0], nnue: args[1]);
  final fen = game.startFen;
  final ucis = [for (final p in game.plies) p.uci];
  final quick = <PositionEval?>[];
  final full = <PositionEval?>[];
  for (var i = 0; i <= ucis.length; i++) {
    quick.add(await engine.analyse(fen, moves: ucis.sublist(0, i), depth: 12, multiPv: 5));
  }
  for (var i = 0; i <= ucis.length; i++) {
    full.add(await engine.analyse(fen, moves: ucis.sublist(0, i), depth: fullDepth, multiPv: 2));
  }
  engine.quit();
  File(args[3]).writeAsStringSync(jsonEncode(GameAnalysis(quick: quick, full: full).toJson()));
  stderr.writeln('analysed ${ucis.length} plies');
  exit(0);
}
