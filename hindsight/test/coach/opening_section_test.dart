// The openings section: how each opening does, what to change, what goes
// wrong and what to play instead, and the practice each part leads to.
import 'dart:convert';
import 'dart:io' as io;

import 'package:dartchess/dartchess.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/coach/chosen_lines.dart';
import 'package:hindsight/coach/coach_providers.dart';
import 'package:hindsight/coach/coach_service.dart';
import 'package:hindsight/coach/opening_advice.dart';
import 'package:hindsight/coach/opening_lesson.dart';
import 'package:hindsight/coach/repertoire.dart';
import 'package:hindsight/data/book_repository.dart';
import 'package:hindsight/design/theme.dart';
import 'package:hindsight/providers.dart';
import 'package:hindsight/session/review_session.dart';
import 'package:hindsight/settings/settings_controller.dart';
import 'package:hindsight/ui/summary/summary_screen.dart';
import 'package:hindsight/ui/train/opening_detail_screen.dart';
import 'package:hindsight/ui/train/opening_mistake_screen.dart';
import 'package:hindsight/ui/train/opening_suggestion_screen.dart';
import 'package:hindsight/ui/train/openings_screen.dart';
import 'package:hindsight/ui/train/train_screen.dart';
import 'package:hindsight/ui/widgets/board/chess_board.dart';
import 'package:material_ui/material_ui.dart';
import 'package:review_core/review_core.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'opening_trainer_test.dart' show after, move;

final _systems = parseSystems(io.File('assets/openings/systems.json').readAsStringSync());
final _book = MemoryOpeningBook.fromTsv(io.File('assets/openings/named_lines.tsv').readAsStringSync());
const _fixtures = 'packages/review_core/test/fixtures';
final _config = ReviewConfig.parse(io.File('assets/config/review_config.json').readAsStringSync());

/// As White: 1.e4 c5 2.Bc4, which costs a little, and 1.e4 e5 2.Qh5, which
/// drops the queen's time and then a pawn.
Repertoire _white() => Repertoire(Side.white, [
  move([], 'e4', games: 9, book: true, best: 'e2e4'),
  move(['e4'], 'c5', mine: false, games: 6),
  move(['e4'], 'e5', mine: false, games: 3),
  move(['e4', 'c5'], 'Bc4', games: 6, loss: 0.10, best: 'g1f3', leak: true, kind: OpeningMistakeKind.development),
  move(
    ['e4', 'e5'],
    'Qh5',
    games: 3,
    loss: 0.08,
    best: 'g1f3',
    accepted: ['b1c3'],
    leak: true,
    kind: OpeningMistakeKind.queen,
    reply: ['b8c6', 'f1c4', 'g7g6'],
  ),
]);

OpeningRecord _record(
  String name,
  OpeningVerdict verdict, {
  int games = 6,
  int wins = 1,
  double? after = 0.4,
  List<OpeningVariation> variations = const [],
}) => OpeningRecord(
  side: 'white',
  name: name,
  games: games,
  wins: wins,
  draws: 0,
  losses: games - wins,
  judged: games,
  points: wins.toDouble(),
  expected: games / 2,
  after: after,
  verdict: verdict,
  variations: variations,
  latest: const [
    OpeningGame(id: 'g1', atMs: 0, name: 'Sicilian Defense: Bowdler Attack', opponent: 'Ada', result: 0, after: 0.35),
  ],
);

class _Coach implements CoachService {
  final profiles = <String, String>{};
  final asked = <String>[];
  var white = [
    _record(
      'Sicilian Defense',
      OpeningVerdict.lostInOpening,
      variations: const [
        OpeningVariation(name: 'Sicilian Defense: Bowdler Attack', games: 5, points: 1),
        OpeningVariation(name: 'Sicilian Defense', games: 1, points: 0),
      ],
    ),
    _record("King's Pawn Game", OpeningVerdict.new_, games: 3, wins: 2),
  ];

  @override
  Future<String?> profile(String key) async => profiles[key];
  @override
  Future<void> setProfile(String key, String value) async => profiles[key] = value;
  @override
  Future<List<OpeningRecord>> openingRecords(Side side) async => side == Side.black ? const [] : white;
  @override
  Future<Drill?> openingDrill(Side side, String fen, {bool line = false}) async {
    asked.add(fen);
    return null;
  }

  @override
  Future<List<Drill>> gameDrills(String id) async => const [];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The real names and lines, without the database.
class _Books implements BookRepository {
  _Books([this.results = const {}]);
  final Map<String, PositionResults> results;

