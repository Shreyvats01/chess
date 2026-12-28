import 'dart:async';
import 'dart:math' as math;

import 'package:dartchess/dartchess.dart';
import 'package:review_core/review_core.dart' show Eval, parseUciMove, standardUci;

import '../play/position_judge.dart';
import 'board_drill.dart';
import 'coach_service.dart';

/// The exact verdict for a position, or null outside the tables.
typedef TablebaseProbe = Future<TbProbe?> Function(String fen);

/// One endgame drill in play. The player takes the side to move; the
/// opponent defends perfectly (the tablebase's longest resistance) or, for
/// endings beyond the tables, with full-strength Stockfish. Every move is
/// judged: one that throws the result away stops play until it is taken
/// back, so mistakes are caught where they happen.
class EndgameController extends BoardDrill {
  EndgameController({required this.def, required this.probe, this.judge, math.Random? random})
    : start = Chess.fromSetup(Setup.parseFen(def.fen)),
      _random = random ?? math.Random() {
    position = start;
  }

  final EndgameView def;
  final TablebaseProbe probe;

  /// The engine, for drills the tables do not cover.
  final PositionJudge? judge;
  @override
  final Position start;
  final math.Random _random;

  @override
  late Position position;
  @override
  NormalMove? lastMove;

  /// Plies of mate given away against perfect play (tablebase wins).
  int wasted = 0;

  /// Plies to mate from the start with best play (tablebase wins).
  int? bestPlies;

  TbProbe? _probe;
  final List<String> _ucis = [];
  final List<_Step> _history = [];

  bool get tablebase => def.judge == EndgameJudge.tablebase;
  bool get winGoal => def.goal == EndgameGoal.win;

  /// Moves allowed for a win, if limited.
  int? get limit => winGoal ? def.limit : null;

  @override
  int? get length => limit ?? def.hold;

  @override
  bool get hasMoved => _history.isNotEmpty;

  /// 1 to 3 for a success, from how directly it was done and the help used.
  int get stars {
    if (!success) return 0;
    var s = 3;
    if (winGoal) {
      if (tablebase) {
        if (wasted > 8) {
          s -= 2;
        } else if (wasted > 2) {
          s -= 1;
        }
      } else if (def.par case final par?) {
        final mid = (par + (def.limit ?? par * 2)) ~/ 2;
        if (moves > mid) {
          s -= 2;
        } else if (moves > par) {
          s -= 1;
        }
      }
    }
    if (help >= 3) {
      s -= 2;
    } else if (help >= 1) {
      s -= 1;
    }
    return s.clamp(1, 3);
  }

  /// What to record with the coach as hints: three minus the stars for a
  /// success, else the help used.
  @override
  int get recordHints => success ? 3 - stars : math.min(help, 3);

  @override
  String get summary {
    if (status == BoardDrillStatus.ended) return betterSan == null ? 'It comes back soon.' : 'Better was $betterSan.';
    if (missed) return 'Finished after a slip, so this one counts as a miss. Try it again cleanly.';
    if (!winGoal) return 'You held the draw for $moves ${BoardDrill.movesWord(moves)}.';
    final par = def.par;
    if (tablebase) {
      final extra = wasted ~/ 2;
      final how = extra == 0 ? 'the quickest way' : '$extra ${BoardDrill.movesWord(extra)} slower than perfect play';
      return 'Done in $moves ${BoardDrill.movesWord(moves)}: $how.';
    }
    return par == null
        ? 'Done in $moves ${BoardDrill.movesWord(moves)}.'
        : 'Done in $moves ${BoardDrill.movesWord(moves)} (par $par).';
  }

  @override
  void dispose() {
    judge?.cancel();
    super.dispose();
  }

  // ------------------------------------------------------------------ play

  @override
  Future<void> begin() async {
    try {
      if (tablebase) {
        final p = await probe(start.fen);
        if (disposed) return;
        final wanted = winGoal ? TbOutcome.win : TbOutcome.draw;
        if (p == null || p.outcome != wanted) {
          return unavailable('The tables do not cover this position.');
        }
        _probe = p;
        bestPlies = p.plies;
      } else if (judge == null) {
        return unavailable('This drill needs the engine.');
      }
      ready(_goal());
    } catch (e) {
      unavailable('Could not start this drill: $e');
    }
  }

