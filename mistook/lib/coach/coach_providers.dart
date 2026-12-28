import 'package:dartchess/dartchess.dart' show Side;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'coach_service.dart';
import 'opening_advice.dart';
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

/// Positions from your games to play on from.
final checkRecordProvider = FutureProvider<CheckRecord>((ref) => ref.watch(coachProvider).checkRecord());
final playoutsProvider = FutureProvider<List<PlayoutView>>((ref) => ref.watch(coachProvider).playouts());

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
final gameDrillsProvider = FutureProvider.family<List<Drill>, String>(
  (ref, id) => ref.watch(coachProvider).gameDrills(id),
);

/// The player's repeated mistakes.
final habitsProvider = FutureProvider<Habits>((ref) => ref.watch(coachProvider).habits());

/// What one learned game did to them (by review id).
final gameHabitsProvider = FutureProvider.family<List<GameHabit>, String>(
  (ref, id) => ref.watch(coachProvider).gameHabits(id),
);

/// The player's earlier mistakes that look most like one in a learned game.
final lookalikesProvider = FutureProvider.family<List<Lookalike>, ({String game, int ply})>(
  (ref, at) => ref.watch(coachProvider).lookalikes(at.game, at.ply),
);

/// Whether habits are trained in the daily session and by review.
final habitsEnabledProvider = FutureProvider<bool>((ref) => ref.watch(coachProvider).habitsEnabled());

/// The daily XP goal and the usual session length.
final coachPrefsProvider = FutureProvider<({int goalXp, int budgetMin})>((ref) async {
  final coach = ref.watch(coachProvider);
  return (goalXp: await coach.goalXp(), budgetMin: await coach.budgetMin());
});

/// Whether quests, badges and streaks are shown (Settings › Coach).
final badgesShownProvider = FutureProvider<bool>((ref) => ref.watch(coachProvider).badgesShown());

/// Today's quests and the month's badge.
final questsProvider = FutureProvider<Quests>((ref) => ref.watch(coachProvider).quests());

final badgesProvider = FutureProvider<List<BadgeView>>((ref) => ref.watch(coachProvider).badges());

/// What was earned and has not been seen yet.
final momentsProvider = FutureProvider<Moments>((ref) => ref.watch(coachProvider).moments());

/// Everything else on the badges screen: months, records, finds and the
/// sealed moves.
final trophiesProvider =
    FutureProvider<({List<MonthView> months, List<Record> records, List<Find> finds, Album album})>((ref) async {
      final coach = ref.watch(coachProvider);
      return (
        months: await coach.earnedMonths(),
        records: await coach.records(),
        finds: await coach.finds(),
        album: await coach.album(),
      );
    });

/// The plan that runs or is paused, or a finished one that has news.
final planProvider = FutureProvider<PlanView?>((ref) => ref.watch(coachProvider).plan());

/// Plans that came to their end, the latest first.
final pastPlansProvider = FutureProvider<List<PastPlan>>((ref) => ref.watch(coachProvider).finishedPlans());

/// Best Puzzle Rush score, kept with the coach.
final rushBestProvider = FutureProvider<int>((ref) async {
  final v = await ref.watch(coachProvider).profile('rush_best');
  return int.tryParse(v ?? '') ?? 0;
});

/// Everything the coach shows changed (after training, a game or a setting).
void refreshCoach(WidgetRef ref) => _coachViews.forEach(ref.invalidate);

void refreshCoachFrom(Ref ref) => _coachViews.forEach(ref.invalidate);

final _coachViews = [
  todayProvider,
  planProvider,
  pastPlansProvider,
  endgamesProvider,
  playoutsProvider,
  repertoireProvider,
  openingRecordsProvider,
  progressProvider,
  habitsProvider,
  pathProvider,
  questsProvider,
  momentsProvider,
  badgesProvider,
  trophiesProvider,
];
