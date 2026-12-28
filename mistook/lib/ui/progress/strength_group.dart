import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../coach/coach_service.dart';
import '../../design/design.dart';
import 'progress_screen.dart' show Sparkline;

/// "1130 to 1290": where a strength lies, two times in three.
String strengthRange(double rating, double rd) {
  int tens(double x) => (x / 10).round() * 10;
  return '${tens(rating - rd)} to ${tens(rating + rd)}';
}

/// The line under a scale's name.
String strengthDetail(Strength s) {
  final games = '${s.games} ${s.games == 1 ? 'game' : 'games'}';
  final help = s.rd == null ? '' : ' without help';
  if (s.needs > 0) {
    return 'Shown after ${s.needs + s.games} games without help. ${s.games} so far.';
  }
  return s.rd == null ? games : '${strengthRange(s.rating, s.rd!)}  ·  $games$help';
}

/// How strong the player is in games: against the app's bots, and at each
/// site and speed they have games from.
class StrengthGroup extends StatelessWidget {
  const StrengthGroup({super.key, required this.scales});
  final List<Strength> scales;

  @override
  Widget build(BuildContext context) => HGroup(
    label: 'Playing strength',
    footer: scales.length > 1 ? 'Each has its own scale: 1200 in one is not 1200 in another.' : null,
    children: [
      for (final s in scales)
        HRow(
          title: s.name,
          subtitle: strengthDetail(s),
          trailing: s.needs > 0 ? null : _Now(s),
          onTap: s.line.length < 2 ? null : () => _open(context, s),
          semanticLabel: s.needs > 0 ? null : '${s.name}, ${s.rating.round()}. ${strengthDetail(s)}${_spokenChange(s)}',
        ),
    ],
  );

  static String _spokenChange(Strength s) {
    final change = s.change?.round() ?? 0;
    return change == 0 ? '' : '. ${change > 0 ? 'Up' : 'Down'} ${change.abs()} in three months';
  }

  static Future<void> _open(BuildContext context, Strength s) {
    final values = [for (final (_, r) in s.line) r];
    final low = values.reduce(math.min).round(), high = values.reduce(math.max).round();
    final change = s.change?.round();
    return showHSheet<void>(
      context,
      title: s.name,
      subtitle: strengthDetail(s),
      builder: (_) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('${s.rating.round()}', style: HType.display),
          const SizedBox(height: HSpace.x4),
          Sparkline(values: values, height: 120),
          const SizedBox(height: HSpace.x1),
          Text(
            'Last ${values.length} days with games, between $low and $high',
            style: HType.caption.copyWith(color: HColors.textTertiary),
          ),
          const SizedBox(height: HSpace.x4),
          Text(
            [
              if (change != null && change != 0) '${change > 0 ? 'Up' : 'Down'} ${change.abs()} in three months.',
              s.rd == null
                  ? 'This is the site\'s own rating, from the games you brought in.'
                  : 'From your games without help. The true figure is in that range two times in three. '
                        'More games make it narrower, a pause makes it wider.',
            ].join(' '),
            style: HType.callout.copyWith(color: HColors.textSecondary),
          ),
        ],
      ),
    );
  }
}

class _Now extends StatelessWidget {
  const _Now(this.s);
  final Strength s;

  @override
  Widget build(BuildContext context) {
    final change = s.change?.round() ?? 0;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (change != 0) ...[
          Icon(
            change > 0 ? HIcons.trendUp : HIcons.trendDown,
            size: 14,
            color: change > 0 ? HColors.win : HColors.danger,
          ),
          const SizedBox(width: 4),
        ],
        Text('${s.rating.round()}', style: HType.headline),
      ],
    );
  }
}
