// Fingers on the board: they move in small steps, and the board often sits on
// a page that scrolls.
import 'package:dartchess/dartchess.dart';
import 'package:flutter/gestures.dart' show DeviceGestureSettings;
import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/ui/widgets/board/chess_board.dart';
import 'package:material_ui/material_ui.dart';

/// Moves a finger from [from] to [to] the way a phone reports it: a few
/// pixels at a time.
Future<void> slide(WidgetTester tester, Offset from, Offset to) async {
  final finger = await tester.startGesture(from);
  final steps = ((to - from).distance / 3).ceil();
  for (var i = 1; i <= steps; i++) {
    await finger.moveTo(Offset.lerp(from, to, i / steps)!);
    await tester.pump(const Duration(milliseconds: 8));
  }
  await finger.up();
  await tester.pump();
}

void main() {
  final moves = <NormalMove>[];
  final page = ScrollController();

  /// A board of 400 by 400 at the top of a page that is longer than the screen.
  Future<void> open(WidgetTester tester, {bool canMove = true}) async {
    moves.clear();
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          // What Android reports.
          data: MediaQuery.of(context).copyWith(gestureSettings: const DeviceGestureSettings(touchSlop: 8)),
          child: child!,
        ),
        home: ListView(
          controller: page,
          children: [
            ChessBoard(position: Chess.initial, onMove: canMove ? moves.add : null),
            const SizedBox(height: 2000),
          ],
        ),
      ),
    );
  }

  Offset at(Square s) => Offset(s.file.value * 50 + 25, (7 - s.rank.value) * 50 + 25);

  testWidgets('a piece follows the finger in every direction, and the page stays', (tester) async {
    await open(tester);
    await slide(tester, at(Square.e2), at(Square.e4));
    expect(moves, [const NormalMove(from: Square.e2, to: Square.e4)]);
    await slide(tester, at(Square.g1), at(Square.f3));
    expect(moves.last, const NormalMove(from: Square.g1, to: Square.f3));
    expect(page.offset, 0);
  });

  testWidgets('anywhere else the page scrolls', (tester) async {
    await open(tester);
    for (final (from, to) in [(Square.e4, Square.e6), (Square.e7, Square.e8)]) {
      page.jumpTo(0);
      await slide(tester, at(from), at(to));
      expect(page.offset, greaterThan(20), reason: 'from ${from.name}');
    }
    expect(moves, isEmpty);
  });

  testWidgets('a board that is only looked at scrolls with the page', (tester) async {
    await open(tester, canMove: false);
    await slide(tester, at(Square.e2), at(Square.e4));
    expect(page.offset, greaterThan(20));
  });

  testWidgets('a tap that slips a little still picks the piece', (tester) async {
    await open(tester);
    await slide(tester, at(Square.e2), at(Square.e2) + const Offset(9, -9));
    expect(moves, isEmpty);
    await tester.tapAt(at(Square.e4));
    expect(moves, [const NormalMove(from: Square.e2, to: Square.e4)]);
    expect(page.offset, 0);
  });
}
