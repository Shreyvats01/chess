import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../coach/coach_providers.dart';
import '../../coach/coach_service.dart';
import '../../design/design.dart';
import 'emblem.dart';
import 'training.dart';

/// Today's three quests and the month they count for.
class QuestsCard extends ConsumerWidget {
  const QuestsCard({super.key});

  Future<void> _swap(BuildContext context, WidgetRef ref, Quest q) async {
    void say(String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
    try {
      final after = await ref.read(coachProvider).swapQuest(q.slot);
      if (!context.mounted) return;
      if (after.canSwap) say('Nothing else fits today.');
      ref.invalidate(questsProvider);
    } catch (e) {
      if (context.mounted) say(coachErrorText(e));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final q = ref.watch(questsProvider).value;
    // Kept in place while it loads, so the page does not jump.
    if (q == null) return ref.watch(questsProvider).hasError ? const SizedBox.shrink() : const SizedBox(height: 280);
    return QuestsView(quests: q, onStart: (x) => startQuest(context, ref, x), onSwap: (x) => _swap(context, ref, x));
  }
}

class QuestsView extends StatelessWidget {
  const QuestsView({super.key, required this.quests, required this.onStart, required this.onSwap});
  final Quests quests;
  final void Function(Quest) onStart, onSwap;

  @override
  Widget build(BuildContext context) => HGroup(
    label: 'Quests',
    children: [
      for (final q in quests.quests)
        _QuestRow(
          q,
          onTap: q.done ? null : () => onStart(q),
          onSwap: quests.canSwap && q.slot > 0 && !q.done ? () => onSwap(q) : null,
        ),
      _MonthRow(quests.month),
    ],
  );
}

class _QuestRow extends StatelessWidget {
  const _QuestRow(this.quest, {required this.onTap, required this.onSwap});
  final Quest quest;
  final VoidCallback? onTap, onSwap;

  @override
  Widget build(BuildContext context) {
    final q = quest;
    final counted = q.target > 1 && !q.done;
    return Row(
      children: [
        Expanded(
          child: Semantics(
            button: onTap != null,
            label: [
              q.title,
              if (q.detail.isNotEmpty) q.detail,
              if (q.done) 'done' else if (counted) '${q.progress} of ${q.target}',
            ].join(', '),
            excludeSemantics: true,
            onTap: onTap,
            child: HRow(
              leading: Icon(
                q.done ? HIcons.checkCircleFill : _icon(q.kind),
                size: 22,
                color: q.done ? HColors.win : HColors.textSecondary,
              ),
              title: q.title,
              subtitle: q.detail.isEmpty ? null : q.detail,
              trailing: counted ? Text('${q.progress}/${q.target}', style: HType.caption) : null,
              chevron: false,
              onTap: onTap,
            ),
          ),
        ),
        if (onSwap case final swap?)
          HIconButton(
            HIcons.rerun,
            tooltip: 'Swap for another',
            size: 18,
            color: HColors.textTertiary,
            onPressed: swap,
          ),
      ],
    );
  }

  static IconData _icon(QuestKind k) => switch (k) {
    QuestKind.session => HIcons.sun,
    QuestKind.skill => HIcons.target,
    QuestKind.mistakes => HIcons.flag,
    QuestKind.review => HIcons.review,
    QuestKind.endgame => HIcons.crown,
    QuestKind.playout => HIcons.play,
    QuestKind.opening => HIcons.book,
    QuestKind.lesson => HIcons.cap,
    QuestKind.game => HIcons.sword,
  };
}

/// How far the month's badge is.
class _MonthRow extends StatelessWidget {
  const _MonthRow(this.month);
  final MonthView month;

  @override
  Widget build(BuildContext context) {
    final m = month;
    final name = monthNames[m.month - 1];
    final next = monthNames[m.month % 12];
    final line = switch (m) {
      MonthView(earned: true) => 'The badge is yours',
      MonthView(open: false) => 'The next badge starts on 1 $next',
      _ => '${m.points} of ${m.target} quests to its badge',
    };
    return MergeSemantics(
      child: Padding(
        padding: const EdgeInsets.all(HSpace.x4),
        child: Row(
          children: [
            ExcludeSemantics(child: MonthEmblem(m, size: 44)),
            const SizedBox(width: HSpace.x3),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(name, style: HType.body),
                  const SizedBox(height: 2),
                  Text(line, style: HType.caption),
                  if (!m.earned && m.open) ...[
                    const SizedBox(height: HSpace.x2),
                    ExcludeSemantics(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(3),
                        child: LinearProgressIndicator(
                          value: m.target == 0 ? 0 : (m.points / m.target).clamp(0.0, 1.0),
                          minHeight: 4,
                          color: HColors.brass,
                          backgroundColor: HColors.overlay,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
