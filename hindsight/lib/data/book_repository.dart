import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:review_core/review_core.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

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
        'SELECT epd, uci, san, games FROM moves WHERE epd IN ($marks) ORDER BY games DESC',
        chunk,
      )) {
        moves
            .putIfAbsent(row['epd']! as String, () => [])
            .add(BookMove(uci: row['uci']! as String, san: row['san']! as String, games: row['games']! as int));
      }
    }
    final builtIn = MemoryOpeningBook(games: games, namedLinePositions: named, openings: openings, moves: moves);
    if (polyglotPath == null) return builtIn;
    final book = await _loadPolyglot(polyglotPath);
    if (book == null) return builtIn;
    return book.subsetForGame(game, builtIn, minGames: minGames);
  }

  /// Book continuations from one position (by [epdOf]), most played first.
  Future<List<BookMove>> movesFrom(String epd) async => [
    for (final row in await _db.rawQuery('SELECT uci, san, games FROM moves WHERE epd = ? ORDER BY games DESC', [epd]))
      BookMove(uci: row['uci']! as String, san: row['san']! as String, games: row['games']! as int),
  ];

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
