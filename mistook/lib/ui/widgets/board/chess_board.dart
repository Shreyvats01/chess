import 'dart:math' as math;

import 'package:dartchess/dartchess.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/foundation.dart' show mapEquals;
import 'package:material_ui/material_ui.dart';
import 'package:review_core/review_core.dart';

import '../../../design/design.dart';
import 'pieces.dart';

class BoardArrow {
  const BoardArrow(this.from, this.to, {this.color = HColors.arrow});
  final Square from, to;
  final Color color;
}

/// A classification badge pinned to a square's top-right corner.
class BoardBadge {
  const BoardBadge(this.square, this.moveClass, {required this.key});
  final Square square;
  final MoveClass moveClass;

  /// Changes whenever the badge should pop in again (e.g. the ply).
  final Object key;
}

/// The board: squares, pieces, highlights, arrows and an optional badge.
/// When [onMove] is set, pieces of the side to move can be tapped or
/// dragged; moves are reported in dartchess form (castling as king takes
/// rook).
class ChessBoard extends StatefulWidget {
  const ChessBoard({
    super.key,
    required this.position,
    this.orientation = Side.white,
    this.theme = BoardTheme.club,
    this.pieceSet = 0,
    this.coordinates = true,
    this.lastMove,
    this.lastMoveColor,
    this.arrows = const [],
    this.badge,
    this.marks = const [],
    this.onMove,
    this.animate = true,
    this.semanticLabel,
    this.onLongPress,
  });

  final Position position;
  final Side orientation;
  final BoardTheme theme;
  final int pieceSet;
  final bool coordinates;

  /// The move that produced [position] (highlighted and animated).
  final NormalMove? lastMove;

  /// Tints the last move's squares with its classification; the theme's
  /// highlight when null.
  final Color? lastMoveColor;
  final List<BoardArrow> arrows;
  final BoardBadge? badge;

  /// Squares ringed for attention (a hint's piece).
  final List<Square> marks;
  final void Function(NormalMove move)? onMove;
  final bool animate;
  final String? semanticLabel;

  /// Long-press anywhere on the board (used to flip it).
  final VoidCallback? onLongPress;

  @override
  State<ChessBoard> createState() => _ChessBoardState();
}

class _ChessBoardState extends State<ChessBoard> with SingleTickerProviderStateMixin {
  late final AnimationController _slide = AnimationController(vsync: this, duration: HMotion.pieceSlide);
  Square? _selected;
  Square? _dragFrom;
  Offset? _dragPoint;

  @override
  void didUpdateWidget(ChessBoard old) {
    super.didUpdateWidget(old);
    if (old.position != widget.position) {
      _selected = null;
      final m = widget.lastMove;
      if (widget.animate &&
          m != null &&
          _dragFrom == null &&
          old.position.board != widget.position.board &&
          old.position.isLegal(m) &&
          old.position.play(m).board == widget.position.board) {
        _slide.forward(from: 0);
      } else {
        _slide.value = 1;
      }
    }
  }

  @override
  void initState() {
    super.initState();
    _slide.value = 1;
  }

  @override
  void dispose() {
    _slide.dispose();
    super.dispose();
  }

  bool get _flipped => widget.orientation == Side.black;

  Offset _squareOrigin(Square sq, double s) {
    final file = sq.file.value, rank = sq.rank.value;
    return _flipped ? Offset((7 - file) * s, rank * s) : Offset(file * s, (7 - rank) * s);
  }

  Square? _squareAt(Offset local, double s) {
    final x = (local.dx / s).floor(), y = (local.dy / s).floor();
    if (x < 0 || x > 7 || y < 0 || y > 7) return null;
    final file = _flipped ? 7 - x : x;
    final rank = _flipped ? y : 7 - y;
    return Square.fromCoords(File(file), Rank(rank));
  }

  /// Destination squares shown for a piece: castling appears on the king's
  /// destination square (g1/c1) rather than on the rook.
  Map<Square, Square> _targets(Square from) {
    final pos = widget.position;
    final piece = pos.board.pieceAt(from);
    if (piece == null || piece.color != pos.turn) return const {};
    final legal = pos.legalMoves[from];
    if (legal == null) return const {};
    final out = <Square, Square>{};
    for (final to in legal.squares) {
      final target = pos.board.pieceAt(to);
      if (piece.role == Role.king && target != null && target.color == piece.color && target.role == Role.rook) {
        final kingSide = to.file.value > from.file.value;
        out[Square.fromCoords(File(kingSide ? 6 : 2), from.rank)] = to;
      } else {
        out[to] = to;
      }
    }
    return out;
  }

