import 'dart:math' as math;

import 'package:dartchess/dartchess.dart' show Piece, Role, Side;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../coach/coach_service.dart';
import '../../design/design.dart';
import '../../settings/settings_controller.dart';
import '../widgets/board/pieces.dart';
import 'badge_art.dart';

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

/// The picture of a badge. It shows what the badge is about, in a frame that
/// gets a new shape with every piece; the rim fills in thirds, one for each
/// step within a piece, and after the king the crowns are counted. Faint
/// until the first step is earned.
class BadgeEmblem extends StatelessWidget {
  const BadgeEmblem(this.id, this.rank, {super.key, this.size = 48, this.filled = 1});
  BadgeEmblem.of(BadgeView badge, {super.key, this.size = 48, this.filled = 1}) : id = badge.id, rank = badge.rank;
  final String id;
  final Rank? rank;
  final double size;

  /// How much of the rim's last third is drawn, for its entrance.
  final double filled;

  @override
  Widget build(BuildContext context) {
    final r = rank;
    final crowns = r?.crowns ?? 0;
    // Whatever shows a badge says in words what the picture does.
    return ExcludeSemantics(
      child: CustomPaint(
        size: Size.square(size),
        painter: BadgePainter(
          id,
          piece: r?.piece,
          thirds: r == null ? 0 : (crowns > 0 ? 3 : r.thirds - 1 + filled),
          crowns: crowns,
        ),
        child: SizedBox.square(
          dimension: size,
          child: crowns == 0
              ? null
              // In the middle of the chip that [BadgePainter] draws. More than
              // one are a number alone: beside a crown it would be too small.
              : Align(
                  alignment: const Alignment(0, 0.973),
                  child: SizedBox.square(
                    dimension: size * 0.26,
                    child: Center(
                      child: crowns == 1
                          ? Icon(HIcons.crown, size: size * 0.18, color: HColors.onBrass)
                          : Text(
                              '$crowns',
                              textScaler: TextScaler.noScaling,
                              style: HType.caption.copyWith(
                                color: HColors.onBrass,
                                fontSize: size * (crowns > 9 ? 0.15 : 0.19),
                                fontWeight: FontWeight.w700,
                                height: 1,
                              ),
                            ),
                    ),
                  ),
                ),
        ),
      ),
    );
  }
}

/// The picture of something rare found in the player's games.
class FindEmblem extends StatelessWidget {
  const FindEmblem(this.id, {super.key, this.size = 48});
  final String id;
  final double size;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: CustomPaint(size: Size.square(size), painter: FindPainter(id)),
  );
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
