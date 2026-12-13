import 'package:dartchess/dartchess.dart';

/// A player as read from the PGN headers.
class PlayerInfo {
  const PlayerInfo({required this.name, this.rating, this.title});

  final String name;
  final int? rating;
  final String? title;

  Map<String, Object?> toJson() => {
    'name': name,
    'rating': rating,
    'title': title,
  };

  static PlayerInfo fromJson(Map<String, Object?> j) => PlayerInfo(
    name: j['name']! as String,
    rating: j['rating'] as int?,
    title: j['title'] as String?,
  );
}

/// One half-move of the game's main line.
class GamePly {
  GamePly({
    required this.ply,
    required this.move,
    required this.san,
    required this.uci,
    required this.before,
    required this.after,
    this.clock,
  });

  /// 1-based: ply 1 is White's first move (or the first move of the game).
  final int ply;
  final NormalMove move;

  /// SAN as written by the move generator (normalised, with check marks).
  final String san;

  /// Standard UCI (castling as e1g1), as Stockfish expects.
  final String uci;
  final Position before;
  final Position after;

  /// The mover's remaining clock after the move, from `[%clk]`.
  final Duration? clock;

  Side get side => before.turn;

  /// Move number as shown in notation (1 for 1.e4 and 1...e5).
  int get moveNumber => before.fullmoves;

  /// `12.Nf3` or `12...Nf3`.
  String get numberedSan =>
      side == Side.white ? '$moveNumber.$san' : '$moveNumber...$san';
}

/// A parsed game: headers, players and the main line with every position.
class ImportedGame {
  ImportedGame({
    required this.headers,
    required this.start,
    required this.plies,
    required this.pgn,
  });

  /// Original PGN text, kept for caching and re-analysis.
  final String pgn;
  final Map<String, String> headers;
  final Position start;
  final List<GamePly> plies;

  /// Positions P0 … Pn (P0 = start, Pk = after ply k).
  late final List<Position> positions = [
    start,
    for (final p in plies) p.after,
  ];

  String get startFen => start.fen;
  bool get isStandardStart => start.fen == Chess.initial.fen;

  PlayerInfo get white => _player('White');
  PlayerInfo get black => _player('Black');
  PlayerInfo player(Side side) => side == Side.white ? white : black;

  String get result => headers['Result'] ?? '*';
  String? get date => _clean(headers['UTCDate'] ?? headers['Date']);
  String? get event => _clean(headers['Event']);
  String? get site => _clean(headers['Site']);
  String? get termination => _clean(headers['Termination']);
  String? get timeControl => _clean(headers['TimeControl']);
  String? get eco => _clean(headers['ECO']);

  /// Which site's rating scale the game's ratings are on: "lichess",
  /// "chesscom", or null (over the board, or unknown). Game Rating
  /// parameters can be fitted per scale (see `ratingScales` in the config).
  String? get ratingScale {
    final s = site?.toLowerCase() ?? '';
    if (s.contains('lichess.org')) return 'lichess';
    if (s.contains('chess.com')) return 'chesscom';
    return null;
  }

  /// "bullet", "blitz", "rapid", "classical" or "daily", from the
  /// TimeControl header (estimated duration = base + 40 × increment).
  /// Chess.com games use Chess.com's boundaries (rapid from 10 minutes, no
  /// classical); everything else uses Lichess's.
  String? get timeControlCategory {
    final tc = timeControl;
    if (tc == null) return null;
    if (tc.contains('/')) return 'daily';
    final parts = tc.split('+');
    final base = int.tryParse(parts[0]);
    if (base == null) return null;
    final inc = parts.length > 1 ? int.tryParse(parts[1]) ?? 0 : 0;
    final total = base + 40 * inc;
    if (total < 180) return 'bullet';
    if (ratingScale == 'chesscom') return total < 600 ? 'blitz' : 'rapid';
    if (total < 480) return 'blitz';
    if (total < 1500) return 'rapid';
    return 'classical';
  }