  Future<void> _tryMove(Square from, Square shown) async {
    final target = _targets(from)[shown];
    if (target == null) return;
    final piece = widget.position.board.pieceAt(from)!;
    Role? promotion;
    if (piece.role == Role.pawn && (shown.rank.value == 7 || shown.rank.value == 0)) {
      promotion = await _askPromotion(piece.color);
      if (promotion == null) return;
    }
    widget.onMove?.call(NormalMove(from: from, to: target, promotion: promotion));
  }

  Future<Role?> _askPromotion(Side color) => showDialog<Role>(
    context: context,
    builder: (context) => SimpleDialog(
      title: const Text('Promote to'),
      backgroundColor: HColors.raised,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            for (final role in const [Role.queen, Role.rook, Role.bishop, Role.knight])
              Semantics(
                button: true,
                label: roleName(role),
                child: InkWell(
                  onTap: () => Navigator.pop(context, role),
                  child: Padding(
                    padding: const EdgeInsets.all(6),
                    child: PieceView(
                      Piece(color: color, role: role),
                      set: widget.pieceSet,
                      size: 52,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ],
    ),
  );

  /// Whether a finger at [local] is on a piece it can move.
  bool _onOwnPiece(Offset local, double s) {
    final sq = _squareAt(local, s);
    return sq != null && widget.position.board.pieceAt(sq)?.color == widget.position.turn;
  }

  void _onDragStart(Offset local, double s) {
    if (!_onOwnPiece(local, s)) return;
    setState(() {
      _dragFrom = _squareAt(local, s);
      _dragPoint = local;
      _selected = null;
    });
  }

  void _onDragEnd(double s) {
    final from = _dragFrom;
    final to = _dragPoint == null ? null : _squareAt(_dragPoint!, s);
    setState(() {
      _dragFrom = null;
      _dragPoint = null;
      // Let go where it stood: a tap that slipped, so the piece is picked.
      if (from != null && to == from) _selected = from;
    });
    if (from != null && to != null && to != from) _tryMove(from, to);
  }

  void _onTap(Offset local, double s) {
    if (widget.onMove == null) return;
    final sq = _squareAt(local, s);
    if (sq == null) return;
    final sel = _selected;
    if (sel != null && _targets(sel).containsKey(sq)) {
      setState(() => _selected = null);
      _tryMove(sel, sq);
      return;
    }
    final piece = widget.position.board.pieceAt(sq);
    setState(() => _selected = piece != null && piece.color == widget.position.turn && sel != sq ? sq : null);
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: widget.semanticLabel ?? 'Chess board',
      child: AspectRatio(
        aspectRatio: 1,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final size = constraints.maxWidth;
            final s = size / 8;
            final interactive = widget.onMove != null;
            final targets = _selected == null ? const <Square, Square>{} : _targets(_selected!);
            final dragTargets = _dragFrom == null ? const <Square, Square>{} : _targets(_dragFrom!);
            final m = widget.lastMove;
            final children = <Widget>[
              Positioned.fill(
                child: CustomPaint(
                  painter: _SquaresPainter(
                    theme: widget.theme,
                    flipped: _flipped,
                    coordinates: widget.coordinates,
                    highlights: {
                      if (m != null) ...{
                        m.from: widget.lastMoveColor ?? widget.theme.highlight,
                        _landing(m): widget.lastMoveColor ?? widget.theme.highlight,
                      },
                      ?_selected: widget.theme.highlight,
                      ?_dragFrom: widget.theme.highlight,
                    },
                    dots: {...targets.keys, ...dragTargets.keys},
                    marks: widget.marks,
                    occupied: widget.position.board.occupied,
                    check: widget.position.isCheck ? widget.position.board.kingOf(widget.position.turn) : null,
                  ),
                ),
              ),
            ];
            for (final (sq, piece) in widget.position.board.pieces) {
              if (sq == _dragFrom) continue;
              final origin = _squareOrigin(sq, s);
              final animated = m != null && sq == _landing(m) && _slide.value < 1;
              children.add(
                animated
                    ? AnimatedBuilder(
                        animation: _slide,
                        builder: (context, child) {
                          final from = _squareOrigin(m.from, s);
                          final t = Curves.easeOutCubic.transform(_slide.value);
                          final o = Offset.lerp(from, origin, t)!;
                          return Positioned(left: o.dx, top: o.dy, width: s, height: s, child: child!);
                        },
                        child: PieceView(piece, set: widget.pieceSet),
                      )
                    : Positioned(
                        left: origin.dx,
                        top: origin.dy,
                        width: s,
                        height: s,
                        child: PieceView(piece, set: widget.pieceSet),
                      ),
              );
            }
            if (widget.arrows.isNotEmpty) {
              children.add(
                Positioned.fill(
                  child: IgnorePointer(
                    child: CustomPaint(
                      painter: _ArrowPainter(widget.arrows, (sq) => _squareOrigin(sq, s) + Offset(s / 2, s / 2), s),
                    ),
                  ),
                ),
              );
            }
            final badge = widget.badge;
            if (badge != null) {
              final o = _squareOrigin(badge.square, s);
              final bs = math.max(18.0, s * 0.42);
              children.add(
                Positioned(
                  // Overhang the square's corner, but stay inside the board's
                  // rounded clip on the top rank and the right-hand file.
                  left: math.min(o.dx + s - bs * 0.72, s * 8 - bs - 1),
                  top: math.max(o.dy - bs * 0.28, 1),
                  width: bs,
                  height: bs,
                  child: IgnorePointer(
                    child: TweenAnimationBuilder<double>(
                      key: ValueKey(badge.key),
                      tween: Tween(begin: 0.2, end: 1),
                      duration: HMotion.of(context, HMotion.badgePop),
                      curve: Curves.easeOutBack,
                      builder: (context, v, child) => Transform.scale(scale: v, child: child),
                      child: ClassBadge(badge.moveClass, size: bs, ring: true),
                    ),
                  ),
                ),
              );
            }
            if (_dragFrom != null && _dragPoint != null) {
              final piece = widget.position.board.pieceAt(_dragFrom!);
              if (piece != null) {
                children.add(
                  Positioned(
                    left: _dragPoint!.dx - s * 0.6,
                    top: _dragPoint!.dy - s * 0.9,
                    width: s * 1.2,
                    height: s * 1.2,
                    child: IgnorePointer(child: PieceView(piece, set: widget.pieceSet)),
                  ),
                );
              }
            }
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: interactive ? (d) => _onTap(d.localPosition, s) : null,
              onLongPress: widget.onLongPress,
              child: RawGestureDetector(
                behavior: HitTestBehavior.opaque,
                excludeFromSemantics: true,
                gestures: {
                  if (interactive)
                    _PieceDrag: GestureRecognizerFactoryWithHandlers<_PieceDrag>(
                      _PieceDrag.new,
                      (drag) => drag
                        ..startsAt = ((local) => _onOwnPiece(local, s))
                        ..gestureSettings = MediaQuery.maybeGestureSettingsOf(context)
                        // Start where the finger went down, not where the
                        // drag was recognised (which can be on the next
                        // square).
                        ..dragStartBehavior = DragStartBehavior.down
                        ..onStart = ((d) => _onDragStart(d.localPosition, s))
                        ..onUpdate = ((d) {
                          if (_dragFrom != null) setState(() => _dragPoint = d.localPosition);
                        })
                        ..onEnd = ((_) => _onDragEnd(s)),
                    ),
                },
                child: Stack(clipBehavior: Clip.none, children: children),
              ),
            );
          },
        ),
      ),
    );
  }

  /// Where the moving piece ends up (the king's square for castling).
  Square _landing(NormalMove m) {
    final before = widget.position.board;
    final piece = before.pieceAt(m.to);
    // After castling in dartchess form the king sits on the g/c file.
    if (piece == null) {
      final king = before.pieceAt(Square.fromCoords(File(m.to.file.value > m.from.file.value ? 6 : 2), m.from.rank));
      if (king != null && king.role == Role.king) {
        return Square.fromCoords(File(m.to.file.value > m.from.file.value ? 6 : 2), m.from.rank);
      }
    }
    return m.to;
  }
}

