import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../coach/coach_providers.dart';
import '../../coach/coach_service.dart';
import '../../design/design.dart';
import '../badges/badges_screen.dart';
import '../train/drill_screen.dart';
import '../train/openings_screen.dart';
import 'fingerprint_group.dart';
import 'habits_group.dart';
import 'strength_group.dart';

/// Progress: how you are doing over time, and what to work on.
class ProgressScreen extends ConsumerWidget {
  const ProgressScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final progress = ref.watch(progressProvider);
    final margin = HSpace.margin(context);
    return Scaffold(
      appBar: AppBar(
        centerTitle: false,
        titleSpacing: margin,
        title: Text('Progress', style: HType.title2),
      ),
      body: progress.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text(coachErrorText(e), style: HType.callout)),
        data: (p) => RefreshIndicator(
          onRefresh: () async => refreshCoach(ref),
          child: ProgressView(
            progress: p,
            onSkill: (id, name) => openDrills(context, ref, TrainDrills(TrainKind.skill, name, key: id)),
            mind: const FingerprintGroup(),
            badges: const BadgesSection(),
            habits: const HabitsSection(),
            onKnowledge: (on) async {
              await ref.read(coachProvider).setKnowledgeEnabled(on);
              ref.invalidate(progressProvider);
            },
            onOpenings: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const OpeningsScreen())),
          ),
        ),
      ),
    );
  }
}

/// What the knowledge memory shows about the player's form: a title and a
/// line. [KnowledgeReport.weekAway] and [KnowledgeReport.twentiethToday] are
/// changes in the chance of solving a puzzle they solve 75% of the time
/// when fresh.
(String, String) formText(KnowledgeReport k) {
  if (k.predictions < k.needed) {
    return ('Still learning your form', '${k.predictions} of ${k.needed} rated puzzles');
  }
  if (!k.active) {
    return (
      'Your results follow your ratings',
      'Over ${k.predictions} puzzles, time away and long sessions changed your results no more than your ratings predict.',
    );
  }
  String pct(double change) => '${((0.75 + change) * 100).round()}%';
  final parts = [
    if (k.weekAway.abs() >= 0.03) 'after a week away from a skill, ${pct(k.weekAway)}',
    if (k.twentiethToday.abs() >= 0.03) 'by your 20th puzzle of a day, ${pct(k.twentiethToday)}',
  ];
  return (
    'How your form changes',
    parts.isEmpty
        ? 'Your results differ from what your ratings predict, and the coach accounts for it when it picks puzzles.'
        : 'On a puzzle you solve 75% of the time when fresh: ${parts.join('; ')}.',
  );
}

class ProgressView extends StatelessWidget {
  const ProgressView({
    super.key,
    required this.progress,
    required this.onSkill,
    this.mind,
    this.badges,
    this.habits,
    this.onKnowledge,
    this.onOpenings,
  });
  final Progress progress;
  final void Function(String id, String name) onSkill;

  /// Lets the knowledge memory pitch puzzles, or not.
  final void Function(bool on)? onKnowledge;

  /// Opens the openings section.
  final VoidCallback? onOpenings;

  /// The coach brain's fingerprint group, under the slips (left out in tests
  /// that have no coach brain).
  final Widget? mind;

  /// The badges nearest to a new piece.
  final Widget? badges;

  /// Repeated mistakes, first among what to work on.
  final Widget? habits;

