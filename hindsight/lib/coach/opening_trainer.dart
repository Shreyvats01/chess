import 'dart:async';
import 'dart:math' as math;

import 'package:dartchess/dartchess.dart';
import 'package:flutter/foundation.dart';
import 'package:review_core/review_core.dart' show BookMove, parseUciMove, standardUci;

import 'chosen_lines.dart';
import 'coach_service.dart' show RepertoireMove;
import 'repertoire.dart';

enum LineStatus {
  /// Waiting for the first move.
  loading,

  /// Your move.
  yourTurn,

  /// You missed; play the move shown to go on.
  retry,

  /// The line is over.
  done,
}

enum LineTone { neutral, good, bad }

/// Plays through your openings from the start. The opponent answers with
/// the moves your opponents actually played (as often as they played
/// them), then with book moves once your games run out. Each of your moves
/// is checked against what the review found best in your own games, or the
/// book where your games have not been. With [lines] it asks for the lines
/// you chose instead, and nothing else.
class OpeningLineTrainer extends ChangeNotifier {
  OpeningLineTrainer({
    required this.repertoire,
    required this.book,
    this.lines,
    this.start = const [],
    this.onJudged,
    this.maxMoves = 8,
    math.Random? random,
  }) : _random = random ?? math.Random();

  final Repertoire repertoire;

  /// Book moves at a position, most played first.
  final Future<List<BookMove>> Function(Position position) book;

  /// Lines to know by heart, when that is what is practised.
  final LineBook? lines;

  /// The moves (SAN) that are played before the practice begins, to
  /// practise one opening.
  final List<String> start;

  /// Told once per position you are asked about: right first time or not.
  final Future<void> Function(Position position, bool right)? onJudged;

  /// Your moves in one run.
  final int maxMoves;
  final math.Random _random;

  Position position = Chess.initial;
  NormalMove? lastMove;

  /// The position before [lastMove].
  Position? before;
  final List<String> sans = [];
  LineStatus status = LineStatus.loading;
  bool busy = false;
  String message = '';
  LineTone tone = LineTone.neutral;

  /// After a miss: the move to play.
  NormalMove? shown;
  int asked = 0, right = 0;

  Set<String> _good = {};
  String? _best;
  bool _fromBook = false;
  bool _disposed = false;

  Side get side => lines?.side ?? repertoire.side;
  bool get yourTurn => !busy && (status == LineStatus.yourTurn || status == LineStatus.retry);

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> begin() async {
    for (final san in start) {
      final m = position.parseSan(san);
      if (m is! NormalMove) break;
      _apply(m, position.makeSan(m).$2);
    }
    if (side != position.turn) {
      await _reply();
    } else {
      await _yourTurn();
    }
  }

  /// Plays your [move]: right moves go on to the reply; a miss shows the
  /// move to play instead.
  Future<void> play(NormalMove move) async {
    if (!yourTurn) return;
    final m = parseUciMove(position, move.uci);
    if (m == null) return;
    final uci = standardUci(position, m);
    final good = _good.contains(uci);
    if (status == LineStatus.retry) {
      if (!good) {
        _say('Play ${_san(shown)} to go on.', LineTone.bad);
        return;
      }
    } else {
      asked++;
      if (good) right++;
      unawaited(onJudged?.call(position, good));
      if (!good) {
        final leak = repertoire.mine(position).where((x) => x.uci == uci && x.leak).firstOrNull;
        shown = _best == null ? null : parseUciMove(position, _best!);
        status = LineStatus.retry;
        final instead = shown == null ? '' : ' Play ${_san(shown)} instead.';
        _say(
          lines != null
              ? 'Your line goes on another way.$instead'
              : leak != null
              ? 'This is the move that has cost you here, about ${(leak.avgLoss * 100).round()}% a game.$instead'
              : _fromBook
              ? 'Not a main book move here.$instead'
              : 'Not the best move here.$instead',
          LineTone.bad,
        );
        return;
      }
    }
    final san = position.makeSan(m).$2;
    final wasRetry = status == LineStatus.retry;
    _apply(m, san);
    shown = null;
    if (asked >= maxMoves) return _finish();
    _say(
      wasRetry
          ? 'That is the one.'
          : lines != null
          ? 'Right.'
          : (_fromBook ? 'Good: a book move.' : 'Good: your best move here.'),
      LineTone.good,
    );
    await _reply();
  }

  void _apply(NormalMove m, String san) {
    before = position;
    position = position.play(m);
    lastMove = m;
    sans.add(san);
  }

  /// Your opponents' moves here (weighted by how often they came), else
  /// the book's.
  Future<void> _reply() async {
    if (position.isGameOver) return _finish();
    busy = true;
    _notify();
    final weighted = <(String, int)>[
      if (lines case final l?)
        for (final u in l.at(position)) (u, 1)
      else
        for (final m in repertoire.theirs(position)) (m.uci, m.games),
    ];
    if (weighted.isEmpty && lines == null) {
      final moves = await book(position);
      if (_disposed) return;
      weighted.addAll([for (final b in moves.take(4)) (b.uci, math.max(1, b.games > 0 ? b.games : b.lines))]);
    }
    busy = false;
    if (weighted.isEmpty) return _finish(outOfLine: true);
    final total = weighted.fold<int>(0, (n, w) => n + w.$2);
    var pick = _random.nextInt(total);
    var uci = weighted.first.$1;
    for (final (u, w) in weighted) {
      if (pick < w) {
        uci = u;
        break;
      }
      pick -= w;
    }
    final m = parseUciMove(position, uci);
    if (m == null) return _finish(outOfLine: true);
    _apply(m, position.makeSan(m).$2);
    await _yourTurn();
  }

  /// What counts as right at your move: the review's best move from your
  /// games and the moves about as good, plus your sound moves; where your
  /// games have not been, any book move.
  Future<void> _yourTurn() async {
    if (position.isGameOver) return _finish();
    final good = <String>{...?lines?.at(position)};
    String? best = good.firstOrNull;
    for (final m in lines != null ? const <RepertoireMove>[] : repertoire.mine(position)) {
      if (m.best case final b?) {
        best ??= b;
        good.add(b);
      }
      good.addAll(m.accepted);
      if (m.book || (!m.leak && m.avgLoss < 0.03)) good.add(m.uci);
    }
    _fromBook = good.isEmpty && lines == null;
    if (_fromBook) {
      busy = true;
      _notify();
      final moves = await book(position);
      if (_disposed) return;
      busy = false;
      good.addAll(moves.map((b) => b.uci));
      best = moves.firstOrNull?.uci;
    }
    if (good.isEmpty) return _finish(outOfLine: true);
    _good = good;
    _best = best ?? good.first;
    status = LineStatus.yourTurn;
    if (sans.isEmpty) {
      _say(lines != null ? 'Play the first move of your line.' : 'Play your usual first move.', LineTone.neutral);
    } else if (tone != LineTone.good) {
      _say('Your move.', LineTone.neutral);
    } else {
      _notify();
    }
  }

  void _finish({bool outOfLine = false}) {
    busy = false;
    status = LineStatus.done;
    final score = asked == 0 ? 'No moves asked.' : '$right of $asked right first time.';
    _say(
      lines != null
          ? 'The end of this line. $score'
          : outOfLine
          ? 'That is as far as your games and the book go. $score'
          : score,
      LineTone.neutral,
    );
  }

  void _say(String text, LineTone t) {
    message = text;
    tone = t;
    _notify();
  }

  String _san(NormalMove? m) => m == null ? '' : position.makeSan(m).$2;
}
