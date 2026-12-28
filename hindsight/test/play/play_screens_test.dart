import 'package:dartchess/dartchess.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/design/design.dart';
import 'package:hindsight/design/theme.dart';
import 'package:hindsight/engine/engine_leases.dart';
import 'package:hindsight/play/bot.dart';
import 'package:hindsight/play/play_controller.dart';
import 'package:hindsight/play/play_setup.dart';
import 'package:hindsight/play/time_control.dart';
import 'package:hindsight/settings/settings_controller.dart';
import 'package:hindsight/ui/play/game_screen.dart';
import 'package:hindsight/ui/widgets/board/chess_board.dart';
import 'package:hindsight/ui/play/play_screen.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Bot extends Bot {
  _Bot(this.script);
  final List<String> script;
  int _i = 0;
  @override
  String get name => 'Test bot';
  @override
  int get rating => 1500;
  @override
  Future<BotMove?> choose(BotTurn turn) async => _i < script.length ? BotMove(script[_i++]) : null;
  @override
  void cancel() {}
}

void main() {
  late SharedPreferences prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  ProviderContainer container(Bot bot) {
    final c = ProviderContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs), botFactoryProvider.overrideWithValue((_) => bot)],
    );
    addTearDown(c.dispose);
    return c;
  }

  Widget app(ProviderContainer c, Widget home) => UncontrolledProviderScope(
    container: c,
    child: MaterialApp(theme: buildTheme(), home: home),
  );

  testWidgets('the Play tab sets up a game and opens it', (tester) async {
    await tester.binding.setSurfaceSize(const Size(420, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final c = container(_Bot(['e2e4']));
    await tester.pumpWidget(app(c, const PlayScreen()));
    await tester.pump();
    expect(find.text('A game with your coach'), findsOneWidget);
    expect(find.text('About your level.'), findsOneWidget);
    expect(find.text('Blunder check'), findsOneWidget);

    await tester.tap(find.text('Black'));
    await tester.tap(find.text('No clock'));
    await tester.pump();
    expect(find.text('Ease off as I improve'), findsOneWidget);
    final play = find.widgetWithText(HButton, 'Play');
    await tester.tap(play);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    // The game screen, with the bot's first move played.
    expect(find.byType(GameScreen), findsOneWidget);
    expect(find.text('Test bot'), findsOneWidget);
    expect(find.text('e4'), findsOneWidget);
    final s = c.read(playControllerProvider)!;
    expect(s.you, Side.black);
    expect(s.yourTurn, isTrue);
    expect(prefs.getString('play.setup'), contains('black'));
  });

  testWidgets('the game screen: take back, then the result card', (tester) async {
    await tester.binding.setSurfaceSize(const Size(420, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final c = container(_Bot(['e7e5', 'e7e5', 'd8h4']));
    await c
        .read(playControllerProvider.notifier)
        .start(
          const PlaySetup(botRating: 1500, side: Side.white, control: TimeControl.untimed(), guidance: Guidance.hints),
        );
    await tester.pumpWidget(app(c, const GameScreen()));
    await tester.pump();
    expect(find.text('Long-press the board to flip it'), findsOneWidget);

    await c.read(playControllerProvider.notifier).move(const NormalMove(from: Square.f2, to: Square.f3));
    await tester.pump();
    expect(find.text('e5'), findsOneWidget);
    await tester.tap(find.text('Take back'));
    await tester.pump();
    expect(c.read(playControllerProvider)!.moves, isEmpty);

    // A hint, then walk into the fool's mate. Without an engine, the hint
    // cannot come, but the quick blunder check still sees the mate.
    await c.read(playControllerProvider.notifier).move(const NormalMove(from: Square.f2, to: Square.f3));
    await tester.pump();
    expect(find.text('Hint'), findsOneWidget);
    await c.read(playControllerProvider.notifier).move(const NormalMove(from: Square.g2, to: Square.g4));
    await tester.pumpAndSettle();
    expect(find.text('Blunder check'), findsOneWidget);
    expect(find.text('This allows mate in one.'), findsOneWidget);
    await tester.tap(find.widgetWithText(HButton, 'Play g4'));
    await tester.pumpAndSettle();
    expect(find.text('You lost by checkmate'), findsOneWidget);
    expect(find.text('Game review'), findsOneWidget);
  });

  testWidgets('leaving an unfinished game gives the engine back; coming back takes it again', (tester) async {
    await tester.binding.setSurfaceSize(const Size(420, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final c = container(_Bot(['e7e5', 'b8c6']));
    final play = c.read(playControllerProvider.notifier);
    await play.start(const PlaySetup(botRating: 1500, side: Side.white, control: TimeControl.untimed()));
    await tester.pumpWidget(app(c, const Scaffold()));
    Future<void> open() async {
      final context = tester.element(find.byType(Scaffold).first);
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const GameScreen())).ignore();
      await tester.pumpAndSettle();
    }

    await open();
    await play.move(const NormalMove(from: Square.e2, to: Square.e4));
    await tester.pumpAndSettle();
    expect(c.read(engineLeasesProvider), {'play'});
    await tester.tap(find.byTooltip('Leave'));
    await tester.pumpAndSettle();
    expect(find.byType(GameScreen), findsNothing);
    expect(c.read(engineLeasesProvider), isEmpty);
    expect(c.read(playControllerProvider)!.over, isFalse);

    await open();
    expect(c.read(engineLeasesProvider), {'play'});
  });

  testWidgets('looking back at earlier moves, then the game again', (tester) async {
    await tester.binding.setSurfaceSize(const Size(420, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final c = container(_Bot(['e7e5', 'b8c6']));
    final play = c.read(playControllerProvider.notifier);
    await play.start(
      const PlaySetup(botRating: 1500, side: Side.white, control: TimeControl.untimed(), guidance: Guidance.off),
    );
    await tester.pumpWidget(app(c, const GameScreen()));
    await play.move(const NormalMove(from: Square.e2, to: Square.e4));
    await tester.pump();
    ChessBoard board() => tester.widget(find.byType(ChessBoard));
    expect(board().onMove, isNotNull);

    await tester.tap(find.text('Back'));
    await tester.pump();
    expect(board().position.board.pieceAt(Square.e5), isNull);
    expect(board().onMove, isNull, reason: 'no moves in the past');
    await tester.tap(find.text('Back'));
    await tester.pump();
    expect(board().position.board.pieceAt(Square.e2), isNotNull);

    await tester.tap(find.text('Forward'));
    await tester.pump();
    await tester.tap(find.text('Forward'));
    await tester.pump();
    expect(board().position.fen, c.read(playControllerProvider)!.position.fen);
    expect(board().onMove, isNotNull);
  });

  testWidgets('focus mode leaves the board alone, and back leaves focus mode first', (tester) async {
    await tester.binding.setSurfaceSize(const Size(420, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final c = container(_Bot(['e7e5', 'd8h4']));
    final play = c.read(playControllerProvider.notifier);
    await play.start(
      const PlaySetup(
        botRating: 1500,
        side: Side.white,
        control: TimeControl.untimed(),
        guidance: Guidance.blunderCheck,
      ),
    );
    await tester.pumpWidget(app(c, const GameScreen()));
    await tester.pump();
    await tester.tap(find.byTooltip('Focus mode'));
    await tester.pumpAndSettle();
    expect(find.text('Test bot'), findsNothing);
    expect(find.text('Options'), findsNothing);
    expect(find.byType(ChessBoard), findsOneWidget);

    // A question of the blunder check still gets through.
    await play.move(const NormalMove(from: Square.f2, to: Square.f3));
    await play.move(const NormalMove(from: Square.g2, to: Square.g4));
    await tester.pumpAndSettle();
    expect(find.text('This allows mate in one.'), findsOneWidget);
    await tester.tap(find.text('Take it back'));
    await tester.pumpAndSettle();

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(GameScreen), findsOneWidget);
    expect(find.text('Test bot'), findsOneWidget);
  });
}
