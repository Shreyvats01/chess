import 'package:dartchess/dartchess.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/design/design.dart';
import 'package:hindsight/design/theme.dart';
import 'package:hindsight/ui/format.dart';
import 'package:material_ui/material_ui.dart';
import 'package:review_core/review_core.dart';

Widget _app(Widget child) => MaterialApp(home: Scaffold(body: Center(child: child)));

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
      await tester.pumpWidget(_app(Column(children: [
        HButton('Next', onPressed: () => taps++),
        const HButton('Retry', onPressed: null),
      ])));
      await tester.tap(find.text('Next'));
      await tester.tap(find.text('Retry'), warnIfMissed: false);
      expect(taps, 1);
    });

    testWidgets('a switch row toggles from anywhere on the row', (tester) async {
      var value = false;
      await tester.pumpWidget(_app(StatefulBuilder(
        builder: (context, setState) => HGroup(children: [
          HSwitchRow(title: 'Coordinates', value: value, onChanged: (v) => setState(() => value = v)),
        ]),
      )));
      await tester.tap(find.text('Coordinates'));
      await tester.pump();
      expect(value, isTrue);
    });

    testWidgets('sheets open with a title and close', (tester) async {
      await tester.pumpWidget(MaterialApp(
        theme: buildTheme(),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: HButton('Open', onPressed: () => showHSheet<void>(context, title: 'All moves', builder: (_) => const Text('Table'))),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.text('All moves'), findsOneWidget);
      expect(find.text('Table'), findsOneWidget);
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
      expect(find.text('Table'), findsNothing);
    });
  });
}
