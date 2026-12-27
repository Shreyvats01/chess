import 'dart:io' as io;

import 'package:dartchess/dartchess.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/coach/chosen_lines.dart';
import 'package:hindsight/coach/coach_service.dart';
import 'package:hindsight/coach/opening_advice.dart';
import 'package:hindsight/coach/repertoire.dart';
import 'package:hindsight/data/book_repository.dart';
import 'package:review_core/review_core.dart';

import 'opening_trainer_test.dart' show move;

/// The real catalogue and the real names.
final systems = parseSystems(io.File('assets/openings/systems.json').readAsStringSync());
final book = MemoryOpeningBook.fromTsv(io.File('assets/openings/named_lines.tsv').readAsStringSync());
final map = SystemMap(systems, {
  for (final s in systems)
    for (final l in s.lines)
      for (final p in positionsAlong(l)) epdOf(p): ?book.opening(epdOf(p)),
});

OpeningRecord record(
  Side side,
  String name, {
  OpeningVerdict verdict = OpeningVerdict.lostInOpening,
  int games = 8,
  double points = 1,
  double expected = 4,
  double? after = 0.38,
}) => OpeningRecord(
  side: side.name,
  name: name,
  games: games,
  wins: points.floor(),
  draws: 0,
  losses: games - points.floor(),
  judged: games,
  points: points,
  expected: expected,
  after: after,
  verdict: verdict,
  variations: const [],
  latest: const [],
);

List<OpeningAdvice> advise(
  Side side,
  List<OpeningRecord> records,
  Map<String, List<String>> starts, {
  List<RepertoireMove> moves = const [],
  Map<LineSlot, OpeningSystem> chosen = const {},
  Map<String, PositionResults> results = const {},
  double rating = 1100,
}) => openingAdvice(
  side: side,
  records: records,
  systems: systems,
  map: map,
  repertoire: Repertoire(side, moves),
  starts: starts,
  chosen: chosen,
  results: results,
  rating: rating,
);

List<String> ids(OpeningAdvice a, SuggestionKind kind) => [
  for (final s in a.suggestions)
    if (s.kind == kind) s.system.id,
];

