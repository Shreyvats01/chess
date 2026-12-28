import 'package:dartchess/dartchess.dart';
import 'package:material_ui/material_ui.dart';

import '../../../design/design.dart';
import 'pieces.dart';

/// A small, static board (lists, the analyzing screen, previews).
class MiniBoard extends StatelessWidget {
  const MiniBoard({
    super.key,
    required this.board,
    this.orientation = Side.white,
    this.theme = BoardTheme.club,
    this.pieceSet = 0,
    this.lastMove,
    this.size,
    this.radius = HRadius.board,
  });

  /// Builds from a FEN; an unreadable FEN shows the start position.
  factory MiniBoard.fen(
    String fen, {
    Key? key,
    Side orientation = Side.white,
    BoardTheme theme = BoardTheme.club,
    int pieceSet = 0,
    double? size,
  }) {
    Board board;
    try {
      board = Board.parseFen(fen.split(' ').first);
    } catch (_) {
      board = Board.standard;
    }
    return MiniBoard(key: key, board: board, orientation: orientation, theme: theme, pieceSet: pieceSet, size: size);
  }

  final Board board;
  final Side orientation;
  final BoardTheme theme;
  final int pieceSet;
  final NormalMove? lastMove;
  final double? size;
  final double radius;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: SizedBox(
        width: size,
        height: size,
        child: AspectRatio(
          aspectRatio: 1,
          child: CustomPaint(painter: _MiniBoardPainter(board, orientation, theme, pieceSet, lastMove)),
        ),
      ),
    ),
  );
}

class _MiniBoardPainter extends CustomPainter {
  _MiniBoardPainter(this.board, this.orientation, this.theme, this.pieceSet, this.lastMove);

  final Board board;
  final Side orientation;
  final BoardTheme theme;
  final int pieceSet;
  final NormalMove? lastMove;

  Offset _origin(Square sq, double s) {
    final f = sq.file.value, r = sq.rank.value;
    return orientation == Side.black ? Offset((7 - f) * s, r * s) : Offset(f * s, (7 - r) * s);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 8;
    final light = Paint()..color = theme.light;
    final dark = Paint()..color = theme.dark;
    canvas.drawRect(Offset.zero & size, dark);
    for (var f = 0; f < 8; f++) {
      for (var r = 0; r < 8; r++) {
        if ((f + r).isOdd) canvas.drawRect(_origin(Square.fromCoords(File(f), Rank(r)), s) & Size(s, s), light);
      }
    }
    final m = lastMove;
    if (m != null) {
      final hl = Paint()..color = theme.highlight;
      canvas.drawRect(_origin(m.from, s) & Size(s, s), hl);
      canvas.drawRect(_origin(m.to, s) & Size(s, s), hl);
    }
    for (final (sq, piece) in board.pieces) {
      canvas.save();
      final o = _origin(sq, s);
      canvas.translate(o.dx, o.dy);
      PiecePainter(piece, set: pieceSet).paint(canvas, Size(s, s));
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_MiniBoardPainter old) =>
      old.board != board ||
      old.orientation != orientation ||
      old.theme != theme ||
      old.pieceSet != pieceSet ||
      old.lastMove != lastMove;
}