  @override
  Future<List<BookMove>> movesFrom(String epd) async => _book.movesFrom(epd);
  @override
  Future<Map<String, OpeningName>> namesAt(Iterable<String> epds) async => {for (final e in epds) e: ?_book.opening(e)};
  @override
  Future<List<String>?> lineTo(String family) async => switch (family) {
    'Sicilian Defense' => ['e4', 'c5'],
    "King's Pawn Game" => ['e4'],
    _ => null,
  };
  @override
  Future<Map<String, PositionResults>> resultsAt(Iterable<String> epds, int band) async => {
    for (final e in epds) e: ?results[e],
  };
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Session extends ReviewSessionController {
  _Session(this._start);
  final ReviewSession _start;
  @override
  ReviewSession? build() => _start;
}

void main() {
  late SharedPreferences prefs;
  late _Coach coach;

  setUp(() async {
    SharedPreferences.setMockInitialValues({'settings.v1': '{"sound": false}'});
    prefs = await SharedPreferences.getInstance();
    coach = _Coach();
  });

  Future<void> open(WidgetTester tester, Widget home, {_Books? books, ReviewSession? session}) async {
    tester.view.physicalSize = const Size(1260, 6600);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        retry: (_, _) => null,
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          reviewConfigProvider.overrideWithValue(_config),
          coachProvider.overrideWithValue(coach),
          engineHostProvider.overrideWith((ref) => throw StateError('no engine here')),
          bookRepositoryProvider.overrideWithValue(books ?? _Books()),
          openingSystemsProvider.overrideWith((ref) => _systems),
          playerRatingProvider.overrideWith((ref) async => 1300),
          repertoireProvider.overrideWith(
            (ref, side) async => side == Side.white ? _white() : Repertoire(side, const []),
          ),
          if (session != null) reviewSessionProvider.overrideWith(() => _Session(session)),
        ],
        child: MaterialApp(theme: buildTheme(), home: home),
      ),
    );
    await tester.pumpAndSettle();
  }

  ChessBoard board(WidgetTester tester) => tester.widget(find.byType(ChessBoard));
  String at(WidgetTester tester) => epdOf(board(tester).position);

  testWidgets('an opening that keeps losing comes first, with what to play instead', (tester) async {
    await open(tester, const OpeningsScreen());
    expect(find.text('You keep losing in the Sicilian Defense'), findsOneWidget);
    expect(find.textContaining('1 point from the last 6 games, where about 3 were to be expected.'), findsOneWidget);
    expect(find.text('Stay with it, but play 2.c3'), findsOneWidget);
    expect(find.text('1.d4 with the London'), findsOneWidget);

    // Learning the other way to meet it sets it as the opening for White.
    await tester.tap(find.text('Stay with it, but play 2.c3'));
    await tester.pumpAndSettle();
    expect(at(tester), epdOf(after(['e4', 'c5', 'c3'])));
    expect(
      find.textContaining('It is still the Sicilian Defense, but with 2.c3 in place of your Bc4.'),
      findsOneWidget,
    );
    await tester.tap(find.byTooltip('Previous move'));
    await tester.pump();
    expect(at(tester), epdOf(after(['e4', 'c5'])));
    await tester.tap(find.text('Learn this opening'));
    await tester.pumpAndSettle();
    expect(find.byType(OpeningLineScreen), findsOneWidget);
    expect(jsonDecode(coach.profiles.values.single), {'white': 'italian'});
  });

  testWidgets('results of players like you are shown when the book has them', (tester) async {
    final results = {
      epdOf(after(['e4', 'c5', 'c3'])): const PositionResults(games: 2000, white: 1000, draws: 120),
      epdOf(after(['e4', 'c5', 'Bc4'])): const PositionResults(games: 5000, white: 2300, draws: 200),
      epdOf(after(['d4'])): const PositionResults(games: 399, white: 399, draws: 0),
    };
    await open(tester, const OpeningsScreen(), books: _Books(results));
    expect(find.textContaining('53% at your level'), findsOneWidget);
    await tester.tap(find.text('Stay with it, but play 2.c3'));
    await tester.pumpAndSettle();
    expect(
      find.text(
        'White scores 53% after 2.c3 between players rated 1200 to 1600 on Lichess (2,000 games), and 48% after Bc4.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('a move that does worse at your level is not suggested', (tester) async {
    final results = {
      epdOf(after(['e4', 'c5', 'c3'])): const PositionResults(games: 2000, white: 900, draws: 100),
      epdOf(after(['e4', 'c5', 'Bc4'])): const PositionResults(games: 2000, white: 1000, draws: 100),
    };
    await open(tester, const OpeningsScreen(), books: _Books(results));
    expect(find.text('Stay with it, but play 2.c3'), findsNothing);
    expect(find.text('1.d4 with the London'), findsOneWidget);
  });

  testWidgets('mistakes by kind, and each with what to play instead', (tester) async {
    await open(tester, const OpeningsScreen());
    // 6 games at 10% against 3 at 8%.
    expect(find.text('71%'), findsOneWidget);
    expect(find.text('29%'), findsOneWidget);
    await tester.tap(find.text('Queen out too early').first);
    await tester.pumpAndSettle();
    expect(find.text(OpeningMistakeKind.queen.advice), findsOneWidget);
    await tester.tap(find.text('1.e4 e5 2.Qh5').last);
    await tester.pumpAndSettle();

    expect(find.byType(OpeningMistakeScreen), findsOneWidget);
    expect(
      find.text('You have played Qh5 here 3 times. It costs about 8% of your expected score each time.'),
      findsOneWidget,
    );
    expect(find.text('It runs into 2...Nc6 3.Bc4 g6'), findsOneWidget);
    expect(board(tester).arrows, hasLength(2));
    expect(find.text('Best  ·  book move'), findsOneWidget);
    expect(find.text('About as good  ·  book move'), findsOneWidget);
    expect(
      find.text('Book move'),
      findsNWidgets(2),
      reason: 'the main moves of theory that the engine did not look at',
    );

    // Another answer on the board, then the played move and what follows.
    await tester.tap(find.text('Nc3'));
    await tester.pump();
    expect(at(tester), epdOf(after(['e4', 'e5', 'Nc3'])));
    await tester.tap(find.text('Qh5'));
    await tester.pump();
    expect(at(tester), epdOf(after(['e4', 'e5', 'Qh5'])));
    await tester.tap(find.byTooltip('Next move'));
    await tester.pump();
    expect(at(tester), epdOf(after(['e4', 'e5', 'Qh5', 'Nc6'])));

    await tester.tap(find.text('Practise'));
    await tester.pump();
    await tester.pump();
    expect(epdOf(Chess.fromSetup(Setup.parseFen(coach.asked.single))), epdOf(after(['e4', 'e5'])));
    expect(find.text('There is no drill for this move yet.'), findsOneWidget);
  });

  testWidgets('one opening: its results, its own mistakes, and practice from its position', (tester) async {
    await open(tester, const OpeningsScreen());
    await tester.tap(find.text('Sicilian Defense'));
    await tester.pumpAndSettle();
    expect(find.byType(OpeningDetailScreen), findsOneWidget);
    expect(find.text('17%'), findsWidgets);
    expect(find.text('1 won, 5 lost'), findsOneWidget);
    expect(find.text('1.e4 c5 2.Bc4'), findsOneWidget);
    expect(find.text('1.e4 e5 2.Qh5'), findsNothing, reason: 'another opening');
    expect(find.text('Bowdler Attack'), findsOneWidget);
    expect(find.text('Bowdler Attack  ·  35% after the opening'), findsOneWidget);
    expect(find.text('Other lines'), findsOneWidget);
    expect(find.text('Against Ada'), findsOneWidget);
    await tester.tap(find.text('Practise this opening'));
    await tester.pumpAndSettle();
    expect(at(tester), epdOf(after(['e4', 'c5'])));
    expect(board(tester).onMove, isNotNull, reason: 'it is your move');
  });

  testWidgets('Train has a section for openings, and says which one to change', (tester) async {
    await open(tester, const TrainScreen());
    expect(find.text('Your openings'), findsOneWidget);
    await tester.tap(find.text('As White, you keep losing in the Sicilian Defense'));
    await tester.pumpAndSettle();
    expect(find.byType(OpeningAdviceCard), findsOneWidget);
  });

  testWidgets('the game report names the opening mistakes, and an opening that keeps losing', (tester) async {
    final game = importPgn(io.File('$_fixtures/beginner_500.pgn').readAsStringSync());
    final analysis = GameAnalysis.fromJson(
      (jsonDecode(io.File('$_fixtures/beginner_500.analysis.json').readAsStringSync()) as Map).cast(),
    );
    final review = ReviewJob(_config, _book, game, analysis, const ReviewSettings()).run();
    final side = Side.values.firstWhere(
      (s) => openingMistakes(game, review, analysis, s, winProbability: _config.winProbability, book: _book).isNotEmpty,
    );
    final mistake = openingMistakes(
      game,
      review,
      analysis,
      side,
      winProbability: _config.winProbability,
      book: _book,
    ).first;
    expect(review.opening.opening!.name, startsWith("King's Pawn Game"));
    coach
      ..profiles['learned.g1'] = 'white'
      ..white = [_record("King's Pawn Game", OpeningVerdict.lostLater, after: 0.5)];
    await open(
      tester,
      const SummaryScreen(),
      session: ReviewSession(
        id: 'g1',
        game: game,
        reviewSide: side,
        analysis: analysis,
        book: _book,
        stage: SessionStage.done,
        engineKey: '',
        review: review,
      ),
    );
    final row = find.textContaining('${mistake.kind.label}  ·  better ${mistake.options.first.san}');
    expect(row, findsOneWidget);
    expect(side, Side.white);
    expect(find.text("You keep losing in the King's Pawn Game"), findsOneWidget);
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(find.byType(OpeningMistakeScreen), findsOneWidget);
    expect(find.text('See the game'), findsNothing);
    expect(at(tester), epdOf(game.plies[mistake.ply - 1].before));
  });

  test('a lesson from a costly move: the best, those about as good, then theory, four at most', () {
    final leak = _white().leaks.firstWhere((l) => l.move.san == 'Qh5');
    final lesson = OpeningLesson.leak(Side.white, leak, theory: _book.movesFrom(epdOf(leak.position)));
    expect(lesson.options, hasLength(4));
    expect(lesson.options.take(2).map((o) => o.san), ['Nf3', 'Nc3']);
    expect(lesson.options.map((o) => o.uci), isNot(contains('d1h5')), reason: 'a named line, but it costs points');
    expect(lesson.playedSan, 'Qh5');
  });
}
