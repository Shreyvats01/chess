import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../coach/coach_providers.dart';
import '../../coach/coach_service.dart';
import '../../design/design.dart';
import 'make_plan_screen.dart';
import 'plan_screen.dart';
import 'plan_text.dart';
import 'report_screen.dart';
import 'week_check_screen.dart';

/// Moves the plan one [step], and shows it everywhere.
Future<void> movePlan(BuildContext context, WidgetRef ref, PlanStep step) async {
  try {
    await ref.read(coachProvider).movePlan(step);
    if (!context.mounted) return;
    ref.invalidate(coachPrefsProvider);
    refreshCoach(ref);
  } catch (e) {
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(coachErrorText(e))));
  }
}

/// Today's strip: where the plan is, and at most one thing it has to say.
class PlanCard extends ConsumerWidget {
  const PlanCard({super.key, required this.plan});
  final PlanView plan;

  void _open(BuildContext context, Widget screen) =>
      unawaited(Navigator.push(context, MaterialPageRoute<void>(builder: (_) => screen)));

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = plan;
    if (p.status == PlanStatus.finished) {
      return HGroup(
        children: [
          HRow(
            leading: Icon(HIcons.trophy, color: HColors.text),
            title: 'Your plan\'s report',
            subtitle: p.news,
            onTap: () => _open(context, ReportScreen(id: p.id.toInt())),
          ),
        ],
      );
    }
    final week = p.weeks[p.week - 1];
    final main = p.goals.where((g) => g.main && !g.over).firstOrNull?.title ?? '';
    final paused = p.status == PlanStatus.paused;
    return HGroup(
      children: [
        Semantics(
          button: true,
          label: paused
              ? 'Your plan is paused, in week ${p.week} of ${p.weeks.length}'
              : 'Your plan: week ${p.week} of ${p.weeks.length}, ${week.title}. $main. ${week.trained} of ${week.planned} days trained',
          excludeSemantics: true,
          onTap: () => _open(context, const PlanScreen()),
          child: HRow(
            title: paused ? 'Your plan is paused' : 'Week ${p.week} of ${p.weeks.length}  ·  ${week.title}',
            subtitle: main.isEmpty ? null : main,
            trailing: paused ? null : DayDots(trained: week.trained, planned: week.planned),
            onTap: () => _open(context, const PlanScreen()),
          ),
        ),
        if (!paused)
          if (p.checkDue)
            HRow(
              leading: Icon(HIcons.gauge, color: HColors.text),
              title: 'Look back on week ${p.week}',
              subtitle: 'Under a minute, and it shapes what comes next',
              onTap: () => _open(context, const WeekCheckScreen()),
            )
          else if (p.offer.isNotEmpty)
            SmallerPlan(offer: p.offer)
          else if (p.note.isNotEmpty)
            Row(
              children: [
                Expanded(
                  child: HRow(
                    leading: Icon(HIcons.info, color: HColors.textSecondary),
                    title: p.note,
                    chevron: false,
                  ),
                ),
                HIconButton(
                  HIcons.close,
                  tooltip: 'Got it',
                  size: 18,
                  color: HColors.textTertiary,
                  onPressed: () => movePlan(context, ref, PlanStep.noteSeen),
                ),
              ],
            ),
      ],
    );
  }
}

/// Two busy weeks in a row: a smaller plan is offered, never forced.
class SmallerPlan extends ConsumerWidget {
  const SmallerPlan({super.key, required this.offer});
  final String offer;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Padding(
    padding: const EdgeInsets.all(HSpace.x4),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Two busy weeks. $offer', style: HType.body),
        const SizedBox(height: HSpace.x1),
        Text('A smaller plan counts the same.', style: HType.caption),
        const SizedBox(height: HSpace.x3),
        HPair(
          HButton(
            'Keep it',
            kind: HButtonKind.ghost,
            compact: true,
            expand: true,
            onPressed: () => movePlan(context, ref, PlanStep.keepAsIs),
          ),
          HButton(
            'Make it smaller',
            kind: HButtonKind.ghost,
            compact: true,
            expand: true,
            onPressed: () => movePlan(context, ref, PlanStep.takeOffer),
          ),
        ),
      ],
    ),
  );
}

/// Without a plan: one row that offers one.
class PlanOffer extends StatelessWidget {
  const PlanOffer({super.key});

  @override
  Widget build(BuildContext context) => HGroup(
    children: [
      HRow(
        leading: Icon(HIcons.calendar, color: HColors.text),
        title: 'Make a plan',
        subtitle: 'Four questions, and your coach plans the weeks',
        onTap: () => openMakePlan(context),
      ),
    ],
  );
}

/// In the weeks about games: the one thing to keep in mind.
class FocusCard extends ConsumerWidget {
  const FocusCard({super.key, this.padding = EdgeInsets.zero});

  /// Around the card, when there is one.
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final focus = ref.watch(planProvider).value?.focus ?? '';
    if (focus.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: padding,
      child: HSurface(
        child: Row(
          children: [
            Icon(HIcons.target, size: 22, color: HColors.text),
            const SizedBox(width: HSpace.x3),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Keep in mind', style: HType.caption),
                  const SizedBox(height: 2),
                  Text(focus, style: HType.body),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
