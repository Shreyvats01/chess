import 'package:dartchess/dartchess.dart' show Side;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'coach_service.dart';
import 'repertoire.dart';

/// The coach, opened at startup (see main.dart).
final coachProvider = Provider<CoachService>((ref) => throw UnimplementedError('overridden in main'));

final todayProvider = FutureProvider<Today>((ref) => ref.watch(coachProvider).today());
final progressProvider = FutureProvider<Progress>((ref) => ref.watch(coachProvider).progress());
final pathProvider = FutureProvider<List<PathUnit>>((ref) => ref.watch(coachProvider).path());
final themesProvider = FutureProvider<List<ThemeChoice>>((ref) => ref.watch(coachProvider).themes());
final packsProvider = FutureProvider<List<PackInfo>>((ref) => ref.watch(coachProvider).packs());

/// The endgame drills with your stars and what is due again.
final endgamesProvider = FutureProvider<List<EndgameView>>((ref) => ref.watch(coachProvider).endgames());

/// Your openings as White or as Black, from your games.
final repertoireProvider = FutureProvider.family<Repertoire, Side>((ref, side) async {
  return Repertoire(side, await ref.watch(coachProvider).openingTree(side));
});

/// Costly opening moves as White and as Black.
final openingLeakCountProvider = FutureProvider<int>((ref) async {
  final white = await ref.watch(repertoireProvider(Side.white).future);
  final black = await ref.watch(repertoireProvider(Side.black).future);
  return white.leaks.length + black.leaks.length;
});

/// Drills made from one game's mistakes (by review id).
final gameDrillsProvider = FutureProvider.family<List<Drill>, String>((ref, id) => ref.watch(coachProvider).gameDrills(id));

/// The daily XP goal and the usual session length.
final coachPrefsProvider = FutureProvider<({int goalXp, int budgetMin})>((ref) async {
  final coach = ref.watch(coachProvider);
  return (goalXp: await coach.goalXp(), budgetMin: await coach.budgetMin());
});

/// Best Puzzle Rush score, kept with the coach.
final rushBestProvider = FutureProvider<int>((ref) async {
  final v = await ref.watch(coachProvider).profile('rush_best');
  return int.tryParse(v ?? '') ?? 0;
});

/// Everything the coach shows changed (after training, a game or a setting).
void refreshCoach(WidgetRef ref) {
  ref.invalidate(todayProvider);
  ref.invalidate(endgamesProvider);
  ref.invalidate(repertoireProvider);
  ref.invalidate(progressProvider);
  ref.invalidate(pathProvider);
}

void refreshCoachFrom(Ref ref) {
  ref.invalidate(todayProvider);
  ref.invalidate(endgamesProvider);
  ref.invalidate(repertoireProvider);
  ref.invalidate(progressProvider);
  ref.invalidate(pathProvider);
}
