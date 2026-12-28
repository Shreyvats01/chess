import 'package:dartchess/dartchess.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:review_core/review_core.dart';

import '../data/book_repository.dart';
import '../providers.dart';
import 'chosen_lines.dart';
import 'coach_providers.dart';
import 'coach_service.dart';
import 'repertoire.dart';

/// The opening without its variation: "Sicilian Defense" of "Sicilian
/// Defense: Najdorf Variation".
String openingFamily(String name) => name.split(':').first.trim();

/// The position after [sans] from the start, or as far as they are legal.
Position positionAfter(Iterable<String> sans) => positionsAlong(sans).last;

/// The start and the position after each of [sans].
List<Position> positionsAlong(Iterable<String> sans) {
  final out = <Position>[Chess.initial];
  for (final san in sans) {
    final m = out.last.parseSan(san);
    if (m == null) break;
    out.add(out.last.play(m));
  }
  return out;
}

extension OpeningVerdictText on OpeningVerdict {
  /// Whether the player keeps losing with it.
  bool get losing =>
      this == OpeningVerdict.lostInOpening || this == OpeningVerdict.lostLater || this == OpeningVerdict.losing;
}

/// A line of a system that goes through some opening, and the ply at which
/// it gets that opening's name.
typedef LineThrough = ({List<String> line, int ply});

/// Which openings the lines of each system go through, by family.
class SystemMap {
  SystemMap._(this._through, this._own);

  /// [names] has the openings named at the systems' positions, by EPD.
  factory SystemMap(Iterable<OpeningSystem> systems, Map<String, OpeningName> names) {
    final through = <String, Map<String, List<LineThrough>>>{};
    final own = <String, Set<String>>{};
    for (final s in systems) {
      final mine = through[s.id] = {};
      final called = own[s.id] = {};
      for (final line in s.lines) {
        final main = s.start.isNotEmpty && line.take(s.start.length).join(' ') == s.start.join(' ');
        // Of a name given twice on the way ("King's Pawn Game" is 1.e4 and
        // 1.e4 e5) the later counts: by then both sides have moved.
        final at = <String, int>{};
        for (final (ply, p) in positionsAlong(line).indexed) {
          final name = names[epdOf(p)];
          if (name == null) continue;
          final family = openingFamily(name.name);
          if ((at[family] ?? 0) < 2) at[family] = ply;
          if (main && ply >= s.start.length) called.add(family);
        }
        for (final e in at.entries) {
          mine.putIfAbsent(e.key, () => []).add((line: line, ply: e.value));
        }
      }
    }
    return SystemMap._(through, own);
  }

  final Map<String, Map<String, List<LineThrough>>> _through;
  final Map<String, Set<String>> _own;

  /// The lines of [system] that go through [family].
  List<LineThrough> lines(OpeningSystem system, String family) => _through[system.id]?[family] ?? const [];

  /// What the main lines of [system] are called.
  Set<String> families(OpeningSystem system) => _own[system.id] ?? const {};
}

enum SuggestionKind {
  /// Another opening, which does not lead there.
  change,

  /// The same opening, played another way.
  improve,
}

/// Something else to play instead of an opening that keeps losing.
class OpeningSuggestion {
  const OpeningSuggestion({
    required this.system,
    required this.kind,
    required this.line,
    this.instead,
    this.record,
    this.results,
    this.now,
    this.score = 0,
  });

  final OpeningSystem system;
  final SuggestionKind kind;

  /// The moves to the new idea, in SAN.
  final List<String> line;

  /// For [SuggestionKind.improve]: what the player plays there now.
  final String? instead;

  /// The player's own results with it, when they have played it.
  final OpeningRecord? record;

  /// How players of about their rating do from the end of [line].
  final PositionResults? results;

  /// How they do with what the player plays now.
  final PositionResults? now;

  /// The higher, the sooner it is suggested.
  final double score;

  /// "2.c3" of a line that ends with it.
  String get move => formatMove(line.length, line.last);
}

/// "3.Bc4" or "3...Nf6", by the number of moves played with it.
String formatMove(int ply, String san) => '${(ply + 1) ~/ 2}.${ply.isEven ? '..' : ''}$san';

/// What to do about an opening that keeps losing.
class OpeningAdvice {
  const OpeningAdvice({required this.side, required this.record, required this.slot, required this.suggestions});
  final Side side;
  final OpeningRecord record;

  /// Null when White began with a move the catalogue has no answer to.
  final LineSlot? slot;

  /// The best first. May be empty.
  final List<OpeningSuggestion> suggestions;

  /// "You keep losing in the Sicilian Defense".
  String get title => 'You keep losing in the ${record.name}';

  /// The results the advice rests on, and where the games go wrong.
  String get text => '${recordText(record)} ${whereText(record)}'.trim();
}

/// "1½ points from the last 8 games, where about 4 were to be expected."
String recordText(OpeningRecord r) {
  final points = switch (r.points) {
    0 => 'No points',
    0.5 => 'Half a point',
    1 => '1 point',
    final p => '${halves(p)} points',
  };
  final expected = halves((r.expected * 2).round() / 2);
  return '$points from the last ${r.judged} games, where about $expected ${expected == '1' ? 'was' : 'were'} to be expected.';
}

