import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../coach/coach_providers.dart';
import '../../coach/coach_service.dart';
import '../../design/design.dart';
import '../../reminders/reminders.dart';
import '../badges/training.dart';
import 'make_plan_screen.dart';
import 'plan_card.dart';
import 'plan_pickers.dart';
import 'plan_text.dart';
import 'report_screen.dart';
import 'week_check_screen.dart';
import 'week_parts.dart';

/// Your plan: this week, what it is about, what changed and why, and what
/// can be changed.
class PlanScreen extends ConsumerWidget {
  const PlanScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final plan = ref.watch(planProvider);
    return Scaffold(
      appBar: AppBar(
        leading: HIconButton(HIcons.back, tooltip: 'Back', onPressed: () => Navigator.maybePop(context)),
        title: const Text('Your plan'),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: plan.when(
            skipLoadingOnReload: true,
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (e, _) => Center(child: Text(coachErrorText(e), style: HType.callout)),
            data: (p) => p == null || p.status == PlanStatus.finished ? _NoPlan(news: p) : _PlanBody(p),
          ),
        ),
      ),
    );
  }
}

class _NoPlan extends ConsumerWidget {
  const _NoPlan({this.news});
  final PlanView? news;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final margin = HSpace.margin(context);
    return ListView(
      padding: EdgeInsets.fromLTRB(margin, HSpace.x2, margin, HSpace.x12),
      children: [
        Text('No plan is running', style: HType.title1),
        const SizedBox(height: HSpace.x2),
        Text(
          'A plan picks what costs you the most, gives each week a purpose, and ends by showing what it came to in your games.',
          style: HType.body.copyWith(color: HColors.textSecondary),
        ),
        const SizedBox(height: HSpace.x6),
        if (news case final p?) ...[PlanCard(plan: p), const SizedBox(height: HSpace.x6)],
        HButton('Make a plan', expand: true, onPressed: () => openMakePlan(context)),
        const SizedBox(height: HSpace.x8),
        const PastPlansGroup(),
      ],
    );
  }
}

class _PlanBody extends ConsumerWidget {
  const _PlanBody(this.plan);
  final PlanView plan;