  @override
  Future<void> play(NormalMove move) async {
    if (!yourTurn) return;
    final m = parseUciMove(position, move.uci);
    if (m == null) return;
    final before = position;
    final uci = standardUci(before, m);
    _history.add(_Step(before, _probe, lastMove, wasted, _ucis.length));
    clearHint();
    position = before.play(m);
    lastMove = m;
    _ucis.add(uci);
    moves++;
    busy = true;
    notify();
    try {
      if (tablebase) {
        await _afterTablebaseMove(before, uci, m);
      } else {
        await _afterEngineMove(before, m);
      }
    } catch (e) {
      if (disposed) return;
      busy = false;
      unavailable('Lost the thread: $e');
      return;
    }
    if (disposed) return;
    busy = false;
    notify();
  }

  Future<void> _afterTablebaseMove(Position before, String uci, NormalMove m) async {
    final p = _probe!;
    final judged = p.moves.where((x) => x.uci == uci).firstOrNull;
    if (judged == null) throw StateError('no verdict for $uci');
    final after = position;
    if (winGoal) {
      if (judged.outcome != TbOutcome.win) return slip(_lostWin(after, p.ending));
      final extra = (judged.plies ?? 0) - (p.plies ?? 0);
      wasted += extra;
      if (after.isCheckmate) return done('Checkmate.');
      if (m.promotion != null) return done('The pawn promotes safely: the rest is a basic mate.');
      if (_outOfMoves()) return;
      final left = (judged.plies ?? 1) ~/ 2;
      if (extra == 0) {
        say(p.ending == Ending.kpk ? 'Best move.' : 'Best move: mate in $left.', DrillTone.good);
      } else {
        final more = extra ~/ 2;
        say('That still wins, but takes $more more ${BoardDrill.movesWord(more)}.', DrillTone.neutral);
      }
    } else {
      if (judged.outcome == TbOutcome.loss) {
        return slip('That loses: ${_side(player.opposite)} now wins with best play.');
      }
      if (after.isInsufficientMaterial) return done('The pawn is gone: a dead draw.');
      if (moves >= (def.hold ?? 0)) return done('Held.');
      final left = (def.hold ?? 0) - moves;
      say('Still a draw. $left to go.', DrillTone.good);
    }
    final child = await probe(after.fen);
    if (disposed) return;
    if (child == null || child.moves.isEmpty) throw StateError('no reply from ${after.fen}');
    final reply = await _tablebaseReply(child, after);
    if (disposed) return;
    _reply(reply);
    if (!winGoal && (position.isInsufficientMaterial || position.isStalemate)) return done('A dead draw.');
    _probe = await probe(position.fen);
    if (_probe == null) throw StateError('no verdict for ${position.fen}');
  }

  /// The defence: the longest resistance when losing. Holding a draw, the
  /// attacker tries the move that leaves the fewest saving replies.
  Future<String> _tablebaseReply(TbProbe child, Position at) async {
    final best = _best(child);
    if (winGoal || best.length == 1) return best[_random.nextInt(best.length)].uci;
    var fewest = 1 << 30;
    final testing = <String>[];
    for (final c in best) {
      final m = parseUciMove(at, c.uci);
      if (m == null) continue;
      final next = await probe(at.play(m).fen);
      // A stalemate or a dead draw is no test at all.
      final saving = next == null || next.moves.isEmpty
          ? 1 << 29
          : next.moves.where((x) => x.outcome != TbOutcome.loss).length;
      if (saving < fewest) {
        fewest = saving;
        testing.clear();
      }
      if (saving == fewest) testing.add(c.uci);
    }
    if (testing.isEmpty) return best.first.uci;
    return testing[_random.nextInt(testing.length)];
  }

  Future<void> _afterEngineMove(Position before, NormalMove m) async {
    final after = position;
    final eval = await judge!.judge(
      startFen: def.fen,
      ucis: List.of(_ucis),
      position: after,
      depth: 14,
      movetimeMs: 700,
    );
    if (disposed || eval == null) return;
    final e = eval.eval;
    if (winGoal) {
      if (after.isCheckmate) return done('Checkmate.');
      if (!_winning(e)) return slip(after.isStalemate ? _stalemate : 'That lets the win slip.');
      if (m.promotion == Role.queen) return done('Promoted, still winning.');
      if (_outOfMoves()) return;
      final mate = e.mate;
      say(
        mate != null && e.matingSide == player ? 'Still winning: mate in ${mate.abs()}.' : 'Still winning.',
        DrillTone.good,
      );
    } else {
      if (_losing(e)) return slip('That loses: ${_side(player.opposite)} can now force the win.');
      if (after.isStalemate || after.isInsufficientMaterial) return done('A dead draw.');
      if (moves >= (def.hold ?? 0)) return done('Held.');
      final left = (def.hold ?? 0) - moves;
      say('Still holding. $left to go.', DrillTone.good);
    }
    final reply = eval.lines.firstOrNull?.uci;
    if (reply == null) throw StateError('no reply from ${after.fen}');
    _reply(reply);
    if (position.isCheckmate) return end('Checkmated.');
    if (position.isStalemate || position.isInsufficientMaterial) {
      return winGoal ? end('The game ended in a draw.') : done('A dead draw.');
    }
  }

