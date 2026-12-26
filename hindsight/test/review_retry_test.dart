import 'dart:convert';
import 'dart:io';

import 'package:dartchess/dartchess.dart' show NormalMove, Side;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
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
        after: PositionEval(eval: line.eval, lines: [EngineLine(uci: line.pv[1], eval: line.eval, pv: line.pv.sublist(1))]),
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
    await tester.pumpWidget(ProviderScope(
      retry: (_, _) => null,
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        reviewConfigProvider.overrideWithValue(_config),
        engineHostProvider.overrideWith((ref) => throw StateError('the engine is not needed')),
        reviewSessionProvider.overrideWith(() => _Session(ReviewSession(
          id: 'x',
          game: game,
          reviewSide: Side.white,
          analysis: analysis,
          stage: SessionStage.done,
          engineKey: '',
          review: review,
        ))),
      ],
      child: MaterialApp(theme: buildTheme(), home: ReviewScreen(initialPly: ply)),
    ));
    await tester.pumpAndSettle();
    ChessBoard board() => tester.widget(find.byType(ChessBoard));
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(board().position.fen, before.fen);
    board().onMove!(move);
    await tester.pump();
    await tester.pump();
    expect(board().lastMove, isA<NormalMove>().having((m) => standardUci(before.play(move), m), 'the reply', line.pv[1]));
    expect(find.textContaining('Try again.'), findsOneWidget);
    expect(find.textContaining(before.makeSan(move).$2), findsWidgets);
    await tester.pump(const Duration(milliseconds: 1700));
    await tester.pump();
    expect(board().position.fen, before.fen);
  });
}
