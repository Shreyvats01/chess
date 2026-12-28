import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../coach/coach_providers.dart';
import '../../coach/coach_service.dart';
import '../../providers.dart';
import '../progress/habit_screen.dart';
import '../progress/habits_group.dart';
import '../plan/plan_screen.dart';
import '../review/open_saved.dart';
import '../shell/shell.dart';
import '../train/drill_screen.dart';
import '../train/endgame_screen.dart';
import '../train/playouts_screen.dart';
import '../train/train_screen.dart';

/// Goes back to the shell and shows one of its tabs.
void showTab(BuildContext context, WidgetRef ref, int tab) {
  ref.read(shellTabProvider.notifier).show(tab);
  Navigator.of(context).popUntil((r) => r.isFirst);
}

void _say(BuildContext context, String text) =>
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

/// Today's session: the one under way, or a new one of the usual length.
Future<void> _session(BuildContext context, WidgetRef ref) async {
  final today = await ref.read(todayProvider.future);
  final open = today.session;
  final id = open != null && !open.done
      ? open.id
      : (await ref.read(coachProvider).startSession(budgetMin: today.budgetMin)).id;
  if (context.mounted) await openDrills(context, ref, SessionDrills(id.toInt(), 'Today'));
}

/// The player's own mistakes, or their opening moves, that are due.
Future<void> _due(BuildContext context, WidgetRef ref, {bool openings = false}) async {
  final drills = await ref.read(coachProvider).dueDrills(openings: openings);
  if (!context.mounted) return;
  if (drills.isEmpty) {
    _say(context, 'None is due right now. They come back when it is time.');
    return;
  }
  await openDrills(context, ref, ListDrills(drills, openings ? 'Your openings' : 'Your mistakes'));
}

Future<void> _guarded(BuildContext context, Future<void> Function() start) async {
  try {
    await start();
  } catch (e) {
    if (context.mounted) _say(context, coachErrorText(e));
  }
}

/// Starts what a quest asks for.
Future<void> startQuest(BuildContext context, WidgetRef ref, Quest q) => _guarded(context, () async {
  switch (q.kind) {
    case QuestKind.session:
      await _session(context, ref);
    case QuestKind.skill:
      await openDrills(context, ref, TrainDrills(TrainKind.skill, q.title.split(':').first, key: q.key));
    case QuestKind.mistakes:
      await _due(context, ref);
    case QuestKind.opening:
      await _due(context, ref, openings: true);
    case QuestKind.review:
      if (await ref.read(reviewStoreProvider).load(q.key) == null) {
        // Its review was cleared: the quest could never be done.
        final after = await ref.read(coachProvider).swapQuest(q.slot);
        ref.invalidate(questsProvider);
        if (context.mounted && after.quests.every((x) => x.key != q.key)) {
          _say(context, 'The saved review of that game was cleared, so here is another quest.');
          return;
        }
      }
      if (!context.mounted) return;
      await openSavedReview(context, ref, q.key);
      refreshCoach(ref);
    case QuestKind.endgame:
      final all = await ref.read(endgamesProvider.future);
      if (context.mounted) await openEndgame(context, ref, all.firstWhere((e) => e.id == q.key));
    case QuestKind.playout:
      final next = (await ref.read(playoutsProvider.future)).where((p) => p.due || p.attempts == 0).firstOrNull;
      if (!context.mounted) return;
      if (next == null) {
        _say(context, 'No position waits right now. Your games bring new ones.');
      } else {
        await openPlayout(context, ref, next);
      }
    case QuestKind.lesson:
      final path = await ref.read(pathProvider.future);
      if (context.mounted) await startLesson(context, ref, path.firstWhere((u) => u.unit.skill == q.key));
    case QuestKind.game:
      showTab(context, ref, Tabs.play);
  }
});

/// Starts what a week of the plan asks for. What the daily session brings
/// anyway, the session starts.
Future<void> startTask(BuildContext context, WidgetRef ref, TaskView t) => _guarded(context, () async {
  switch (t.kind) {
    case TaskKind.lesson:
      final path = await ref.read(pathProvider.future);
      if (context.mounted) await startLesson(context, ref, path.firstWhere((u) => u.unit.skill == t.key));
    case TaskKind.endgames:
      await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const EndgamesScreen()));
      refreshCoach(ref);
    case TaskKind.playouts:
      await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const PlayoutsScreen()));
      refreshCoach(ref);
    case TaskKind.games || TaskKind.alone:
      showTab(context, ref, Tabs.play);
    case TaskKind.reviews:
      showTab(context, ref, Tabs.review);
    case TaskKind.goal || TaskKind.mixed || TaskKind.check:
      await _session(context, ref);
  }
});

/// What the button on a badge's page says.
String trainingFor(String badge) => switch (badge) {
  'clean_game' || 'closer' || 'escape_artist' || 'ladder' => 'Play a game',
  'habit_breaker' => 'Work on a habit',
  'sharp_eye' => 'Solve puzzles',
  'second_look' => 'Solve your mistakes',
  'long_memory' => 'Review what is due',
  'reviewer' => 'Review a game',
  'endgame_technique' => 'Play an endgame',
  'scholar' => 'Go to the lessons',
  'plan_keeper' => 'Open your plan',
  _ => 'Start today\'s session',
};

/// Starts what earns a badge.
Future<void> trainForBadge(BuildContext context, WidgetRef ref, String badge) => _guarded(context, () async {
  switch (badge) {
    case 'clean_game' || 'closer' || 'escape_artist' || 'ladder':
      showTab(context, ref, Tabs.play);
    case 'habit_breaker':
      final habits = await ref.read(habitsProvider.future);
      final open = habits.habits.where((h) => !h.settled).firstOrNull;
      if (!context.mounted) return;
      if (open == null) {
        _say(context, 'No open habit right now. Your games show them.');
      } else {
        await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => HabitScreen(habitKey: open.key)));
      }
    case 'sharp_eye':
      await openDrills(context, ref, const TrainDrills(TrainKind.adaptive, 'Puzzles'));
    case 'second_look':
      await _due(context, ref);
    case 'long_memory':
      await openDrills(context, ref, const TrainDrills(TrainKind.review, 'Review'));
    case 'reviewer':
      showTab(context, ref, Tabs.review);
    case 'endgame_technique':
      await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const EndgamesScreen()));
    case 'scholar':
      showTab(context, ref, Tabs.train);
    case 'plan_keeper':
      await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const PlanScreen()));
    default:
      await _session(context, ref);
  }
});
