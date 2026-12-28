import 'package:material_ui/material_ui.dart';

import '../../coach/coach_service.dart';
import '../../design/design.dart';

const _days = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];

extension _MarkText on DayMark {
  String? get spoken => switch (this) {
    DayMark.kept => 'trained',
    DayMark.frozen => 'kept by a freeze',
    DayMark.off => 'a day off',
    DayMark.missed => 'no training',
    DayMark.open => 'today, still open',
    DayMark.blank => null,
  };
}

/// The seven days of this week and what became of each.
class WeekStrip extends StatelessWidget {
  const WeekStrip(this.week, {super.key, this.onFelt = false});
  final List<DayMark> week;

  /// Drawn on the green panel.
  final bool onFelt;

  @override
  Widget build(BuildContext context) => Semantics(
    // A stop of its own for a screen reader, not a part of what is around it.
    container: true,
    label:
        'This week: ${[for (final (i, m) in week.indexed)
          if (m.spoken case final s?) '${_days[i]} $s'].join(', ')}',
    excludeSemantics: true,
    child: Row(
      children: [
        for (final (i, m) in week.indexed)
          Expanded(
            child: Column(
              children: [
                Text(
                  _days[i][0],
                  textScaler: MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.4),
                  style: HType.caption.copyWith(color: onFelt ? HColors.onFeltSoft : null),
                ),
                const SizedBox(height: HSpace.x1),
                _Mark(m, onFelt: onFelt),
              ],
            ),
          ),
      ],
    ),
  );
}

class _Mark extends StatelessWidget {
  const _Mark(this.mark, {required this.onFelt});
  final DayMark mark;
  final bool onFelt;

  @override
  Widget build(BuildContext context) {
    final brass = onFelt ? HColors.onFeltBrass : HColors.brass;
    final faint = onFelt ? HColors.onFeltFaint : HColors.overlay;
    final soft = onFelt ? HColors.onFeltSoft : HColors.textSecondary;
    final on = onFelt ? const Color(0xFF26262A) : HColors.onBrass;
    final (Color? fill, Color? line, IconData? icon, Color color) = switch (mark) {
      DayMark.kept => (brass, null, HIcons.checkBold, on),
      DayMark.frozen => (faint, null, HIcons.snowflake, onFelt ? HColors.onFelt : HColors.text),
      DayMark.off => (null, null, HIcons.minus, soft),
      DayMark.missed => (faint, null, null, soft),
      DayMark.open => (null, brass, null, soft),
      DayMark.blank => (null, faint, null, soft),
    };
    return Container(
      width: 26,
      height: 26,
      decoration: BoxDecoration(
        color: fill,
        shape: BoxShape.circle,
        border: line == null ? null : Border.all(color: line, width: 2),
      ),
      child: icon == null ? null : Icon(icon, size: 14, color: color),
    );
  }
}

/// "12 days in a row".
String daysInARow(int n) => n == 1 ? 'One day' : '$n days in a row';

/// The streak: the week, what comes next, and how it is kept, with nothing
/// left to find out by losing it.
Future<void> showStreak(BuildContext context, Today t) => showHSheet<void>(
  context,
  title: t.streak.current == 0 ? 'Your streak' : daysInARow(t.streak.current),
  subtitle: t.streak.best > t.streak.current ? 'Your best so far: ${t.streak.best}' : null,
  builder: (_) => StreakDetails(today: t),
);

class StreakDetails extends StatelessWidget {
  const StreakDetails({super.key, required this.today});
  final Today today;

