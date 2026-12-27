import 'dart:collection';

import 'package:dartchess/dartchess.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:review_core/review_core.dart';

import '../play/game_record.dart';
import '../providers.dart';
import '../session/review_session.dart';
import '../settings/settings.dart';
import '../settings/settings_controller.dart';
import 'coach_providers.dart';
import 'coach_service.dart';
import 'game_digest.dart';

/// A move of yours that keeps costing points, with the line that reaches it.
class RepertoireLeak {
  const RepertoireLeak({required this.move, required this.line, required this.position, this.bestSan});
  final RepertoireMove move;

  /// SAN moves from the start to the leak's position (the most played way).
  final List<String> line;
  final Position position;
  final String? bestSan;

  /// "1.e4 e5 2.Nf3 Nc6 3.Bc4".
  String get text => formatLine([...line, move.san]);

  /// Expected points it has cost over all games.
  double get cost => move.avgLoss * move.games;

  OpeningMistakeKind get kind => move.kind == null
      // Learned before mistakes had a kind, and its game is gone.
      ? openingMistakeKind(position, parseUciMove(position, move.uci)!, best: [?move.best])
      : OpeningMistakeKind.parse(move.kind);
}

/// Your openings as one side: every move from your games, by position.
class Repertoire {
  Repertoire(this.side, List<RepertoireMove> moves) {
    for (final m in moves) {
      _byPosition.putIfAbsent(m.fen, () => []).add(m);
    }
    for (final list in _byPosition.values) {
      list.sort((a, b) => b.games.compareTo(a.games));
    }
    _walk();
  }

  final Side side;
  final _byPosition = <String, List<RepertoireMove>>{};
  final _lines = <String, (Position, List<String>)>{};

  bool get isEmpty => _byPosition.isEmpty;

  /// Positions reached in your games.
  int get positions => _byPosition.length;

  /// Games in the repertoire (moves played from the start position).
  int get games => (_byPosition[epdOf(Chess.initial)] ?? const []).fold(0, (n, m) => n + m.games);

  /// Your moves at [position], most played first.
  List<RepertoireMove> mine(Position position) => [
    for (final m in _byPosition[epdOf(position)] ?? const <RepertoireMove>[])
      if (m.mine) m,
  ];

  /// Your opponents' moves at [position], most played first.
  List<RepertoireMove> theirs(Position position) => [
    for (final m in _byPosition[epdOf(position)] ?? const <RepertoireMove>[])
      if (!m.mine) m,
  ];

  /// The costly moves, the most damaging (loss times games) first. The same
  /// objects every time, so that what is known about each can be looked up.
  late final List<RepertoireLeak> leaks = _findLeaks();

  List<RepertoireLeak> _findLeaks() {
    final out = <RepertoireLeak>[];
    for (final list in _byPosition.values) {
      for (final m in list) {
        if (!m.leak) continue;
        final reached = _lines[m.fen];
        if (reached == null) continue;
        final (position, line) = reached;
        final best = m.best == null ? null : parseUciMove(position, m.best!);
        out.add(
          RepertoireLeak(
            move: m,
            line: line,
            position: position,
            bestSan: best == null ? null : position.makeSan(best).$2,
          ),
        );
      }
    }
    out.sort((a, b) => b.cost.compareTo(a.cost));
    return out;
  }

  /// Breadth first from the start along the most played moves, so each
  /// position gets the shortest, most common line to it.
  void _walk() {
    final queue = Queue<(Position, List<String>)>()..add((Chess.initial, const []));
    _lines[epdOf(Chess.initial)] = (Chess.initial, const []);
    while (queue.isNotEmpty) {
      final (pos, line) = queue.removeFirst();
      for (final m in _byPosition[epdOf(pos)] ?? const <RepertoireMove>[]) {
        final move = parseUciMove(pos, m.uci);
        if (move == null) continue;
        final (next, san) = pos.makeSan(move);
        final key = epdOf(next);
        if (_lines.containsKey(key) || !_byPosition.containsKey(key)) continue;
        final path = [...line, san];
        _lines[key] = (next, path);
        queue.add((next, path));
      }
    }
  }
}

/// "1.e4 e5 2.Nf3" from SAN moves starting with White.
String formatLine(List<String> sans) {
  final b = StringBuffer();
  for (var i = 0; i < sans.length; i++) {
    if (i.isEven) b.write('${i ~/ 2 + 1}.');
    b.write(sans[i]);
    if (i < sans.length - 1) b.write(' ');
  }
  return b.toString();
}

/// The profile key set once the history has been filled in. The number goes
/// up when a new record is added, so older games are read again for it.
const historyBackfilled = 'history.backfilled.4';

/// Fills the opening repertoire, the move record, the mistake memory and your
/// ratings at the sites from games the coach learned before they existed: each stored review of a
/// learned game is reviewed again (no engine; the stored analysis is
/// reused), then its opening, moves and moments are recorded. Each game counts once, so running it
/// again is harmless. Reports (done, total); returns the opening cards made.
Future<int> backfillHistory(WidgetRef ref, {void Function(int done, int total)? onProgress, int limit = 300}) async {
  final coach = ref.read(coachProvider);
  final store = ref.read(reviewStoreProvider);
  final config = ref.read(reviewConfigProvider);
  final settings = ref.read(settingsProvider);
  final recent = await store.recent(limit: limit);
  final learned = <(String, Side)>[];
  for (final r in recent) {
    final side = await coach.profile('learned.${r.id}');
    if (side == 'white' || side == 'black') learned.add((r.id, Side.values.byName(side!)));
  }
  var cards = 0;
  for (var i = 0; i < learned.length; i++) {
    onProgress?.call(i, learned.length);
    final (id, side) = learned[i];
    final stored = await store.load(id);
    final analysis = stored?.analysis;
    if (stored == null || analysis == null) continue;
    try {
      final game = importPgn(stored.pgn);
      if (analysis.length != game.plies.length + 1) continue;
      final book = await ref
          .read(bookRepositoryProvider)
          .forGame(
            game,
            polyglotPath: settings.bookSource == BookSource.polyglot ? settings.polyglotPath : null,
            minGames: config.classification.bookMinGames,
          );
      final review = await reviewInBackground(ReviewJob(config, book, game, analysis, settings.reviewSettings(side)));
      // The whole digest, so moves already carded as game mistakes are
      // not carded again as opening leaks.
      cards += await coach.backfillGame(
        digestGame(
          id: id,
          game: game,
          review: review,
          analysis: analysis,
          side: side,
          config: config,
          assistsUnknown: hindsightPlayer(game) != null,
        ),
      );
    } catch (_) {
      continue; // A game that no longer parses is skipped.
    }
  }
  onProgress?.call(learned.length, learned.length);
  await coach.setProfile(historyBackfilled, '1');
  ref.invalidate(repertoireProvider);
  refreshCoach(ref);
  return cards;
}
