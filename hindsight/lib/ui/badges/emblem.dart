import 'dart:math' as math;

import 'package:dartchess/dartchess.dart' show Piece, Role, Side;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../coach/coach_service.dart';
import '../../design/design.dart';
import '../../settings/settings_controller.dart';
import '../widgets/board/pieces.dart';

const monthNames = [
  'January', 'February', 'March', 'April', 'May', 'June', //
  'July', 'August', 'September', 'October', 'November', 'December',
];

extension BadgePieceText on BadgePiece {
  String get label => switch (this) {
    BadgePiece.pawn => 'Pawn',
    BadgePiece.knight => 'Knight',
    BadgePiece.bishop => 'Bishop',
    BadgePiece.rook => 'Rook',
    BadgePiece.queen => 'Queen',
    BadgePiece.king => 'King',
  };

  Role get role => switch (this) {
    BadgePiece.pawn => Role.pawn,
    BadgePiece.knight => Role.knight,
    BadgePiece.bishop => Role.bishop,
    BadgePiece.rook => Role.rook,
    BadgePiece.queen => Role.queen,
    BadgePiece.king => Role.king,
  };
}

extension RankText on Rank {
  /// "Knight", "King with 2 crowns".
  String get label => switch (crowns) {
    0 => piece.label,
    1 => '${piece.label} with a crown',
    _ => '${piece.label} with $crowns crowns',
  };
}

extension BadgeText on BadgeView {
  /// "Knight, 2 of 3".
  String get rankLine => switch (rank) {
    null => 'Not started',
    final r when r.crowns > 0 => r.label,
    final r => '${r.label}, ${r.thirds} of 3',
  };

  /// What a screen reader says: "Closer, Knight, step two of three, 12 of 22.
  /// 10 more to Bishop."
  String get spoken {
    const words = ['zero', 'one', 'two', 'three'];
    final r = rank;
    final where = [
      name,
      if (r == null) 'not started' else r.label,
      if (r != null && r.crowns == 0) 'step ${words[r.thirds.clamp(0, 3)]} of three',
      if (next case final n?) '$value of $n',
    ].join(', ');
    return '$where. $toNext';
  }

  /// How far the player is between the piece they have and the next one,
  /// from 0 to 1. Null when there is none to reach.
  double? get towardPiece {
    // A new piece every third step, from the first.
    int start(int piece) => 3 * piece;
    final at = step == 0 ? -1 : (step - 1) ~/ 3;
    final to = start(at + 1);
    if (to >= ladder.length) return null;
    final from = at < 0 ? 0 : ladder[start(at)];
    return ((value - from) / math.max(1, ladder[to] - from)).clamp(0.0, 1.0);
  }
}

/// The picture of a badge: one of the app's own pieces on a plain disc. The
/// rim fills in thirds, one for each step within a piece; after the king
/// there are crowns to count.
class BadgeEmblem extends ConsumerWidget {
  const BadgeEmblem(this.rank, {super.key, this.size = 48, this.filled = 1});
  final Rank? rank;
  final double size;

