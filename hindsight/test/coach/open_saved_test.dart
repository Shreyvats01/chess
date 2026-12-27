import 'dart:convert';
import 'dart:io';

import 'package:dartchess/dartchess.dart' show Side;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/coach/coach_providers.dart';
import 'package:hindsight/coach/coach_service.dart';
import 'package:hindsight/data/review_store.dart';
import 'package:hindsight/design/theme.dart';
import 'package:hindsight/providers.dart';
import 'package:hindsight/session/review_session.dart';
import 'package:hindsight/settings/settings_controller.dart';
import 'package:hindsight/ui/review/review_screen.dart';
import 'package:material_ui/material_ui.dart';
import 'package:review_core/review_core.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'habits_test.dart' as h show habit, habitList, moment;

final _config = ReviewConfig.parse(File('assets/config/review_config.json').readAsStringSync());
const _pgns = {'now': '1. e4 e5 2. Nf3 Nc6 *', 'then': '1. d4 d5 2. c4 e6 *'};
final _games = {for (final e in _pgns.entries) e.key: importPgn(e.value)};
final _ids = {for (final e in _games.entries) e.key: ReviewStore.gameId(e.value)};

GameAnalysis _level(ImportedGame g) {
  final evals = [
    for (final _ in [...g.plies, null]) const PositionEval(eval: Eval.cp(20), depth: 12),
  ];
  return GameAnalysis(quick: evals, full: evals);
}

/// Opens at once what the test has already "analysed".
class _Session extends ReviewSessionController {
  final opened = <String>[];

  @override
  Future<void> open(ImportedGame game, {Side? reviewSide, bool reanalyse = false}) async {
    final id = ReviewStore.gameId(game);
    opened.add(id);
    final analysis = _level(game);
    final side = reviewSide ?? Side.white;
    state = ReviewSession(
      id: id,
      game: game,
      reviewSide: side,
      analysis: analysis,
      stage: SessionStage.done,
      engineKey: '',
      review: ReviewJob(_config, MemoryOpeningBook(), game, analysis, const ReviewSettings()).run(),
    );
  }
}

class _Store implements ReviewStore {
  @override
  Future<StoredReview?> load(String id) async {
    final which = _ids.entries.where((e) => e.value == id).firstOrNull?.key;
    if (which == null) return null;
    return StoredReview(
      id: id,
      pgn: _pgns[which]!,
      white: '',
      black: '',
      whiteRating: null,
      blackRating: null,
      result: '*',
      date: null,
      whiteAccuracy: null,
      blackAccuracy: null,
      engineKey: '',
      complete: true,
      reviewSide: Side.white,
      updatedAt: DateTime(2026),
      analysisJson: jsonEncode(_level(_games[which]!).toJson()),
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Coach implements CoachService {
  @override
  Future<Habits> habits() async => h.habitList([
    h.habit('fork', 'You miss forks', misses: 2, moments: [h.moment(_ids['now']!, 3), h.moment(_ids['then']!, 1)]),
  ]);

  @override
  Future<List<Lookalike>> lookalikes(String gameId, int ply) async => [
    if (gameId == _ids['now'] && ply == 3)
      Lookalike(
        key: 'missed:fork',
        game: _ids['then']!,
        ply: 1,
        atMs: DateTime(2025, 10, 12).millisecondsSinceEpoch,
        opponent: 'Ann',
        fen: _games['then']!.startFen,
        played: 'd2d4',
        best: 'e2e4',
        similarity: 0.9,
      ),
  ];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('a mistake in review leads to the one it is most like, and back', (tester) async {
    tester.view.physicalSize = const Size(1080, 4800);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({'settings.sound': false});
    final prefs = await SharedPreferences.getInstance();
    final session = _Session();
    final container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        reviewConfigProvider.overrideWithValue(_config),
        reviewStoreProvider.overrideWithValue(_Store()),
        coachProvider.overrideWithValue(_Coach()),
        reviewSessionProvider.overrideWith(() => session),
      ],
    );
    addTearDown(container.dispose);
    container.listen(reviewSessionProvider, (_, _) {});
    await session.open(_games['now']!);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(theme: buildTheme(), home: const ReviewScreen(initialPly: 3)),
      ),
    );
    await tester.pumpAndSettle();
    Future<void> openSheet() async {
      await tester.tap(find.byWidgetPredicate((w) => '${w.runtimeType}' == '_CoachStrip'));
      await tester.pumpAndSettle();
    }

    await openSheet();
    expect(find.text('You had done this once before.'), findsOneWidget);
    expect(find.text('Move 1 against Ann · Oct 12, 2025'), findsOneWidget);
    await tester.tap(find.text('Most like this one'));
    await tester.pumpAndSettle();
    expect(container.read(reviewSessionProvider)!.id, _ids['then']);
    await openSheet();
    expect(find.text('This was the first time.'), findsOneWidget, reason: 'the older game, at that move');
    final navigator = Navigator.of(tester.element(find.byType(ReviewScreen)));
    navigator.pop(); // The sheet.
    await tester.pumpAndSettle();
    navigator.pop();
    await tester.pumpAndSettle();
    expect(session.opened, [_ids['now'], _ids['then'], _ids['now']]);
    await openSheet();
    expect(find.text('You had done this once before.'), findsOneWidget, reason: 'where the player left off');
  });
}