  /// "10+5", "3 min", "1 day", or null.
  String? get timeControlLabel {
    final tc = timeControl;
    if (tc == null) return null;
    if (tc.contains('/')) {
      final secs = int.tryParse(tc.split('/').last);
      if (secs == null) return 'Daily';
      final days = (secs / 86400).round();
      return days == 1 ? '1 day' : '$days days';
    }
    final parts = tc.split('+');
    final base = int.tryParse(parts[0]);
    if (base == null) return null;
    final inc = parts.length > 1 ? int.tryParse(parts[1]) ?? 0 : 0;
    final minutes = base / 60;
    final m = minutes == minutes.roundToDouble()
        ? minutes.round().toString()
        : minutes.toStringAsFixed(1);
    return inc == 0 ? '$m min' : '$m+$inc';
  }

  PlayerInfo _player(String color) {
    final name = _clean(headers[color]) ?? color;
    final rating = int.tryParse(headers['${color}Elo'] ?? '');
    return PlayerInfo(
      name: name,
      rating: (rating != null && rating > 0) ? rating : null,
      title: _clean(headers['${color}Title']),
    );
  }

  static String? _clean(String? v) {
    if (v == null) return null;
    final t = v.trim();
    if (t.isEmpty || t == '?' || t == '????.??.??' || t == '-') return null;
    return t;
  }
}

/// Why a PGN could not be imported.
class PgnImportException implements Exception {
  const PgnImportException(this.message, {this.line, this.moveText});

  final String message;

  /// 1-based line of the offending move in the PGN text, when known.
  final int? line;

  /// The move as written, e.g. `14...Qxd4`.
  final String? moveText;

  @override
  String toString() => line == null ? message : '$message (line $line)';
}

/// Summary of one game in a multi-game file, for the game picker.
class PgnGameSummary {
  const PgnGameSummary({
    required this.index,
    required this.white,
    required this.black,
    required this.result,
    this.date,
    this.event,
    required this.pgn,
  });

  final int index;
  final String white, black, result;
  final String? date, event;
  final String pgn;
}

/// Splits a (possibly multi-game) PGN file into games, reading headers only.
List<PgnGameSummary> listPgnGames(String text) {
  final games = PgnGame.parseMultiGameLazy(text.replaceAll('\r\n', '\n'));
  return [
    for (var i = 0; i < games.length; i++)
      PgnGameSummary(
        index: i,
        white: games[i].headers['White'] ?? '?',
        black: games[i].headers['Black'] ?? '?',
        result: games[i].headers['Result'] ?? '*',
        date: games[i].headers['UTCDate'] ?? games[i].headers['Date'],
        event: games[i].headers['Event'],
        pgn: games[i].rawPgn,
      ),
  ];
}

/// Parses the main line of a single-game PGN. Variations and comments are
/// ignored, except `[%clk]` clock times.
///
/// Throws [PgnImportException] for illegal moves or unsupported games.
ImportedGame importPgn(String text) {
  final source = text.replaceAll('\r\n', '\n').trim();
  if (source.isEmpty) {
    throw const PgnImportException('The PGN is empty.');
  }
  final game = PgnGame.parsePgn(source);
  final headers = Map<String, String>.of(game.headers);

  final variant = headers['Variant'];
  if (variant != null &&
      !const {'standard', 'chess', 'from position'}.contains(variant.toLowerCase())) {
    throw PgnImportException(
      'Only standard chess can be reviewed (this game is "$variant").',
    );
  }

  Position position;
  try {
    position = headers.containsKey('FEN')
        ? Chess.fromSetup(Setup.parseFen(headers['FEN']!))
        : Chess.initial;
  } catch (e) {
    throw PgnImportException('The starting position (FEN header) is invalid.');
  }
  final start = position;

  final sans = game.moves.mainline().toList();
  final plies = <GamePly>[];
  for (var i = 0; i < sans.length; i++) {
    final data = sans[i];
    final move = position.parseSan(data.san);
    if (move is! NormalMove) {
      final number = position.turn == Side.white
          ? '${position.fullmoves}.${data.san}'
          : '${position.fullmoves}...${data.san}';
      throw PgnImportException(
        'Illegal move $number',
        line: _lineOfMainlineToken(source, i),
        moveText: number,
      );
    }
    final (after, san) = position.makeSan(move);
    Duration? clock;
    for (final c in data.comments ?? const <String>[]) {
      clock ??= PgnComment.fromPgn(c).clock;
    }
    plies.add(
      GamePly(
        ply: i + 1,
        move: move,
        san: san,
        uci: standardUci(position, move),
        before: position,
        after: after,
        clock: clock,
      ),
    );
    position = after;
  }

  if (plies.isEmpty) {
    throw const PgnImportException('The PGN has no moves to review.');
  }
  return ImportedGame(headers: headers, start: start, plies: plies, pgn: source);
}

