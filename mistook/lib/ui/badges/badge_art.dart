import 'dart:math' as math;

import 'package:dartchess/dartchess.dart' show Role;
import 'package:material_ui/material_ui.dart';

import '../../coach/coach_service.dart';
import '../../design/design.dart';
import '../widgets/board/pieces.dart';

/// The badges' own pictures, drawn from vector paths on a 100 × 100 grid like
/// the pieces. A picture shows what its badge is about, so that it can be told
/// from the others without reading; the frame around it shows how far it is.

/// The middle of the frame, and how far it reaches. The rank stands below it.
const _mid = Offset(50, 45);
const _reach = 42.0;

const _ivory = Color(0xFFF7F5F0);
const _ink = Color(0xFF26262A);
const _dark = Color(0xFF3A3734);
const _gold = Color(0xFFE3B256);

// ------------------------------------------------------------- frames ---

Path _polar(double r, int lobes, double depth) {
  final p = Path();
  const n = 180;
  for (var i = 0; i <= n; i++) {
    final a = 2 * math.pi * i / n;
    final at = _mid + Offset.fromDirection(a - math.pi / 2, r * (1 - depth + depth * math.cos(lobes * a)));
    i == 0 ? p.moveTo(at.dx, at.dy) : p.lineTo(at.dx, at.dy);
  }
  return p..close();
}

/// A polygon with round corners that starts in the middle of its first side.
Path _rounded(List<Offset> corners, double radius) {
  final p = Path();
  final n = corners.length;
  final start = Offset.lerp(corners[0], corners[1], 0.5)!;
  p.moveTo(start.dx, start.dy);
  for (var i = 1; i <= n; i++) {
    final c = corners[i % n];
    final a = corners[(i - 1) % n], b = corners[(i + 1) % n];
    final from = c + (a - c) / (a - c).distance * radius;
    final to = c + (b - c) / (b - c).distance * radius;
    p
      ..lineTo(from.dx, from.dy)
      ..quadraticBezierTo(c.dx, c.dy, to.dx, to.dy);
  }
  return p..close();
}

/// A shape for every piece, richer with each, so that the rank of a badge
/// shows from afar. All start at the top and go round with the clock.
Path _frame(BadgePiece? piece, double r) => switch (piece) {
  null || BadgePiece.pawn => _polar(r, 1, 0),
  BadgePiece.knight =>
    Path()
      ..moveTo(_mid.dx, _mid.dy - r * 0.98)
      ..quadraticBezierTo(_mid.dx + r * 0.5, _mid.dy - r * 0.98, _mid.dx + r * 0.88, _mid.dy - r * 0.8)
      ..cubicTo(_mid.dx + r * 1.04, _mid.dy + r * 0.1, _mid.dx + r * 0.72, _mid.dy + r * 0.72, _mid.dx, _mid.dy + r)
      ..cubicTo(
        _mid.dx - r * 0.72,
        _mid.dy + r * 0.72,
        _mid.dx - r * 1.04,
        _mid.dy + r * 0.1,
        _mid.dx - r * 0.88,
        _mid.dy - r * 0.8,
      )
      ..quadraticBezierTo(_mid.dx - r * 0.5, _mid.dy - r * 0.98, _mid.dx, _mid.dy - r * 0.98)
      ..close(),
  BadgePiece.bishop => _rounded([
    for (var i = 0; i < 6; i++) _mid + Offset.fromDirection(-2 * math.pi / 3 + i * math.pi / 3, r * 1.06),
  ], r * 0.24),
  BadgePiece.rook => _rounded([
    for (final (x, y) in const [(-1, -1), (1, -1), (1, 1), (-1, 1)]) _mid + Offset(x * r * 0.93, y * r * 0.93),
  ], r * 0.42),
  BadgePiece.queen => _polar(r * 1.02, 8, 0.045),
  BadgePiece.king => _polar(r * 1.03, 12, 0.055),
};

// ------------------------------------------------------------ pictures ---

/// Draws the way the pieces are drawn: a soft shadow, a flat fill with its
/// right half a little darker, and one outline.
class _Pen {
  _Pen(this.canvas);
  final Canvas canvas;