  @override
  Widget build(BuildContext context) {
    final p = progress;
    final margin = HSpace.margin(context);
    final groups = <String, List<SkillView>>{};
    for (final s in p.skills) {
      groups.putIfAbsent(s.group, () => []).add(s);
    }
    const groupNames = {'tactics': 'Tactics', 'endgames': 'Endgames', 'play': 'Playing well'};
    final g = p.games;
    final maxCost = p.costs.fold<double>(0, (m, c) => math.max(m, c.points));
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640),
        child: ListView(
          padding: EdgeInsets.fromLTRB(margin, HSpace.x2, margin, HSpace.x12),
          children: [
            _RatingCard(progress: p),
            const SizedBox(height: HSpace.x8),
            if (p.strength.isNotEmpty) ...[StrengthGroup(scales: p.strength), const SizedBox(height: HSpace.x8)],
            ?badges,
            if (habits != null && g.games > 0) habits!,
            if (p.costs.isNotEmpty) ...[
              HGroup(
                label: 'What\'s costing you points',
                footer: 'Expected points lost per game in your recent analysed games. Tap to practise.',
                children: [
                  for (final c in p.costs.take(6))
                    _CostRow(cost: c, max: maxCost, onTap: () => onSkill(c.skill, c.name)),
                ],
              ),
              const SizedBox(height: HSpace.x8),
            ],
            for (final entry in groups.entries) ...[
              HGroup(
                label: groupNames[entry.key] ?? entry.key,
                children: [
                  for (final s in entry.value)
                    _SkillRow(skill: s, overall: p.rating, onTap: () => onSkill(s.id, s.name)),
                ],
              ),
              const SizedBox(height: HSpace.x8),
            ],
            if (p.puzzles > 0) ...[
              _FormGroup(report: p.knowledge, off: p.knowledgeOff, onChanged: onKnowledge),
              const SizedBox(height: HSpace.x8),
            ],
            if (g.games > 0) ...[
              const Padding(padding: EdgeInsets.symmetric(horizontal: 4), child: HOverline('Your games')),
              const SizedBox(height: HSpace.x2),
              _GamesCard(games: g),
              const SizedBox(height: HSpace.x8),
              _SlipsGroup(slips: p.slips, skills: p.skills, onSkill: onSkill),
              const SizedBox(height: HSpace.x8),
              if (mind != null) ...[mind!, const SizedBox(height: HSpace.x8)],
            ],
            if (p.openings.isNotEmpty) ...[
              HGroup(
                label: 'Openings you play',
                children: [
                  for (final o in p.openings.take(8))
                    HRow(
                      title: o.name,
                      subtitle:
                          '${o.games} ${o.games == 1 ? 'game' : 'games'}'
                          '${o.accuracy == null ? '' : '  ·  ${o.accuracy!.toStringAsFixed(0)}% accuracy'}',
                      value: '${(o.score * 100).round()}%',
                    ),
                  if (onOpenings != null) HRow(title: 'What goes wrong, and what to try', onTap: onOpenings),
                ],
              ),
              const SizedBox(height: HSpace.x8),
            ],
            HGroup(
              label: 'Training',
              children: [
                HRow(title: 'Puzzles played', value: '${p.puzzles}'),
                HRow(
                  title: 'Solved in the last 30 days',
                  value: p.puzzles30D == 0 ? '—' : '${p.puzzlesSolved30D}/${p.puzzles30D}',
                ),
                HRow(title: 'Positions in review', value: '${p.cards}  ·  ${p.dueCards} due'),
                HRow(title: 'Reviews done', value: '${p.reviews}'),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _RatingCard extends StatelessWidget {
  const _RatingCard({required this.progress});
  final Progress progress;

  @override
  Widget build(BuildContext context) {
    final p = progress;
    final history = [for (final (_, r) in p.ratingHistory) r];
    final soft = HType.caption.copyWith(color: HColors.onFeltSoft);
    return HFelt(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Puzzle rating', style: soft),
          const SizedBox(height: HSpace.x1),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text('${p.rating.round()}', style: HType.display.copyWith(color: HColors.onFelt)),
              const SizedBox(width: HSpace.x2),
              Text('± ${p.ratingRd.round()}', style: HType.callout.copyWith(color: HColors.onFeltSoft)),
            ],
          ),
          if (p.ratingRd > 150) Text('Provisional: a few more puzzles will settle it.', style: soft),
          if (history.length >= 2) ...[
            const SizedBox(height: HSpace.x4),
            Sparkline(values: history, height: 64, color: HColors.onFelt),
            const SizedBox(height: HSpace.x1),
            Text('Last ${history.length} days with training', style: soft),
          ],
        ],
      ),
    );
  }
}

class _CostRow extends StatelessWidget {
  const _CostRow({required this.cost, required this.max, required this.onTap});
  final Cost cost;
  final double max;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => HRow(
    title: cost.name,
    subtitle: '${cost.points.toStringAsFixed(2)} points a game',
    trailing: SizedBox(
      width: 72,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(3),
        child: LinearProgressIndicator(
          value: max <= 0 ? 0 : cost.points / max,
          minHeight: 6,
          color: HColors.warning,
          backgroundColor: HColors.overlay,
        ),
      ),
    ),
    onTap: onTap,
  );
}

