import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../audio/sounds.dart';
import '../../coach/coach_providers.dart';
import '../../coach/coach_service.dart';
import '../../design/design.dart';
import '../../settings/settings_controller.dart';
import '../badges/level.dart';
import '../badges/moments.dart';
import '../badges/quests_card.dart';
import '../badges/sealed_screen.dart';
import '../badges/week.dart';

/// What a run of drills adds up to.
class RunTally {
  int xp = 0, done = 0, solved = 0;

  /// Right answers in a row, now and at most.
  int row = 0, best = 0;
  final Map<String, SkillChange> _skills = {};

  void add(DrillFeedback fb, {required bool success}) {
    xp += fb.xp.toInt();
    done++;
    if (success) solved++;
    row = success ? row + 1 : 0;
    best = math.max(best, row);
    for (final s in fb.skills) {
      _skills[s.skill] = SkillChange(
        skill: s.skill,
        name: s.name,
        before: _skills[s.skill]?.before ?? s.before,
        after: s.after,
      );
    }
  }

  /// The skill that grew most, if one did.
  SkillChange? get improved => _skills.values
      .where((s) => (s.after - s.before).round() > 0)
      .fold(null, (a, b) => a == null || b.after - b.before > a.after - a.before ? b : a);
}

/// The end of a run: what it brought, one thing after another, and where the
/// player stands now.
class RunSummary extends StatelessWidget {
  const RunSummary({
    super.key,
    required this.rush,
    required this.run,
    required this.best,
    required this.onDone,
    this.news,
  });
  final bool rush;
  final RunTally run;

  /// The best Puzzle Rush so far.
  final int? best;
  final VoidCallback onDone;

  /// What the run moved besides.
  final Widget? news;

  @override
  Widget build(BuildContext context) {
    final margin = HSpace.margin(context);
    final RunTally(:xp, :done, :solved) = run;
    final nothing = done == 0 && xp == 0;
    final title = rush
        ? '$solved solved'
        : switch (done) {
            0 when xp > 0 => 'Session done',
            0 => 'Nothing to train right now',
            _ when solved == 0 => 'Done. These will come back.',
            _ => '$solved of $done solved',
          };
    final subtitle = [
      if (rush) best != null && solved >= best! && solved > 0 ? 'A new best' : 'Best: ${best ?? 0}',
      if (nothing && !rush) 'Come back later, or try another mode.',
      if (run.best >= 3 && run.best < done) '${run.best} in a row',
      if (run.improved case final s?) '${s.name} +${(s.after - s.before).round()}',
    ].join('  ·  ');
    return Column(
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (context, c) => SingleChildScrollView(
              padding: EdgeInsets.symmetric(horizontal: margin),
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: c.maxHeight),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 480),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const SizedBox(height: HSpace.x6),
                        Icon(
                          rush ? HIcons.trophy : HIcons.checkCircle,
                          size: 48,
                          color: nothing ? HColors.textTertiary : HColors.win,
                        ),
                        const SizedBox(height: HSpace.x3),
                        if (xp > 0)
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            child: CountUp(
                              value: xp.toDouble(),
                              format: (v) => '+${v.round()} XP',
                              style: HType.display,
                            ),
                          ),
                        const SizedBox(height: HSpace.x1),
                        Semantics(
                          header: true,
                          child: Text(title, style: xp > 0 ? HType.title2 : HType.title1, textAlign: TextAlign.center),
                        ),
                        if (subtitle.isNotEmpty) ...[
                          const SizedBox(height: HSpace.x1),
                          Text(
                            subtitle,
                            style: HType.body.copyWith(color: HColors.textSecondary),
                            textAlign: TextAlign.center,
                          ),
                        ],
                        if (news case final news?)
                          Padding(
                            padding: const EdgeInsets.only(top: HSpace.x6),
                            child: news,
                          ),
                        const SizedBox(height: HSpace.x6),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.all(margin),
          child: HButton('Done', expand: true, onPressed: onDone),
        ),
      ],
    );
  }
}

/// How things stood before a run, so that its end can show what it moved.
typedef Standing = ({Today? today, Quests? quests});

/// What a run moved: the pawn, the streak, the quests and the badges, each
/// only when it did. Nothing where the player hid all that.
class RunNews extends ConsumerStatefulWidget {
  const RunNews(this.before, {super.key});
  final Standing before;

  @override
  ConsumerState<RunNews> createState() => _RunNewsState();
}

class _RunNewsState extends ConsumerState<RunNews> {
  @override
  void initState() {
    super.initState();
    if (ref.read(settingsProvider).sound) Sounds.instance.done();
  }

  @override
  Widget build(BuildContext context) {
    if (!(ref.watch(badgesShownProvider).value ?? false)) return const SizedBox.shrink();
    final Standing(today: was, quests: had) = widget.before;
    final now = ref.watch(todayProvider).value;
    final quests = ref.watch(questsProvider).value;
    final open = {
      for (final q in had?.quests ?? const <Quest>[])
        if (!q.done) '${q.slot} ${q.kind} ${q.key}',
    };
    final finished = [
      for (final q in quests?.quests ?? const <Quest>[])
        if (q.done && open.contains('${q.slot} ${q.kind} ${q.key}')) q,
    ];
    final kept = was != null && now != null && now.trained && !was.trained;
    final parts = <Widget>[
      if (now != null && was != null && now.level.walked > was.level.walked)
        HSurface(child: LevelView(now.level, before: was.level)),
      if (kept)
        HSurface(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(HIcons.flameFill, size: 20, color: HColors.brass),
                  const SizedBox(width: HSpace.x2),
                  Expanded(child: Text(daysInARow(now.streak.current), style: HType.headline)),
                ],
              ),
              const SizedBox(height: HSpace.x3),
              WeekStrip(now.week),
            ],
          ),
        ),
      if (finished.isNotEmpty)
        HGroup(
          children: [
            for (final q in finished)
              HRow(
                leading: Icon(HIcons.checkCircleFill, size: 22, color: HColors.win),
                title: q.title,
                subtitle: 'Quest done',
              ),
            if (quests?.envelope case final e? when e.waiting > 0)
              EnvelopeRow(e, onOpen: () => unawaited(openSealed(context, ref))),
          ],
        ),
      const MomentsLines(),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, p) in parts.indexed)
          _Arrive(
            index: i,
            child: Padding(
              padding: const EdgeInsets.only(bottom: HSpace.x4),
              child: p,
            ),
          ),
      ],
    );
  }
}

/// Fades in a moment after the one above it.
class _Arrive extends StatelessWidget {
  const _Arrive({required this.index, required this.child});
  final int index;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final whole = 260 + 160 * index;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: HMotion.of(context, Duration(milliseconds: whole)),
      curve: Interval(160 * index / whole, 1, curve: HMotion.emphasized),
      builder: (context, v, child) => Opacity(
        opacity: v.clamp(0, 1),
        child: Transform.translate(offset: Offset(0, 12 * (1 - v)), child: child),
      ),
      child: child,
    );
  }
}