  /// How much of the rim's last third is drawn, for its entrance.
  final double filled;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final r = rank;
    final set = ref.watch(settingsProvider.select((s) => s.pieceSet));
    final crowns = r?.crowns ?? 0;
    // Whatever shows a badge says in words what the picture does.
    return ExcludeSemantics(
      child: SizedBox.square(
        dimension: size,
        child: Stack(
          alignment: Alignment.center,
          children: [
            CustomPaint(
              size: Size.square(size),
              painter: _Rim(r == null ? 0 : (crowns > 0 ? 3 : r.thirds - 1 + filled), math.max(2, size / 18)),
            ),
            Padding(
              // Room for the crowns below it.
              padding: EdgeInsets.only(bottom: crowns > 0 ? size * 0.16 : 0),
              child: PieceView(
                Piece(color: Side.white, role: r?.piece.role ?? Role.pawn),
                set: set,
                size: size * (crowns > 0 ? 0.54 : 0.62),
                opacity: r == null ? 0.3 : 1,
              ),
            ),
            if (crowns > 0)
              Positioned(
                bottom: 0,
                child: Container(
                  padding: EdgeInsets.symmetric(horizontal: size * 0.07, vertical: size * 0.02),
                  decoration: BoxDecoration(color: HColors.brass, borderRadius: BorderRadius.circular(size)),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(HIcons.crown, size: size * 0.2, color: Colors.white),
                      if (crowns > 1)
                        Text(
                          '$crowns',
                          textScaler: TextScaler.noScaling,
                          style: HType.caption.copyWith(color: Colors.white, fontSize: size * 0.18, height: 1.1),
                        ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Rim extends CustomPainter {
  _Rim(this.thirds, this.width);
  final double thirds, width;
  final HPalette palette = HColors.palette;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final radius = size.shortestSide / 2 - width / 2;
    canvas.drawCircle(c, radius - width, Paint()..color = HColors.felt);
    const gap = 0.16;
    const sweep = 2 * math.pi / 3 - gap;
    final rect = Rect.fromCircle(center: c, radius: radius);
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..strokeCap = StrokeCap.round;
    for (var i = 0; i < 3; i++) {
      final from = -math.pi / 2 + gap / 2 + i * 2 * math.pi / 3;
      canvas.drawArc(rect, from, sweep, false, line..color = HColors.overlay);
      final part = (thirds - i).clamp(0.0, 1.0);
      if (part > 0) canvas.drawArc(rect, from, sweep * part, false, line..color = HColors.brass);
    }
  }

  @override
  bool shouldRepaint(_Rim old) => old.thirds != thirds || old.width != width || old.palette != palette;
}

/// The badge of a month: a piece on a pattern of squares, both made from
/// the month, with the year below. Faint until it is earned.
class MonthEmblem extends ConsumerWidget {
  const MonthEmblem(this.month, {super.key, this.size = 72});
  final MonthView month;
  final double size;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final set = ref.watch(settingsProvider.select((s) => s.pieceSet));
    final m = month;
    final theme = BoardTheme.values[(m.month - 1 + m.year) % BoardTheme.values.length];
    return Semantics(
      label: '${monthNames[m.month - 1]} ${m.year}${m.earned ? '' : ', ${m.points} of ${m.target} quests'}',
      excludeSemantics: true,
      child: Opacity(
        opacity: m.earned ? 1 : 0.55,
        child: SizedBox.square(
          dimension: size,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(size * 0.2),
            child: CustomPaint(
              painter: _Pattern(m.year * 12 + m.month, theme),
              child: Column(
                children: [
                  Expanded(
                    child: Center(
                      child: PieceView(
                        Piece(color: Side.white, role: Role.values[(m.month * 5 + m.year) % Role.values.length]),
                        set: set,
                        size: size * 0.58,
                      ),
                    ),
                  ),
                  Container(
                    width: double.infinity,
                    color: const Color(0xB80C1F18),
                    alignment: Alignment.center,
                    height: size * 0.24,
                    child: Text(
                      '${m.year}',
                      textScaler: TextScaler.noScaling,
                      style: HType.caption.copyWith(color: Colors.white, fontSize: size * 0.15, height: 1.1),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Pattern extends CustomPainter {
  _Pattern(this.seed, this.theme);
  final int seed;
  final HPalette palette = HColors.palette;
  final BoardTheme theme;

  static const _n = 6;

  @override
  void paint(Canvas canvas, Size size) {
    final dark = Color.lerp(theme.dark, HPalette.light.felt, 0.35)!;
    canvas.drawRect(Offset.zero & size, Paint()..color = dark);
    final cell = size.width / _n;
    final light = Paint()..color = Color.lerp(theme.light, theme.dark, 0.45)!;
    // The left half decides, the right half mirrors it.
    final random = math.Random(seed * 7919);
    for (var y = 0; y < _n; y++) {
      for (var x = 0; x < _n / 2; x++) {
        if (random.nextDouble() > 0.45) continue;
        for (final at in {x, _n - 1 - x}) {
          canvas.drawRect(Rect.fromLTWH(at * cell, y * cell, cell + 0.5, cell + 0.5), light);
        }
      }
    }
  }

  @override
  bool shouldRepaint(_Pattern old) => old.seed != seed || old.theme != theme || old.palette != palette;
}
