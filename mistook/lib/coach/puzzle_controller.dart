import 'package:dartchess/dartchess.dart';
import 'package:review_core/review_core.dart' show Punishment, parseUciMove, standardUci;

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

  /// What the last wrong move ran into, once it is known.
  Punishment? punishment;

  /// A wrong move, and then the reply to it, while they are on the board.
  ({Position position, NormalMove move})? _tried;

  /// Hints used: 1 the idea, 2 the piece, 3 the move.
  int hints = 0;

  /// The solution was shown.
  bool revealed = false;

  /// The side the player plays.
  Side get solver => start.turn.opposite;

  /// The player is to move.
  bool get awaitingPlayer => status == PuzzleStatus.playing && index.isOdd && _tried == null;

  /// A wrong move is on the board, for its reply to be seen. The puzzle
  /// itself waits at [position].
  bool get answering => _tried != null;

  /// What the board shows: [position], or the wrong move being answered.
  Position get boardPosition => _tried?.position ?? position;
  NormalMove? get boardMove => _tried?.move ?? lastMove;

  /// The opponent's reply is due.
  bool get replyDue => status == PuzzleStatus.playing && index.isEven && index < moves.length;

  /// The moves that would be right now.
  List<NormalMove> get solutions => [
    if (awaitingPlayer) ...[
      ?expected,
      if (index == 1)
        for (final m in accepted) ?parseUciMove(position, m),
    ],
  ];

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

  /// Puts a wrong move on the board, to be answered and taken back.
  void tryOut(NormalMove move) {
    punishment = null;
    if (awaitingPlayer && position.isLegal(move)) _tried = (position: position.play(move), move: move);
  }

  /// Answers the move on the board.
  void answer(Punishment? p) {
    final tried = _tried;
    if (tried == null) return;
    punishment = p;
    if (p?.reply case final reply?) _tried = (position: tried.position.play(reply), move: reply);
  }

  /// Takes the wrong move back; what was said about it stays.
  void takeBack() => _tried = null;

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
    punishment = null;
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
    takeBack();
    punishment = null;
    if (awaitingPlayer) revealed = true;
    _play(moves[index]);
    index++;
    if (index >= moves.length) status = PuzzleStatus.solved;
  }

  /// Back to the start, for another go (the first result stands).
  void restart() {
    takeBack();
    punishment = null;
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
