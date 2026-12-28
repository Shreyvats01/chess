import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Who is using the engine for something the user is waiting on, such as
/// a game in progress. Background work (the batch analyser) waits while
/// any lease is held, so the engine's queue stays free for it.
final engineLeasesProvider = NotifierProvider<EngineLeases, Set<String>>(EngineLeases.new);

class EngineLeases extends Notifier<Set<String>> {
  @override
  Set<String> build() => const {};

  void acquire(String holder) {
    if (!state.contains(holder)) state = {...state, holder};
  }

  void release(String holder) {
    if (state.contains(holder)) state = {...state}..remove(holder);
  }
}
