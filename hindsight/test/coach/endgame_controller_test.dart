// The endgame drill against real tablebase verdicts. They are recorded in
// test/fixtures/endgame_probes.json; to record new positions, build the
// tools (`cargo build --release -p coach_tools` in rust/) and run with
// UPDATE_ENDGAME_PROBES=1.
import 'dart:convert';
import 'dart:io' as io;
import 'dart:math' as math;

import 'package:dartchess/dartchess.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/coach/coach_service.dart';
import 'package:hindsight/coach/endgame_controller.dart';
import 'package:hindsight/play/position_judge.dart';
import 'package:review_core/review_core.dart';

const _fixture = 'test/fixtures/endgame_probes.json';

/// Tablebase verdicts by FEN (without the move counters), one line each:
/// "Kqk W13 h1c6:W13 h1d5:D …".
class _Tables {
  _Tables() {
    final f = io.File(_fixture);
    if (f.existsSync()) _data.addAll((jsonDecode(f.readAsStringSync()) as Map).cast<String, String?>());
  }

  final _data = <String, String?>{};
  final _record = io.Platform.environment['UPDATE_ENDGAME_PROBES'] == '1';
  bool _dirty = false;

  static String _key(String fen) => fen.split(' ').take(4).join(' ');

  Future<TbProbe?> probe(String fen) async {
    final key = _key(fen);
    if (!_data.containsKey(key)) {
      if (!_record) throw StateError('No recorded verdict for $key: run with UPDATE_ENDGAME_PROBES=1.');
      _data[key] = _run(fen);
      _dirty = true;
    }
    final line = _data[key];
    return line == null ? null : _parse(line);
  }

  static String? _run(String fen) {
    final r = io.Process.runSync('rust/target/release/coach-tools', ['probe', ...fen.split(' '), '--json']);
    if (r.exitCode != 0) return null;
    final j = jsonDecode(r.stdout as String) as Map<String, Object?>;
    String v(Object? outcome, Object? plies) => '${(outcome! as String)[0]}${plies ?? ''}';
    return [
      j['ending'],
      v(j['outcome'], j['plies']),
      for (final m in (j['moves']! as List).cast<Map<String, Object?>>()) '${m['uci']}:${v(m['outcome'], m['plies'])}',
    ].join(' ');
  }

  static TbProbe _parse(String line) {
    final parts = line.split(' ');
    (TbOutcome, int?) v(String s) => (
      switch (s[0]) { 'W' => TbOutcome.win, 'D' => TbOutcome.draw, _ => TbOutcome.loss },
      s.length > 1 ? int.parse(s.substring(1)) : null,
    );
    final (outcome, plies) = v(parts[1]);
    return TbProbe(
      ending: Ending.values.byName(parts[0].toLowerCase()),
      outcome: outcome,
      plies: plies,
      moves: [
        for (final m in parts.skip(2))
          () {
            final (o, p) = v(m.split(':')[1]);
            return TbMove(uci: m.split(':')[0], outcome: o, plies: p);
          }(),
      ],
    );
  }

  void save() {
    if (!_dirty) return;
    final sorted = Map.fromEntries(_data.entries.toList()..sort((a, b) => a.key.compareTo(b.key)));
    io.File(_fixture).writeAsStringSync('${const JsonEncoder.withIndent(' ').convert(sorted)}\n');
  }
}

EndgameView _def(
  String fen, {
  EndgameGoal goal = EndgameGoal.win,
  EndgameJudge judge = EndgameJudge.tablebase,
  int? par,
  int? limit,
  int? hold,
}) => EndgameView(
  id: 'test',
  group: 'Test',
  title: 'Test',
  goal: goal,
  fen: fen,
  judge: judge,
  par: par,
  limit: limit,
  hold: hold,
  skill: 'queen_endgames',
  skillName: 'Queen endgames',
  rating: 900,
  idea: 'The idea.',
  about: 'About.',
  stars: 0,
  attempts: 0,
  due: false,
);