class _SkillRow extends StatelessWidget {
  const _SkillRow({required this.skill, required this.overall, required this.onTap});
  final SkillView skill;
  final double overall;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final s = skill;
    final change = s.change30D.round();
    final tag = s.provisional ? 'Not enough data yet' : s.blurb;
    return HRow(
      title: s.name,
      subtitle: tag,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (change != 0 && !s.provisional) ...[
            Icon(
              change > 0 ? HIcons.trendUp : HIcons.trendDown,
              size: 14,
              color: change > 0 ? HColors.win : HColors.danger,
            ),
            const SizedBox(width: 4),
          ],
          Text(
            s.provisional ? '~${s.rating.round()}' : '${s.rating.round()}',
            style: HType.headline.copyWith(color: s.provisional ? HColors.textTertiary : _tone(s.rating - overall)),
          ),
        ],
      ),
      onTap: onTap,
    );
  }

  static Color _tone(double gap) => gap < -100 ? HColors.danger : (gap > 100 ? HColors.win : HColors.text);
}

/// How time away and long sessions change your results, once the knowledge
/// memory has shown it predicts them better than your ratings.
class _FormGroup extends StatelessWidget {
  const _FormGroup({required this.report, required this.off, required this.onChanged});
  final KnowledgeReport report;
  final bool off;
  final void Function(bool on)? onChanged;

  @override
  Widget build(BuildContext context) {
    final (title, subtitle) = formText(report);
    return HGroup(
      label: 'Your form',
      footer: report.active
          ? 'Judged on each puzzle before its result: over ${report.predictions} puzzles it predicted yours better '
                'than your ratings alone (log-loss ${report.loss.toStringAsFixed(3)} against '
                '${report.baseLoss.toStringAsFixed(3)}).'
          : 'Used only once it predicts your results better than your ratings alone.',
      children: [
        HRow(title: title, subtitle: subtitle),
        if (report.active && onChanged != null)
          HSwitchRow(title: 'Pick puzzles with it', value: !off, onChanged: onChanged!),
      ],
    );
  }
}

/// Where your mistakes cluster, from your own moves: shown only once the
/// record makes a pattern clear.
class _SlipsGroup extends StatelessWidget {
  const _SlipsGroup({required this.slips, required this.skills, required this.onSkill});
  final SlipReport slips;
  final List<SkillView> skills;
  final void Function(String id, String name) onSkill;

  static String _every(double rate) => rate <= 0 ? 'none' : 'every ${(1 / rate).round()}';

  @override
  Widget build(BuildContext context) {
    final s = slips;
    if (s.moves < s.needed) {
      return HGroup(
        label: 'When you slip',
        footer: 'Patterns show once enough of your moves are on record to make them clear.',
        children: [HRow(title: 'Still learning how you play', subtitle: '${s.moves} of ${s.needed} moves recorded')],
      );
    }
    return HGroup(
      label: 'When you slip',
      footer: s.patterns.isEmpty
          ? null
          : 'From your last ${s.moves} moves. Shown only where the difference is clear, not chance. Tap to practise.',
      children: [
        if (s.patterns.isEmpty)
          HRow(
            title: 'No clear pattern',
            subtitle:
                'Over ${s.moves} moves your mistakes (one in ${(1 / math.max(s.mistakeRate, 1e-9)).round()}) '
                'are spread across situations.',
          )
        else
          for (final pattern in s.patterns)
            HRow(
              title: pattern.label,
              subtitle:
                  'A mistake ${_every(pattern.rate)} moves, against ${_every(pattern.otherRate)} otherwise. '
                  '${pattern.advice}',
              onTap: switch (pattern.skill) {
                final id? => () => onSkill(id, skills.where((k) => k.id == id).firstOrNull?.name ?? pattern.label),
                null => null,
              },
            ),
      ],
    );
  }
}

