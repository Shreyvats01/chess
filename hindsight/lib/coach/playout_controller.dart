import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:dartchess/dartchess.dart';
import 'package:review_core/review_core.dart' show Eval, PositionEval, WinProbabilityConfig, parseUciMove;
import 'package:shared_preferences/shared_preferences.dart';

import '../play/bot.dart';
import '../play/game_record.dart';
import '../play/position_judge.dart';
import 'board_drill.dart';
import 'coach_service.dart';

/// A play-out left in the middle: as it stood when it was last your move.
class SavedPlayout {
  const SavedPlayout({
    required this.id,
    this.ucis = const [],
    this.help = 0,
    this.missed = false,
    this.ms = 0,
    this.keep,
  });

  /// One at a time: a new one takes the place of the last.
  static const key = 'playout.current';

  final String id;
  final List<String> ucis;
  final int help;

  /// The goal was lost on the way, and the move taken back.
  final bool missed;
  final int ms;

  /// The expected points to keep, as judged at the start.
  final double? keep;

  Map<String, Object?> toJson() => {'id': id, 'moves': ucis, 'help': help, 'missed': missed, 'ms': ms, 'keep': ?keep};

  static SavedPlayout? load(SharedPreferences prefs) {
    try {
      final j = (jsonDecode(prefs.getString(key)!) as Map).cast<String, Object?>();
      return SavedPlayout(
        id: j['id']! as String,
        ucis: (j['moves']! as List).cast<String>(),
        help: j['help']! as int,
        missed: j['missed']! as bool,
        ms: j['ms']! as int,
        keep: (j['keep'] as num?)?.toDouble(),
      );
    } catch (_) {
      // None, or nothing that can be read.
      return null;
    }
  }

  static Future<void> store(SharedPreferences prefs, SavedPlayout? s) =>
      s == null ? prefs.remove(key) : prefs.setString(key, jsonEncode(s.toJson()));
}

/// A position from one of the player's games, played on against a bot at
/// their level. Stockfish judges every move: one that costs as much as the
/// move in the game did stops play until it is taken back. The goal is
/// reached by mate, or by still having enough after the last move.
class PlayoutController extends BoardDrill {
  PlayoutController({
    required this.def,
    required this.judge,
    required this.bot,
    required this.curve,
    this.saved,
    this.onSave,
  }) : _record = GameRecord(Chess.fromSetup(Setup.parseFen(def.fen)));

  final PlayoutView def;
  final PositionJudge judge;
  final Bot bot;

  /// How centipawns become expected points.
  final WinProbabilityConfig curve;

  /// Where an earlier attempt was left.
  final SavedPlayout? saved;

  /// Keeps the attempt, whenever it is your move, or forgets it (null).
  final void Function(SavedPlayout?)? onSave;

  GameRecord _record;

  /// The verdict on the position it is your move in, asked for early.
  Future<PositionEval?>? _before;

  /// The one your last move was played from.
  PositionEval? _last;
  late double _keep = def.keep;

  bool get winGoal => def.goal == PlayoutGoal.win;

  @override
  Position get start => _record.start;
  @override
  Position get position => _record.position;
  @override
  NormalMove? get lastMove => _record.lastMove;
  @override
  int? get length => def.moves;
  @override
  bool get hasMoved => _record.length > 0;

  /// The move that was played in the game.
  String? get playedSan {
    final m = parseUciMove(start, def.played);
    return m == null ? null : start.makeSan(m).$2;
  }

  @override
  String get summary {
    if (status == BoardDrillStatus.ended) return betterSan == null ? 'It comes back soon.' : 'Better was $betterSan.';
    if (missed) return 'Finished after a slip, so this one counts as a miss. It comes back soon.';
    final n = '$moves ${BoardDrill.movesWord(moves)}';
    final how = position.isCheckmate
        ? 'You won it in $n.'
        : winGoal
        ? 'You kept the win for $n.'
        : 'You held on for $n.';
    final played = playedSan;
    return played == null ? how : '$how In the game you played $played.';
  }

  @override
  void dispose() {
    judge.cancel();
    bot.cancel();
    super.dispose();
  }

  // ------------------------------------------------------------------ play

  @override
  Future<void> begin() async {
    final from = saved;
    if (from != null && from.id == def.id) {
      try {
        for (final uci in from.ucis) {
          _record.playUci(uci);
        }
        if (position.turn != player || _record.automaticOutcome() != null) throw const FormatException();
        moves = _record.length ~/ 2;
        help = from.help;
        missed = from.missed;
        earlierMs = from.ms;
        _keep = from.keep ?? def.keep;
      } catch (_) {
        _record = GameRecord(start);
      }
    }
    try {
      _before = _judge();
      if (_record.length == 0) {
        final e = await _before;
        if (disposed) return;
        if (e == null) throw StateError('no verdict');
        // A quick look may see a little less in it than the review did.
        _keep = math.min(def.keep, _ep(e.eval) - 0.03);
      }
      ready(_record.length == 0 ? _goal : 'Where you left it. $_goal');
      _save();
    } catch (e) {
      if (!disposed) unavailable('Could not start this position: $e');
    }
  }

  String get _goal => winGoal ? 'Win it this time.' : 'Hold on this time.';

