import 'dart:math' as math;

import 'package:dartchess/dartchess.dart';
import 'package:material_ui/material_ui.dart';
import 'package:review_core/review_core.dart';

import '../../design/design.dart';
import '../../settings/settings.dart';

/// White's share of the bar: the neutral win-probability curve.
double whiteShare(Eval e, ReviewConfig config) =>
    e.expectedPoints(Side.white, k: config.winProbability.k, cpClamp: config.winProbability.cpClamp);

String evalLabel(Eval e, EvalFormat format, ReviewConfig config, {bool short = true}) {
  if (format == EvalFormat.winPercent && e.mate == null) {
    return '${(100 * whiteShare(e, config)).round()}%';
  }
  return short ? formatEvalShort(e) : formatEval(e);
}

/// The slim evaluation bar beside the board: ivory for White, graphite for
/// Black, easing to each new value.
class EvalBar extends StatelessWidget {
  const EvalBar({super.key, required this.eval, required this.config, required this.orientation, this.width = 8});

  final Eval eval;
  final ReviewConfig config;
  final Side orientation;
  final double width;

  @override
  Widget build(BuildContext context) {
    final share = whiteShare(eval, config).clamp(0.03, 0.97);
    return Semantics(
      label: 'Evaluation ${describeEval(eval)}',
      excludeSemantics: true,
      child: SizedBox(
        width: width,
        child: TweenAnimationBuilder<double>(
          tween: Tween(end: share),
          duration: HMotion.of(context, HMotion.evalBar),
          curve: Curves.easeOutCubic,
          builder: (context, v, _) => ClipRRect(
            borderRadius: BorderRadius.circular(width / 2),
            child: Stack(
              children: [
                Positioned.fill(child: ColoredBox(color: HColors.blackSide)),
                Align(
                  alignment: orientation == Side.white ? Alignment.bottomCenter : Alignment.topCenter,
                  child: FractionallySizedBox(
                    heightFactor: v,
                    widthFactor: 1,
                    child: const ColoredBox(color: HColors.whiteSide),
                  ),
                ),
                // A hairline at the midpoint so small edges are readable.
                const Align(
                  child: SizedBox(
                    height: 1,
                    width: double.infinity,
                    child: ColoredBox(color: Color(0x40000000)),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The evaluation along the top of a full-width board: White's share from
/// the left, with the number on the side that is better.
class EvalStrip extends StatelessWidget {
  const EvalStrip({super.key, required this.eval, required this.config, required this.text, this.height = 18});

  final Eval eval;
  final ReviewConfig config;
  final String text;
  final double height;

  @override
  Widget build(BuildContext context) {
    final share = whiteShare(eval, config).clamp(0.04, 0.96);
    final white = share >= 0.5;
    return Semantics(
      label: 'Evaluation ${describeEval(eval)}',
      excludeSemantics: true,
      child: SizedBox(
        height: height,
        child: TweenAnimationBuilder<double>(
          tween: Tween(end: share),
          duration: HMotion.of(context, HMotion.evalBar),
          curve: Curves.easeOutCubic,
          builder: (context, v, child) => Stack(
            children: [
              Positioned.fill(child: ColoredBox(color: HColors.graphBlack)),
              Align(
                alignment: Alignment.centerLeft,
                child: FractionallySizedBox(
                  widthFactor: v,
                  heightFactor: 1,
                  child: const ColoredBox(color: HColors.whiteSide),
                ),
              ),
              child!,
            ],
          ),
          child: Align(
            alignment: white ? Alignment.centerLeft : Alignment.centerRight,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: HSpace.x2),
              child: Text(
                text,
                textScaler: TextScaler.noScaling,
                style: HType.caption.copyWith(
                  fontSize: 11.5,
                  height: 1.1,
                  fontWeight: FontWeight.w700,
                  color: white ? HPalette.light.text : Colors.white,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The evaluation graph: White's area above the midline, Black's below,
/// clamped to ±8 pawns, with dots on notable moves. Tapping or dragging
/// reports the ply under the finger.
class EvalGraph extends StatelessWidget {
  const EvalGraph({
    super.key,
    required this.evals,
    required this.classes,
    this.selectedPly,
    this.onSelect,
    this.height = 120,
    this.showDots = true,
    this.phaseMarks = const [],
    this.radius = 10,
  });

  /// Evaluations of P0 … Pn (White's view).
  final List<Eval> evals;

  /// Classification of each ply (index 0 = ply 1).
  final List<MoveClass> classes;
  final int? selectedPly;
  final void Function(int ply)? onSelect;
  final double height;
  final bool showDots;
  final List<int> phaseMarks;
  final double radius;

  int _plyAt(double x, double width) {
    final n = evals.length - 1;
    if (n <= 0) return 0;
    return (x / width * n).round().clamp(0, n);
  }

  @override
  Widget build(BuildContext context) => Semantics(
    label: onSelect == null ? 'Evaluation graph' : 'Evaluation graph. Tap to open a move.',
    child: SizedBox(
      height: height,
      child: LayoutBuilder(
        builder: (context, c) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: onSelect == null ? null : (d) => onSelect!(_plyAt(d.localPosition.dx, c.maxWidth)),
          onHorizontalDragUpdate: onSelect == null ? null : (d) => onSelect!(_plyAt(d.localPosition.dx, c.maxWidth)),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(radius),
            child: DecoratedBox(
              position: DecorationPosition.foreground,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(radius),
                border: Border.all(color: HColors.hairlineStrong),
              ),
              child: CustomPaint(
                size: Size(c.maxWidth, height),
                painter: _GraphPainter(evals, classes, selectedPly, showDots, phaseMarks),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

class _GraphPainter extends CustomPainter {
  _GraphPainter(this.evals, this.classes, this.selected, this.showDots, this.phaseMarks);
  final List<Eval> evals;
  final List<MoveClass> classes;
  final int? selected;
  final bool showDots;
  final List<int> phaseMarks;

  final HPalette palette = HColors.palette;

  static const _dotClasses = {
    MoveClass.brilliant,
    MoveClass.great,
    MoveClass.miss,
    MoveClass.mistake,
    MoveClass.blunder,
  };

  double _y(Eval e, double h) {
    final pawns = e.pawnsFor(Side.white, mateCap: 8).clamp(-8.0, 8.0);
    // A gentle curve: small edges stay visible, big ones don't flatten.
    final t = pawns.sign * (1 - math.exp(-pawns.abs() / 3)) / (1 - math.exp(-8 / 3));
    return h / 2 - t * (h / 2 - 3);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    canvas.drawRect(Offset.zero & size, Paint()..color = HColors.graphBlack);
    final n = evals.length - 1;
    if (n < 1) return;
    double x(int i) => i / n * w;
    final area = Path()..moveTo(0, h);
    for (var i = 0; i <= n; i++) {
      area.lineTo(x(i), _y(evals[i], h));
    }
    area
      ..lineTo(w, h)
      ..close();
    canvas.drawPath(area, Paint()..color = HColors.graphWhite);
    canvas.drawLine(
      Offset(0, h / 2),
      Offset(w, h / 2),
      Paint()
        ..color = const Color(0x55808C86)
        ..strokeWidth = 1,
    );
    for (final m in phaseMarks) {
      final px = x(m);
      _dashed(canvas, Offset(px, 0), Offset(px, h), const Color(0x73808C86));
    }
    if (selected != null) {
      final px = x(selected!.clamp(0, n));
      canvas.drawLine(
        Offset(px, 0),
        Offset(px, h),
        Paint()
          ..color = HColors.brass
          ..strokeWidth = 1.5,
      );
    }
    if (!showDots) return;
    for (var ply = 1; ply <= n && ply <= classes.length; ply++) {
      final c = classes[ply - 1];
      if (!_dotClasses.contains(c)) continue;
      final p = Offset(x(ply), _y(evals[ply], h).clamp(5.0, h - 5));
      canvas.drawCircle(p, 5, Paint()..color = HColors.bg);
      canvas.drawCircle(p, 3.6, Paint()..color = HColors.ofClass(c));
    }
  }

  void _dashed(Canvas canvas, Offset a, Offset b, Color color) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1;
    const dash = 3.0, gap = 3.0;
    var y = a.dy;
    while (y < b.dy) {
      canvas.drawLine(Offset(a.dx, y), Offset(a.dx, math.min(y + dash, b.dy)), paint);
      y += dash + gap;
    }
  }

  @override
  bool shouldRepaint(_GraphPainter old) =>
      old.evals != evals ||
      old.classes != classes ||
      old.selected != selected ||
      old.showDots != showDots ||
      old.palette != palette;
}

/// Hindsight's mark: a white ring that runs backwards around a pawn, on
/// green.
class HindsightMark extends StatelessWidget {
  const HindsightMark({super.key, this.size = 36, this.tile = true});
  final double size;

  /// Draw the green tile behind the mark.
  final bool tile;

  @override
  Widget build(BuildContext context) => Semantics(
    label: 'Hindsight',
    excludeSemantics: true,
    child: CustomPaint(size: Size.square(size), painter: _MarkPainter(tile)),
  );
}

class _MarkPainter extends CustomPainter {
  _MarkPainter(this.tile);
  final bool tile;
  final HPalette palette = HColors.palette;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width;
    if (tile) {
      final rect = Offset.zero & size;
      canvas.drawRRect(RRect.fromRectAndRadius(rect, Radius.circular(s * 0.28)), Paint()..color = HColors.felt);
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect.deflate(0.5), Radius.circular(s * 0.28)),
        Paint()
          ..color = HColors.hairline
          ..style = PaintingStyle.stroke,
      );
    }
    paintHindsightGlyph(canvas, Offset(s / 2, s / 2), s * (tile ? 1 : 1.25), tile ? HColors.onFelt : HColors.text);
  }

  @override
  bool shouldRepaint(_MarkPainter old) => old.tile != tile || old.palette != palette;
}

/// The glyph alone (shared with the icon generator's geometry).
void paintHindsightGlyph(Canvas canvas, Offset c, double s, Color color) {
  final r = s * 0.29;
  final ring = Paint()
    ..color = color
    ..style = PaintingStyle.stroke
    ..strokeWidth = s * 0.06
    ..strokeCap = StrokeCap.round;
  // The ring starts at one o'clock and runs anticlockwise, leaving a gap.
  const start = -math.pi * 0.36;
  const sweep = -math.pi * 1.62;
  canvas.drawArc(Rect.fromCircle(center: c, radius: r), start, sweep, false, ring);
  final end = c + Offset(math.cos(start + sweep), math.sin(start + sweep)) * r;
  canvas.drawCircle(end, s * 0.055, Paint()..color = color);
  // Pawn.
  final fill = Paint()..color = color;
  canvas.drawCircle(c + Offset(0, -s * 0.085), s * 0.062, fill);
  // The body starts where it meets the head, or a step shows at the neck.
  final body = Path()
    ..moveTo(c.dx - s * 0.04, c.dy - s * 0.0382)
    ..lineTo(c.dx + s * 0.04, c.dy - s * 0.0382)
    ..quadraticBezierTo(c.dx + s * 0.045, c.dy + s * 0.06, c.dx + s * 0.095, c.dy + s * 0.115)
    ..lineTo(c.dx - s * 0.095, c.dy + s * 0.115)
    ..quadraticBezierTo(c.dx - s * 0.045, c.dy + s * 0.06, c.dx - s * 0.04, c.dy - s * 0.0382)
    ..close();
  canvas.drawPath(body, fill);
  canvas.drawRRect(
    RRect.fromRectAndRadius(
      Rect.fromCenter(center: c + Offset(0, s * 0.13), width: s * 0.22, height: s * 0.035),
      Radius.circular(s * 0.02),
    ),
    fill,
  );
}