  void solid(Path p, {Color fill = _ivory, Color line = _ink, double width = 2.4, bool facet = true}) {
    canvas.drawPath(
      p.shift(const Offset(0, 1.8)),
      Paint()
        ..color = const Color(0x40000000)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1.6),
    );
    canvas.drawPath(p, Paint()..color = fill);
    if (facet) {
      final b = p.getBounds();
      canvas
        ..save()
        ..clipPath(p)
        ..drawRect(
          Rect.fromLTRB(b.center.dx, b.top, b.right + 1, b.bottom + 1),
          Paint()..color = const Color(0x1F2B2A3A),
        )
        ..restore();
    }
    canvas.drawPath(p, _stroke(line, width));
  }

  Paint _stroke(Color color, double width) => Paint()
    ..color = color
    ..style = PaintingStyle.stroke
    ..strokeWidth = width
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;

  void stroke(Path p, Color color, double width) => canvas.drawPath(p, _stroke(color, width));

  /// A thick line with the outline of a solid shape.
  void rod(Path p, double width, {Color fill = _ivory, Color line = _ink}) {
    canvas.drawPath(p, _stroke(line, width + 4));
    canvas.drawPath(p, _stroke(fill, width));
  }

  void line(double x1, double y1, double x2, double y2, Color color, double width) =>
      canvas.drawLine(Offset(x1, y1), Offset(x2, y2), _stroke(color, width));

  void dot(double x, double y, double r, Color color) => canvas.drawCircle(Offset(x, y), r, Paint()..color = color);

  /// A piece `size` high with its middle at `x`, `y`.
  void piece(Role role, double x, double y, double size, {bool dark = false, double turn = 0}) {
    final m = Matrix4.identity()
      ..translateByDouble(x, y, 0, 1)
      ..rotateZ(turn)
      ..scaleByDouble(size / 80, size / 80, 1, 1)
      ..translateByDouble(-50, -49, 0, 1);
    final p = piecePath(role).transform(m.storage);
    // On a dark field a dark piece needs a light edge.
    dark ? solid(p, fill: _dark, line: _ivory, width: 2.2, facet: false) : solid(p);
    if (role != Role.king) return;
    // The two bars of the cross are two shapes: take the lines between them
    // away.
    final w = 1.3 * 80 / size;
    final cross = Path()
      ..addRect(Rect.fromLTRB(46 + w, 8 + w, 54 - w, 30 - w))
      ..addRect(Rect.fromLTRB(39 + w, 14 + w, 61 - w, 22 - w));
    canvas.drawPath(cross.transform(m.storage), Paint()..color = dark ? _dark : _ivory);
  }

  /// What everything stands on.
  void ground(double from, double to, double y) => rod(_segment(from, y, to, y), 2.6, fill: _gold);
}

Path _segment(double x1, double y1, double x2, double y2) => Path()
  ..moveTo(x1, y1)
  ..lineTo(x2, y2);

Path _box(double l, double t, double r, double b, double radius) =>
    Path()..addRRect(RRect.fromLTRBR(l, t, r, b, Radius.circular(radius)));

Path _circle(double x, double y, double r) => Path()..addOval(Rect.fromCircle(center: Offset(x, y), radius: r));

Path _tick(double x, double y, double s) => Path()
  ..moveTo(x - s, y)
  ..lineTo(x - s * 0.25, y + s * 0.7)
  ..lineTo(x + s, y - s * 0.75);

/// A star with four points, for a glint.
Path _glint(double x, double y, double r) => Path()
  ..moveTo(x, y - r)
  ..quadraticBezierTo(x, y, x + r, y)
  ..quadraticBezierTo(x, y, x, y + r)
  ..quadraticBezierTo(x, y, x - r, y)
  ..quadraticBezierTo(x, y, x, y - r)
  ..close();

typedef _Picture = void Function(_Pen);