  Future<PositionEval?> _judge() =>
      judge.judge(startFen: def.fen, ucis: _record.ucis, position: position, depth: 14, movetimeMs: 700);

  double _ep(Eval e) => e.expectedPoints(player, k: curve.k, cpClamp: curve.cpClamp);

  @override
  Future<void> play(NormalMove move) async {
    if (!yourTurn) return;
    final before = _before ??= _judge();
    try {
      _record.play(move);
    } on ArgumentError {
      return;
    }
    clearHint();
    moves++;
    busy = true;
    notify();
    try {
      _last = await before;
      if (disposed) return;
      await _afterMove();
    } catch (e) {
      if (!disposed) unavailable('Lost the thread: $e');
    }
    if (disposed) return;
    busy = false;
    if (status == BoardDrillStatus.playing) _before = _judge();
    _save();
    notify();
  }

  Future<void> _afterMove() async {
    if (position.isCheckmate) return done('Checkmate.');
    if (_record.automaticOutcome() != null) {
      if (!winGoal) return done('A draw. That saves it.');
      return slip(position.isStalemate ? 'Stalemate: the king has no move, so it is a draw.' : 'That is a draw.');
    }
    final verdict = await _judge();
    if (disposed) return;
    final last = _last;
    if (verdict == null || last == null) throw StateError('no verdict');
    final had = _ep(last.eval), has = _ep(verdict.eval);
    final loss = math.max(0.0, had - has);
    if (has < _keep && (loss >= def.slip || has < _keep * 0.6)) return slip(_slipped(verdict));
    if (moves >= def.moves) {
      if (has >= _keep) return done(winGoal ? 'Still winning.' : 'Still in the game.');
      return end(winGoal ? 'The win is gone.' : 'This is lost now.');
    }
    _comment(has, loss);
    final reply = await bot.choose(BotTurn(startFen: def.fen, ucis: _record.ucis, position: position));
    if (disposed) return;
    if (reply == null) throw StateError('no reply');
    _record.playUci(reply.uci);
    if (position.isCheckmate) return end('Checkmated.');
    if (_record.automaticOutcome() != null) {
      return winGoal ? end('The game ended in a draw.') : done('A draw. That saves it.');
    }
  }

  /// What the slip allows, and whether it was the game's own.
  String _slipped(PositionEval verdict) {
    final again = _record.length == 1 && _record.moves.first.uci == def.played;
    final what = winGoal ? 'lets the win go' : 'loses';
    final answer = parseUciMove(position, verdict.best?.uci ?? '');
    return [
      again ? 'That is the move from the game, and it $what.' : 'That $what.',
      if (answer != null) 'The answer is ${position.makeSan(answer).$2}.',
    ].join(' ');
  }

  void _comment(double has, double loss) {
    final fine = loss < 0.06 && has >= _keep;
    final text = has < _keep
        ? winGoal
              ? 'The win is getting thin.'
              : 'This is getting hard.'
        : !fine
        ? winGoal
              ? 'Still winning, but there was better.'
              : 'Still a game, but there was better.'
        : winGoal
        ? has >= 0.95
              ? 'Good. This is winning clearly.'
              : 'Good. Still winning.'
        : has >= 0.65
        ? 'Good. You are the one who is better now.'
        : 'Good. Still a game.';
    say(text, fine ? DrillTone.good : DrillTone.neutral);
  }

  // ----------------------------------------------------------- help, undo

  @override
  Future<NormalMove?> bestMove() async {
    final e = await (_before ??= _judge());
    final uci = e?.best?.uci;
    return uci == null ? null : parseUciMove(position, uci);
  }

  @override
  Future<String?> betterThanLast() async {
    final uci = _last?.best?.uci;
    if (uci == null) return null;
    final at = _record.length < 2 ? start : _record.moves[_record.length - 2].after;
    final m = parseUciMove(at, uci);
    return m == null ? null : at.makeSan(m).$2;
  }

  @override
  Future<void> showHint() async {
    await super.showHint();
    _save();
  }

  @override
  void takeBack() {
    if (!canTakeBack) return;
    final slipped = status == BoardDrillStatus.slipped;
    // The reply too, if there was one.
    _record.undo(slipped ? 1 : 2);
    _before = slipped && _last != null ? Future.value(_last) : _judge();
    moves--;
    help++;
    clearHint();
    status = BoardDrillStatus.playing;
    say('Taken back. $_goal', DrillTone.neutral);
    _save();
  }

  @override
  Future<void> giveUp() async {
    await super.giveUp();
    _save();
  }

  /// Keeps the position it is your move in. After a slip that is the one
  /// before it, with the slip on record.
  void _save() {
    final keep = onSave;
    if (keep == null || disposed) return;
    if (finished) return keep(null);
    final slipped = status == BoardDrillStatus.slipped;
    if (!slipped && status != BoardDrillStatus.playing) return;
    final ucis = _record.ucis;
    keep(
      SavedPlayout(
        id: def.id,
        ucis: slipped ? ucis.sublist(0, ucis.length - 1) : ucis,
        help: help,
        missed: missed,
        ms: ms,
        keep: _keep,
      ),
    );
  }
}
