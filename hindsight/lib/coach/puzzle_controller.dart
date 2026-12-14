import 'package:dartchess/dartchess.dart';
import 'package:review_core/review_core.dart' show parseUciMove, standardUci;

enum PuzzleStatus {
  /// The starting position, before the opponent's move.
  ready,

  /// The player's turn (or the opponent's reply is due).
  playing,
  solved,
}

enum MoveOutcome {
  /// Right move; the opponent replies next (see [PuzzleController.reply]).
  correct,
  solved,
  wrong,
}

/// One puzzle in Lichess form: [moves] starts with the opponent's move from
/// [fen], then alternates the player's moves and the opponent's replies.
/// Moves are standard UCI.
class PuzzleController {
  PuzzleController({required this.fen, required this.moves, this.accepted = const []})
    : assert(moves.length >= 2),
      start = Chess.fromSetup(Setup.parseFen(fen)) {
    position = start;
  }

  final String fen;
  final List<String> moves;

  /// Other first moves that also solve it (positions from the player's
  /// games, where several moves win).
  final List<String> accepted;
  final Position start;

  late Position position;
  NormalMove? lastMove;

  /// Index into [moves] of the next move to be played.
  int index = 0;
  PuzzleStatus status = PuzzleStatus.ready;

  /// The player went wrong at least once (the attempt counts as failed).
  bool missed = false;

  /// Hints used: 1 the idea, 2 the piece, 3 the move.
  int hints = 0;

  /// The solution was shown.
  bool revealed = false;

  /// The side the player plays.
  Side get solver => start.turn.opposite;

  /// The player is to move.
  bool get awaitingPlayer => status == PuzzleStatus.playing && index.isOdd;

  /// The opponent's reply is due.
  bool get replyDue => status == PuzzleStatus.playing && index.isEven && index < moves.length;

  /// The player's move the solution expects now.
  NormalMove? get expected => awaitingPlayer ? parseUciMove(position, moves[index]) : null;

  /// The solved attempt counts as a success: no wrong move and the solution
  /// not shown.
  bool get clean => status == PuzzleStatus.solved && !missed && !revealed;

  /// Plays the opponent's first move.
  void begin() {
    if (status != PuzzleStatus.ready) return;
    _play(moves[0]);
    index = 1;
    status = PuzzleStatus.playing;
  }

  /// The player's move, in dartchess form (castling as king takes rook).
  MoveOutcome play(NormalMove move) {
    if (!awaitingPlayer) return MoveOutcome.wrong;
    final uci = standardUci(position, move);
    final want = moves[index];
    final last = index == moves.length - 1;
    final after = position.isLegal(move) ? position.play(move) : null;
    final mateInstead = last && after != null && after.isCheckmate;
    final alternative = index == 1 && accepted.contains(uci);
    if (uci != want && !mateInstead && !alternative) {
      missed = true;
      return MoveOutcome.wrong;
    }
    position = after!;
    lastMove = move;
    index++;
    if (last || alternative) {
      status = PuzzleStatus.solved;
      return MoveOutcome.solved;
    }
    return MoveOutcome.correct;
  }

  /// Plays the opponent's reply.
  void reply() {
    if (!replyDue) return;
    _play(moves[index]);
    index++;
  }

  /// Plays the next move of the solution, whoever's it is; the attempt no
  /// longer counts as solved by the player.
  void step() {
    if (status == PuzzleStatus.ready) {
      begin();
      return;
    }
    if (status != PuzzleStatus.playing || index >= moves.length) return;
    if (awaitingPlayer) revealed = true;
    _play(moves[index]);
    index++;
    if (index >= moves.length) status = PuzzleStatus.solved;
  }

  /// Back to the start, for another go (the first result stands).
  void restart() {
    position = start;
    lastMove = null;
    index = 0;
    status = PuzzleStatus.ready;
    begin();
  }

  void _play(String uci) {
    final m = parseUciMove(position, uci);
    if (m == null) throw StateError('Illegal move $uci in ${position.fen}');
    position = position.play(m);
    lastMove = m;
  }
}