/// UCI for [move] in [position], writing castling as the king's two-square
/// move (e1g1) rather than dartchess's king-takes-rook form.
String standardUci(Position position, NormalMove move) {
  final piece = position.board.pieceAt(move.from);
  if (piece?.role == Role.king) {
    final target = position.board.pieceAt(move.to);
    if (target != null &&
        target.color == piece!.color &&
        target.role == Role.rook) {
      final file = move.to > move.from ? File.g : File.c;
      final to = Square.fromCoords(file, move.from.rank);
      return move.from.name + to.name;
    }
  }
  return move.uci;
}

/// Parses an engine UCI move in [position]; returns null if it is illegal.
NormalMove? parseUciMove(Position position, String uci) {
  final m = Move.parse(uci);
  if (m is! NormalMove || !position.isLegal(m)) return null;
  return position.normalizeMove(m) as NormalMove;
}

/// SAN for a UCI move, or the UCI itself if it is not legal here.
String sanOfUci(Position position, String uci) {
  final m = parseUciMove(position, uci);
  if (m == null) return uci;
  return position.makeSan(m).$2;
}

/// Converts a UCI line to SAN moves, stopping at the first illegal move.
List<String> sanLine(Position position, List<String> ucis, {int? max}) {
  final out = <String>[];
  var p = position;
  for (final u in ucis) {
    if (max != null && out.length >= max) break;
    final m = parseUciMove(p, u);
    if (m == null) break;
    final (next, san) = p.makeSan(m);
    out.add(san);
    p = next;
  }
  return out;
}

/// Formats SAN moves with move numbers, starting from [position]:
/// `24.Rxe5 Qxe5 25.Qd8+` or `24...Qxe5 25.Qd8+`.
String numberedLine(Position position, List<String> sans) {
  final b = StringBuffer();
  var number = position.fullmoves;
  var side = position.turn;
  for (var i = 0; i < sans.length; i++) {
    if (side == Side.white) {
      if (b.isNotEmpty) b.write(' ');
      b.write('$number.');
    } else if (i == 0) {
      b.write('$number...');
    } else {
      b.write(' ');
    }
    b.write(sans[i]);
    if (side == Side.black) number++;
    side = side.opposite;
  }
  return b.toString();
}

/// EPD key of a position: the first four FEN fields, with the en passant
/// square only when an en passant capture is legal (as python-chess writes
/// it), so transpositions match.
String epdOf(Position position) =>
    position.fen.split(' ').take(4).join(' ');

/// Finds the source line of the [index]-th main-line move token, skipping
/// headers, comments, variations, NAGs and move numbers.
int? _lineOfMainlineToken(String text, int index) {
  var line = 1;
  var depth = 0;
  var count = 0;
  var i = 0;
  final n = text.length;
  bool atLineStart = true;
  while (i < n) {
    final c = text[i];
    if (c == '\n') {
      line++;
      atLineStart = true;
      i++;
      continue;
    }
    if (atLineStart && c == '[') {
      // Header line.
      while (i < n && text[i] != '\n') {
        i++;
      }
      continue;
    }
    atLineStart = false;
    if (c == '{') {
      while (i < n && text[i] != '}') {
        if (text[i] == '\n') line++;
        i++;
      }
      i++;
      continue;
    }
    if (c == ';') {
      while (i < n && text[i] != '\n') {
        i++;
      }
      continue;
    }
    if (c == '(') {
      depth++;
      i++;
      continue;
    }
    if (c == ')') {
      depth--;
      i++;
      continue;
    }
    if (c == ' ' || c == '\t' || c == '\r') {
      i++;
      continue;
    }
    final start = i;
    while (i < n && !' \t\r\n(){};'.contains(text[i])) {
      i++;
    }
    var token = text.substring(start, i);
    if (depth > 0) continue;
    // Strip a leading move number such as "12." or "12...".
    token = token.replaceFirst(RegExp(r'^\d+\.+'), '');
    if (token.isEmpty ||
        token.startsWith(r'$') ||
        const {'1-0', '0-1', '1/2-1/2', '*'}.contains(token)) {
      continue;
    }
    if (count == index) return line;
    count++;
  }
  return null;
}
