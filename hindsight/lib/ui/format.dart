import 'package:dartchess/dartchess.dart';
import 'package:review_core/review_core.dart';

/// "2024.03.17" → "2024-03-17"; partial PGN dates keep only the known part
/// ("1997.??.??" → "1997").
String? displayDate(String? pgnDate) {
  if (pgnDate == null) return null;
  final parts = pgnDate.split('.');
  final known = <String>[];
  for (final p in parts) {
    if (p.contains('?') || p.isEmpty) break;
    known.add(p);
  }
  return known.isEmpty ? null : known.join('-');
}

/// "1,234,567".
String groupedNumber(int n) => n.toString().replaceAllMapped(RegExp(r'\B(?=(\d{3})+$)'), (_) => ',');

/// "14.Qe7" or "14…Qe7".
String numberedMove(MoveReview m) => m.side == Side.white ? '${m.moveNumber}.${m.san}' : '${m.moveNumber}…${m.san}';

/// A clock reading: "4:05", "1:02:10", or "0:08.4" under 20 seconds.
String formatClock(Duration d) {
  final h = d.inHours, m = d.inMinutes % 60, s = d.inSeconds % 60;
  final tenth = d.inHours == 0 && d.inMinutes == 0 && d.inSeconds < 20 ? '.${(d.inMilliseconds % 1000) ~/ 100}' : '';
  return h > 0
      ? '$h:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}'
      : '$m:${s.toString().padLeft(2, '0')}$tenth';
}

/// A short phrase for a key move ("Hung the knight", "Missed a win").
String keyPhrase(MoveReview m) {
  final p = m.phrase;
  if (p != null && p.isNotEmpty) return p[0].toUpperCase() + p.substring(1);
  return switch (m.moveClass) {
    MoveClass.brilliant => 'Brilliant sacrifice',
    MoveClass.great => 'Found the only good move',
    MoveClass.best => 'Best move',
    MoveClass.excellent => 'Excellent move',
    MoveClass.good => 'Solid move',
    MoveClass.book => 'Last book move',
    MoveClass.inaccuracy => 'Slight slip',
    MoveClass.mistake => 'Gave away the edge',
    MoveClass.miss => 'Missed a chance',
    MoveClass.blunder => 'Turned the game',
    MoveClass.forced => 'Only move',
  };
}

/// Splits a paragraph into its first sentence and the rest.
(String, String) firstSentence(String text) {
  final m = RegExp(r'^(.+?[.!?])\s+(.+)$', dotAll: true).firstMatch(text.trim());
  if (m == null) return (text.trim(), '');
  return (m.group(1)!, m.group(2)!);
}

String playerName(PlayerInfo p) => [?p.title, p.name].join(' ');