/// Drags a piece, on a page that scrolls too. A finger that goes down on a
/// piece you can move drags it, whichever way it goes: a drag in any
/// direction normally waits for more movement than scrolling does, so the
/// page would take it first. A finger that goes down anywhere else is left to
/// the page.
class _PieceDrag extends PanGestureRecognizer {
  bool Function(Offset local) startsAt = (_) => false;

  @override
  bool isPointerAllowed(PointerEvent event) => startsAt(event.localPosition) && super.isPointerAllowed(event);

  @override
  bool hasSufficientGlobalDistanceToAccept(PointerDeviceKind pointerDeviceKind, double? deviceTouchSlop) =>
      globalDistanceMoved.abs() > computeHitSlop(pointerDeviceKind, gestureSettings);
}

class _SquaresPainter extends CustomPainter {
  _SquaresPainter({
    required this.theme,
    required this.flipped,
    required this.coordinates,
    required this.highlights,
    required this.dots,
    required this.occupied,
    required this.check,
    this.marks = const [],
  });

  final BoardTheme theme;
  final bool flipped, coordinates;
  final Map<Square, Color> highlights;
  final Set<Square> dots;
  final List<Square> marks;
  final SquareSet occupied;
  final Square? check;

  Rect _rect(Square sq, double s) {
    final f = sq.file.value, r = sq.rank.value;
    return flipped ? Rect.fromLTWH((7 - f) * s, r * s, s, s) : Rect.fromLTWH(f * s, (7 - r) * s, s, s);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 8;
    final light = Paint()..color = theme.light;
    final dark = Paint()..color = theme.dark;
    for (var f = 0; f < 8; f++) {
      for (var r = 0; r < 8; r++) {
        final sq = Square.fromCoords(File(f), Rank(r));
        canvas.drawRect(_rect(sq, s), (f + r).isOdd ? light : dark);
      }
    }
    highlights.forEach((sq, color) => canvas.drawRect(_rect(sq, s), Paint()..color = color));
    if (check != null) {
      final r = _rect(check!, s);
      canvas.drawCircle(
        r.center,
        s * 0.5,
        Paint()..shader = const RadialGradient(colors: [Color(0xB3E5605A), Color(0x00E5605A)]).createShader(r),
      );
    }
    final ring = Paint()
      ..color = HColors.arrow
      ..style = PaintingStyle.stroke
      ..strokeWidth = s * 0.09;
    for (final sq in marks) {
      canvas.drawRRect(RRect.fromRectAndRadius(_rect(sq, s).deflate(s * 0.045), Radius.circular(s * 0.12)), ring);
    }
    final dot = Paint()..color = const Color(0x33000000);
    for (final sq in dots) {
      final r = _rect(sq, s);
      if (occupied.has(sq)) {
        canvas.drawCircle(
          r.center,
          s * 0.44,
          Paint()
            ..color = const Color(0x33000000)
            ..style = PaintingStyle.stroke
            ..strokeWidth = s * 0.08,
        );
      } else {
        canvas.drawCircle(r.center, s * 0.16, dot);
      }
    }
    if (coordinates) {
      final fs = s * 0.2;
      for (var i = 0; i < 8; i++) {
        final file = flipped ? 7 - i : i;
        final rank = flipped ? i : 7 - i;
        // Files along the bottom edge, ranks along the left edge.
        // Each label takes the colour of the opposite square shade.
        final bottomRank = flipped ? 7 : 0;
        final leftFile = flipped ? 7 : 0;
        final fileSquareLight = (file + bottomRank).isOdd;
        final rankSquareLight = (leftFile + rank).isOdd;
        _text(
          canvas,
          String.fromCharCode(97 + file),
          Offset((i + 1) * s - fs * 0.8, 8 * s - fs * 1.25),
          fs,
          fileSquareLight ? theme.dark : theme.light,
        );
        _text(
          canvas,
          '${rank + 1}',
          Offset(fs * 0.25, i * s + fs * 0.15),
          fs,
          rankSquareLight ? theme.dark : theme.light,
        );
      }
    }
  }