/// "3½", "½", "0".
String halves(double points) {
  final whole = points.floor();
  if (points - whole < 0.25) return '$whole';
  return whole == 0 ? '½' : '$whole½';
}

/// Where the games of an opening go wrong, when that is known.
String whereText(OpeningRecord r) {
  final after = r.after == null ? '' : '${(r.after! * 100).round()}%';
  return switch (r.verdict) {
    OpeningVerdict.lostInOpening =>
      'You leave the opening worse: your chances are down to about $after by then. Another opening, or better moves in this one, should help.',
    OpeningVerdict.lostLater =>
      'You leave the opening about level ($after), so these games are lost later. A new opening alone will not fix that, but one with a clearer plan can make the middlegame easier.',
    _ => '',
  };
}

/// How far a rating makes a player suffer from having a lot to learn.
double _studyCost(double rating) => rating < 1200 ? 1 : (rating < 1600 ? 0.6 : 0.3);

/// Advice on each opening in [records] that keeps losing, the worst first.
///
/// [starts] has the moves to each of those openings. [rating] is the
/// player's, and [results] how players like them do, by EPD.
List<OpeningAdvice> openingAdvice({
  required Side side,
  required List<OpeningRecord> records,
  required List<OpeningSystem> systems,
  required SystemMap map,
  required Repertoire repertoire,
  required Map<String, List<String>> starts,
  Map<LineSlot, OpeningSystem> chosen = const {},
  Map<String, PositionResults> results = const {},
  double rating = 1500,
  int max = 3,
}) {
  final losing = records.where((r) => r.verdict.losing).toList()
    ..sort((a, b) => (b.expected - b.points).compareTo(a.expected - a.points));
  final bad = {for (final r in losing) r.name};
  final byName = {for (final r in records) r.name: r};

  PositionResults? known(List<String> line) {
    final r = results[epdOf(positionAfter(line))];
    return r != null && r.games >= minResultGames ? r : null;
  }

  OpeningSuggestion? suggest(OpeningSystem s, OpeningRecord r, List<String> start) {
    final through = map.lines(s, r.name);
    var line = s.start;
    var kind = SuggestionKind.change;
    String? instead;
    // As White, only another first move is another opening: what comes after
    // it is Black's choice. As Black, a name from before their first move
    // says nothing.
    final sameWay = side == Side.white ? s.start.first == start.first : through.any((t) => t.ply >= 2);
    if (sameWay) {
      final other = [for (final t in through) ?_firstNewMove(side, t, repertoire)].firstOrNull;
      if (other == null) return null;
      kind = SuggestionKind.improve;
      (line, instead) = other;
    }
    final leads = [for (final f in map.families(s)) ?byName[f]]..sort((a, b) => b.games.compareTo(a.games));
    // Nothing is gained by a change to another opening that keeps losing.
    if (kind == SuggestionKind.change && leads.any((x) => bad.contains(x.name))) return null;
    final own = kind == SuggestionKind.change ? leads.firstOrNull : null;
    final at = known(line);
    final now = known(kind == SuggestionKind.change ? start : [...line.take(line.length - 1), instead!]);
    // Their own move does better at their level: not the one to change.
    if (kind == SuggestionKind.improve && at != null && now != null && at.score(side) < now.score(side) - 0.01) {
      return null;
    }
    // What is usual for the side to score, before the choice is made.
    final usual = known([if (side == Side.black) ?start.firstOrNull])?.score(side) ?? 0.5;
    final score =
        (kind == SuggestionKind.change ? 0.5 : 0.0) +
        switch (s.style) {
          OpeningStyle.solid => 0.8,
          OpeningStyle.balanced => 0.4,
          OpeningStyle.sharp => 0.0,
        } -
        (s.theory - 1) * _studyCost(rating) +
        switch (own?.verdict) {
          OpeningVerdict.good => 1.5,
          OpeningVerdict.fine => 0.5,
          _ => 0.0,
        } +
        // Ten points of a hundred weigh as much as an own opening that does
        // well; the fewer games, the less.
        (at == null ? 0 : (at.score(side) - usual) * 15 * at.games / (at.games + 1000));
    return OpeningSuggestion(
      system: s,
      kind: kind,
      line: line,
      instead: instead,
      record: own,
      results: at,
      now: now,
      score: score,
    );
  }

  return [
    for (final r in losing)
      () {
        final start = starts[r.name] ?? const <String>[];
        final slot = side == Side.white
            ? LineSlot.white
            : LineSlot.values.where((s) => s.side == Side.black && s.name == start.firstOrNull).firstOrNull;
        final all = slot == null || start.isEmpty
            ? <OpeningSuggestion>[]
            : [for (final s in systems.where((s) => s.slot == slot)) ?suggest(s, r, start)];
        // Sorted by score; what was chosen already, or comes first in the
        // catalogue, wins a tie.
        final order = {for (final (i, s) in all.indexed) s: s.system.id == chosen[slot]?.id ? -1 : i};
        all.sort((a, b) => a.score != b.score ? b.score.compareTo(a.score) : order[a]!.compareTo(order[b]!));
        // Both ways out are worth showing: something new, and the same
        // opening played better.
        final change = all.where((s) => s.kind == SuggestionKind.change).toList();
        final improve = all.where((s) => s.kind == SuggestionKind.improve).toList();
        final fixes = improve.take(change.length >= max - 1 ? 1 : max - change.length).toList();
        return OpeningAdvice(
          side: side,
          record: r,
          slot: slot,
          suggestions: [...change.take(max - fixes.length), ...fixes],
        );
      }(),
  ];
}