/// A scoresheet with nothing to mark on it.
void _cleanGame(_Pen p) {
  p.solid(
    Path()
      ..moveTo(31, 18)
      ..lineTo(56, 18)
      ..lineTo(67, 29)
      ..lineTo(67, 69)
      ..lineTo(31, 69)
      ..close(),
  );
  p.solid(
    Path()
      ..moveTo(56, 18)
      ..lineTo(56, 29)
      ..lineTo(67, 29)
      ..close(),
    fill: const Color(0xFFD9D4C8),
    width: 2,
    facet: false,
  );
  for (var y = 30.0; y < 66; y += 8) {
    p.line(37, y, 45, y, const Color(0x8026262A), 2.6);
    if (y > 34) p.line(50, y, 60, y, const Color(0x8026262A), 2.6);
  }
  p.solid(_circle(66, 60, 13), fill: _gold);
  p.stroke(_tick(66, 60, 6), _ink, 4);
}

/// The other king, laid down.
void _closer(_Pen p) {
  p
    ..ground(24, 76, 68)
    ..piece(Role.king, 49, 50, 56, dark: true, turn: 1.22);
}

/// A king in a lifebuoy.
void _escapeArtist(_Pen p) {
  final ring = Path.combine(PathOperation.difference, _circle(50, 45, 30), _circle(50, 45, 17));
  p.solid(ring);
  final c = p.canvas
    ..save()
    ..clipPath(ring);
  for (var i = 0; i < 4; i++) {
    c.drawArc(
      Rect.fromCircle(center: const Offset(50, 45), radius: 34),
      math.pi / 4 - 0.3 + i * math.pi / 2,
      0.6,
      true,
      Paint()..color = _gold,
    );
  }
  c.restore();
  p
    ..stroke(_circle(50, 45, 30), _ink, 2.4)
    ..stroke(_circle(50, 45, 17), _ink, 2.4)
    ..piece(Role.king, 50, 44, 40);
}

/// A chain with a link that broke.
void _habitBreaker(_Pen p) {
  p.canvas
    ..save()
    ..translate(50, 45)
    ..rotate(-math.pi / 5);
  for (final side in const [-1.0, 1.0]) {
    p.rod(
      Path()
        ..moveTo(side * 9, -9)
        ..lineTo(side * 17, -9)
        ..arcToPoint(Offset(side * 17, 9), radius: const Radius.circular(9), clockwise: side > 0)
        ..lineTo(side * 11, 9),
      5.5,
    );
    p.rod(_segment(side * 22, 0, side * 34, 0), 6.5);
  }
  p.canvas.restore();
  for (final (x1, y1, x2, y2) in const [
    (43.0, 27.0, 40.0, 19.0),
    (52.0, 25.0, 54.0, 16.0),
    (48.0, 64.0, 46.0, 73.0),
    (57.0, 63.0, 60.0, 71.0),
  ]) {
    p.line(x1, y1, x2, y2, _gold, 3.4);
  }
}

/// A ladder, and the bot at the top of it.
void _ladder(_Pen p) {
  p
    ..rod(_segment(38, 72, 41, 40), 4)
    ..rod(_segment(62, 72, 59, 40), 4);
  for (final y in const [48.0, 57.0, 66.0]) {
    p.rod(_segment(42, y, 58, y), 2.6, fill: _gold);
  }
  p
    ..line(50, 22, 50, 15, _ivory, 2.6)
    ..dot(50, 14, 3.4, _gold)
    ..solid(_box(34, 20, 66, 41, 7))
    ..dot(43, 30, 3.8, _ink)
    ..dot(57, 30, 3.8, _ink)
    ..line(46, 36.5, 54, 36.5, _ink, 2.2);
}

void _sharpEye(_Pen p) {
  p
    ..solid(
      Path()
        ..moveTo(19, 47)
        ..quadraticBezierTo(50, 15, 81, 47)
        ..quadraticBezierTo(50, 77, 19, 47)
        ..close(),
    )
    ..solid(_circle(50, 46, 13.5), fill: _gold, width: 2.2)
    ..dot(50, 46, 6.5, _ink)
    ..dot(54.5, 41.5, 3, _ivory)
    ..solid(_glint(74, 23, 10), fill: _ivory, width: 1.6, facet: false);
}

