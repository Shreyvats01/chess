import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../coach/coach_providers.dart';
import '../../coach/coach_service.dart';
import '../../coach/game_learner.dart';
import '../../design/design.dart';
import '../../session/review_session.dart';
import '../train/drill_screen.dart';

/// The end of a review: the game's mistakes become drills for the coach.
///
/// The player's own games are learned automatically; any other game (or
/// the other side of one) is learned when asked.
class LearnCard extends ConsumerStatefulWidget {
  const LearnCard({super.key, required this.session});

  final ReviewSession session;

  @override
  ConsumerState<LearnCard> createState() => _LearnCardState();
}

class _LearnCardState extends ConsumerState<LearnCard> {
  bool _busy = false;
  String? _error;

  Future<void> _learn() async {
    final s = widget.session;
    final review = s.review;
    if (review == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref
          .read(gameLearnerProvider)
          .learn(id: s.id, game: s.game, review: review, analysis: s.analysis, side: s.reviewSide);
    } catch (e) {
      debugPrint('Learning from ${s.id} failed: $e');
      if (mounted) setState(() => _error = coachErrorText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final id = widget.session.id;
    final learned = ref.watch(learnedGameProvider(id));
    if (learned.hasError) return const SizedBox.shrink();
    final done = learned.value;
    if (done == null) return const SizedBox(height: 88);
    if (!done) {
      return _Shell(
        title: 'Learn from this game',
        body: _error ?? 'Turn your mistakes into drills and update your skill map.',
        action: HButton('Learn', kind: HButtonKind.ghost, compact: true, loading: _busy, onPressed: _learn),
      );
    }
    final drills = ref.watch(gameDrillsProvider(id)).value;
    if (drills == null) return const SizedBox(height: 88);
    final habits = HabitLines(ref.watch(gameHabitsProvider(id)).value ?? const []);
    if (drills.isEmpty) {
      return _Shell(
        title: 'Nothing to drill',
        body: 'No mistakes clear enough to practise. The coach still counted this game.',
        below: habits,
      );
    }
    final n = drills.length;
    return _Shell(
      below: habits,
      title: n == 1 ? '1 moment to train' : '$n moments to train',
      body: 'They come back in your daily sessions until they stick.',
      action: HButton(
        'Drill now',
        kind: HButtonKind.ghost,
        compact: true,
        onPressed: () => openDrills(context, ref, ListDrills(drills, 'This game')),
      ),
    );
  }
}

class _Shell extends StatelessWidget {
  const _Shell({required this.title, required this.body, this.action, this.below});

  final String title;
  final String body;
  final Widget? action;
  final HabitLines? below;

  @override
  Widget build(BuildContext context) => HSurface(
    padding: const EdgeInsets.all(HSpace.x4),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Icon(HIcons.cap, size: 24, color: HColors.win),
            const SizedBox(width: HSpace.x3),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: HType.headline),
                  const SizedBox(height: 2),
                  Text(body, style: HType.caption.copyWith(color: HColors.textSecondary)),
                ],
              ),
            ),
            if (action != null) ...[const SizedBox(width: HSpace.x3), action!],
          ],
        ),
        ?below,
      ],
    ),
  );
}

/// What a game says about one of the player's habits, in a few words.
({IconData icon, Color color, String text}) habitLine(GameHabit h) {
  // Every label starts with "You".
  final does = h.label.replaceFirst('You ', '');
  final held = h.chances - h.misses;
  return switch (h.became) {
    HabitStatus.new_ => (icon: HIcons.repeat, color: HColors.warning, text: 'A new habit: you $does.'),
    HabitStatus.returned => (icon: HIcons.repeat, color: HColors.danger, text: 'An old habit is back: you $does.'),
    HabitStatus.fixed => (icon: HIcons.checkCircleFill, color: HColors.win, text: 'Fixed: you no longer $does.'),
    _ when h.misses == 0 => (
      icon: HIcons.checkCircle,
      color: HColors.win,
      text: 'Habit held off: you took ${h.chances == 1 ? 'your chance' : 'all ${h.chances} chances'} for ${h.noun}.',
    ),
    _ when h.kind == HabitKind.allowed || h.chances == 1 => (
      icon: HIcons.repeat,
      color: HColors.danger,
      text: 'It happened again: you $does.',
    ),
    _ => (
      icon: HIcons.repeat,
      color: HColors.danger,
      text: 'An old habit: you $does. You took $held of ${h.chances} chances.',
    ),
  };
}

/// The habits a game touched: those it changed or that slipped, then those
/// that held.
class HabitLines extends StatelessWidget {
  const HabitLines(this.habits, {super.key});
  final List<GameHabit> habits;

  static const _max = 4;

  @override
  Widget build(BuildContext context) {
    // Every game is one in which something could have been allowed. That it
    // was not is news only when it changed something.
    final told = habits.where((h) => h.kind == HabitKind.missed || h.misses > 0 || _news(h)).take(_max).toList();
    if (told.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: HSpace.x3),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Divider(height: 1),
          for (final line in told.map(habitLine))
            Padding(
              padding: const EdgeInsets.only(top: HSpace.x3),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(line.icon, size: 18, color: line.color),
                  const SizedBox(width: HSpace.x3),
                  Expanded(child: Text(line.text, style: HType.callout)),
                ],
              ),
            ),
        ],
      ),
    );
  }

  static bool _news(GameHabit h) =>
      h.became == HabitStatus.new_ || h.became == HabitStatus.returned || h.became == HabitStatus.fixed;
}
