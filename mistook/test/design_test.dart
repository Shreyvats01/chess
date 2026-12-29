import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:dartchess/dartchess.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mistook/coach/line_words.dart';
import 'package:mistook/design/design.dart';
import 'package:mistook/design/theme.dart';
import 'package:mistook/settings/settings.dart';
import 'package:mistook/ui/format.dart';
import 'package:mistook/ui/widgets/eval_widgets.dart';
import 'package:review_core/review_core.dart';

Widget _app(Widget child) => MaterialApp(
  home: Scaffold(body: Center(child: child)),
);

void main() {
  group('format helpers', () {
    test('firstSentence splits the coach overview', () {
      expect(firstSentence('White won a piece. Then it was easy.'), ('White won a piece.', 'Then it was easy.'));
      expect(firstSentence('One sentence only.'), ('One sentence only.', ''));
      expect(firstSentence('Mate on move 2 (2.g4??). Avoid it.'), ('Mate on move 2 (2.g4??).', 'Avoid it.'));
    });

    test('formatClock', () {
      expect(formatClock(const Duration(minutes: 4, seconds: 5)), '4:05');
      expect(formatClock(const Duration(hours: 1, minutes: 2, seconds: 10)), '1:02:10');
      expect(formatClock(const Duration(seconds: 8, milliseconds: 420)), '0:08.4');
    });

    test('relativeDate', () {
      final now = DateTime(2026, 12, 13, 18);
      expect(relativeDate(DateTime(2026, 12, 13, 9), now: now), 'Today');
      expect(relativeDate(DateTime(2026, 12, 12, 23), now: now), 'Yesterday');
      expect(relativeDate(DateTime(2026, 12, 10), now: now), '3d ago');
      expect(relativeDate(DateTime(2026, 3, 4), now: now), 'Mar 4');
      expect(relativeDate(DateTime(2024, 3, 4), now: now), 'Mar 4, 2024');
    });

    // The clocks go forward on 29 March 2026 in Europe, so that day has 23
    // hours. In UTC this passes either way: run it with TZ=Europe/Berlin.
    test('relativeDate follows the calendar when the clocks change', () {
      final now = DateTime(2026, 3, 30, 12);
      expect(relativeDate(DateTime(2026, 3, 30, 9), now: now), 'Today');
      expect(relativeDate(DateTime(2026, 3, 29, 9), now: now), 'Yesterday');
      expect(relativeDate(DateTime(2026, 3, 28, 9), now: now), '2d ago');
    });

    test('relativeDate at a week and at a new year', () {
      final now = DateTime(2027, 1, 1, 0, 30);
      expect(relativeDate(DateTime(2026, 12, 31, 23, 50), now: now), 'Yesterday');
      expect(relativeDate(DateTime(2026, 12, 26), now: now), '6d ago');
      expect(relativeDate(DateTime(2026, 12, 25), now: now), 'Dec 25, 2026');
    });

    test('outcomeFor reads the result from either side', () {
      expect(outcomeFor('1-0', Side.white), GameOutcome.win);
      expect(outcomeFor('1-0', Side.black), GameOutcome.loss);
      expect(outcomeFor('0-1', Side.black), GameOutcome.win);
      expect(outcomeFor('1/2-1/2', Side.white), GameOutcome.draw);
      expect(outcomeFor('*', Side.white), GameOutcome.unknown);
    });
  });

  group('components', () {
    testWidgets('a badge pairs its colour with a label for screen readers', (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(_app(const ClassBadge(MoveClass.blunder, size: 28)));
      expect(find.bySemanticsLabel('Blunder'), findsOneWidget);
      expect(find.text('??'), findsOneWidget);
      handle.dispose();
    });

    testWidgets('every class has a badge', (tester) async {
      await tester.pumpWidget(_app(Wrap(children: [for (final c in MoveClass.values) ClassBadge(c)])));
      expect(find.byType(ClassBadge), findsNWidgets(MoveClass.values.length));
      expect(tester.takeException(), isNull);
    });

    testWidgets('CountUp lands on the value', (tester) async {
      await tester.pumpWidget(_app(CountUp(value: 86.4, format: (v) => v.toStringAsFixed(1), style: HType.display)));
      await tester.pumpAndSettle();
      expect(find.text('86.4'), findsOneWidget);
    });

    testWidgets('a disabled button does not fire', (tester) async {
      var taps = 0;
      await tester.pumpWidget(
        _app(
          Column(
            children: [
              HButton('Next', onPressed: () => taps++),
              const HButton('Retry', onPressed: null),
            ],
          ),
        ),
      );
      await tester.tap(find.text('Next'));
      await tester.tap(find.text('Retry'), warnIfMissed: false);
      expect(taps, 1);
    });

    testWidgets('a switch row toggles from anywhere on the row', (tester) async {
      var value = false;
      await tester.pumpWidget(
        _app(
          StatefulBuilder(
            builder: (context, setState) => HGroup(
              children: [HSwitchRow(title: 'Coordinates', value: value, onChanged: (v) => setState(() => value = v))],
            ),
          ),
        ),
      );
      await tester.tap(find.text('Coordinates'));
      await tester.pump();
      expect(value, isTrue);
    });

    testWidgets('sheets open with a title and close', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: HButton(
                  'Open',
                  onPressed: () => showHSheet<void>(context, title: 'All moves', builder: (_) => const Text('Table')),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.text('All moves'), findsOneWidget);
      expect(find.text('Table'), findsOneWidget);
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
      expect(find.text('Table'), findsNothing);
    });
  });

  testWidgets("the pawn in the app's mark has no step at the neck", (tester) async {
    const size = 1000;
    final recorder = ui.PictureRecorder();
    paintMistookGlyph(Canvas(recorder), const Offset(size / 2, size / 2), size * 1.0, const Color(0xFFFFFFFF));
    final pixels = await tester.runAsync(() async {
      final image = await recorder.endRecording().toImage(size, size);
      return image.toByteData();
    });
    // How wide the pawn is on a row, counted out from its middle.
    int width(int y) {
      var half = 0;
      while (pixels!.getUint8((y * size + size ~/ 2 + half) * 4 + 3) > 127) {
        half++;
      }
      return half;
    }

    // From the middle of the head down to the base, only the neck is narrow,
    // and it is as wide as the body that starts there.
    final narrowest = [for (var y = 415; y < 610; y++) width(y)].reduce(math.min);
    expect(narrowest, greaterThanOrEqualTo(39));
  });

  group('appearance', () {
    tearDown(() => HColors.palette = HPalette.light);

    double contrast(Color a, Color b) {
      final x = a.computeLuminance(), y = b.computeLuminance();
      return (x > y ? x + 0.05 : y + 0.05) / (x > y ? y + 0.05 : x + 0.05);
    }

    test('the app is light unless the player asks for dark', () {
      expect(const AppSettings().appearance, Appearance.light);
      expect(AppSettings.fromJson(const {}).appearance, Appearance.light);
      expect(AppSettings.fromJson(const AppSettings(appearance: Appearance.dark).toJson()).appearance, Appearance.dark);
    });

    for (final (name, p) in [('light', HPalette.light), ('dark', HPalette.dark)]) {
      test('text reads on every surface ($name)', () {
        for (final (what, ink, ground) in [
          for (final ground in [p.bg, p.surface, p.raised]) ...[
            ('text', p.text, ground),
            ('secondary', p.textSecondary, ground),
            ('danger', p.danger, ground),
          ],
          ('tertiary', p.textTertiary, p.bg),
          ('tertiary', p.textTertiary, p.surface),
          ('accent', p.accent, p.surface),
          ('accent on its tint', p.accent, p.accentSoft),
          ('button', p.onPrimary, p.primary),
          ('panel', HColors.onFelt, p.felt),
          ('panel, soft', HColors.onFeltSoft, p.felt),
        ]) {
          expect(contrast(ink, ground), greaterThanOrEqualTo(4.5), reason: '$what on $ground');
        }
      });
    }

    test('the theme follows the palette', () {
      expect(buildTheme().brightness, Brightness.light);
      HColors.palette = HPalette.dark;
      expect(buildTheme().brightness, Brightness.dark);
      expect(HType.body.color, HPalette.dark.text);
    });
  });

  test('a line in words', () {
    String say(String fen, String uci) {
      final p = Chess.fromSetup(Setup.parseFen(fen));
      return moveInWords(p, parseUciMove(p, uci)!);
    }

    expect(say(kInitialFEN, 'g1f3'), 'White\'s knight goes to f3.');
    expect(say('4k3/8/8/4n3/8/8/4R3/4K3 w - - 0 1', 'e2e5'), 'White\'s rook takes the knight on e5, with check.');
    expect(say('4k3/8/8/8/8/8/8/4K2R w K - 0 1', 'e1g1'), 'White castles kingside.');
    expect(say('8/P6k/8/8/8/8/8/K7 w - - 0 1', 'a7a8q'), 'White\'s pawn goes to a8 and becomes a queen.');
    expect(say('4k3/8/8/3pP3/8/8/8/4K3 w - d6 0 1', 'e5d6'), 'White\'s pawn takes the pawn in passing.');
    expect(standingInWords(const Eval.cp(20)), 'The game stays level.');
    expect(standingInWords(const Eval.cp(-450)), 'Black is winning.');
    expect(standingInWords(const Eval.mate(-3)), 'Black mates by force.');
  });
}
