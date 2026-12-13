import 'dart:math' as math;

import 'package:dartchess/dartchess.dart';
import 'package:material_ui/material_ui.dart';
import 'package:review_core/review_core.dart';

import '../../settings/settings.dart';
import '../../theme/palette.dart';

/// White's share of the bar: the neutral win-probability curve.
double whiteShare(Eval e, ReviewConfig config) =>
    e.expectedPoints(Side.white, k: config.winProbability.k, cpClamp: config.winProbability.cpClamp);

String evalLabel(Eval e, EvalFormat format, ReviewConfig config, {bool short = true}) {
  if (format == EvalFormat.winPercent && e.mate == null) {
    return '${(100 * whiteShare(e, config)).round()}%';
  }
  return short ? formatEvalShort(e) : formatEval(e);
}

/// The vertical evaluation bar beside the board. Fills white from the
/// bottom (or top when flipped) and animates over 200 ms.
class EvalBar extends StatelessWidget {
  const EvalBar({super.key, required this.eval, required this.config, required this.orientation, required this.format, this.width = 22});

  final Eval eval;
  final ReviewConfig config;
  final Side orientation;
  final EvalFormat format;
  final double width;

  @override
  Widget build(BuildContext context) {
    final share = whiteShare(eval, config).clamp(0.02, 0.98);
    final whiteAhead = (eval.mate != null ? (eval.mate! > 0 || eval.matedSide == Side.black) : (eval.cp ?? 0) >= 0);
    final label = evalLabel(eval, format, config);
    return Semantics(
      label: 'Evaluation ${describeEval(eval)}',
      excludeSemantics: true,
      child: SizedBox(
        width: width,
        child: TweenAnimationBuilder<double>(
          tween: Tween(end: share),
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
          builder: (context, v, _) {
            final whiteAtBottom = orientation == Side.white;
            return ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: Stack(children: [
                Container(color: const Color(0xFF403F3D)),
                Align(
                  alignment: whiteAtBottom ? Alignment.bottomCenter : Alignment.topCenter,
                  child: FractionallySizedBox(heightFactor: v, child: Container(color: const Color(0xFFF2F2F0))),
                ),
                Align(
                  alignment: (whiteAhead == whiteAtBottom) ? Alignment.bottomCenter : Alignment.topCenter,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: FittedBox(
                      child: Text(
                        label,
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w800,
                          color: whiteAhead ? const Color(0xFF333333) : const Color(0xFFEDEDED),
                        ),
                      ),
                    ),
                  ),
                ),
              ]),
            );
          },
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

  int _plyAt(double x, double width) {
    final n = evals.length - 1;
    if (n <= 0) return 0;
    return (x / width * n).round().clamp(0, n);
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: 'Evaluation graph. Tap to open a move.',
      child: SizedBox(
        height: height,
        child: LayoutBuilder(builder: (context, c) {
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: onSelect == null ? null : (d) => onSelect!(_plyAt(d.localPosition.dx, c.maxWidth)),
            onHorizontalDragUpdate: onSelect == null ? null : (d) => onSelect!(_plyAt(d.localPosition.dx, c.maxWidth)),
            child: CustomPaint(
              size: Size(c.maxWidth, height),
              painter: _GraphPainter(evals, classes, selectedPly, showDots, phaseMarks),
            ),
          );
        }),
      ),
    );
  }
}

class _GraphPainter extends CustomPainter {
  _GraphPainter(this.evals, this.classes, this.selected, this.showDots, this.phaseMarks);
  final List<Eval> evals;
  final List<MoveClass> classes;
  final int? selected;
  final bool showDots;
  final List<int> phaseMarks;

  static const _dotClasses = {MoveClass.brilliant, MoveClass.great, MoveClass.miss, MoveClass.mistake, MoveClass.blunder};

