import 'dart:math' as math;

import 'package:dartchess/dartchess.dart';

import 'game.dart';

/// A named opening line from lichess-org/chess-openings.
class OpeningName {
  const OpeningName({required this.eco, required this.name, required this.pgn});
  final String eco;
  final String name;

  /// The line's moves, e.g. `1. e4 e5 2. Nf3 Nc6 3. Bb5`.
  final String pgn;

  Map<String, Object?> toJson() => {'eco': eco, 'name': name, 'pgn': pgn};
  static OpeningName fromJson(Map<String, Object?> j) => OpeningName(
    eco: j['eco']! as String,
    name: j['name']! as String,
    pgn: j['pgn']! as String,
  );
}

/// A book continuation from a position.
class BookMove {
  const BookMove({required this.uci, required this.san, required this.games, this.lines = 0});
  final String uci;
  final String san;

  /// Games in the frequency book (0 when the move is known only from a
  /// named line).
  final int games;

  /// Named lines that go on with it. Without game counts this tells the main
  /// moves from the odd ones that have a name too.
  final int lines;

  /// Most played first, then by how much theory follows.
  static int byUse(BookMove a, BookMove b) => a.games != b.games ? b.games.compareTo(a.games) : b.lines.compareTo(a.lines);

  Map<String, Object?> toJson() => {'uci': uci, 'san': san, 'games': games, if (lines > 0) 'lines': lines};
  static BookMove fromJson(Map<String, Object?> j) => BookMove(
    uci: j['uci']! as String,
    san: j['san']! as String,
    games: j['games']! as int,
    lines: j['lines'] as int? ?? 0,
  );
}

/// The moves of [book] worth recommending, the most used first: those with
/// at least a twentieth of the use of the main one. Having a name does not
/// make a move good: 2.Qg4 against the Sicilian has one.
List<BookMove> mainMoves(Iterable<BookMove> book) {
  final all = [...book]..sort(BookMove.byUse);
  if (all.isEmpty) return all;
  final counted = all.first.games > 0;
  int use(BookMove m) => counted ? m.games : m.lines;
  final least = math.max(2, use(all.first) / 20);
  return [for (final m in all) if (use(m) >= least) m];
}

/// Opening knowledge, looked up by EPD (see [epdOf]).
abstract interface class OpeningBook {
  /// How often the position occurs among strong players' games.
  int games(String epd);

  /// Whether a named line passes through the position.
  bool inNamedLine(String epd);

  /// The opening named exactly at this position, if any.
  OpeningName? opening(String epd);

  /// Book continuations, most played first.
  List<BookMove> movesFrom(String epd);
}

/// An in-memory [OpeningBook]. The app fills one per game from its SQLite
/// book (only the game's positions), so the review itself stays synchronous.
class MemoryOpeningBook implements OpeningBook {
  MemoryOpeningBook({
    Map<String, int>? games,
    Set<String>? namedLinePositions,
    Map<String, OpeningName>? openings,
    Map<String, List<BookMove>>? moves,
  }) : _games = games ?? {},
       _named = namedLinePositions ?? {},
       _openings = openings ?? {},
       _moves = moves ?? {};

  /// Builds a book from named lines only (eco, name, pgn), as in the
  /// lichess-org/chess-openings TSV files. Every position along a line is
  /// in book; the line's final position carries its name.
  factory MemoryOpeningBook.fromNamedLines(Iterable<(String, String, String)> lines) {
    final book = MemoryOpeningBook();
    for (final (eco, name, pgn) in lines) {
      Position p = Chess.initial;
      book._named.add(epdOf(p));
      for (final san in sanTokens(pgn)) {
        final move = p.parseSan(san);
        if (move is! NormalMove) break;
        final (next, normalized) = p.makeSan(move);
        final from = epdOf(p);
        final uci = standardUci(p, move);
        final list = book._moves.putIfAbsent(from, () => []);
        final i = list.indexWhere((m) => m.uci == uci);
        final known = i < 0 ? 0 : list[i].lines;
        final entry = BookMove(uci: uci, san: normalized, games: 0, lines: known + 1);
        i < 0 ? list.add(entry) : list[i] = entry;
        p = next;
        book._named.add(epdOf(p));
      }
      book._openings.putIfAbsent(epdOf(p), () => OpeningName(eco: eco, name: name, pgn: pgn));
    }
    return book;
  }

