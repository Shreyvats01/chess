import 'package:dartchess/dartchess.dart';
import 'package:review_core/review_core.dart';

import 'time_control.dart';

/// How a game ended.
enum GameEnd {
  checkmate('checkmate', 'Normal'),
  stalemate('stalemate', 'Normal'),
  insufficientMaterial('insufficient material', 'Normal'),
  threefold('threefold repetition', 'Normal'),
  fiftyMoves('the fifty-move rule', 'Normal'),
  timeout('time', 'Time forfeit'),
  timeoutVsInsufficient('time, with no mating material left', 'Time forfeit'),
  resignation('resignation', 'Normal'),
  agreement('agreement', 'Normal');

  const GameEnd(this.label, this.termination);

  /// "won by checkmate", "drawn by agreement".
  final String label;

  /// The PGN Termination tag.
  final String termination;
}

/// The result of a finished game.
class GameResult {
  const GameResult(this.end, {this.winner});

  final GameEnd end;

  /// Null for a draw.
  final Side? winner;

  bool get draw => winner == null;

  /// The PGN result: 1-0, 0-1 or 1/2-1/2.
  String get result => switch (winner) {
    Side.white => '1-0',
    Side.black => '0-1',
    null => '1/2-1/2',
  };

  /// From [side]'s point of view: 1 for a win, 0.5 for a draw, 0 for a loss.
  double scoreFor(Side side) => draw ? 0.5 : (winner == side ? 1 : 0);

  /// "You won by checkmate", "Draw by threefold repetition".
  String describe(Side you) => switch (winner) {
    null => 'Draw by ${end.label}',
    final w when w == you => 'You won by ${end.label}',
    _ => 'You lost by ${end.label}',
  };

  Map<String, Object?> toJson() => {'end': end.name, 'winner': winner?.name};

  static GameResult fromJson(Map<String, Object?> json) => GameResult(
    GameEnd.values.byName(json['end']! as String),
    winner: switch (json['winner']) {
      'white' => Side.white,
      'black' => Side.black,
      _ => null,
    },
  );

  @override
  bool operator ==(Object other) => other is GameResult && other.end == end && other.winner == winner;

  @override
  int get hashCode => Object.hash(end, winner);

  @override
  String toString() => '$result (${end.name})';
}

/// One move of the game, with the mover's clock after it.
class PlayedMove {
  const PlayedMove({required this.move, required this.san, required this.uci, required this.after, this.clock});

  /// The move as dartchess plays it (castling as king takes rook).
  final NormalMove move;
  final String san;

  /// Standard UCI (castling as e1g1), as engines expect.
  final String uci;
  final Position after;

  /// The mover's remaining time after the move (and its increment).
  final Duration? clock;
}

/// The moves of a game from its start position, with the rules that end
/// a game on their own: mate, stalemate, insufficient material, threefold
/// repetition and the fifty-move rule. Draws by repetition and fifty moves
/// are applied at once, as most apps do, rather than claimed.
class GameRecord {
  GameRecord(this.start) : _keys = [_key(start)];

  final Position start;
  final List<PlayedMove> _moves = [];
  final List<String> _keys;

  List<PlayedMove> get moves => List.unmodifiable(_moves);
  int get length => _moves.length;
  Position get position => _moves.isEmpty ? start : _moves.last.after;
  Side get turn => position.turn;
  List<String> get ucis => [for (final m in _moves) m.uci];
  NormalMove? get lastMove => _moves.isEmpty ? null : _moves.last.move;

  /// Plays [move] for the side to move. Throws [ArgumentError] if it is
  /// illegal.
  PlayedMove play(NormalMove move, {Duration? clock}) {
    final before = position;
    if (!before.isLegal(move)) throw ArgumentError('Illegal move ${move.uci} in ${before.fen}');
    final normal = before.normalizeMove(move) as NormalMove;
    final (after, san) = before.makeSan(normal);
    final played = PlayedMove(move: normal, san: san, uci: standardUci(before, normal), after: after, clock: clock);
    _moves.add(played);
    _keys.add(_key(after));
    return played;
  }

  /// Plays a move given in UCI (either castling notation).
  PlayedMove playUci(String uci, {Duration? clock}) {
    final move = Move.parse(uci);
    if (move is! NormalMove) throw ArgumentError('Not a move: $uci');
    return play(move, clock: clock);
  }

  /// Takes back the last [plies] moves.
  void undo(int plies) {
    for (var i = 0; i < plies && _moves.isNotEmpty; i++) {
      _moves.removeLast();
      _keys.removeLast();
    }
  }

