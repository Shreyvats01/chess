import 'dart:math' as math;

import 'package:review_core/review_core.dart';
import 'package:test/test.dart';

import 'helpers.dart';

void main() {
  final c = loadConfig().accuracy;

  test('move accuracy formula', () {
    expect(moveAccuracy(50, 50, c), 100);
    expect(moveAccuracy(50, 60, c), 100);
    expect(moveAccuracy(60, 50, c), closeTo(103.1668 * math.exp(-0.04354 * 10) - 3.1669, 1e-9));
    expect(moveAccuracy(100, 0, c), 0);
    expect(moveAccuracy(55, 50, c), closeTo(79.8, 0.5));
  });

  test('game accuracy: perfect play is 100, errors pull it down', () {
    final win = <double>[50, 50, 50, 50, 50];
    final perfect = [for (var i = 0; i < 4; i++) AccuracyMove(white: i.isEven, accuracy: 100)];
    final (w, b) = gameAccuracy(win, perfect, c);
    expect(w, closeTo(100, 1e-9));
    expect(b, closeTo(100, 1e-9));

    final mixed = [
      const AccuracyMove(white: true, accuracy: 100),
      const AccuracyMove(white: false, accuracy: 40),
      const AccuracyMove(white: true, accuracy: 90),
      const AccuracyMove(white: false, accuracy: 100),
    ];
    final (w2, b2) = gameAccuracy([50, 52, 70, 68, 68], mixed, c);
    expect(w2!, inInclusiveRange(90, 100));
    // Harmonic mean punishes the bad move: below the plain mean of 70.
    expect(b2!, lessThan(70));
  });

  test('forced moves are skipped', () {
    final moves = [
      const AccuracyMove(white: true, accuracy: 100),
      const AccuracyMove(white: false, accuracy: 0, skip: true),
    ];
    final (_, b) = gameAccuracy([50, 50, 50], moves, c);
    expect(b, isNull);
  });

  test('window weights are clamped', () {
    final weights = accuracyWeights([for (var i = 0; i < 41; i++) i.isEven ? 0.0 : 100.0], c);
    expect(weights.length, 40);
    expect(weights.every((w) => w >= c.minWeight && w <= c.maxWeight), isTrue);
    expect(weights.first, c.maxWeight);
  });
}
