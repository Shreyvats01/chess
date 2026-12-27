import 'dart:convert';
import 'dart:io';

import 'package:dartchess/dartchess.dart' show Side;
import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/session/review_session.dart';
import 'package:hindsight/session/review_track.dart';
import 'package:review_core/review_core.dart';

const _fixtures = 'packages/review_core/test/fixtures';

void main() {
  final config = ReviewConfig.parse(File('assets/config/review_config.json').readAsStringSync());
  final game = importPgn(File('$_fixtures/beginner_500.pgn').readAsStringSync());
  final analysis = GameAnalysis.fromJson(
    (jsonDecode(File('$_fixtures/beginner_500.analysis.json').readAsStringSync()) as Map).cast(),
  );
  final review = ReviewJob(config, MemoryOpeningBook(), game, analysis, const ReviewSettings()).run();
  final keys = review.keyMoments.where((k) => k >= 1).toList();

  test('a review ends with its last key moment and the last mistake tried again', () {
    final t = ReviewTrack();
    final own = t.left(review, Side.white);
    expect(own, isNotEmpty);
    expect(own.every((k) => review.moves[k - 1].side == Side.white), isTrue);
    for (final k in keys) {
      expect(t.seenAll(review), isFalse);
      t.see(k);
    }
    expect((t.seenAll(review), t.complete(review, Side.white)), (true, false));
    own.forEach(t.tried);
    expect(t.complete(review, Side.white), isTrue);
    expect(t.complete(review, Side.black), t.left(review, Side.black).isEmpty);
  });

  test('jumping to the end skips it', () {
    final t = ReviewTrack()..see(review.moves.length);
    expect(t.complete(review, Side.white), isFalse);
  });

  test('a review opened again goes on where it was', () {
    ReviewTrack.of('a').see(keys.first);
    expect(identical(ReviewTrack.of('a'), ReviewTrack.of('a')), isTrue);
    expect(identical(ReviewTrack.of('a'), ReviewTrack.of('b')), isFalse);
  });
}
