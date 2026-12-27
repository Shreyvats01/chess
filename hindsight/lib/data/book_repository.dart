import 'dart:io';

import 'package:dartchess/dartchess.dart' show Side;
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:review_core/review_core.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// How games went from one position, between players of about one rating.
class PositionResults {
  const PositionResults({required this.games, required this.white, required this.draws});

  /// Games, White's wins and draws.
  final int games, white, draws;

  /// The share of the points [side] made, 0 to 1.
  double score(Side side) {
    final w = (white + draws / 2) / games;
    return side == Side.white ? w : 1 - w;
  }
}

/// The rating bands of the book's results, by where each begins, on
/// Lichess's scale. The same as in tool/build_book.py.
const resultBands = [0, 1200, 1600, 2000];

/// The band a [rating] is in.
int resultBand(double rating) => resultBands.lastWhere((b) => rating >= b, orElse: () => 0);

/// "under 1200", "1200 to 1600", "over 2000".
String resultBandLabel(int band) {
  final i = resultBands.indexOf(band);
  if (i <= 0) return 'under ${resultBands[1]}';
  return i == resultBands.length - 1 ? 'over $band' : '$band to ${resultBands[i + 1]}';
}

/// The bundled opening book (assets/book/book.sqlite, built by
/// tool/build_book.py). Reviews get an in-memory subset holding only the
/// game's positions, so classification itself stays synchronous.
class BookRepository {
  BookRepository._(this._db);

  final Database _db;
  PolyglotBook? _polyglot;
  String? _polyglotPath;

  static const _asset = 'assets/book/book.sqlite';

  /// Copies the book out of the app bundle when it changed, then opens it.
  static Future<BookRepository> open(DatabaseFactory factory, Directory supportDir) async {
    final bytes = await rootBundle.load(_asset);
    final target = File(p.join(supportDir.path, 'book.sqlite'));
    if (!target.existsSync() || target.lengthSync() != bytes.lengthInBytes) {
      await target.parent.create(recursive: true);
      await target.writeAsBytes(bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes), flush: true);
    }
    final db = await factory.openDatabase(target.path, options: OpenDatabaseOptions(readOnly: true));
    return BookRepository._(db);
  }

  /// The book subset for [game]. With [polyglotPath], book membership comes
  /// from that Polyglot file and names still come from the built-in book.
  Future<MemoryOpeningBook> forGame(ImportedGame game, {String? polyglotPath, required int minGames}) async {
    final epds = {for (final pos in game.positions) epdOf(pos)}.toList();
    final games = <String, int>{};
    final named = <String>{};
    final openings = <String, OpeningName>{};
    final moves = <String, List<BookMove>>{};
    for (var i = 0; i < epds.length; i += 400) {
      final chunk = epds.sublist(i, (i + 400).clamp(0, epds.length));
      final marks = List.filled(chunk.length, '?').join(',');
      for (final row in await _db.rawQuery('SELECT epd, games, named FROM positions WHERE epd IN ($marks)', chunk)) {
        final epd = row['epd']! as String;
        games[epd] = row['games']! as int;
        if ((row['named']! as int) != 0) named.add(epd);
      }
      for (final row in await _db.rawQuery('SELECT epd, eco, name, pgn FROM openings WHERE epd IN ($marks)', chunk)) {
        openings[row['epd']! as String] = OpeningName(
          eco: row['eco']! as String,
          name: row['name']! as String,
          pgn: row['pgn']! as String,
        );
      }
      for (final row in await _db.rawQuery(
        'SELECT epd, uci, san, games, lines FROM moves WHERE epd IN ($marks) ORDER BY games DESC, lines DESC',
        chunk,
      )) {
        moves.putIfAbsent(row['epd']! as String, () => []).add(_move(row));
      }
    }
    final builtIn = MemoryOpeningBook(games: games, namedLinePositions: named, openings: openings, moves: moves);
    if (polyglotPath == null) return builtIn;
    final book = await _loadPolyglot(polyglotPath);
    if (book == null) return builtIn;
    return book.subsetForGame(game, builtIn, minGames: minGames);
  }

  /// Book continuations from one position (by [epdOf]), most used first.
  Future<List<BookMove>> movesFrom(String epd) async => [
    for (final row in await _db.rawQuery(
      'SELECT uci, san, games, lines FROM moves WHERE epd = ? ORDER BY games DESC, lines DESC',
      [epd],
    ))
      _move(row),
  ];

  static BookMove _move(Map<String, Object?> row) => BookMove(
    uci: row['uci']! as String,
    san: row['san']! as String,
    games: row['games']! as int,
    lines: row['lines']! as int,
  );

  /// The openings named exactly at these positions (by [epdOf]).
  Future<Map<String, OpeningName>> namesAt(Iterable<String> epds) async {
    final all = epds.toSet().toList();
    final out = <String, OpeningName>{};
    for (var i = 0; i < all.length; i += 400) {
      final chunk = all.sublist(i, (i + 400).clamp(0, all.length));
      final marks = List.filled(chunk.length, '?').join(',');
      for (final r in await _db.rawQuery('SELECT epd, eco, name, pgn FROM openings WHERE epd IN ($marks)', chunk)) {
        out[r['epd']! as String] = OpeningName(
          eco: r['eco']! as String,
          name: r['name']! as String,
          pgn: r['pgn']! as String,
        );
      }
    }
    return out;
  }

  /// The shortest line to an opening, by its name without the variation
  /// ("Sicilian Defense"), in SAN. Null for a name the book lacks.
  Future<List<String>?> lineTo(String family) async {
    final rows = await _db.rawQuery(
      "SELECT pgn FROM openings WHERE name = ?1 OR substr(name, 1, length(?1) + 1) = ?1 || ':' ORDER BY name <> ?1, length(pgn), pgn LIMIT 1",
      [family],
    );
    return rows.isEmpty ? null : sanTokens(rows.first['pgn']! as String);
  }

  bool? _hasResults;

  /// How games went from these positions in a rating [band]. Empty when the
  /// book was built without results (tool/build_book.py --results).
  Future<Map<String, PositionResults>> resultsAt(Iterable<String> epds, int band) async {
    _hasResults ??= (await _db.rawQuery("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'results'"))
        .isNotEmpty;
    if (!_hasResults!) return const {};
    final all = epds.toSet().toList();
    final out = <String, PositionResults>{};
    for (var i = 0; i < all.length; i += 400) {
      final chunk = all.sublist(i, (i + 400).clamp(0, all.length));
      final marks = List.filled(chunk.length, '?').join(',');
      for (final r in await _db.rawQuery(
        'SELECT epd, games, white, draws FROM results WHERE band = ? AND epd IN ($marks)',
        [band, ...chunk],
      )) {
        out[r['epd']! as String] = PositionResults(
          games: r['games']! as int,
          white: r['white']! as int,
          draws: r['draws']! as int,
        );
      }
    }
    return out;
  }

  Future<PolyglotBook?> _loadPolyglot(String path) async {
    if (_polyglotPath == path && _polyglot != null) return _polyglot;
    final file = File(path);
    if (!file.existsSync()) return null;
    final bytes = await file.readAsBytes();
    _polyglot = PolyglotBook(ByteData.sublistView(bytes));
    _polyglotPath = path;
    return _polyglot;
  }
}