class _GamesCard extends StatelessWidget {
  const _GamesCard({required this.games});
  final GamesSummary games;

  @override
  Widget build(BuildContext context) {
    final g = games;
    String acc(double? a) => a == null ? '—' : a.toStringAsFixed(0);
    Widget stat(String value, String label) => Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(value, style: HType.title2),
          Text(label, style: HType.caption),
        ],
      ),
    );
    final phases = g.accuracyByPhase;
    return HSurface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              stat('${g.games}', 'games analysed'),
              stat(acc(g.accuracy), 'average accuracy'),
              stat(g.blundersPerGame.toStringAsFixed(1), 'blunders a game'),
            ],
          ),
          if (g.recentAccuracy.length >= 2) ...[
            const SizedBox(height: HSpace.x4),
            Sparkline(values: g.recentAccuracy, height: 48),
            const SizedBox(height: HSpace.x1),
            Text('Accuracy, game by game', style: HType.caption.copyWith(color: HColors.textTertiary)),
          ],
          const SizedBox(height: HSpace.x4),
          Row(
            children: [
              stat(acc(phases.isNotEmpty ? phases[0] : null), 'opening'),
              stat(acc(phases.length > 1 ? phases[1] : null), 'middlegame'),
              stat(acc(phases.length > 2 ? phases[2] : null), 'endgame'),
            ],
          ),
          if (g.timeTroubleMistakes > 0) ...[
            const SizedBox(height: HSpace.x4),
            Row(
              children: [
                Icon(HIcons.clock, size: 18, color: HColors.textSecondary),
                const SizedBox(width: HSpace.x2),
                Expanded(
                  child: Text(
                    '${g.timeTroubleMistakes} mistakes came with little time left '
                    '(${(g.timeTroubleShare * 100).round()}% of the points you lost).',
                    style: HType.callout,
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// A small line chart of [values], oldest first.
class Sparkline extends StatelessWidget {
  const Sparkline({super.key, required this.values, this.height = 56, this.range, this.target, this.color});
  final List<double> values;

  /// The accent when null.
  final Color? color;
  final double height;

  /// The values at the bottom and the top; the line's own when null.
  final (double, double)? range;

  /// A dashed line to get to.
  final double? target;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: height,
    width: double.infinity,
    child: CustomPaint(painter: _SparkPainter(values, range, target, color ?? HColors.accent)),
  );
}

class _SparkPainter extends CustomPainter {
  _SparkPainter(this.values, this.range, this.target, this.color);
  final Color color;
  final List<double> values;
  final (double, double)? range;
  final double? target;

  @override
  void paint(Canvas canvas, Size size) {
    if (values.length < 2) return;
    final (lo, hi) = range ?? (values.reduce(math.min), values.reduce(math.max));
    final span = math.max(hi - lo, 1e-6);
    double y(double v) => size.height - 3 - (size.height - 6) * ((v - lo) / span).clamp(0.0, 1.0);
    Offset at(int i) => Offset(size.width * i / (values.length - 1), y(values[i]));
    if (target case final t?) {
      final dash = Paint()
        ..color = HColors.textTertiary
        ..strokeWidth = 1;
      for (var x = 0.0; x < size.width; x += 8) {
        canvas.drawLine(Offset(x, y(t)), Offset(math.min(x + 4, size.width), y(t)), dash);
      }
    }
    final path = Path()..moveTo(at(0).dx, at(0).dy);
    for (var i = 1; i < values.length; i++) {
      path.lineTo(at(i).dx, at(i).dy);
    }
    final fill = Path.from(path)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(fill, Paint()..color = color.withValues(alpha: 0.12));
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeJoin = StrokeJoin.round,
    );
    canvas.drawCircle(at(values.length - 1), 3.5, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_SparkPainter old) =>
      old.values != values || old.range != range || old.target != target || old.color != color;
}