  Future<void> _change(BuildContext context, WidgetRef ref, Future<PlanView?> Function(CoachService coach) work) async {
    try {
      await work(ref.read(coachProvider));
      if (!context.mounted) return;
      ref.invalidate(coachPrefsProvider);
      refreshCoach(ref);
    } catch (e) {
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(coachErrorText(e))));
    }
  }

  Future<void> _days(BuildContext context, WidgetRef ref) async {
    var days = plan.intake.days;
    await showHSheet<void>(
      context,
      title: 'Training days',
      subtitle: 'The weeks are sized again to fit',
      builder: (_) => StatefulBuilder(
        builder: (context, set) => DayPicker(days: days, onChanged: (d) => set(() => days = d)),
      ),
    );
    if (days != plan.intake.days && context.mounted) await _change(context, ref, (c) => c.setPlanDays(days));
  }

  Future<void> _minutes(BuildContext context, WidgetRef ref) async {
    final m = await showHSheet<int>(
      context,
      title: 'Minutes a day',
      subtitle: 'The weeks are sized again to fit',
      builder: (context) => MinutePicker(minutes: plan.intake.minutes, onChanged: (m) => Navigator.pop(context, m)),
    );
    if (m != null && m != plan.intake.minutes && context.mounted) {
      await _change(context, ref, (c) => c.setPlanMinutes(m));
    }
  }

  Future<void> _cue(BuildContext context, WidgetRef ref) async {
    final picked = await showHSheet<(String, int)>(
      context,
      title: 'When?',
      builder: (context) =>
          CuePicker(cue: plan.intake.cue, onChanged: (cue, minute) => Navigator.pop(context, (cue, minute))),
    );
    if (picked == null || !context.mounted) return;
    final (cue, minute) = picked;
    await _change(context, ref, (c) => c.setPlanTime(cue, plan.intake.remindAt == null ? null : minute));
  }

  Future<void> _end(BuildContext context, WidgetRef ref) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('End this plan?'),
        content: const Text(
          'It stops here, without a report. What you trained stays yours. To come back to it later, pause it instead.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Keep it')),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text('End it', style: TextStyle(color: HColors.danger)),
          ),
        ],
      ),
    );
    if (sure != true || !context.mounted) return;
    await movePlan(context, ref, PlanStep.stop);
    if (context.mounted) unawaited(Navigator.maybePop(context));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = plan;
    final margin = HSpace.margin(context);
    final week = p.weeks[p.week - 1];
    final paused = p.status == PlanStatus.paused;
    final phone = ref.watch(reminderPhoneProvider);
    return ListView(
      padding: EdgeInsets.fromLTRB(margin, HSpace.x2, margin, HSpace.x12),
      children: [
        Semantics(
          header: true,
          child: Text(paused ? 'Paused in week ${p.week}' : 'Week ${p.week} of ${p.weeks.length}', style: HType.title1),
        ),
        const SizedBox(height: HSpace.x1),
        Row(
          children: [
            Expanded(
              child: Text(
                '${week.title}: ${week.about.toLowerCase()}',
                style: HType.body.copyWith(color: HColors.textSecondary),
              ),
            ),
            DayDots(trained: week.trained, planned: week.planned),
          ],
        ),
        const SizedBox(height: HSpace.x6),
        if (paused) ...[
          HButton('Go on', icon: HIcons.play, expand: true, onPressed: () => movePlan(context, ref, PlanStep.resume)),
          const SizedBox(height: HSpace.x6),
        ] else if (p.checkDue) ...[
          HButton(
            'Look back on the week',
            expand: true,
            onPressed: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const WeekCheckScreen())),
          ),
          const SizedBox(height: HSpace.x6),
        ] else if (p.offer.isNotEmpty) ...[
          HGroup(children: [SmallerPlan(offer: p.offer)]),
          const SizedBox(height: HSpace.x6),
        ],
        HGroup(
          label: 'This week',
          footer: '${dateSpan(week.firstDay.toInt(), week.lastDay.toInt())}. Your daily session brings most of it.',
          children: [
            for (final t in week.tasks) TaskRow(t, onTap: paused || t.done ? null : () => startTask(context, ref, t)),
          ],
        ),
        const SizedBox(height: HSpace.x6),
        HGroup(label: 'What it is about', children: [for (final g in p.goals) _GoalRow(g)]),
        const SizedBox(height: HSpace.x6),
        WeeksGroup(p.weeks, running: p.week),
        if (p.changes.isNotEmpty) ...[
          const SizedBox(height: HSpace.x6),
          HGroup(
            label: 'What changed, and why',
            children: [
              for (final c in p.changes)
                HRow(
                  title: c.text,
                  subtitle: relativeDate(DateTime.fromMillisecondsSinceEpoch(c.atMs.toInt())),
                  chevron: false,
                ),
            ],
          ),
        ],
        const SizedBox(height: HSpace.x6),
        HGroup(
          label: 'Change it',
          footer: p.intake.cue.isEmpty ? null : cueSentence(p.intake.cue),
          children: [
            HRow(title: 'Days', value: daysText(p.intake.days), onTap: () => _days(context, ref)),
            HRow(title: 'Minutes a day', value: '${p.intake.minutes}', onTap: () => _minutes(context, ref)),
            HRow(title: 'When', value: p.intake.cue, onTap: () => _cue(context, ref)),
            if (phone.supported)
              HRow(title: 'Reminders', value: reminderText(context, p), onTap: () => showReminders(context)),
            if (!paused)
              HRow(
                title: 'Pause',
                subtitle: 'For a holiday or an exam. The week waits for you',
                chevron: false,
                onTap: () => movePlan(context, ref, PlanStep.pause),
              ),
            HRow(title: 'End this plan', destructive: true, chevron: false, onTap: () => _end(context, ref)),
          ],
        ),
        const SizedBox(height: HSpace.x6),
        const PastPlansGroup(),
      ],
    );
  }
}

