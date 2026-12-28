import 'package:dartchess/dartchess.dart';
import 'package:material_ui/material_ui.dart';

/// Hindsight's two original piece sets, drawn from vector paths on a
/// 100 × 100 grid. Set 0 "Facet" is shaded with a darker right half; set 1
/// "Linear" is flat with a heavier outline and engraved detail lines.
const pieceSetNames = ['Facet', 'Linear'];

Path _base() => Path()..addRRect(RRect.fromLTRBR(24, 76, 76, 88, const Radius.circular(4)));

Path _pawn() => Path()
  ..addOval(Rect.fromCircle(center: const Offset(50, 29), radius: 12))
  ..moveTo(41, 42)
  ..lineTo(59, 42)
  ..quadraticBezierTo(61, 60, 68, 76)
  ..lineTo(32, 76)
  ..quadraticBezierTo(39, 60, 41, 42)
  ..close()
  ..addPath(_base(), Offset.zero);

Path _rook() => Path()
  ..moveTo(28, 18)
  ..lineTo(37, 18)
  ..lineTo(37, 25)
  ..lineTo(45, 25)
  ..lineTo(45, 18)
  ..lineTo(55, 18)
  ..lineTo(55, 25)
  ..lineTo(63, 25)
  ..lineTo(63, 18)
  ..lineTo(72, 18)
  ..lineTo(72, 36)
  ..lineTo(65, 40)
  ..lineTo(67, 76)
  ..lineTo(33, 76)
  ..lineTo(35, 40)
  ..lineTo(28, 36)
  ..close()
  ..addPath(_base(), Offset.zero);

Path _knight() => Path()
  ..moveTo(31, 76)
  ..lineTo(69, 76)
  ..cubicTo(71, 58, 70, 38, 60, 26)
  ..cubicTo(55, 20, 49, 16, 44, 14)
  ..lineTo(42, 22)
  ..cubicTo(34, 26, 26, 38, 22, 48)
  ..lineTo(28, 56)
  ..lineTo(36, 52)
  ..lineTo(46, 47)
  ..cubicTo(44, 58, 34, 64, 31, 76)
  ..close()
  ..addPath(_base(), Offset.zero);

Path _bishop() => Path()
  ..addOval(Rect.fromCircle(center: const Offset(50, 14), radius: 6))
  ..moveTo(50, 20)
  ..cubicTo(64, 30, 72, 46, 62, 62)
  ..lineTo(64, 76)
  ..lineTo(36, 76)
  ..lineTo(38, 62)
  ..cubicTo(28, 46, 36, 30, 50, 20)
  ..close()
  ..addPath(_base(), Offset.zero);

Path _queen() {
  final p = Path()
    ..moveTo(32, 76)
    ..lineTo(68, 76)
    ..lineTo(76, 30)
    ..lineTo(64, 50)
    ..lineTo(60, 22)
    ..lineTo(50, 46)
    ..lineTo(40, 22)
    ..lineTo(36, 50)
    ..lineTo(24, 30)
    ..close();
  for (final c in const [Offset(24, 27), Offset(40, 19), Offset(60, 19), Offset(76, 27)]) {
    p.addOval(Rect.fromCircle(center: c, radius: 5));
  }
  p.addOval(Rect.fromCircle(center: const Offset(50, 40), radius: 5));
  return p..addPath(_base(), Offset.zero);
}

Path _king() => Path()
  ..addRect(const Rect.fromLTRB(46, 8, 54, 30))
  ..addRect(const Rect.fromLTRB(39, 14, 61, 22))
  ..moveTo(32, 76)
  ..lineTo(68, 76)
  ..lineTo(72, 50)
  ..cubicTo(78, 38, 64, 28, 50, 38)
  ..cubicTo(36, 28, 22, 38, 28, 50)
  ..close()
  ..addPath(_base(), Offset.zero);

final Map<Role, Path> _paths = {
  Role.pawn: _pawn(),
  Role.knight: _knight(),
  Role.bishop: _bishop(),
  Role.rook: _rook(),
  Role.queen: _queen(),
  Role.king: _king(),
};

/// The outline of a piece on its 100 × 100 grid, for drawings that need one
/// without the board's shading.
Path piecePath(Role role) => _paths[role]!;

/// Detail strokes drawn over the silhouette (in the outline colour).
List<(Offset, Offset)> _details(Role role) => switch (role) {
  Role.pawn => const [(Offset(36, 70), Offset(64, 70))],
  Role.rook => const [(Offset(35, 40), Offset(65, 40)), (Offset(34, 70), Offset(66, 70))],
  Role.knight => const [(Offset(44, 22), Offset(52, 40))],
  Role.bishop => const [(Offset(46, 36), Offset(57, 48)), (Offset(38, 62), Offset(62, 62))],
  Role.queen => const [(Offset(32, 66), Offset(68, 66))],
  Role.king => const [(Offset(30, 64), Offset(70, 64)), (Offset(50, 38), Offset(50, 64))],
};

class PiecePainter extends CustomPainter {
  const PiecePainter(this.piece, {this.set = 0, this.opacity = 1});

  final Piece piece;
  final int set;
  final double opacity;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.shortestSide / 100;
    canvas.save();
    canvas.translate((size.width - 100 * scale) / 2, (size.height - 100 * scale) / 2);
    canvas.scale(scale);
    final path = _paths[piece.role]!;
    final white = piece.color == Side.white;
    final fill = white ? const Color(0xFFF7F5F0) : const Color(0xFF2F2D2B);
    final line = white ? const Color(0xFF26262A) : const Color(0xFF0D0D0E);
    final detail = white ? const Color(0xFF26262A) : const Color(0xFFCFC9BD);
    Color a(Color c) => c.withValues(alpha: c.a * opacity);

    // Soft drop shadow so pieces read on both square colours.
    canvas.drawPath(
      path.shift(const Offset(0, 2.5)),
      Paint()
        ..color = a(const Color(0x40000000))
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2),
    );
    canvas.drawPath(path, Paint()..color = a(fill));
    if (set == 0) {
      canvas.save();
      canvas.clipPath(path);
      canvas.drawRect(
        const Rect.fromLTRB(50, 0, 100, 100),
        Paint()..color = a(white ? const Color(0x1F2B2A3A) : const Color(0x26FFFFFF)),
      );
      canvas.restore();
    }
    final stroke = Paint()
      ..color = a(line)
      ..style = PaintingStyle.stroke
      ..strokeWidth = set == 0 ? 2.6 : 4.2
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;
    canvas.drawPath(path, stroke);
    final detailPaint = Paint()
      ..color = a(detail)
      ..strokeWidth = set == 0 ? 2.2 : 3
      ..strokeCap = StrokeCap.round;
    for (final (from, to) in _details(piece.role)) {
      canvas.drawLine(from, to, detailPaint);
    }
    if (piece.role == Role.knight) {
      canvas.drawCircle(const Offset(47, 29), 3, Paint()..color = a(detail));
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(PiecePainter old) => old.piece != piece || old.set != set || old.opacity != opacity;
}

class PieceView extends StatelessWidget {
  const PieceView(this.piece, {super.key, this.set = 0, this.size, this.opacity = 1});
  final Piece piece;
  final int set;
  final double? size;
  final double opacity;

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: size == null ? Size.infinite : Size.square(size!),
    painter: PiecePainter(piece, set: set, opacity: opacity),
  );
}
