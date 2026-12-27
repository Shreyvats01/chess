import 'package:dartchess/dartchess.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'tokens.dart';

/// A number that counts up once when first shown (instant with reduced
/// motion).
class CountUp extends StatelessWidget {
  const CountUp({super.key, required this.value, required this.format, required this.style, this.semanticsLabel});

  final double value;
  final String Function(double v) format;
  final TextStyle style;
  final String? semanticsLabel;

  @override
  Widget build(BuildContext context) => Semantics(
    label: semanticsLabel ?? format(value),
    excludeSemantics: true,
    child: TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: value),
      duration: HMotion.of(context, HMotion.countUp),
      curve: Curves.easeOutExpo,
      builder: (context, v, _) => Text(format(v), style: style),
    ),
  );
}

/// A small square showing which side a player had.
class SideSwatch extends StatelessWidget {
  const SideSwatch(this.side, {super.key, this.size = 12});
  final Side side;
  final double size;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      color: side == Side.white ? HColors.whiteSide : HColors.blackSide,
      borderRadius: BorderRadius.circular(size * 0.28),
      border: Border.all(color: HColors.isDark && side == Side.white ? Colors.transparent : HColors.hairlineStrong),
    ),
  );
}

enum GameOutcome { win, loss, draw, unknown }

/// The outcome for [side] from a PGN result ("1-0", "0-1", "1/2-1/2").
GameOutcome outcomeFor(String result, Side side) => switch (result) {
  '1-0' => side == Side.white ? GameOutcome.win : GameOutcome.loss,
  '0-1' => side == Side.black ? GameOutcome.win : GameOutcome.loss,
  '1/2-1/2' => GameOutcome.draw,
  _ => GameOutcome.unknown,
};

extension GameOutcomeText on GameOutcome {
  String get label => switch (this) {
    GameOutcome.win => 'Won',
    GameOutcome.loss => 'Lost',
    GameOutcome.draw => 'Draw',
    GameOutcome.unknown => 'Unfinished',
  };

  Color get color => switch (this) {
    GameOutcome.win => HColors.win,
    GameOutcome.loss => HColors.loss,
    GameOutcome.draw => HColors.draw,
    GameOutcome.unknown => HColors.textTertiary,
  };
}

/// "● Won": a result dot and word.
class ResultMark extends StatelessWidget {
  const ResultMark(this.outcome, {super.key, this.style});
  final GameOutcome outcome;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(
        width: 7,
        height: 7,
        decoration: BoxDecoration(color: outcome.color, shape: BoxShape.circle),
      ),
      const SizedBox(width: 6),
      Text(outcome.label, style: style ?? HType.caption),
    ],
  );
}

/// Light haptics tied to meaning.
abstract final class Haptics {
  /// Told by the settings; off means nothing in the app vibrates.
  static bool enabled = true;

  static void step() => enabled ? HapticFeedback.selectionClick() : null;
  static void error() => enabled ? HapticFeedback.lightImpact() : null;
  static void brilliant() => enabled ? HapticFeedback.mediumImpact() : null;
}

/// A quiet surface block (no shadow).
class HSurface extends StatelessWidget {
  const HSurface({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(HSpace.x4),
    this.onTap,
    this.color,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;
  final Color? color;

  @override
  Widget build(BuildContext context) => Material(
    color: color ?? HColors.surface,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(HRadius.card),
      side: BorderSide(color: HColors.hairline),
    ),
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: onTap,
      highlightColor: HColors.press,
      splashColor: HColors.press,
      child: Padding(padding: padding, child: child),
    ),
  );
}

/// The green panel: the one thing a screen is about. Squares of a board
/// fade in from its corner.
class HFelt extends StatelessWidget {
  const HFelt({super.key, required this.child, this.padding = const EdgeInsets.all(HSpace.x5), this.onTap});

  final Widget child;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Material(
    color: HColors.felt,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(HRadius.panel)),
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: onTap,
      splashColor: HColors.onFeltFaint,
      highlightColor: HColors.onFeltFaint,
      child: CustomPaint(
        painter: const _FeltSquares(),
        child: Padding(padding: padding, child: child),
      ),
    ),
  );
}

class _FeltSquares extends CustomPainter {
  const _FeltSquares();

  @override
  void paint(Canvas canvas, Size size) {
    const cell = 34.0;
    const reach = 7;
    for (var x = 0; x < reach; x++) {
      for (var y = 0; y * cell < size.height; y++) {
        if ((x + y).isEven) continue;
        final fade = 1 - (x + y * 0.8) / reach;
        if (fade <= 0) continue;
        canvas.drawRect(
          Rect.fromLTWH(size.width - (x + 1) * cell, y * cell, cell, cell),
          Paint()..color = Colors.white.withValues(alpha: 0.055 * fade),
        );
      }
    }
  }

  @override
  bool shouldRepaint(_FeltSquares old) => false;
}

/// How far a few short pages are.
class HDots extends StatelessWidget {
  const HDots({super.key, required this.index, required this.count});
  final int index, count;

  @override
  Widget build(BuildContext context) => Semantics(
    label: 'Step ${index + 1} of $count',
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < count; i++)
          AnimatedContainer(
            duration: HMotion.of(context, HMotion.coach),
            margin: const EdgeInsets.symmetric(horizontal: 3),
            width: i == index ? 18 : 6,
            height: 6,
            decoration: BoxDecoration(
              color: i <= index ? HColors.accent : HColors.overlay,
              borderRadius: BorderRadius.circular(3),
            ),
          ),
      ],
    ),
  );
}

/// Relative date for lists: "Today", "Yesterday", "3d", "Mar 4", "2024".
String relativeDate(DateTime d, {DateTime? now}) {
  final n = now ?? DateTime.now();
  final today = DateTime(n.year, n.month, n.day);
  final day = DateTime(d.year, d.month, d.day);
  final days = today.difference(day).inDays;
  if (days <= 0) return 'Today';
  if (days == 1) return 'Yesterday';
  if (days < 7) return '${days}d ago';
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  if (d.year == n.year) return '${months[d.month - 1]} ${d.day}';
  return '${months[d.month - 1]} ${d.day}, ${d.year}';
}

/// Two buttons side by side, or one above the other when the text is too
/// large for that.
class HPair extends StatelessWidget {
  const HPair(this.first, this.second, {super.key});
  final Widget first;
  final Widget second;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, c) => c.maxWidth < MediaQuery.textScalerOf(context).scale(270)
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              first,
              const SizedBox(height: HSpace.x2),
              second,
            ],
          )
        : Row(
            children: [
              Expanded(child: first),
              const SizedBox(width: HSpace.x3),
              Expanded(child: second),
            ],
          ),
  );
}
