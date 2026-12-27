import 'package:material_ui/material_ui.dart';

import '../../coach/coach_service.dart';
import '../../design/design.dart';
import 'plan_text.dart';

/// One thing a week asks for, and how much of it is done.
class TaskRow extends StatelessWidget {
  const TaskRow(this.task, {super.key, this.begun = true, this.onTap});
  final TaskView task;

  /// The week has begun: how far it is, is said.
  final bool begun;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final t = task;
    final counted = begun && !t.done && t.target > 1;
    return Semantics(
      button: onTap != null,
      label: [
        t.title,
        t.detail,
        if (begun && t.done) 'done' else if (counted) '${t.progress} of ${t.target}',
      ].join(', '),
      excludeSemantics: true,
      onTap: onTap,
      child: HRow(
        leading: Icon(
          begun && t.done ? HIcons.checkCircleFill : t.kind.icon,
          size: 22,
          color: begun && t.done ? HColors.win : HColors.textSecondary,
        ),
        title: t.title,
        subtitle: t.detail,
        trailing: counted ? Text('${t.progress}/${t.target}', style: HType.caption) : null,
        chevron: onTap != null,
        onTap: onTap,
      ),
    );
  }
}

/// A plan's weeks. Each opens on what it asks for.
class WeeksGroup extends StatelessWidget {
  const WeeksGroup(this.weeks, {super.key, this.running});
  final List<WeekView> weeks;

  /// The number of the week that is running.
  final int? running;

  String _state(WeekView w) => switch (w) {
    WeekView(closed: true) => '${w.trained} of ${w.planned} days',
    _ when w.week == running => 'Now',
    _ => '',
  };

  @override
  Widget build(BuildContext context) => HGroup(
    label: 'The weeks',
    children: [
      for (final w in weeks)
        HRow(
          leading: Icon(
            w.closed ? HIcons.checkCircleFill : w.purpose.icon,
            size: 22,
            color: w.closed ? HColors.win : HColors.textSecondary,
          ),
          title: '${w.week}. ${w.title}',
          subtitle: w.about,
          value: switch (_state(w)) {
            '' => null,
            final s => s,
          },
          onTap: () => showWeek(context, w),
        ),
    ],
  );
}

Future<void> showWeek(BuildContext context, WeekView w) => showHSheet<void>(
  context,
  title: 'Week ${w.week}: ${w.title}',
  subtitle: '${dateSpan(w.firstDay.toInt(), w.lastDay.toInt())}  ·  ${w.about}',
  builder: (_) => HGroup(
    footer: w.begun ? null : 'As it looks now. Your training and your games change what comes.',
    children: [for (final t in w.tasks) TaskRow(t, begun: w.begun)],
  ),
);
