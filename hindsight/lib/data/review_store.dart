import 'package:dartchess/dartchess.dart';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:review_core/review_core.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// A row of the recent-reviews list.
class StoredReview {
  const StoredReview({
    required this.id,
    required this.pgn,
    required this.white,
    required this.black,
    required this.whiteRating,
    required this.blackRating,
    required this.result,
    required this.date,
    required this.whiteAccuracy,
    required this.blackAccuracy,
    required this.engineKey,
    required this.complete,
    required this.reviewSide,
    required this.updatedAt,
    this.analysisJson,
  });

  final String id;
  final String pgn;
  final String white, black;
  final int? whiteRating, blackRating;
  final String result;
  final String? date;
  final double? whiteAccuracy, blackAccuracy;
  final String engineKey;
  final bool complete;
  final Side reviewSide;
  final DateTime updatedAt;
  final String? analysisJson;

  GameAnalysis? get analysis => analysisJson == null
      ? null
      : GameAnalysis.fromJson((jsonDecode(analysisJson!) as Map).cast<String, Object?>());

  static StoredReview fromRow(Map<String, Object?> r) => StoredReview(
    id: r['id']! as String,
    pgn: r['pgn']! as String,
    white: r['white']! as String,
    black: r['black']! as String,
    whiteRating: r['white_rating'] as int?,
    blackRating: r['black_rating'] as int?,
    result: r['result']! as String,
    date: r['date'] as String?,
    whiteAccuracy: (r['white_accuracy'] as num?)?.toDouble(),
    blackAccuracy: (r['black_accuracy'] as num?)?.toDouble(),
    engineKey: r['engine_key']! as String,
    complete: (r['complete']! as int) != 0,
    reviewSide: (r['review_side'] as String?) == 'black' ? Side.black : Side.white,
    updatedAt: DateTime.fromMillisecondsSinceEpoch(r['updated_at']! as int),
    analysisJson: r['analysis'] as String?,
  );
}

/// The local cache of analysed games (SQLite). A review is keyed by a hash
/// of the game's moves and start position; the engine settings it was
/// analysed with are stored alongside, so a change marks it stale.
class ReviewStore {
  ReviewStore._(this._db);

  final Database _db;

  static Future<ReviewStore> open(DatabaseFactory factory, Directory supportDir) async {
    final db = await factory.openDatabase(
      p.join(supportDir.path, 'reviews.sqlite'),
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: (db, _) async {
          await db.execute('''
            CREATE TABLE reviews(
              id TEXT PRIMARY KEY,
              pgn TEXT NOT NULL,
              white TEXT NOT NULL,
              black TEXT NOT NULL,
              white_rating INTEGER,
              black_rating INTEGER,
              result TEXT NOT NULL,
              date TEXT,
              white_accuracy REAL,
              black_accuracy REAL,
              engine_key TEXT NOT NULL,
              complete INTEGER NOT NULL,
              review_side TEXT NOT NULL,
              updated_at INTEGER NOT NULL,
              analysis TEXT
            )''');
        },
      ),
    );
    return ReviewStore._(db);
  }

  /// Cache key: the start position and the mainline moves.
  static String gameId(ImportedGame game) {
    final text = '${game.startFen}|${game.plies.map((pl) => pl.uci).join(' ')}';
    return sha256.convert(utf8.encode(text)).toString().substring(0, 32);
  }

  Future<List<StoredReview>> recent({int limit = 100}) async {
    final rows = await _db.query(
      'reviews',
      columns: [
        'id', 'pgn', 'white', 'black', 'white_rating', 'black_rating', 'result', 'date',
        'white_accuracy', 'black_accuracy', 'engine_key', 'complete', 'review_side', 'updated_at',
      ],
      orderBy: 'updated_at DESC',
      limit: limit,
    );
    return rows.map(StoredReview.fromRow).toList();
  }

  Future<StoredReview?> load(String id) async {
    final rows = await _db.query('reviews', where: 'id = ?', whereArgs: [id]);
    return rows.isEmpty ? null : StoredReview.fromRow(rows.first);
  }

  Future<void> save({
    required ImportedGame game,
    required GameAnalysis analysis,
    required GameReview? review,
    required String engineKey,
    required bool complete,
    required Side reviewSide,
  }) async {
    await _db.insert(
      'reviews',
      {
        'id': gameId(game),
        'pgn': game.pgn,
        'white': game.white.name,
        'black': game.black.name,
        'white_rating': game.white.rating,
        'black_rating': game.black.rating,
        'result': game.result,
        'date': game.date,
        'white_accuracy': review?.white.accuracy,
        'black_accuracy': review?.black.accuracy,
        'engine_key': engineKey,
        'complete': complete ? 1 : 0,
        'review_side': reviewSide.name,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
        'analysis': jsonEncode(analysis.toJson()),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> updateAccuracies(String id, double? white, double? black) =>
      _db.update('reviews', {'white_accuracy': white, 'black_accuracy': black}, where: 'id = ?', whereArgs: [id]);

  Future<void> delete(String id) => _db.delete('reviews', where: 'id = ?', whereArgs: [id]);

  Future<void> clear() => _db.delete('reviews');
}