/// Back to where it went wrong.
void _secondLook(_Pen p) {
  final arc = Path()..addArc(Rect.fromCircle(center: const Offset(50, 45), radius: 25), -0.6, 5.0);
  p
    ..rod(arc, 5.5, fill: _gold)
    ..solid(
      Path()
        ..moveTo(57, 21)
        ..lineTo(41, 12)
        ..lineTo(42, 31)
        ..close(),
      fill: _gold,
    )
    ..piece(Role.pawn, 50, 46, 38);
}

/// An elephant never forgets.
void _longMemory(_Pen p) {
  p
    ..rod(
      Path()
        ..moveTo(76, 40)
        ..quadraticBezierTo(82, 45, 80, 53),
      1.8,
    )
    ..solid(
      Path()
        ..moveTo(78, 45)
        ..cubicTo(78, 32, 66, 27, 55, 28)
        ..cubicTo(50, 20, 38, 18, 31, 24)
        ..cubicTo(24, 30, 23, 38, 23, 45)
        ..cubicTo(23, 54, 23, 59, 18, 63)
        ..lineTo(23, 69)
        ..cubicTo(31, 64, 32, 57, 33, 51)
        ..cubicTo(36, 54, 39, 55, 43, 55)
        ..lineTo(43, 71)
        ..lineTo(53, 71)
        ..lineTo(53, 60)
        ..lineTo(64, 60)
        ..lineTo(64, 71)
        ..lineTo(74, 71)
        ..lineTo(75, 57)
        ..cubicTo(77, 53, 78, 49, 78, 45)
        ..close(),
    )
    ..solid(
      Path()
        ..moveTo(42, 27)
        ..cubicTo(55, 22, 63, 33, 58, 45)
        ..cubicTo(54, 53, 45, 50, 43, 43)
        ..cubicTo(41, 37, 40, 31, 42, 27)
        ..close(),
      fill: const Color(0xFFE2DCCF),
      width: 2,
    )
    ..dot(33, 34, 2.4, _ink)
    ..rod(
      Path()
        ..moveTo(35, 50)
        ..quadraticBezierTo(34, 57, 28, 58),
      2.2,
      fill: _gold,
    );
}

/// A board under a glass.
void _reviewer(_Pen p) {
  p.rod(_segment(61, 57, 74, 70), 7, fill: _gold);
  final glass = _circle(45, 41, 23);
  final c = p.canvas
    ..save()
    ..clipPath(glass)
    ..drawPaint(Paint()..color = const Color(0xFFE9E2CF));
  for (var y = 0; y < 5; y++) {
    for (var x = 0; x < 5; x++) {
      if ((x + y).isOdd) {
        c.drawRect(Rect.fromLTWH(20 + x * 10, 16 + y * 10, 10, 10), Paint()..color = const Color(0xFF7FA08C));
      }
    }
  }
  c.restore();
  p
    ..piece(Role.pawn, 45, 42, 32, dark: false)
    ..rod(glass, 4);
}

/// The king that walks its pawn home.
void _endgameTechnique(_Pen p) {
  p
    ..ground(24, 76, 70)
    ..piece(Role.pawn, 65, 50, 42)
    ..piece(Role.king, 41, 44, 56);
}

void _scholar(_Pen p) {
  p
    ..piece(Role.pawn, 50, 50, 50)
    ..solid(
      Path()
        ..moveTo(38, 31)
        ..lineTo(38, 38)
        ..quadraticBezierTo(50, 44, 62, 38)
        ..lineTo(62, 31)
        ..close(),
      fill: _dark,
      line: _ivory,
      width: 1.8,
      facet: false,
    )
    ..solid(
      Path()
        ..moveTo(50, 16)
        ..lineTo(79, 27)
        ..lineTo(50, 38)
        ..lineTo(21, 27)
        ..close(),
      fill: _dark,
      line: _ivory,
      width: 1.8,
      facet: false,
    )
    ..stroke(
      Path()
        ..moveTo(50, 27)
        ..lineTo(72, 31)
        ..lineTo(72, 42),
      _gold,
      2.6,
    )
    ..dot(72, 45, 4, _gold);
}