  /// The result the rules give the current position, or null if play goes on.
  GameResult? automaticOutcome() {
    final p = position;
    if (p.isCheckmate) return GameResult(GameEnd.checkmate, winner: p.turn.opposite);
    if (p.isStalemate) return const GameResult(GameEnd.stalemate);
    if (p.isInsufficientMaterial) return const GameResult(GameEnd.insufficientMaterial);
    final now = _keys.last;
    if (_keys.where((k) => k == now).length >= 3) return const GameResult(GameEnd.threefold);
    if (p.halfmoves >= 100) return const GameResult(GameEnd.fiftyMoves);
    return null;
  }

  /// The outcome when [flagged] runs out of time: a loss, unless the other
  /// side has no way to mate.
  GameResult timeoutOutcome(Side flagged) => position.hasInsufficientMaterial(flagged.opposite)
      ? const GameResult(GameEnd.timeoutVsInsufficient)
      : GameResult(GameEnd.timeout, winner: flagged.opposite);

  /// The game as PGN, with `[%clk]` after each move when it was timed.
  String toPgn({required Map<String, String> headers, GameResult? outcome}) {
    final tags = <String, String>{
      ...headers,
      'Result': outcome?.result ?? '*',
      if (outcome != null) 'Termination': outcome.end.termination,
      if (start.fen != Chess.initial.fen) ...{'SetUp': '1', 'FEN': start.fen},
    };
    final out = StringBuffer();
    for (final e in tags.entries) {
      out.writeln('[${e.key} "${_escape(e.value)}"]');
    }
    out.writeln();
    final tokens = <String>[];
    var p = start;
    for (var i = 0; i < _moves.length; i++) {
      final m = _moves[i];
      if (p.turn == Side.white) {
        tokens.add('${p.fullmoves}.');
      } else if (i == 0) {
        tokens.add('${p.fullmoves}...');
      }
      tokens.add(m.san);
      if (m.clock != null) tokens.add('{ [%clk ${formatPgnClock(m.clock!)}] }');
      p = m.after;
    }
    tokens.add(outcome?.result ?? '*');
    out.write(_wrap(tokens));
    out.writeln();
    return out.toString();
  }

  static String _escape(String v) => v.replaceAll(r'\', r'\\').replaceAll('"', r'\"');

  static String _wrap(List<String> tokens) {
    final lines = <String>[];
    var line = StringBuffer();
    for (final t in tokens) {
      if (line.isNotEmpty && line.length + 1 + t.length > 79) {
        lines.add(line.toString());
        line = StringBuffer();
      }
      if (line.isNotEmpty) line.write(' ');
      line.write(t);
    }
    if (line.isNotEmpty) lines.add(line.toString());
    return lines.join('\n');
  }

  /// Board, side to move, castling rights and en passant: what makes two
  /// positions the same for repetition.
  static String _key(Position p) => p.fen.split(' ').take(4).join(' ');
}

/// PGN headers for a game played in Mistook.
Map<String, String> playedGameHeaders({
  required DateTime date,
  required String white,
  required String black,
  required TimeControl control,
  required Side player,
  int? whiteElo,
  int? blackElo,
}) {
  String two(int n) => n.toString().padLeft(2, '0');
  final d = date.toUtc();
  final day = '${d.year}.${two(d.month)}.${two(d.day)}';
  return {
    'Event': 'Mistook training game',
    'Site': mistookSite,
    'Date': day,
    'UTCDate': day,
    'UTCTime': '${two(d.hour)}:${two(d.minute)}:${two(d.second)}',
    'White': white,
    'Black': black,
    'WhiteElo': whiteElo?.toString() ?? '?',
    'BlackElo': blackElo?.toString() ?? '?',
    'TimeControl': control.pgnTag,
    mistookPlayerTag: player == Side.white ? 'White' : 'Black',
  };
}

/// The Site tag of games played in the app.
const mistookSite = 'Mistook';

/// Names the side the app's user played, in games played in the app.
const mistookPlayerTag = 'MistookPlayer';

/// The same tag in games from before the app was called Mistook. Restored
/// backups and exported games still have it.
const _formerPlayerTag = 'HindsightPlayer';

/// The side the user played, for a game played in the app.
Side? mistookPlayer(ImportedGame game) => switch (game.headers[mistookPlayerTag] ?? game.headers[_formerPlayerTag]) {
  'White' => Side.white,
  'Black' => Side.black,
  _ => null,
};

/// h:mm:ss, as in `[%clk 0:04:59]`.
String formatPgnClock(Duration d) {
  final s = d.isNegative ? 0 : d.inSeconds;
  return '${s ~/ 3600}:${(s ~/ 60 % 60).toString().padLeft(2, '0')}:${(s % 60).toString().padLeft(2, '0')}';
}
