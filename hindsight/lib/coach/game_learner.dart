import 'dart:async';

import 'package:dartchess/dartchess.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:review_core/review_core.dart';

import '../data/online_games.dart';
import '../ml/moment_reader.dart';
import '../play/assists.dart';
import '../providers.dart';
import '../settings/settings_controller.dart';
import 'coach_providers.dart';
import 'coach_service.dart';
import 'game_digest.dart';

/// The usernames the player fetched games for (their own accounts).
Iterable<String> savedUsernames(Ref ref) {
  final prefs = ref.read(sharedPreferencesProvider);
  return [
    for (final site in GameSite.values) ?prefs.getString('fetch.user.${site.name}'),
  ];
}

/// The side whose moves the coach learned from in a game (by review id), or
/// null when it has not.
final learnedSideProvider = FutureProvider.family<Side?, String>((ref, id) async {
  final side = await ref.watch(coachProvider).profile('learned.$id');
  return side == null ? null : Side.values.asNameMap()[side] ?? Side.white;
});

/// Whether the coach has learned from a game (by review id).
final learnedGameProvider = FutureProvider.family<bool, String>(
  (ref, id) async => await ref.watch(learnedSideProvider(id).future) != null,
);

final gameLearnerProvider = Provider<GameLearner>(GameLearner.new);

/// Feeds reviewed games to the coach: the player's own games automatically,
/// others when they ask.
class GameLearner {
  GameLearner(this._ref);
  final Ref _ref;

  /// Learns from a complete review of [game] for [side].
  Future<IngestReport> learn({
    required String id,
    required ImportedGame game,
    required GameReview review,
    required GameAnalysis analysis,
    required Side side,
  }) async {
    final coach = _ref.read(coachProvider);
    final prefs = _ref.read(sharedPreferencesProvider);
    final digest = digestGame(
      id: id,
      game: game,
      review: review,
      analysis: analysis,
      side: side,
      config: _ref.read(reviewConfigProvider),
      assists: GameAssists.load(prefs, id),
    );
    final report = await coach.learn(digest);
    await coach.setProfile('learned.$id', side.name);
    await GameAssists.clear(prefs, id);
    _ref.invalidate(learnedSideProvider(id));
    _ref.invalidate(learnedGameProvider(id));
    _ref.invalidate(gameDrillsProvider(id));
    // An older game can change what every later one did.
    _ref.invalidate(gameHabitsProvider);
    refreshCoachFrom(_ref);
    unawaited(_ref.read(momentReaderProvider).run());
    return report;
  }

  /// Learns from [game] when it is one of the player's own.
  Future<void> learnIfOwn({
    required String id,
    required ImportedGame game,
    required GameReview review,
    required GameAnalysis analysis,
    required Side side,
  }) async {
    if (!isOwnGame(game, side, savedUsernames(_ref))) return;
    await learn(id: id, game: game, review: review, analysis: analysis, side: side);
  }
}