/// A calendar with its days ticked off.
void _planKeeper(_Pen p) {
  final page = _box(24, 22, 76, 70, 6);
  p.solid(page);
  p.canvas
    ..save()
    ..clipPath(page)
    ..drawRect(const Rect.fromLTRB(24, 22, 76, 35), Paint()..color = _gold)
    ..restore();
  p
    ..stroke(page, _ink, 2.4)
    ..line(24, 35, 76, 35, _ink, 2.2)
    ..rod(_segment(37, 17, 37, 26), 2.6)
    ..rod(_segment(63, 17, 63, 26), 2.6);
  for (var i = 0; i < 8; i++) {
    final x = 33.5 + (i % 4) * 11, y = 45.0 + (i ~/ 4) * 14;
    i < 6 ? p.stroke(_tick(x, y, 4), _ink, 3) : p.dot(x, y, 2.4, const Color(0x5526262A));
  }
}

/// Every day again.
void _regular(_Pen p) {
  final c = p.canvas
    ..save()
    ..clipRect(const Rect.fromLTRB(0, 0, 100, 57));
  for (var i = 0; i < 7; i++) {
    final a = math.pi + (i + 0.5) * math.pi / 7;
    final from = const Offset(50, 57) + Offset.fromDirection(a, 25),
        to = const Offset(50, 57) + Offset.fromDirection(a, 35);
    p.rod(_segment(from.dx, from.dy, to.dx, to.dy), 3.6, fill: _gold);
  }
  p.solid(_circle(50, 57, 18), fill: _gold);
  c.restore();
  p
    ..rod(_segment(20, 58, 80, 58), 3)
    ..rod(_segment(30, 67, 70, 67), 2.6)
    ..rod(_segment(41, 75, 59, 75), 2.2);
}

// Rare things from the player's games.

/// A piece over the king it mated.
_Picture _mate(Role role) => (p) {
  p
    ..ground(24, 76, 68)
    ..piece(Role.king, 65, 57, 34, dark: true, turn: 1.4)
    ..piece(role, 37, 44, 48);
};

void _underpromotion(_Pen p) {
  p
    ..piece(Role.knight, 44, 46, 56)
    ..rod(_chevron(72, 34), 3.4, fill: _gold)
    ..rod(_chevron(72, 45), 3.4, fill: _gold);
}

Path _chevron(double x, double y) => Path()
  ..moveTo(x - 7, y + 4)
  ..lineTo(x, y - 4)
  ..lineTo(x + 7, y + 4);

void _smotheredMate(_Pen p) {
  p
    ..piece(Role.king, 65, 33, 34, dark: true)
    ..piece(Role.pawn, 56, 60, 26, dark: true)
    ..piece(Role.pawn, 76, 58, 26, dark: true)
    ..piece(Role.knight, 33, 47, 44);
}

void _castlingMate(_Pen p) {
  p
    ..piece(Role.rook, 35, 51, 38)
    ..piece(Role.king, 63, 47, 46)
    ..rod(
      Path()
        ..moveTo(36, 23)
        ..quadraticBezierTo(50, 10, 62, 18),
      2.8,
      fill: _gold,
    );
}

void _enPassantMate(_Pen p) {
  p
    ..piece(Role.pawn, 36, 50, 46)
    ..piece(Role.pawn, 64, 50, 46, dark: true)
    ..rod(
      Path()
        ..moveTo(36, 23)
        ..quadraticBezierTo(48, 12, 64, 20),
      2.8,
      fill: _gold,
    );
}

void _brilliant(_Pen p) {
  for (final x in const [38.0, 62.0]) {
    p
      ..solid(
        Path()
          ..moveTo(x - 8, 20)
          ..quadraticBezierTo(x, 15, x + 8, 20)
          ..lineTo(x + 4, 51)
          ..lineTo(x - 4, 51)
          ..close(),
      )
      ..solid(_circle(x, 64, 6.5));
  }
}

/// Between two walls.
void _narrowEscape(_Pen p) {
  p
    ..piece(Role.rook, 28, 48, 36, dark: true)
    ..piece(Role.rook, 72, 48, 36, dark: true)
    ..piece(Role.king, 50, 44, 46);
}

void _nearPerfect(_Pen p) {
  p
    ..solid(_circle(50, 45, 29))
    ..solid(_circle(50, 45, 20), fill: _gold)
    ..solid(_circle(50, 45, 11.5))
    ..dot(50, 45, 4, _ink);
}

