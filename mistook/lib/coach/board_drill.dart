import 'dart:math' as math;

import 'package:dartchess/dartchess.dart';
import 'package:flutter/foundation.dart';

enum BoardDrillStatus {
  /// Getting ready: the first verdict is not in yet.
  loading,

  /// The player is to move, or the opponent is replying.
  playing,

  /// The last move lost the goal: take it back, or end the attempt.
  slipped,

  /// The goal is reached.
  done,

  /// The attempt ended without reaching the goal.
  ended,

  /// The drill cannot be judged here: no engine, or not a table position.
  unavailable,
}

enum DrillTone { neutral, good, bad }

/// A position played out against an opponent: an endgame, or a moment from
/// one of the player's games. The player takes the side to move. Every move
/// is judged, and one that throws the goal away stops play until it is taken
/// back, so mistakes are caught where they happen.
abstract class BoardDrill extends ChangeNotifier {
  Position get start;
  Position get position;
  NormalMove? get lastMove;

  BoardDrillStatus status = BoardDrillStatus.loading;

  /// Waiting for a verdict, a reply or a hint.
  bool busy = false;

  /// The line under the board: the goal, then the verdict on each move.
  String message = '';
  DrillTone tone = DrillTone.neutral;

  /// Hints asked for this move: 1 marks the piece, 2 shows the move.
  int hintLevel = 0;
  NormalMove? _hint;

  /// Hint steps and takebacks over the attempt.
  int help = 0;

  /// The goal was lost at some point (the attempt no longer counts as a
  /// success, even if it is taken back and finished).
  bool missed = false;

  /// Your moves so far.
  int moves = 0;

  /// After the attempt ended: a move that kept the goal instead.
  String? betterSan;

  final _watch = Stopwatch();

  /// Time on this attempt before it was left and taken up again.
  @protected
  int earlierMs = 0;

  bool _disposed = false;

  /// Time spent on the attempt.
  int get ms => earlierMs + _watch.elapsedMilliseconds;

  Side get player => start.turn;

  /// Moves the goal takes or allows, if there is such a number.
  int? get length;

  /// Whether there is a move of yours to take back.
  @protected
  bool get hasMoved;

  bool get yourTurn => status == BoardDrillStatus.playing && !busy && position.turn == player;
  bool get canHint => yourTurn && hintLevel < 2;
  bool get canTakeBack =>
      !busy && (status == BoardDrillStatus.playing || status == BoardDrillStatus.slipped) && hasMoved;
  bool get finished => status == BoardDrillStatus.done || status == BoardDrillStatus.ended;

  /// The hinted move, once a hint is shown.
  NormalMove? get hint => hintLevel > 0 ? _hint : null;

  /// The goal reached without losing it on the way.
  bool get success => status == BoardDrillStatus.done && !missed;

  /// What to record with the coach as hints.
  int get recordHints => math.min(help, 3);

  /// One line on how it went, once it is over.
  String get summary;

  /// Gets ready; play begins once the position is judged.
  Future<void> begin();

  /// Plays the player's [move], judges it and, unless that ends the drill,
  /// plays the reply.
  Future<void> play(NormalMove move);

  /// Takes back your last move (and the reply to it). Counts as help.
  void takeBack();

  /// Ends an attempt that slipped, naming a move that kept the goal.
  Future<void> giveUp() async {
    if (status != BoardDrillStatus.slipped || busy) return;
    busy = true;
    notify();
    try {
      betterSan = await betterThanLast();
    } catch (_) {
      // It ends without one.
    }
    if (disposed) return;
    busy = false;
    _watch.stop();
    status = BoardDrillStatus.ended;
    notify();
  }

  /// The next hint: the piece to move, then the move.
  Future<void> showHint() async {
    if (!canHint) return;
    if (_hint == null) {
      busy = true;
      notify();
      try {
        _hint = await bestMove();
      } catch (_) {
        _hint = null;
      }
      if (disposed) return;
      busy = false;
      if (_hint == null) return say('No hint right now.', DrillTone.neutral);
    }
    hintLevel++;
    help++;
    notify();
  }

  // ------------------------------------------------------- for the drills

  /// The best move in the position on the board, for a hint.
  @protected
  Future<NormalMove?> bestMove();

  /// The best move where the last one of yours was played.
  @protected
  Future<String?> betterThanLast();

  @protected
  bool get disposed => _disposed;

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  @protected
  void notify() {
    if (!_disposed) notifyListeners();
  }

  /// The position is judged: play begins.
  @protected
  void ready(String goal) {
    _watch.start();
    status = BoardDrillStatus.playing;
    say(goal, DrillTone.neutral);
  }

  @protected
  void clearHint() {
    _hint = null;
    hintLevel = 0;
  }

  @protected
  void say(String text, DrillTone t) {
    message = text;
    tone = t;
    notify();
  }

  @protected
  void slip(String why) {
    missed = true;
    status = BoardDrillStatus.slipped;
    say(why, DrillTone.bad);
  }

  @protected
  void done(String why) {
    _watch.stop();
    status = BoardDrillStatus.done;
    say(why, DrillTone.good);
  }

  @protected
  void end(String why) {
    _watch.stop();
    missed = true;
    status = BoardDrillStatus.ended;
    say(why, DrillTone.bad);
  }

  @protected
  void unavailable(String why) {
    status = BoardDrillStatus.unavailable;
    say(why, DrillTone.bad);
  }

  static String movesWord(int n) => n == 1 ? 'move' : 'moves';
}