/// Results from fewer games than this are mostly chance: with 400 the score
/// is still up to five points off.
const minResultGames = 400;

/// The first move in the line [through] an opening that the player does not
/// usually play, as the moves up to it and what they play there instead.
/// Null when they know the line, or their games have not gone there.
(List<String>, String)? _firstNewMove(Side side, LineThrough through, Repertoire repertoire) {
  final line = through.line;
  final at = positionsAlong(line);
  for (var i = 0; i < at.length - 1; i++) {
    if (at[i].turn != side) continue;
    final mine = repertoire.mine(at[i]);
    // Before the opening has its name, it is enough to have gone that way.
    if (i < through.ply && mine.any((m) => m.san == line[i])) continue;
    if (i < through.ply || mine.isEmpty) return null;
    if (mine.first.san != line[i]) return (line.take(i + 1).toList(), mine.first.san);
  }
  return null;
}

/// How the player does with each opening as White or as Black.
final openingRecordsProvider = FutureProvider.family<List<OpeningRecord>, Side>(
  (ref, side) => ref.watch(coachProvider).openingRecords(side),
);

/// The catalogue, placed in the book.
final systemMapProvider = FutureProvider<SystemMap>((ref) async {
  final systems = await ref.watch(openingSystemsProvider.future);
  final names = await ref.watch(bookRepositoryProvider).namesAt([
    for (final s in systems)
      for (final l in s.lines)
        for (final p in positionsAlong(l)) epdOf(p),
  ]);
  return SystemMap(systems, names);
});

/// About how strong the player is in games: their rating at a site if they
/// have one, else against the bots, else in puzzles.
final playerRatingProvider = FutureProvider<double>((ref) async {
  final p = await ref.watch(progressProvider.future);
  final known = p.strength.where((s) => s.needs == 0).toList();
  return (known.where((s) => s.rd == null).firstOrNull ?? known.firstOrNull)?.rating ?? p.rating;
});

/// What to do about the openings that keep losing, the worst first.
final openingAdviceProvider = FutureProvider.family<List<OpeningAdvice>, Side>((ref, side) async {
  final records = await ref.watch(openingRecordsProvider(side).future);
  final losing = records.where((r) => r.verdict.losing).toList();
  if (losing.isEmpty) return const [];
  final books = ref.watch(bookRepositoryProvider);
  final systems = await ref.watch(openingSystemsProvider.future);
  final rating = await ref.watch(playerRatingProvider.future);
  final starts = <String, List<String>>{for (final r in losing) r.name: ?await books.lineTo(r.name)};
  final repertoire = await ref.watch(repertoireProvider(side).future);
  final at = {
    for (final l in [
      ...starts.values,
      for (final s in systems) ...[s.start, ...s.lines],
    ])
      for (final p in positionsAlong(l)) epdOf(p): p,
  };
  final results = await books.resultsAt([
    ...at.keys,
    // And after what the player plays there.
    for (final p in at.values)
      if (repertoire.mine(p).firstOrNull case final m?)
        if (parseUciMove(p, m.uci) case final move?) epdOf(p.play(move)),
  ], resultBand(rating));
  return openingAdvice(
    side: side,
    records: records,
    systems: systems,
    map: await ref.watch(systemMapProvider.future),
    repertoire: repertoire,
    starts: starts,
    chosen: await ref.watch(chosenOpeningsProvider.future),
    results: results,
    rating: rating,
  );
});

/// The openings the costly moves of the repertoire belong to, by family. A
/// move in a position with no name goes with the last name before it.
final leakFamiliesProvider = FutureProvider.family<Map<String, List<RepertoireLeak>>, Side>((ref, side) async {
  final leaks = (await ref.watch(repertoireProvider(side).future)).leaks;
  if (leaks.isEmpty) return const {};
  final paths = {
    for (final l in leaks) l: positionsAlong([...l.line, l.move.san]),
  };
  final names = await ref.watch(bookRepositoryProvider).namesAt([
    for (final path in paths.values)
      for (final p in path) epdOf(p),
  ]);
  final out = <String, List<RepertoireLeak>>{};
  for (final l in leaks) {
    final name = [for (final p in paths[l]!) ?names[epdOf(p)]].lastOrNull;
    if (name != null) out.putIfAbsent(openingFamily(name.name), () => []).add(l);
  }
  return out;
});