final Map<String, _Picture> _pictures = {
  'clean_game': _cleanGame,
  'closer': _closer,
  'escape_artist': _escapeArtist,
  'habit_breaker': _habitBreaker,
  'ladder': _ladder,
  'sharp_eye': _sharpEye,
  'second_look': _secondLook,
  'long_memory': _longMemory,
  'reviewer': _reviewer,
  'endgame_technique': _endgameTechnique,
  'scholar': _scholar,
  'plan_keeper': _planKeeper,
  'regular': _regular,
  'find:underpromotion': _underpromotion,
  'find:smothered_mate': _smotheredMate,
  'find:pawn_mate': _mate(Role.pawn),
  'find:king_mate': _mate(Role.king),
  'find:castling_mate': _castlingMate,
  'find:en_passant_mate': _enPassantMate,
  'find:brilliant': _brilliant,
  'find:narrow_escape': _narrowEscape,
  'find:near_perfect': _nearPerfect,
};

/// Whether there is a picture for a badge or, with "find:", for a find.
bool hasBadgeArt(String id) => _pictures.containsKey(id);

/// What kind of training a badge is about. The kinds share a colour, and
/// the badges page names them.
enum BadgeFamily {
  games('In your games'),
  puzzles('Solving'),
  study('Study and memory'),
  habit('Keeping at it');

  const BadgeFamily(this.label);
  final String label;

  static BadgeFamily of(String id) => switch (id) {
    'sharp_eye' || 'second_look' => puzzles,
    'long_memory' || 'reviewer' || 'endgame_technique' || 'scholar' => study,
    'plan_keeper' || 'regular' => habit,
    _ => games,
  };

  Color get field => switch (this) {
    games => HEnamel.green,
    puzzles => HEnamel.blue,
    study => HEnamel.plum,
    habit => HEnamel.umber,
  };
}

/// Paints a badge: its field and picture, and the rim that fills in thirds.
class BadgePainter extends CustomPainter {
  BadgePainter(this.id, {this.piece, this.thirds = 0, this.crowns = 0});
  final String id;

  /// None before the first step.
  final BadgePiece? piece;
  final double thirds;
  final int crowns;
  final HPalette palette = HColors.palette;

  @override
  void paint(Canvas canvas, Size size) {
    canvas
      ..save()
      ..scale(size.width / 100, size.height / 100);
    final earned = piece != null;
    final field = _frame(piece, _reach - 5);
    final color = BadgeFamily.of(id).field;
    // Not earned yet, it is there to be seen, without its colours.
    if (!earned) canvas.saveLayer(null, Paint()..color = const Color(0x8C000000));
    canvas.drawPath(field, Paint()..color = earned ? color : Color.lerp(color, HColors.overlay, 0.72)!);
    canvas
      ..save()
      ..clipPath(field)
      ..drawRect(const Rect.fromLTRB(50, 0, 100, 100), Paint()..color = const Color(0x14000000))
      ..restore();
    if (!earned) canvas.saveLayer(null, Paint()..colorFilter = _grey);
    // The frames differ in room, most of all below, where the rank stands.
    final fit = switch (piece) {
      BadgePiece.knight => 0.8,
      BadgePiece.rook => 0.93,
      _ => 0.88,
    };
    canvas
      ..save()
      ..translate(50, 41)
      ..scale(earned ? fit : 0.95)
      ..translate(-50, earned ? -45 : -42);
    _pictures[id]?.call(_Pen(canvas));
    canvas.restore();
    if (!earned) {
      canvas
        ..restore()
        ..restore();
    }
    _rim(canvas);
    if (earned) _rank(canvas);
    canvas.restore();
  }

  static const _grey = ColorFilter.matrix([
    0.33, 0.33, 0.33, 0, 0, //
    0.33, 0.33, 0.33, 0, 0,
    0.33, 0.33, 0.33, 0, 0,
    0, 0, 0, 1, 0,
  ]);