  double _y(Eval e, double h) {
    final pawns = e.pawnsFor(Side.white, mateCap: 8).clamp(-8.0, 8.0);
    return h / 2 - pawns / 8 * (h / 2);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    canvas.drawRect(Offset.zero & size, Paint()..color = Palette.graphBlack);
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
    canvas.drawPath(area, Paint()..color = Palette.graphWhite);
    canvas.drawLine(Offset(0, h / 2), Offset(w, h / 2), Paint()..color = const Color(0x55888888)..strokeWidth = 1);
    for (final m in phaseMarks) {
      final px = x(m);
      canvas.drawLine(Offset(px, 0), Offset(px, h), Paint()..color = const Color(0x557C6CF2)..strokeWidth = 1);
    }
    if (selected != null) {
      final px = x(selected!.clamp(0, n));
      canvas.drawLine(Offset(px, 0), Offset(px, h), Paint()..color = Palette.accent..strokeWidth = 2);
    }
    if (!showDots) return;
    for (var ply = 1; ply <= n && ply <= classes.length; ply++) {
      final c = classes[ply - 1];
      if (!_dotClasses.contains(c)) continue;
      final p = Offset(x(ply), _y(evals[ply], h));
      canvas.drawCircle(p, 4.5, Paint()..color = const Color(0xFF1E1F22));
      canvas.drawCircle(p, 3.5, Paint()..color = Palette.of(c));
    }
  }

  @override
  bool shouldRepaint(_GraphPainter old) =>
      old.evals != evals || old.classes != classes || old.selected != selected || old.showDots != showDots;
}

/// The coach's speech bubble with the app's mark as the avatar.
class CoachBubble extends StatelessWidget {
  const CoachBubble({super.key, required this.child, this.avatar = true});
  final Widget child;
  final bool avatar;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      if (avatar) ...[const HindsightMark(size: 40), const SizedBox(width: 10)],
      Expanded(
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: Palette.surfaceHigh,
            borderRadius: BorderRadius.only(
              topLeft: Radius.circular(avatar ? 4 : 14),
              topRight: const Radius.circular(14),
              bottomLeft: const Radius.circular(14),
              bottomRight: const Radius.circular(14),
            ),
          ),
          child: child,
        ),
      ),
    ],
  );
}

/// Hindsight's mark: a violet tile with a rewind arc circling a pawn.
class HindsightMark extends StatelessWidget {
  const HindsightMark({super.key, this.size = 36});
  final double size;

  @override
  Widget build(BuildContext context) => Semantics(
    label: 'Hindsight',
    excludeSemantics: true,
    child: CustomPaint(size: Size.square(size), painter: _MarkPainter()),
  );
}

class _MarkPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width;
    final rect = Offset.zero & size;
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, Radius.circular(s * 0.26)),
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF8D7EF7), Color(0xFF5140C8)],
        ).createShader(rect),
    );
    final c = Offset(s / 2, s / 2);
    final arc = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = s * 0.075
      ..strokeCap = StrokeCap.round;
    final r = s * 0.31;
    // An almost-full circle running anticlockwise: looking back.
    canvas.drawArc(Rect.fromCircle(center: c, radius: r), -math.pi * 0.35, -math.pi * 1.55, false, arc);
    final tipAngle = -math.pi * 0.35 - math.pi * 1.55;
    final tip = c + Offset(math.cos(tipAngle), math.sin(tipAngle)) * r;
    final head = Path()
      ..moveTo(tip.dx - s * 0.02, tip.dy - s * 0.11)
      ..lineTo(tip.dx + s * 0.11, tip.dy + s * 0.01)
      ..lineTo(tip.dx - s * 0.06, tip.dy + s * 0.07)
      ..close();
    canvas.drawPath(head, Paint()..color = Colors.white);
    // Pawn.
    final fill = Paint()..color = Colors.white;
    canvas.drawCircle(c + Offset(0, -s * 0.09), s * 0.07, fill);
    final body = Path()
      ..moveTo(c.dx - s * 0.05, c.dy - s * 0.02)
      ..lineTo(c.dx + s * 0.05, c.dy - s * 0.02)
      ..lineTo(c.dx + s * 0.1, c.dy + s * 0.13)
      ..lineTo(c.dx - s * 0.1, c.dy + s * 0.13)
      ..close();
    canvas.drawPath(body, fill);
  }

  @override
  bool shouldRepaint(_MarkPainter old) => false;
}
