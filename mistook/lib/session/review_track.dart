import 'package:dartchess/dartchess.dart' show Side;
import 'package:review_core/review_core.dart';

/// How far the player has gone through a review. It is complete once every
/// key moment was looked at and each of their own mistakes among them tried
/// again, whether or not they found the move.
class ReviewTrack {
  ReviewTrack();

  /// The track of a game, which goes on when its review is opened again.
  factory ReviewTrack.of(String id) => _tracks.putIfAbsent(id, ReviewTrack.new);
  static final _tracks = <String, ReviewTrack>{};

  final _seen = <int>{};
  final _tried = <int>{};

  void see(int ply) => _seen.add(ply);
  void tried(int ply) => _tried.add(ply);

  static Iterable<int> _keys(GameReview review) => review.keyMoments.where((k) => k >= 1);

  /// Every key moment was looked at; without any, the end of the game.
  bool seenAll(GameReview review) {
    final keys = _keys(review);
    return keys.isEmpty ? _seen.contains(review.moves.length) : _seen.containsAll(keys);
  }

  /// The player's mistakes still to try again, in order.
  List<int> left(GameReview review, Side side) => [
    for (final k in _keys(review))
      if (review.moves[k - 1] case final m when m.side == side && m.moveClass.canRetry && !_tried.contains(k)) k,
  ];

  bool complete(GameReview review, Side side) => seenAll(review) && left(review, side).isEmpty;
}
