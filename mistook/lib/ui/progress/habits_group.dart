import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../coach/coach_providers.dart';
import '../../coach/coach_service.dart';
import '../../design/design.dart';
import 'habit_screen.dart';

/// What a habit's status is called, and its colour.
extension HabitStatusText on Habit {
  (String, Color) get chip => dormant
      ? ('Not seen lately', HColors.textTertiary)
      : switch (status) {
          HabitStatus.new_ => ('New', HColors.textSecondary),
          HabitStatus.active => ('Active', HColors.warning),
          HabitStatus.improving => ('Improving', HColors.win),
          HabitStatus.fixed => ('Fixed', HColors.win),
          HabitStatus.returned => ('Came back', HColors.danger),
        };

  /// Nothing to work on now.
  bool get settled => dormant || status == HabitStatus.fixed;

  /// "You missed 4 of your last 6 chances. 5 more taken in a row and it is
  /// fixed."
  String get progressLine {
    final n = needed;
    // Further off than this, a number only discourages.
    if (settled || n == null || n > 10) return summary;
    final more = switch (kind) {
      HabitKind.missed => n == 1 ? 'Take the next one and it is fixed.' : 'Take the next $n and it is fixed.',
      HabitKind.allowed =>
        n == 1 ? 'One more game without it and it is fixed.' : '$n more games without it and it is fixed.',
    };
    return '$summary $more';
  }
}

/// Progress › Your habits, from the coach.
class HabitsSection extends ConsumerWidget {
  const HabitsSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final habits = ref.watch(habitsProvider);
    // Kept in place while it loads, so the page does not jump.
    if (habits.isLoading && !habits.hasValue) return const SizedBox(height: 96);
    final h = habits.value;
    if (h == null || h.games == 0) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: HSpace.x8),
      child: HabitsGroup(
        habits: h,
        onOpen: (key) => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => HabitScreen(habitKey: key))),
      ),
    );
  }
}

/// The mistakes the player repeats: whether they cost less than before, and
/// where each one stands.
class HabitsGroup extends StatefulWidget {
  const HabitsGroup({super.key, required this.habits, required this.onOpen});
  final Habits habits;
  final void Function(String key) onOpen;

  /// Rows shown before "Show all".
  static const shown = 4;

  @override
  State<HabitsGroup> createState() => _HabitsGroupState();
}

class _HabitsGroupState extends State<HabitsGroup> {
  bool _all = false;

  @override
  Widget build(BuildContext context) {
    final h = widget.habits;
    final list = h.habits;
    final rows = _all ? list : list.take(HabitsGroup.shown);
    return HGroup(
      label: 'Your habits',
      footer: list.isEmpty ? null : 'Mistakes you have repeated, the most costly first. Only your games decide when one is fixed, not your puzzles.',
      children: [
        if (h.lostNow case final now?)
          if (h.lostBefore case final before?) _Headline(now: now, before: before, window: h.window),
        if (list.isEmpty)
          HRow(
            title: 'No repeated mistakes yet',
            subtitle:
                'One shows here once it has happened 3 times, in more than one game. '
                '${h.games} ${h.games == 1 ? 'game' : 'games'} looked at so far.',
          ),
        for (final x in rows)
          HRow(title: x.label, subtitle: x.progressLine, trailing: HabitChip(x), onTap: () => widget.onOpen(x.key)),
        if (!_all && list.length > HabitsGroup.shown)
          HRow(title: 'Show all ${list.length}', chevron: false, onTap: () => setState(() => _all = true)),
      ],
    );
  }
}

/// Points lost per game lately, against the games before.
class _Headline extends StatelessWidget {
  const _Headline({required this.now, required this.before, required this.window});
  final double now, before;
  final int window;

  @override
  Widget build(BuildContext context) {
    final change = before <= 0 ? 0.0 : (now - before) / before;
    // A few percent either way is only the luck of the games.
    final (icon, color, word) = change <= -0.1
        ? (HIcons.trendDown, HColors.win, 'down ${(-change * 100).round()}%')
        : change >= 0.1
        ? (HIcons.trendUp, HColors.danger, 'up ${(change * 100).round()}%')
        : (null, HColors.textSecondary, 'about the same');
    return Padding(
      padding: const EdgeInsets.all(HSpace.x4),
      child: MergeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Text(now.toStringAsFixed(2), style: HType.title1),
                const SizedBox(width: HSpace.x3),
                if (icon != null) ...[Icon(icon, size: 16, color: color), const SizedBox(width: 4)],
                Expanded(
                  child: Text(word, style: HType.callout.copyWith(color: color)),
                ),
              ],
            ),
            const SizedBox(height: 2),
            Text(
              'Points a game lost to mistakes, over your last $window games. '
              'It was ${before.toStringAsFixed(2)} over the $window before.',
              style: HType.caption,
            ),
          ],
        ),
      ),
    );
  }
}

/// Where a habit stands, in a word.
class HabitChip extends StatelessWidget {
  const HabitChip(this.habit, {super.key});
  final Habit habit;

  @override
  Widget build(BuildContext context) {
    final (text, color) = habit.chip;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: HColors.raised,
        borderRadius: BorderRadius.circular(HRadius.chip),
        border: Border.all(color: HColors.hairline),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!habit.dormant && habit.status == HabitStatus.fixed) ...[
            Icon(HIcons.checkCircleFill, size: 12, color: color),
            const SizedBox(width: 4),
          ],
          Text(text, style: HType.caption.copyWith(color: color)),
        ],
      ),
    );
  }
}
