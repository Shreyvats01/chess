import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// A move the blunder check stopped. The player meant to play it, so the
/// coach learns from it like a mistake in the game, and drills it later.
class CaughtBlunder {
  const CaughtBlunder({
    required this.ply,
    required this.fen,
    required this.played,
    required this.best,
    required this.bestLine,
    required this.punishLine,
    required this.accepted,
    required this.epBefore,
    required this.epLoss,
    required this.onlyMoveGap,
    required this.moveClass,
    required this.note,
    this.prevFen,
    this.prevMove,
    this.motif,
    this.clockMs,
  });

  /// The ply the move would have been (1 is White's first move).
  final int ply;

  /// The position before the move, and before the opponent's last move.
  final String fen;
  final String? prevFen, prevMove;

  /// Standard UCI.
  final String played, best;
  final List<String> bestLine, punishLine, accepted;
  final double epBefore, epLoss, onlyMoveGap;

  /// "mistake" or "blunder".
  final String moveClass;
  final String? motif;
  final int? clockMs;
  final String note;

  Map<String, Object?> toJson() => {
    'ply': ply,
    'fen': fen,
    'prevFen': prevFen,
    'prevMove': prevMove,
    'played': played,
    'best': best,
    'bestLine': bestLine,
    'punishLine': punishLine,
    'accepted': accepted,
    'epBefore': epBefore,
    'epLoss': epLoss,
    'gap': onlyMoveGap,
    'class': moveClass,
    'motif': motif,
    'clock': clockMs,
    'note': note,
  };

  static CaughtBlunder fromJson(Map<String, Object?> j) => CaughtBlunder(
    ply: j['ply']! as int,
    fen: j['fen']! as String,
    prevFen: j['prevFen'] as String?,
    prevMove: j['prevMove'] as String?,
    played: j['played']! as String,
    best: j['best']! as String,
    bestLine: (j['bestLine'] as List? ?? const []).cast<String>(),
    punishLine: (j['punishLine'] as List? ?? const []).cast<String>(),
    accepted: (j['accepted'] as List? ?? const []).cast<String>(),
    epBefore: (j['epBefore']! as num).toDouble(),
    epLoss: (j['epLoss']! as num).toDouble(),
    onlyMoveGap: (j['gap'] as num? ?? 0).toDouble(),
    moveClass: j['class']! as String,
    motif: j['motif'] as String?,
    clockMs: j['clock'] as int?,
    note: j['note'] as String? ?? '',
  );
}

/// The help a player had in a game against a bot, and how strong it was.
class GameAssists {
  const GameAssists({this.helped = const {}, this.caught = const [], this.hints = 0, this.unaided, this.strength});

  /// The player's plies where they saw a hint or the blunder check stopped
  /// a move: what they then found is not credited to them.
  final Set<int> helped;
  final List<CaughtBlunder> caught;

  /// Hints shown (each level counts).
  final int hints;

  /// Whether the whole game was played with guidance off and no move taken
  /// back. Null when that was not recorded.
  final bool? unaided;

  /// How strong the bot plays (`Bot.strength`). Null when that was not
  /// recorded.
  final int? strength;

  bool get isEmpty => helped.isEmpty && caught.isEmpty && hints == 0 && unaided == null && strength == null;

  Map<String, Object?> toJson() => {
    'v': 1,
    'helped': helped.toList()..sort(),
    'caught': [for (final c in caught) c.toJson()],
    'hints': hints,
    'unaided': ?unaided,
    'strength': ?strength,
  };

  static GameAssists fromJson(Map<String, Object?> j) => GameAssists(
    helped: (j['helped'] as List? ?? const []).cast<int>().toSet(),
    caught: [
      for (final c in (j['caught'] as List? ?? const [])) CaughtBlunder.fromJson((c as Map).cast<String, Object?>()),
    ],
    hints: j['hints'] as int? ?? 0,
    unaided: j['unaided'] as bool?,
    strength: j['strength'] as int?,
  );

  static String _key(String reviewId) => 'play.assists.$reviewId';

  /// The help recorded for a saved game, or null.
  static GameAssists? load(SharedPreferences prefs, String reviewId) {
    final raw = prefs.getString(_key(reviewId));
    if (raw == null) return null;
    try {
      return fromJson((jsonDecode(raw) as Map).cast<String, Object?>());
    } catch (_) {
      return null;
    }
  }

  Future<void> save(SharedPreferences prefs, String reviewId) async {
    if (isEmpty) return;
    await prefs.setString(_key(reviewId), jsonEncode(toJson()));
  }

  /// Forgets it once the coach has learned the game.
  static Future<void> clear(SharedPreferences prefs, String reviewId) => prefs.remove(_key(reviewId));
}
