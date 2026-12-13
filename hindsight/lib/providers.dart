import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:review_core/review_core.dart';

import 'data/book_repository.dart';
import 'data/online_games.dart';
import 'data/review_store.dart';
import 'engine/engine_host.dart';

/// Services created at startup (see main.dart) and injected here.
final reviewConfigProvider = Provider<ReviewConfig>((ref) => throw UnimplementedError('overridden in main'));
final bookRepositoryProvider = Provider<BookRepository>((ref) => throw UnimplementedError('overridden in main'));
final reviewStoreProvider = Provider<ReviewStore>((ref) => throw UnimplementedError('overridden in main'));
final engineHostProvider = Provider<EngineHost>((ref) => throw UnimplementedError('overridden in main'));

final onlineGamesClientProvider = Provider<OnlineGamesClient>((ref) {
  final client = OnlineGamesClient();
  ref.onDispose(client.close);
  return client;
});

/// The recent-reviews list on Home; invalidate after saving or deleting.
final recentReviewsProvider = FutureProvider<List<StoredReview>>((ref) => ref.watch(reviewStoreProvider).recent());