  bool _winning(Eval e) => e.isMate ? e.matingSide == player : e.cpFor(player) >= 200;
  bool _losing(Eval e) => e.isMate ? e.matingSide == player.opposite : e.cpFor(player) <= -250;

  void _reply(String uci) {
    final m = parseUciMove(position, uci);
    if (m == null) throw StateError('illegal reply $uci');
    position = position.play(m);
    lastMove = m;
    _ucis.add(uci);
  }

  bool _outOfMoves() {
    final l = limit;
    if (l == null || moves < l) return false;
    end('Out of moves: the goal was $l.');
    return true;
  }

  // ----------------------------------------------------------- help, undo

  @override
  void takeBack() {
    if (!canTakeBack) return;
    judge?.cancel();
    final s = _history.removeLast();
    position = s.position;
    _probe = s.probe;
    lastMove = s.lastMove;
    wasted = s.wasted;
    _ucis.length = s.ucis;
    moves--;
    help++;
    clearHint();
    busy = false;
    status = BoardDrillStatus.playing;
    say('Taken back. ${_goal()}', DrillTone.neutral);
  }

  @override
  Future<NormalMove?> bestMove() => _bestMove(position, _probe);

  @override
  Future<String?> betterThanLast() async {
    final s = _history.lastOrNull;
    final m = s == null ? null : await _bestMove(s.position, s.probe, ucis: _ucis.sublist(0, s.ucis));
    return m == null ? null : s!.position.makeSan(m).$2;
  }

  Future<NormalMove?> _bestMove(Position at, TbProbe? p, {List<String>? ucis}) async {
    if (tablebase) {
      final best = p == null ? const <TbMove>[] : _best(p);
      return best.isEmpty ? null : parseUciMove(at, best.first.uci);
    }
    final eval = await judge!.judge(
      startFen: def.fen,
      ucis: ucis ?? List.of(_ucis),
      position: at,
      depth: 14,
      movetimeMs: 800,
    );
    final uci = eval?.lines.firstOrNull?.uci;
    return uci == null ? null : parseUciMove(at, uci);
  }

  String _goal() {
    if (!winGoal) return 'Hold the draw for ${def.hold} moves.';
    final p = bestPlies;
    if (tablebase && p != null && _probe?.ending != Ending.kpk) {
      return 'Mate in ${(p + 1) ~/ 2} with best play${limit == null ? '' : '; you have $limit moves'}.';
    }
    if (tablebase) return 'Win: queen the pawn safely.';
    return def.par == null ? 'Win.' : 'Win: par is ${def.par} moves.';
  }

  static String _lostWin(Position after, Ending ending) {
    if (after.isStalemate) return _stalemate;
    return switch (ending) {
      Ending.kqk => 'That leaves the queen to be taken: a draw.',
      Ending.krk => 'That leaves the rook to be taken: a draw.',
      Ending.kpk => 'That lets the win slip: with best defence it is a draw.',
    };
  }

  static const _stalemate = 'Stalemate: the king has no move, so it is a draw.';

  static String _side(Side s) => s == Side.white ? 'White' : 'Black';

  /// The moves that keep a probe's best result, as the tables rank them.
  static List<TbMove> _best(TbProbe p) {
    if (p.moves.isEmpty) return const [];
    final top = p.moves.first;
    return [
      for (final m in p.moves)
        if (m.outcome == top.outcome && (top.outcome == TbOutcome.draw || m.plies == top.plies)) m,
    ];
  }
}

class _Step {
  const _Step(this.position, this.probe, this.lastMove, this.wasted, this.ucis);
  final Position position;
  final TbProbe? probe;
  final NormalMove? lastMove;
  final int wasted;
  final int ucis;
}