  /// Parses TSV text with columns eco, name, pgn (header row allowed).
  factory MemoryOpeningBook.fromTsv(String tsv) => MemoryOpeningBook.fromNamedLines([
    for (final line in tsv.split('\n'))
      if (line.trim().isNotEmpty && !line.startsWith('eco\t'))
        () {
          final f = line.split('\t');
          return (f[0], f[1], f[2]);
        }(),
  ]);

  final Map<String, int> _games;
  final Set<String> _named;
  final Map<String, OpeningName> _openings;
  final Map<String, List<BookMove>> _moves;

  @override
  int games(String epd) => _games[epd] ?? 0;

  @override
  bool inNamedLine(String epd) => _named.contains(epd);

  @override
  OpeningName? opening(String epd) => _openings[epd];

  @override
  List<BookMove> movesFrom(String epd) {
    return [...?_moves[epd]]..sort(BookMove.byUse);
  }

  /// Serialises the book subset (the app caches it with the review).
  Map<String, Object?> toJson() => {
    'games': _games,
    'named': _named.toList(),
    'openings': {for (final e in _openings.entries) e.key: e.value.toJson()},
    'moves': {
      for (final e in _moves.entries) e.key: [for (final m in e.value) m.toJson()],
    },
  };

  static MemoryOpeningBook fromJson(Map<String, Object?> j) => MemoryOpeningBook(
    games: (j['games']! as Map).cast<String, int>(),
    namedLinePositions: (j['named']! as List).cast<String>().toSet(),
    openings: {
      for (final e in (j['openings']! as Map).entries)
        e.key as String: OpeningName.fromJson((e.value as Map).cast()),
    },
    moves: {
      for (final e in (j['moves']! as Map).entries)
        e.key as String: [
          for (final m in e.value as List) BookMove.fromJson((m as Map).cast()),
        ],
    },
  );
}

/// SAN tokens of a PGN move list, without move numbers or annotations.
List<String> sanTokens(String pgn) => [
  for (final t in pgn.split(RegExp(r'\s+')))
    if (t.isNotEmpty && !RegExp(r'^\d+\.+$').hasMatch(t))
      t.replaceFirst(RegExp(r'^\d+\.+'), ''),
].where((t) => t.isNotEmpty && !const {'1-0', '0-1', '1/2-1/2', '*'}.contains(t)).toList();

String _bareSan(String san) => san.replaceAll(RegExp(r'[+#!?]'), '');

/// Thematic offbeat lines that count as Book even when unsound.
class ThematicLines {
  ThematicLines(List<String> lines)
    : _lines = [for (final l in lines) sanTokens(l).map(_bareSan).toList()];

  final List<List<String>> _lines;

  /// Whether the game's first moves [sans] (all of them) follow a thematic
  /// line.
  bool matches(List<String> sans) {
    final bare = sans.map(_bareSan).toList();
    for (final line in _lines) {
      if (bare.length > line.length) continue;
      var ok = true;
      for (var i = 0; i < bare.length; i++) {
        if (bare[i] != line[i]) {
          ok = false;
          break;
        }
      }
      if (ok) return true;
    }
    return false;
  }
}

/// Whether [sans] reached the opening by the named line's own move order.
bool followsLineOrder(List<String> sans, OpeningName opening) {
  final line = sanTokens(opening.pgn).map(_bareSan).toList();
  final bare = sans.map(_bareSan).toList();
  if (line.length != bare.length) return false;
  for (var i = 0; i < line.length; i++) {
    if (line[i] != bare[i]) return false;
  }
  return true;
}