void main() {
  const pirc = ['e4', 'd6', 'd4', 'Nf6', 'Nc3', 'g6'];

  test('an opening that does well gets no advice', () {
    expect(
      advise(Side.black, [record(Side.black, 'Pirc Defense', verdict: OpeningVerdict.fine)], {'Pirc Defense': pirc}),
      isEmpty,
    );
  });

  test('Black, losing with the Pirc: other answers to 1.e4, those with little to learn first', () {
    final a = advise(Side.black, [record(Side.black, 'Pirc Defense')], {'Pirc Defense': pirc}).single;
    expect(a.slot, LineSlot.e4);
    expect(a.title, 'You keep losing in the Pirc Defense');
    expect(
      a.text,
      startsWith('1 point from the last 8 games, where about 4 were to be expected. You leave the opening worse'),
    );
    expect(a.suggestions, hasLength(3));
    expect(a.suggestions.every((s) => s.system.slot == LineSlot.e4 && s.kind == SuggestionKind.change), isTrue);
    expect(a.suggestions.first.system.id, 'scandinavian');
    expect(
      a.suggestions.map((s) => s.system.id),
      isNot(contains('sicilian')),
      reason: 'sharp, with a lot to learn, at 1100',
    );
  });

  test('a change does not lead to another opening that keeps losing', () {
    final all = advise(
      Side.black,
      [record(Side.black, 'Pirc Defense'), record(Side.black, 'Scandinavian Defense', expected: 3.5)],
      {
        'Pirc Defense': pirc,
        'Scandinavian Defense': ['e4', 'd5'],
      },
    );
    expect(all.map((a) => a.record.name), ['Pirc Defense', 'Scandinavian Defense'], reason: 'the worst first');
    for (final a in all) {
      expect(ids(a, SuggestionKind.change), isNot(contains('scandinavian')));
    }
  });

  test('one that works for the player already comes first', () {
    final a = advise(
      Side.black,
      [
        record(Side.black, 'Pirc Defense'),
        record(Side.black, 'French Defense', verdict: OpeningVerdict.good, points: 6),
      ],
      {'Pirc Defense': pirc},
    ).single;
    expect(a.suggestions.first.system.id, 'french');
    expect(a.suggestions.first.record?.points, 6);
  });

  test('White, losing to the Sicilian: another way to meet it, and another first move', () {
    final a = advise(
      Side.white,
      [record(Side.white, 'Sicilian Defense')],
      {
        'Sicilian Defense': ['e4', 'c5'],
      },
      moves: [
        move([], 'e4', games: 9),
        move(['e4', 'c5'], 'Nf3', games: 7),
        move(['e4', 'c5'], 'c3', games: 1),
      ],
    ).single;
    expect(ids(a, SuggestionKind.change).toSet().difference({'london', 'kia', 'queens_gambit'}), isEmpty);
    final meet = a.suggestions.singleWhere((s) => s.kind == SuggestionKind.improve);
    expect((meet.system.id, meet.move, meet.instead), ('italian', '2.c3', 'Nf3'));
    expect(meet.line, ['e4', 'c5', 'c3']);
  });

  test('a name that 1.e4 alone has is not the same opening for every defence', () {
    final a = advise(
      Side.black,
      [record(Side.black, "King's Pawn Game")],
      {
        "King's Pawn Game": ['e4'],
      },
      moves: [
        move(['e4'], 'e5', games: 8),
        move(['e4', 'e5', 'Nf3'], 'f6', games: 6),
      ],
    ).single;
    expect(ids(a, SuggestionKind.change), containsAll(['caro_kann', 'scandinavian']));
    final fix = a.suggestions.singleWhere((s) => s.kind == SuggestionKind.improve);
    expect((fix.system.id, fix.move, fix.instead), ('open_games', '2...Nc6', 'f6'));
  });

  test('how players of that level do counts, once there are enough games', () {
    final sicilian = systems.singleWhere((s) => s.id == 'sicilian');
    List<String> first(int games) => advise(
      Side.black,
      [record(Side.black, 'Pirc Defense')],
      {'Pirc Defense': pirc},
      results: {epdOf(positionAfter(sicilian.start)): PositionResults(games: games, white: games ~/ 10, draws: 0)},
    ).single.suggestions.map((s) => s.system.id).toList();
    expect(first(5000).first, 'sicilian');
    expect(first(50), isNot(contains('sicilian')));
  });

  test('it is the score against the usual one that counts, and what is played now is told', () {
    final french = systems.singleWhere((s) => s.id == 'french');
    // Black scores 48% after 1.e4, 50% in the French and 44% in the Pirc.
    PositionResults black(double score) =>
        PositionResults(games: 10000, white: ((1 - score) * 10000).round(), draws: 0);
    List<OpeningSuggestion> with_(double usual) => advise(
      Side.black,
      [record(Side.black, 'Pirc Defense')],
      {'Pirc Defense': pirc},
      results: {
        epdOf(positionAfter(['e4'])): black(usual),
        epdOf(positionAfter(french.start)): black(0.5),
        epdOf(positionAfter(pirc)): black(0.44),
      },
      rating: 1700,
    ).single.suggestions;
    final now = with_(0.48).firstWhere((s) => s.system.id == 'french');
    expect(now.results!.score(Side.black), closeTo(0.5, 1e-9));
    expect(now.now!.score(Side.black), closeTo(0.44, 1e-9));
    final other = with_(0.40).firstWhere((s) => s.system.id == 'french');
    expect(other.score, greaterThan(now.score + 0.5));
  });

  test('without an answer in the catalogue it still says what is wrong', () {
    final a = advise(
      Side.black,
      [record(Side.black, 'English Opening', verdict: OpeningVerdict.lostLater, after: 0.49)],
      {
        'English Opening': ['c4'],
      },
    ).single;
    expect(a.slot, isNull);
    expect(a.suggestions, isEmpty);
    expect(a.text, contains('about level (49%), so these games are lost later'));
  });

  test('every opening of the catalogue has a start, plans and a name in the book', () {
    for (final s in systems) {
      expect(s.plans, hasLength(3), reason: s.id);
      expect(s.lines.any((l) => l.join(' ').startsWith(s.start.join(' '))), isTrue, reason: s.id);
      expect(positionsAlong(s.start), hasLength(s.start.length + 1), reason: s.id);
      expect(map.families(s), isNotEmpty, reason: s.id);
    }
  });

  test('points and expectations in words', () {
    expect([0.0, 0.5, 1.0, 3.5].map(halves), ['0', '½', '1', '3½']);
    expect(
      recordText(record(Side.white, 'x', points: 0.5, expected: 1.1, games: 5)),
      'Half a point from the last 5 games, where about 1 was to be expected.',
    );
    expect((formatMove(3, 'c3'), formatMove(4, 'Nf6')), ('2.c3', '2...Nf6'));
  });

  test('rating bands', () {
    expect([800.0, 1200.0, 1599.0, 2400.0].map(resultBand), [0, 1200, 1200, 2000]);
    expect(resultBands.map(resultBandLabel), ['under 1200', '1200 to 1600', '1600 to 2000', 'over 2000']);
    const r = PositionResults(games: 100, white: 40, draws: 20);
    expect((r.score(Side.white), r.score(Side.black)), (0.5, 0.5));
  });
}