  @override
  Widget build(BuildContext context) {
    final t = today;
    String days(int n) => n == 1 ? 'one more day' : '$n more days';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        WeekStrip(t.week),
        const SizedBox(height: HSpace.x6),
        HGroup(
          children: [
            if (t.streak.current > 0)
              HRow(
                leading: Icon(HIcons.flag, color: HColors.text),
                title: 'Next mark: ${t.milestone} days',
                subtitle: 'In ${days(t.milestone - t.streak.current)}',
              ),
            HRow(
              leading: Icon(HIcons.snowflake, color: HColors.text),
              title: switch (t.freezes) {
                0 => 'No freeze saved',
                1 => 'One freeze saved',
                final n => '$n freezes saved',
              },
              subtitle: t.freezeIn == null
                  ? 'You have as many as there can be. Each keeps the streak over a day you miss.'
                  : 'The next comes with ${days(t.freezeIn!)} of training. Each keeps the streak over a day you miss.',
            ),
            HRow(
              leading: Icon(HIcons.calendar, color: HColors.text),
              title: '${t.daysMet} ${t.daysMet == 1 ? 'day' : 'days'} trained in all',
              subtitle: 'These stay, whatever happens to a streak.',
            ),
          ],
        ),
        const SizedBox(height: HSpace.x4),
        Text(
          'A day counts when you finish its session, however short, or reach your XP goal. '
          'The days off in your plan never break it.',
          style: HType.caption,
        ),
      ],
    );
  }
}

/// This week against your own weeks, which is the only race here.
class RaceView extends StatelessWidget {
  const RaceView(this.race, {super.key});
  final Race race;

  static String title(Race r) {
    final xp = r.xp.toInt(), usual = r.usual?.toInt(), best = r.best?.toInt();
    return switch ((usual, best)) {
      (null, _) || (_, null) => 'Your first full week',
      (_, final b?) when xp > b => 'Your best week yet',
      (final u?, final b?) when xp >= u => b - xp == 0 ? 'Level with your best week' : '${b - xp} XP to your best week',
      (final u?, _) => '${u - xp} XP to your usual week',
    };
  }

  @override
  Widget build(BuildContext context) {
    final r = race;
    final xp = r.xp.toInt(), usual = r.usual?.toInt(), best = r.best?.toInt();
    final left = r.daysLeft == 1 ? 'last day' : '${r.daysLeft} days left';
    final detail = [
      '$xp XP',
      if (usual != null) 'usual $usual',
      if (best != null && best != usual) 'best $best',
      left,
    ].join('  ·  ');
    final most = [xp, ?usual, ?best, 1].reduce((a, b) => a > b ? a : b) * 1.04;
    return MergeSemantics(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title(r), style: HType.headline),
          const SizedBox(height: HSpace.x3),
          ExcludeSemantics(
            child: SizedBox(
              height: 14,
              width: double.infinity,
              child: TweenAnimationBuilder<double>(
                tween: Tween(begin: 0, end: xp / most),
                duration: HMotion.of(context, HMotion.countUp),
                curve: Curves.easeOutCubic,
                builder: (context, v, _) => CustomPaint(
                  painter: _RacePainter(v, usual == null ? null : usual / most, best == null ? null : best / most),
                ),
              ),
            ),
          ),
          const SizedBox(height: HSpace.x2),
          Text(detail, style: HType.caption),
        ],
      ),
    );
  }
}

class _RacePainter extends CustomPainter {
  _RacePainter(this.at, this.usual, this.best);
  final double at;
  final double? usual, best;
  final HPalette palette = HColors.palette;

  @override
  void paint(Canvas canvas, Size size) {
    RRect bar(double to) =>
        RRect.fromLTRBR(0, 3, (size.width * to).clamp(8, size.width), size.height - 3, const Radius.circular(4));
    canvas.drawRRect(bar(1), Paint()..color = HColors.overlay);
    if (at > 0) canvas.drawRRect(bar(at), Paint()..color = HColors.brass);
    for (final mark in {?usual, ?best}) {
      final x = size.width * mark;
      canvas
        ..drawRect(Rect.fromLTRB(x - 3, 0, x + 3, size.height), Paint()..color = HColors.surface)
        ..drawRRect(
          RRect.fromLTRBR(x - 1.5, 0, x + 1.5, size.height, const Radius.circular(1.5)),
          Paint()..color = HColors.text,
        );
    }
  }

  @override
  bool shouldRepaint(_RacePainter old) =>
      old.at != at || old.usual != usual || old.best != best || old.palette != palette;
}
