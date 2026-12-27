import 'package:dartchess/dartchess.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/design/theme.dart';
import 'package:hindsight/session/review_session.dart';
import 'package:hindsight/settings/settings_controller.dart';
import 'package:hindsight/ui/import/enter_game_screen.dart';
import 'package:hindsight/ui/widgets/board/chess_board.dart';
import 'package:material_ui/material_ui.dart';
import 'package:review_core/review_core.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Session extends ReviewSessionController {
  ImportedGame? opened;
  Side? side;
  @override
  Future<void> open(ImportedGame game, {Side? reviewSide, bool reanalyse = false}) async {
    opened = game;
    side = reviewSide;
  }
}

void main() {
  testWidgets('a game entered on the board goes to the review', (tester) async {
    SharedPreferences.setMockInitialValues({'settings.v1': '{"sound": false}'});
    final prefs = await SharedPreferences.getInstance();
    final session = _Session();
    await tester.binding.setSurfaceSize(const Size(420, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          reviewSessionProvider.overrideWith(() => session),
        ],
        child: MaterialApp(theme: buildTheme(), home: const EnterGameScreen()),
      ),
    );
    Future<void> play(String uci) async {
      tester.widget<ChessBoard>(find.byType(ChessBoard)).onMove!(Move.parse(uci)! as NormalMove);
      await tester.pump();
    }

    for (final m in ['f2f3', 'e7e5', 'g2g3']) {
      await play(m);
    }
    await tester.tap(find.byTooltip('Undo'));
    await tester.pump();
    await play('g2g4');
    expect(find.text('Last move 2.g4  ·  Black to move'), findsOneWidget);
    await play('d8h4');
    // Mate: the result is set by itself, and no move can follow.
    expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Black won')).selected, isTrue);
    expect(tester.widget<ChessBoard>(find.byType(ChessBoard)).onMove, isNull);
    await tester.enterText(find.byType(TextField), 'Anna "the rook"');
    await tester.tap(find.widgetWithText(ChoiceChip, 'Black'));
    await tester.pump();
    await tester.tap(find.text('Review this game'));
    await tester.pump();
    final g = session.opened!;
    expect(
      (g.result, g.white.name, g.black.name, g.plies.length, session.side),
      ('0-1', 'Anna "the rook"', 'You', 4, Side.black),
    );
  });
}