/// A goal: what was counted when it was chosen, and since.
class _GoalRow extends StatelessWidget {
  const _GoalRow(this.goal);
  final GoalView goal;

  @override
  Widget build(BuildContext context) {
    final g = goal;
    final counts = [
      if (g.before.isNotEmpty) 'Before: ${g.before}',
      if (g.since.isNotEmpty) 'Since: ${g.since}',
    ].join('\n');
    return HRow(
      leading: Icon(
        g.over ? HIcons.check : (g.main ? HIcons.target : HIcons.plus),
        size: 22,
        color: HColors.textSecondary,
      ),
      title: g.title,
      subtitle: counts.isNotEmpty ? counts : (g.why.isEmpty ? 'Your next games show how often it comes up' : g.why),
      value: g.since.isEmpty ? null : g.verdict.label,
      onTap: () => showHSheet<void>(
        context,
        title: g.title,
        subtitle: g.over ? 'Its turn is over' : (g.main ? 'The main goal' : 'On the side'),
        builder: (_) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (g.why.isNotEmpty) ...[Text(g.why, style: HType.body), const SizedBox(height: HSpace.x3)],
            if (counts.isNotEmpty) ...[Text(counts, style: HType.body), const SizedBox(height: HSpace.x3)],
            Text(switch (g.verdict) {
              _ when g.since.isEmpty => 'Nothing to compare yet. Only games played since the goal began count.',
              Verdict.clear => 'Clear: it is at least 90% likely that this got better.',
              Verdict.likely => 'Likely: it probably got better, and a few more games will settle it.',
              Verdict.open => 'Can\'t tell yet: a difference this size could still be luck.',
            }, style: HType.body.copyWith(color: HColors.textSecondary)),
          ],
        ),
      ),
    );
  }
}

/// Plans that came to their end, each with its report.
class PastPlansGroup extends ConsumerWidget {
  const PastPlansGroup({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final past = ref.watch(pastPlansProvider).value ?? const [];
    if (past.isEmpty) return const SizedBox.shrink();
    return HGroup(
      label: 'Plans you finished',
      children: [
        for (final p in past)
          HRow(
            title: p.title,
            subtitle: dateSpan(p.firstDay.toInt(), p.lastDay.toInt()),
            onTap: () =>
                Navigator.push(context, MaterialPageRoute<void>(builder: (_) => ReportScreen(id: p.id.toInt()))),
          ),
      ],
    );
  }
}

/// "19:30", or "Off".
String reminderText(BuildContext context, PlanView p) => switch (p.intake.remindAt) {
  final at? => timeText(context, at),
  null => 'Off',
};

/// The reminders of the plan that runs, on or off, and when.
Future<void> showReminders(BuildContext context) => showHSheet<void>(
  context,
  title: 'Reminders',
  builder: (context) => Consumer(
    builder: (context, ref, _) {
      final p = ref.watch(planProvider).value;
      if (p == null || p.status == PlanStatus.finished) {
        return Text(
          'Reminders belong to a plan: they come on its training days, at the time you chose for it. Make one on the Today tab.',
          style: HType.body.copyWith(color: HColors.textSecondary),
        );
      }
      return ReminderPicker(
        minute: p.intake.remindAt,
        usual: timeOfCue(p.intake.cue) ?? 19 * 60 + 30,
        onChanged: (minute) async {
          final coach = ref.read(coachProvider);
          await coach.setPlanTime(p.intake.cue, minute);
          await coach.setProfile(remindersKey, minute == null ? 'no' : 'yes');
          if (context.mounted) refreshCoach(ref);
        },
      );
    },
  ),
);