  void _rim(Canvas canvas) {
    final metric = _frame(piece, _reach - 1.5).computeMetrics().first;
    final third = metric.length / 3;
    const gap = 5.5;
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 5
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    for (var i = 0; i < 3; i++) {
      final from = i * third + gap, to = (i + 1) * third - gap;
      canvas.drawPath(metric.extractPath(from, to), line..color = HColors.overlay);
      final part = (thirds - i).clamp(0.0, 1.0);
      if (part > 0) canvas.drawPath(metric.extractPath(from, from + (to - from) * part), line..color = HColors.brass);
    }
  }

  /// The piece it has come to, below the picture. The crowns after the king
  /// are counted by the widget, which has the type for it.
  void _rank(Canvas canvas) {
    const at = Offset(50, 86);
    canvas
      ..drawCircle(at, 14, Paint()..color = HColors.surface)
      ..drawCircle(at, 11.8, Paint()..color = HColors.brass);
    if (crowns > 0) return;
    final m = Matrix4.identity()
      ..translateByDouble(at.dx, at.dy, 0, 1)
      ..scaleByDouble(0.215, 0.215, 1, 1)
      ..translateByDouble(-50, -48, 0, 1);
    canvas.drawPath(piecePath(Role.values.byName(piece!.name)).transform(m.storage), Paint()..color = HColors.onBrass);
  }

  @override
  bool shouldRepaint(BadgePainter old) =>
      old.id != id || old.piece != piece || old.thirds != thirds || old.crowns != crowns || old.palette != palette;
}

/// Paints a find: a rare thing has no steps, so its picture is on a plain
/// coin with a full rim.
class FindPainter extends CustomPainter {
  FindPainter(this.id);
  final String id;
  final HPalette palette = HColors.palette;

  @override
  void paint(Canvas canvas, Size size) {
    canvas
      ..save()
      ..scale(size.width / 100, size.height / 100)
      // The pictures leave room for a rank below them; a find has none.
      ..translate(50, 50)
      ..scale(1.12)
      ..translate(-_mid.dx, -_mid.dy)
      ..drawCircle(_mid, 40, Paint()..color = HEnamel.slate)
      ..drawCircle(
        _mid,
        41.5,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3
          ..color = HColors.brass,
      );
    _pictures['find:$id']?.call(_Pen(canvas));
    canvas.restore();
  }

  @override
  bool shouldRepaint(FindPainter old) => old.id != id || old.palette != palette;
}

/// Paints a sealed move: an envelope with a pawn in its wax. `open` lifts
/// the flap, from 0 to 1.
class EnvelopePainter extends CustomPainter {
  EnvelopePainter({this.open = 0, this.sealed = true, this.faint = false});
  final double open;

  /// The wax is still on it.
  final bool sealed;

  /// Not earned yet.
  final bool faint;

  @override
  void paint(Canvas canvas, Size size) {
    canvas
      ..save()
      ..scale(size.width / 100, size.height / 100);
    if (faint) canvas.saveLayer(null, Paint()..color = const Color(0x73000000));
    final p = _Pen(canvas);
    Path flap(double tip) => Path()
      ..moveTo(12, 30)
      ..lineTo(50, tip)
      ..lineTo(88, 30)
      ..close();
    // Up behind the letter once it is past the edge.
    final tip = 60 - 58 * open;
    if (tip <= 30) p.solid(flap(tip), fill: const Color(0xFFE2DCCF), facet: false);
    p.solid(_box(12, 30, 88, 80, 4));
    p
      ..line(14, 78, 40, 55, const Color(0x5926262A), 2)
      ..line(86, 78, 60, 55, const Color(0x5926262A), 2);
    if (tip > 30) p.solid(flap(tip), fill: const Color(0xFFEFEBE1), facet: false);
    if (sealed && open == 0) {
      p
        ..solid(_polarAt(const Offset(50, 57), 13, 9, 0.05), fill: _gold)
        ..piece(Role.pawn, 50, 57, 15);
    }
    if (faint) canvas.restore();
    canvas.restore();
  }

  static Path _polarAt(Offset at, double r, int lobes, double depth) => _polar(r, lobes, depth).shift(at - _mid);

  @override
  bool shouldRepaint(EnvelopePainter old) => old.open != open || old.sealed != sealed || old.faint != faint;
}

/// How many kinds of rare things the coach looks for.
final int findKinds = _pictures.keys.where((k) => k.startsWith('find:')).length;
