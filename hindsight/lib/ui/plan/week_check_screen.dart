import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../coach/coach_providers.dart';
import '../../coach/coach_service.dart';
import '../../design/design.dart';
import 'plan_text.dart';
import 'report_screen.dart';
import 'week_parts.dart';

/// The look back on a week: what was done, one question, and what follows
/// from it. Under a minute.
class WeekCheckScreen extends ConsumerStatefulWidget {
  const WeekCheckScreen({super.key});

  @override
  ConsumerState<WeekCheckScreen> createState() => _WeekCheckScreenState();
}

class _WeekCheckScreenState extends ConsumerState<WeekCheckScreen> {
  WeekCheck? _check;
  Feel? _saying;
  int? _plan;

  Future<void> _say(Feel feel) async {
    if (_saying != null) return;
    setState(() => _saying = feel);
    try {
      final check = await ref.read(coachProvider).checkWeek(feel);
      if (!mounted) return;
      ref.invalidate(coachPrefsProvider);
      refreshCoach(ref);
      if (check == null) {
        Navigator.pop(context);
      } else {
        setState(() => _check = check);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _saying = null);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(coachErrorText(e))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final margin = HSpace.margin(context);
    final check = _check;
    final plan = ref.watch(planProvider).value;
    _plan ??= plan?.id.toInt();
    return Scaffold(
      appBar: AppBar(
        leading: HIconButton(HIcons.close, tooltip: 'Close', onPressed: () => Navigator.maybePop(context)),
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Padding(
              padding: EdgeInsets.fromLTRB(margin, 0, margin, HSpace.x4),
              child: switch ((check, plan)) {
                (final c?, _) => _after(c),
                (null, final p?) when p.checkDue => _ask(p.weeks[p.week - 1]),
                (null, null) => const Center(child: CircularProgressIndicator()),
                _ => Center(child: Text('This week is not over yet.', style: HType.body)),
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _title(String text, String about) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Semantics(header: true, child: Text(text, style: HType.title1)),
      const SizedBox(height: HSpace.x2),
      Text(about, style: HType.body.copyWith(color: HColors.textSecondary)),
      const SizedBox(height: HSpace.x6),
    ],
  );

  Widget _ask(WeekView w) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Expanded(
        child: ListView(
          children: [
            _title(
              'Week ${w.week}',
              'You trained on ${w.trained} of the ${w.planned} ${w.planned == 1 ? 'day' : 'days'} you chose.',
            ),
            HGroup(label: 'What you did', children: [for (final t in w.tasks) TaskRow(t)]),
            const SizedBox(height: HSpace.x4),
          ],
        ),
      ),
      Text('How was it?', style: HType.headline, textAlign: TextAlign.center),
      const SizedBox(height: HSpace.x3),
      for (final (feel, label) in const [
        (Feel.tooEasy, 'Too easy'),
        (Feel.right, 'About right'),
        (Feel.tooHard, 'Too hard'),
      ])
        Padding(
          padding: const EdgeInsets.only(top: HSpace.x2),
          child: HButton(
            label,
            kind: HButtonKind.ghost,
            expand: true,
            loading: _saying == feel,
            onPressed: _saying == null ? () => _say(feel) : null,
          ),
        ),
    ],
  );

  Widget _after(WeekCheck c) {
    final next = c.next;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: ListView(
            children: [
              _title(next == null ? 'That was the last week' : 'Week ${c.week.week} is done', c.moved),
              if (next == null)
                HGroup(label: 'What you did', children: [for (final t in c.week.tasks) TaskRow(t)])
              else ...[
                HGroup(
                  label: 'What changes',
                  children: [
                    if (c.changes.isEmpty)
                      const HRow(title: 'Nothing. The plan goes on as it was.', chevron: false)
                    else
                      for (final x in c.changes) HRow(title: x, chevron: false),
                  ],
                ),
                const SizedBox(height: HSpace.x6),
                HGroup(
                  label: 'Week ${next.week}: ${next.title}',
                  footer: '${next.about}. From ${weekdayOf(next.firstDay.toInt())}.',
                  children: [for (final t in next.tasks) TaskRow(t, begun: false)],
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: HSpace.x3),
        if (next == null && _plan != null)
          HButton(
            'See the report',
            expand: true,
            onPressed: () =>
                Navigator.pushReplacement(context, MaterialPageRoute<void>(builder: (_) => ReportScreen(id: _plan!))),
          )
        else
          HButton('Done', expand: true, onPressed: () => Navigator.maybePop(context)),
      ],
    );
  }
}