  void _text(Canvas canvas, String t, Offset at, double size, Color color) {
    final tp = TextPainter(
      text: TextSpan(
        text: t,
        style: TextStyle(fontFamily: HType.family, color: color, fontSize: size, fontWeight: FontWeight.w600),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, at);
  }

  @override
  bool shouldRepaint(_SquaresPainter old) =>
      old.theme != theme ||
      old.flipped != flipped ||
      old.coordinates != coordinates ||
      old.check != check ||
      old.occupied != occupied ||
      !mapEquals(old.highlights, highlights) ||
      !_listEq(old.marks, marks) ||
      !_setEq(old.dots, dots);

  static bool _listEq(List<Square> a, List<Square> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static bool _setEq(Set<Square> a, Set<Square> b) => a.length == b.length && a.containsAll(b);
}

class _ArrowPainter extends CustomPainter {
  _ArrowPainter(this.arrows, this.center, this.square);
  final List<BoardArrow> arrows;
  final Offset Function(Square) center;
  final double square;

  @override
  void paint(Canvas canvas, Size size) {
    for (final a in arrows) {
      final from = center(a.from), to = center(a.to);
      final dir = to - from;
      final len = dir.distance;
      if (len == 0) continue;
      final unit = dir / len;
      final normal = Offset(-unit.dy, unit.dx);
      final width = square * 0.18;
      final head = square * 0.42;
      final start = from + unit * square * 0.18;
      final neck = to - unit * head;
      final path = Path()
        ..moveTo((start + normal * width / 2).dx, (start + normal * width / 2).dy)
        ..lineTo((neck + normal * width / 2).dx, (neck + normal * width / 2).dy)
        ..lineTo((neck + normal * head * 0.6).dx, (neck + normal * head * 0.6).dy)
        ..lineTo(to.dx, to.dy)
        ..lineTo((neck - normal * head * 0.6).dx, (neck - normal * head * 0.6).dy)
        ..lineTo((neck - normal * width / 2).dx, (neck - normal * width / 2).dy)
        ..lineTo((start - normal * width / 2).dx, (start - normal * width / 2).dy)
        ..close();
      canvas.drawPath(path, Paint()..color = a.color);
    }
  }

  @override
  bool shouldRepaint(_ArrowPainter old) => true;
}