NormalMove _m(String uci) => Move.parse(uci)! as NormalMove;

/// A judge with scripted verdicts on the position after each move.
class _ScriptedJudge implements PositionJudge {
  _ScriptedJudge(this.verdict);
  final PositionEval? Function(Position position, List<String> ucis) verdict;
  int cancels = 0;

  @override
  Future<PositionEval?> judge({
    required String startFen,
    required List<String> ucis,
    required Position position,
    required int depth,
    int multiPv = 1,
    int? movetimeMs,
  }) async => verdict(position, ucis);

  @override
  void cancel() => cancels++;
}

void main() {
  final tables = _Tables();
  tearDownAll(tables.save);

  EndgameController make(EndgameView def, {PositionJudge? judge}) =>
      EndgameController(def: def, probe: tables.probe, judge: judge, random: math.Random(7));

  /// Plays the tables' first choice until the drill stops.
  Future<void> playBest(EndgameController c, {int max = 80}) async {
    while (c.status == EndgameStatus.playing && max-- > 0) {
      final p = (await tables.probe(c.position.fen))!;
      await c.play(_m(p.moves.first.uci));
    }
  }

  group('tablebase wins', () {
    test('a mate in one is three stars', () async {
      final c = make(_def('7k/8/6K1/8/8/8/8/1Q6 w - - 0 1', limit: 5));
      await c.begin();
      expect(c.status, EndgameStatus.playing);
      expect(c.bestPlies, 1);
      expect(c.message, contains('Mate in 1'));
      await c.play(_m('b1b8'));
      expect(c.status, EndgameStatus.done);
      expect((c.success, c.stars, c.recordHints, c.moves, c.wasted), (true, 3, 0, 1, 0));
      expect(c.summary, 'Done in 1 move: the quickest way.');
    });

    test('a stalemate slips; taken back and finished it still counts as a miss', () async {
      final c = make(_def('7k/8/6K1/8/8/8/8/1Q6 w - - 0 1', limit: 5));
      await c.begin();
      await c.play(_m('b1b3'));
      expect(c.status, EndgameStatus.slipped);
      expect(c.message, startsWith('Stalemate'));
      expect(c.position.isStalemate, isTrue);
      expect(c.yourTurn, isFalse);

      c.takeBack();
      expect((c.status, c.moves, c.help), (EndgameStatus.playing, 0, 1));
      expect(c.position.fen, c.start.fen);
      await c.play(_m('b1b8'));
      expect(c.status, EndgameStatus.done);
      expect((c.success, c.stars, c.recordHints), (false, 0, 1));
      expect(c.summary, contains('counts as a miss'));
    });

    test('ending a slipped attempt names a move that kept the win', () async {
      final c = make(_def('7k/8/6K1/8/8/8/8/1Q6 w - - 0 1', limit: 5));
      await c.begin();
      await c.play(_m('b1a2'));
      expect(c.status, EndgameStatus.slipped);
      await c.giveUp();
      expect(c.status, EndgameStatus.ended);
      expect(c.betterSan, 'Qb8#');
      expect(c.summary, endsWith('Better was Qb8#.'));
      expect(c.success, isFalse);
    });

    test('leaving the queen to be taken is caught before the capture', () async {
      final c = make(_def('8/8/8/4k3/8/8/8/4K2Q w - - 0 1', limit: 25));
      await c.begin();
      expect(c.bestPlies, 13);
      await c.play(_m('h1e4'));
      expect(c.status, EndgameStatus.slipped);
      expect(c.message, 'That leaves the queen to be taken: a draw.');
    });

    test('against perfect defence, wasted plies are exactly the extra moves', () async {
      final c = make(_def('8/8/8/4k3/8/8/8/4K2Q w - - 0 1', limit: 25));
      await c.begin();
      // h1h2 mates in 19 plies instead of 13: three moves slower.
      await c.play(_m('h1h2'));
      expect(c.wasted, 6);
      expect(c.message, 'That still wins, but takes 3 more moves.');
      expect(c.tone, EndgameTone.neutral);
      await playBest(c);
      expect(c.status, EndgameStatus.done);
      expect(c.position.isCheckmate, isTrue);
      expect(c.moves, (13 + 6 + 1) ~/ 2);
      expect((c.success, c.stars, c.recordHints), (true, 2, 1));
      expect(c.summary, 'Done in 10 moves: 3 moves slower than perfect play.');
    });

    test('hints show the piece, then a quickest move, and cost a star', () async {
      final c = make(_def('8/8/8/4k3/8/8/8/4K2Q w - - 0 1', limit: 25));
      await c.begin();
      await c.showHint();
      expect((c.hintLevel, c.help, c.hint), (1, 1, _m('h1c6')));
      await c.showHint();
      expect((c.hintLevel, c.canHint), (2, false));
      await c.play(c.hint!);
      expect(c.hintLevel, 0);
      expect(c.hint, isNull);
      expect(c.message, startsWith('Best move: mate in 6'));
      await playBest(c);
      expect((c.success, c.wasted, c.stars), (true, 0, 2));
    });

    test('running out of moves ends the attempt', () async {
      final c = make(_def('8/8/8/4k3/8/8/8/4K2Q w - - 0 1', limit: 2));
      await c.begin();
      await playBest(c);
      expect(c.status, EndgameStatus.ended);
      expect(c.moves, 2);
      expect(c.message, 'Out of moves: the goal was 2.');
      expect(c.success, isFalse);
    });

    test('king and pawn: the drill ends at a safe promotion', () async {
      final c = make(_def('4k3/8/4K3/4P3/8/8/8/8 w - - 0 1', limit: 20));
      await c.begin();
      expect(c.message, 'Win: queen the pawn safely.');
      await playBest(c);
      expect(c.status, EndgameStatus.done);
      expect(c.lastMove!.promotion, Role.queen);
      expect((c.success, c.stars), (true, 3));
    });

    test('king and pawn: a king move that gives away the opposition slips', () async {
      final c = make(_def('8/8/4k3/8/8/4K3/4P3/8 w - - 0 1', limit: 25));
      await c.begin();
      await c.play(_m('e3d3'));
      expect(c.status, EndgameStatus.slipped);
      expect(c.message, 'That lets the win slip: with best defence it is a draw.');
    });
  });

  group('tablebase draws', () {
    test('holding for the set number of moves succeeds', () async {
      final c = make(_def('8/8/8/3k4/8/4K3/4P3/8 b - - 0 1', goal: EndgameGoal.draw, hold: 6));
      await c.begin();
      expect(c.message, 'Hold the draw for 6 moves.');
      await playBest(c);
      expect(c.status, EndgameStatus.done);
      expect((c.success, c.stars, c.moves), (true, 3, 6));
      expect(c.summary, 'You held the draw for 6 moves.');
    });

    test('a losing king move slips', () async {
      final c = make(_def('8/8/8/3k4/8/4K3/4P3/8 b - - 0 1', goal: EndgameGoal.draw, hold: 6));
      await c.begin();
      await c.play(_m('d5c4'));
      expect(c.status, EndgameStatus.slipped);
      expect(c.message, 'That loses: White now wins with best play.');
    });

    test('the attacker tries the move with the fewest saving replies', () async {
      final c = make(_def('8/8/8/3k4/8/4K3/4P3/8 b - - 0 1', goal: EndgameGoal.draw, hold: 6));
      await c.begin();
      await c.play(_m('d5e5'));
      expect(c.status, EndgameStatus.playing);
      final reply = c.lastMove!;
      final before = Chess.fromSetup(Setup.parseFen('8/8/8/4k3/8/4K3/4P3/8 w - - 1 2'));
      final options = (await tables.probe(before.fen))!.moves.where((m) => m.outcome == TbOutcome.draw);
      var fewest = 1 << 30;
      final counts = <String, int>{};
      for (final o in options) {
        final next = (await tables.probe(before.play(_m(o.uci)).fen))!;
        final saving = next.moves.isEmpty ? 1 << 29 : next.moves.where((m) => m.outcome != TbOutcome.loss).length;
        counts[o.uci] = saving;
        fewest = math.min(fewest, saving);
      }
      expect(counts[reply.uci], fewest);
    });
  });

  group('engine drills', () {
    const rooks = '8/8/8/3k4/8/8/8/R3K2R w - - 0 1';

    test('a drill beyond the tables needs the engine', () async {
      final c = make(_def(rooks, judge: EndgameJudge.engine, par: 6, limit: 15));
      await c.begin();
      expect(c.status, EndgameStatus.unavailable);
      expect(c.message, 'This drill needs the engine.');
    });

    test('a winning move gets the engine reply; a drawing one slips', () async {
      final judge = _ScriptedJudge((position, ucis) {
        if (ucis.last == 'h1h5') {
          return const PositionEval(eval: Eval.mate(4), lines: [EngineLine(uci: 'd5c6', eval: Eval.mate(4))]);
        }
        return const PositionEval(eval: Eval.cp(0), lines: [EngineLine(uci: 'c6b7', eval: Eval.cp(0))]);
      });
      final c = make(_def(rooks, judge: EndgameJudge.engine, par: 6, limit: 15), judge: judge);
      await c.begin();
      expect(c.message, 'Win: par is 6 moves.');
      await c.play(_m('h1h5'));
      expect(c.status, EndgameStatus.playing);
      expect(c.message, 'Still winning: mate in 4.');
      expect(c.lastMove, _m('d5c6'));
      expect(c.position.turn, Side.white);

      await c.play(_m('a1a2'));
      expect(c.status, EndgameStatus.slipped);
      expect(c.message, 'That lets the win slip.');
      c.takeBack();
      expect(judge.cancels, 1);
      expect((c.moves, c.position.turn, c.lastMove), (1, Side.white, _m('d5c6')));
    });

    test('holding with the engine: a losing move slips, holding succeeds', () async {
      const philidor = '4k3/8/r7/4PK2/8/8/8/7R b - - 0 1';
      var lose = false;
      final judge = _ScriptedJudge((position, ucis) {
        if (lose) return const PositionEval(eval: Eval.cp(600), lines: [EngineLine(uci: 'h1h8', eval: Eval.cp(600))]);
        final reply = position.legalMoves.entries.first;
        final uci = NormalMove(from: reply.key, to: reply.value.squares.first).uci;
        return PositionEval(eval: const Eval.cp(10), lines: [EngineLine(uci: uci, eval: const Eval.cp(10))]);
      });
      final c = make(_def(philidor, goal: EndgameGoal.draw, judge: EndgameJudge.engine, hold: 2), judge: judge);
      await c.begin();
      lose = true;
      await c.play(_m('a6a1'));
      expect(c.status, EndgameStatus.slipped);
      expect(c.message, 'That loses: White can now force the win.');
      c.takeBack();
      lose = false;
      await c.play(_m('a6b6'));
      expect(c.message, 'Still holding. 1 to go.');
      await c.play(_m(c.position.legalMoves.entries
          .where((e) => c.position.board.roleAt(e.key) == Role.king)
          .map((e) => NormalMove(from: e.key, to: e.value.squares.first).uci)
          .first));
      expect(c.status, EndgameStatus.done);
      // The slip still counts: held after a takeback, the attempt is a miss.
      expect((c.success, c.stars, c.recordHints), (false, 0, 1));
    });
  });

  test('a position outside the tables is unavailable', () async {
    final c = make(_def('8/8/8/3k4/8/8/8/R3K2R w - - 0 1'));
    await c.begin();
    expect(c.status, EndgameStatus.unavailable);
  });
}
