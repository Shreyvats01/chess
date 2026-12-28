import 'dart:math' as math;

import 'package:dartchess/dartchess.dart' show Piece, Role, Side;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../coach/coach_service.dart';
import '../../design/design.dart';
import '../../settings/settings_controller.dart';
import '../widgets/board/pieces.dart';

/// Where a pawn stops on its way (levels.rs has the same walk).
const _ranks = [2, 4, 5, 6, 7, 8];
const _steps = 5;

extension XpLevelText on XpLevel {
  int get left => math.max(0, need.toInt() - xp.toInt());

  /// The walk so far in steps, with the part of the one under way.
  double get walked => level - 1 + (need == 0 ? 0 : xp.toInt() / need.toInt());

  String get square => '${'abcdefgh'[file % 8]}$rank';

  /// Queens made in all.
  int get made => boards * 8 + queens;

  String get toNext => rank == 7 ? '$left XP to a new queen' : '$left XP to level ${level + 1}';

  String get queensLine => switch (made) {
    0 => 'The first pawn is on its way',
    1 => 'One queen so far',
    final n => '$n queens so far',
  };

  String get spoken => 'Level $level. $toNext. Your pawn stands on $square. $queensLine.';
}

/// The pawn's walk up its file, laid on its side: eight squares, and the
/// queen it becomes at the end of them.
class LevelTrack extends ConsumerWidget {
  const LevelTrack({super.key, required this.to, this.from, this.height = 40});

  /// The walk as in [XpLevelText.walked]: shown at [to], coming from [from].
  final double to;
  final double? from;
  final double height;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final board = ref.watch(settingsProvider.select((s) => (theme: s.boardTheme, set: s.pieceSet)));
    // Whatever shows the track says in words where the pawn is.
    return ExcludeSemantics(
      child: LayoutBuilder(
        builder: (context, c) {
          final cell = math.min(height, c.maxWidth / 8);
          return TweenAnimationBuilder<double>(
            tween: Tween(begin: from ?? to, end: to),
            duration: HMotion.of(context, HMotion.countUp),
            curve: Curves.easeInOutCubic,
            builder: (context, walked, _) {
              // Rounding must not put a pawn a step back.
              final at = walked + 1e-9;
              final done = at.floor() % _steps;
              final part = at - at.floor();
              final rank = _ranks[done] + (_ranks[done + 1] - _ranks[done]) * part;
              return SizedBox(
                width: cell * 8,
                height: cell,
                child: CustomPaint(
                  painter: _TrackPainter(rank, board.theme),
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Positioned(
                        left: 7 * cell,
                        child: PieceView(_queen, set: board.set, size: cell, opacity: 0.4),
                      ),
                      Positioned(
                        left: (rank - 1) * cell,
                        child: PieceView(_pawn, set: board.set, size: cell),
                      ),
                    ],
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}

const _pawn = Piece(color: Side.white, role: Role.pawn);
const _queen = Piece(color: Side.white, role: Role.queen);

class _TrackPainter extends CustomPainter {
  _TrackPainter(this.rank, this.theme);
  final double rank;
  final BoardTheme theme;

  @override
  void paint(Canvas canvas, Size size) {
    final cell = size.height;
    canvas.clipRRect(RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(HRadius.board)));
    for (var i = 0; i < 8; i++) {
      canvas.drawRect(
        Rect.fromLTWH(i * cell, 0, cell + 0.5, cell),
        Paint()..color = i.isEven ? theme.dark : theme.light,
      );
    }
    // The way behind the pawn, from the square it set off on.
    canvas.drawRect(Rect.fromLTRB(cell, 0, (rank - 0.5) * cell, cell), Paint()..color = theme.highlight);
  }

  @override
  bool shouldRepaint(_TrackPainter old) => old.rank != rank || old.theme != theme;
}

/// The level, the walk, and what is left of this step.
class LevelView extends StatelessWidget {
  const LevelView(this.level, {super.key, this.before});
  final XpLevel level;

  /// Where a run of training began: the pawn sets off from there.
  final XpLevel? before;

  @override
  Widget build(BuildContext context) {
    final l = level;
    return Semantics(
      label: l.spoken,
      excludeSemantics: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: HSpace.x3,
            children: [
              Text('Level ${l.level}', style: HType.headline),
              Text(l.toNext, style: HType.caption),
            ],
          ),
          const SizedBox(height: HSpace.x3),
          LevelTrack(to: l.walked, from: before?.walked),
          const SizedBox(height: HSpace.x2),
          Text(l.queensLine, style: HType.caption),
        ],
      ),
    );
  }
}

/// A pawn that becomes a queen: it takes its last step as this appears.
class PromotionPicture extends ConsumerWidget {
  const PromotionPicture({super.key, this.size = 176, this.moves = true});
  final double size;

  /// Plays the last step; otherwise the queen just stands there.
  final bool moves;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final board = ref.watch(settingsProvider.select((s) => (theme: s.boardTheme, set: s.pieceSet)));
    final cell = size / 2;
    return ExcludeSemantics(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(size * 0.11),
        child: TweenAnimationBuilder<double>(
          tween: Tween(begin: moves ? 0 : 1, end: 1),
          duration: HMotion.of(context, HMotion.countUp * 1.6),
          builder: (context, v, _) {
            final step = Curves.easeInOutCubic.transform((v / 0.5).clamp(0, 1));
            final turn = Curves.easeOutBack.transform(((v - 0.55) / 0.45).clamp(0, 1));
            return SizedBox.square(
              dimension: size,
              child: Stack(
                children: [
                  for (var i = 0; i < 4; i++)
                    Positioned(
                      left: (i % 2) * cell,
                      top: (i ~/ 2) * cell,
                      child: ColoredBox(
                        color: i == 0 || i == 3 ? board.theme.light : board.theme.dark,
                        child: SizedBox.square(dimension: cell),
                      ),
                    ),
                  Positioned(
                    left: cell / 2,
                    top: cell * (1 - step) + cell * 0.5 * step,
                    child: PieceView(_pawn, set: board.set, size: cell, opacity: 1 - turn.clamp(0, 1)),
                  ),
                  Positioned(
                    left: cell / 2,
                    top: cell / 2,
                    child: Transform.scale(
                      scale: 0.5 + 0.65 * turn,
                      child: PieceView(_queen, set: board.set, size: cell, opacity: turn.clamp(0, 1)),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}
