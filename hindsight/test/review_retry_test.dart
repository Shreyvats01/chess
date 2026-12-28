import 'dart:convert';
import 'dart:io';

import 'package:dartchess/dartchess.dart' show NormalMove, Side;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/coach/coach_providers.dart';
import 'package:hindsight/coach/coach_service.dart';
import 'package:hindsight/design/theme.dart';
import 'package:hindsight/providers.dart';
import 'package:hindsight/session/review_session.dart';
import 'package:hindsight/settings/settings_controller.dart';
import 'package:hindsight/ui/review/review_screen.dart';
import 'package:hindsight/ui/widgets/board/chess_board.dart';
import 'package:material_ui/material_ui.dart';
import 'package:review_core/review_core.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _fixtures = 'packages/review_core/test/fixtures';
final _config = ReviewConfig.parse(File('assets/config/review_config.json').readAsStringSync());

class _Session extends ReviewSessionController {
  _Session(this.session);
  final ReviewSession session;
  @override
  ReviewSession? build() => session;
}

void main() {
  testWidgets('a wrong retry shows what it runs into, from the lines already found', (tester) async {
    final game = importPgn(File('$_fixtures/beginner_500.pgn').readAsStringSync());
    final analysis = GameAnalysis.fromJson(
      (jsonDecode(File('$_fixtures/beginner_500.analysis.json').readAsStringSync()) as Map).cast(),
    );
    final review = ReviewJob(_config, MemoryOpeningBook(), game, analysis, const ReviewSettings()).run();

    // A mistake whose second-best answer is known, and clearly worse too.
    (int, EngineLine)? found;
    for (final m in review.moves) {
      final line = analysis.full[m.ply - 1]?.lines.elementAtOrNull(1);
      final best = m.bestUci;
      if (!m.moveClass.canRetry || line == null || best == null || line.uci == best || line.pv.length < 2) continue;
      if (m.evalBefore.cpFor(m.side) - line.eval.cpFor(m.side) < 250) continue;
      final before = game.positions[m.ply - 1];
      final p = punish(
        before: before,
        played: parseUciMove(before, line.uci)!,
        after: PositionEval(
          eval: line.eval,
          lines: [EngineLine(uci: line.pv[1], eval: line.eval, pv: line.pv.sublist(1))],
        ),
        solutions: [parseUciMove(before, best)!],
      );
      if (p?.reply != null) found = (m.ply, line);
    }
    final (ply, line) = found!;
    final before = game.positions[ply - 1];
    final move = parseUciMove(before, line.uci)!;

    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({'settings.sound': false});
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      ProviderScope(
        retry: (_, _) => null,
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          reviewConfigProvider.overrideWithValue(_config),
          engineHostProvider.overrideWith((ref) => throw StateError('the engine is not needed')),
          reviewSessionProvider.overrideWith(
            () => _Session(
              ReviewSession(
                id: 'x',
                game: game,
                reviewSide: Side.white,
                analysis: analysis,
                stage: SessionStage.done,
                engineKey: '',
                review: review,
              ),
            ),
          ),
        ],
        child: MaterialApp(
          theme: buildTheme(),
          home: ReviewScreen(initialPly: ply),
        ),
      ),
    );
    await tester.pumpAndSettle();
    ChessBoard board() => tester.widget(find.byType(ChessBoard));
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(board().position.fen, before.fen);
    board().onMove!(move);
    await tester.pump();
    await tester.pump();
    expect(
      board().lastMove,
      isA<NormalMove>().having((m) => standardUci(before.play(move), m), 'the reply', line.pv[1]),
    );
    expect(find.textContaining('Try again.'), findsOneWidget);
    expect(find.textContaining(before.makeSan(move).$2), findsWidgets);
    await tester.pump(const Duration(milliseconds: 1700));
    await tester.pump();
    expect(board().position.fen, before.fen);
  });

  testWidgets('Follow-up walks through what a move leads to, a move at a time', (tester) async {
    final game = importPgn(File('$_fixtures/beginner_500.pgn').readAsStringSync());
    final analysis = GameAnalysis.fromJson(
      (jsonDecode(File('$_fixtures/beginner_500.analysis.json').readAsStringSync()) as Map).cast(),
    );
    final review = ReviewJob(_config, MemoryOpeningBook(), game, analysis, const ReviewSettings()).run();
    final ply = [
      for (var i = 1; i < game.plies.length; i++)
        if ((analysis.at(i)?.lines.firstOrNull?.pv.length ?? 0) >= 3) i,
    ].first;
    final pv = analysis.at(ply)!.lines.first.pv;
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({'settings.sound': false});
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      ProviderScope(
        retry: (_, _) => null,
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          reviewConfigProvider.overrideWithValue(_config),
          engineHostProvider.overrideWith((ref) => throw StateError('the engine is not needed')),
          reviewSessionProvider.overrideWith(
            () => _Session(
              ReviewSession(
                id: 'follow',
                game: game,
                reviewSide: Side.white,
                analysis: analysis,
                stage: SessionStage.done,
                engineKey: '',
                review: review,
              ),
            ),
          ),
        ],
        child: MaterialApp(
          theme: buildTheme(),
          home: ReviewScreen(initialPly: ply),
        ),
      ),
    );
    await tester.pumpAndSettle();
    ChessBoard board() => tester.widget(find.byType(ChessBoard));
    var p = game.positions[ply];
    final steps = [for (final uci in pv.take(3)) p = p.play(parseUciMove(p, uci)!)];

    await tester.tap(find.text('Follow-up'));
    await tester.pumpAndSettle();
    expect(board().position.fen, steps[0].fen, reason: 'the first move is played at once');
    await tester.tap(find.text('Forward'));
    await tester.pumpAndSettle();
    expect(board().position.fen, steps[1].fen);
    expect(find.text('2 of ${pv.length > 10 ? 10 : pv.length}'), findsOneWidget);
    await tester.tap(find.text('Back'));
    await tester.pumpAndSettle();
    expect(board().position.fen, steps[0].fen);
    await tester.tap(find.text('To game'));
    await tester.pumpAndSettle();
    expect(board().position.fen, game.positions[ply].fen);
  });

  testWidgets('a review gone through to the end counts, once its mistakes were tried again', (tester) async {
    final game = importPgn(File('$_fixtures/beginner_500.pgn').readAsStringSync());
    final analysis = GameAnalysis.fromJson(
      (jsonDecode(File('$_fixtures/beginner_500.analysis.json').readAsStringSync()) as Map).cast(),
    );
    final review = ReviewJob(_config, MemoryOpeningBook(), game, analysis, const ReviewSettings()).run();
    final keys = review.keyMoments.where((k) => k >= 1).toList();
    final own = keys
        .where((k) => review.moves[k - 1].side == Side.white && review.moves[k - 1].moveClass.canRetry)
        .toList();
    expect(own, isNotEmpty);

    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({'settings.sound': false});
    final prefs = await SharedPreferences.getInstance();
    final coach = _Coach();
    Future<void> open(ReviewScreen screen) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        ProviderScope(
          retry: (_, _) => null,
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            reviewConfigProvider.overrideWithValue(_config),
            engineHostProvider.overrideWith((ref) => throw StateError('the engine is not needed')),
            coachProvider.overrideWithValue(coach),
            reviewSessionProvider.overrideWith(
              () => _Session(
                ReviewSession(
                  id: 'to-the-end',
                  game: game,
                  reviewSide: Side.white,
                  analysis: analysis,
                  stage: SessionStage.done,
                  engineKey: '',
                  review: review,
                ),
              ),
            ),
          ],
          child: MaterialApp(theme: buildTheme(), home: screen),
        ),
      );
      await tester.pumpAndSettle();
    }

    await open(ReviewScreen(initialPly: keys.first, keyMovesOnly: true));
    for (var i = 1; i < keys.length; i++) {
      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();
    }
    expect(coach.reviewed, isEmpty);
    expect(find.textContaining('left to try again'), findsOneWidget);

    for (final k in own) {
      // The track goes on when the review is opened again.
      await open(ReviewScreen(initialPly: k));
      expect(coach.reviewed, isEmpty);
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      final best = parseUciMove(game.positions[k - 1], review.moves[k - 1].bestUci!)!;
      tester.widget<ChessBoard>(find.byType(ChessBoard)).onMove!(best);
      await tester.pumpAndSettle();
    }
    expect(coach.reviewed, ['to-the-end']);
    expect(find.text('Reviewed to the end. +15 XP'), findsOneWidget);
  });
}

class _Coach implements CoachService {
  final reviewed = <String>[];

  @override
  Future<DrillFeedback?> markReviewed(String game) async {
    reviewed.add(game);
    return const DrillFeedback(
      xp: 15,
      skills: [],
      retired: false,
      goalMetNow: false,
      streak: Streak(current: 1, best: 1, todayMet: false),
      sessionDone: false,
      sessionXp: 0,
    );
  }

  @override
  Future<bool> reviewOpen(String game) async => reviewed.isEmpty;
  @override
  Future<bool> badgesShown() async => true;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
