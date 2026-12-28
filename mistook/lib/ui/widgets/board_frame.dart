import 'package:dartchess/dartchess.dart';
import 'package:material_ui/material_ui.dart';

import '../../design/design.dart';
import 'board/pieces.dart';

/// The pieces a side has taken, and by how much it is ahead.
class CapturedPieces extends StatelessWidget {
  const CapturedPieces({super.key, required this.board, required this.side, required this.pieceSet, this.size = 16});

  final Board board;
  final Side side;
  final int pieceSet;
  final double size;

  static const _start = {Role.pawn: 8, Role.knight: 2, Role.bishop: 2, Role.rook: 2, Role.queen: 1};
  static const _value = {Role.pawn: 1, Role.knight: 3, Role.bishop: 3, Role.rook: 5, Role.queen: 9};

  @override
  Widget build(BuildContext context) {
    int count(Side s, Role r) => board.pieces.where((p) => p.$2.color == s && p.$2.role == r).length;
    int material(Side s) => [for (final e in _value.entries) e.value * count(s, e.key)].fold(0, (a, b) => a + b);
    final diff = material(side) - material(side.opposite);
    final taken = [
      for (final role in const [Role.queen, Role.rook, Role.bishop, Role.knight, Role.pawn])
        for (var i = 0; i < (_start[role]! - count(side.opposite, role)).clamp(0, 8); i++) role,
    ];
    final lefts = <double>[];
    var x = 0.0;
    for (var i = 0; i < taken.length; i++) {
      // Pieces of a kind overlap; the next kind stands a little apart.
      if (i > 0) x += taken[i] == taken[i - 1] ? size * 0.42 : size * 0.8;
      lefts.add(x);
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (taken.isNotEmpty)
          ExcludeSemantics(
            child: SizedBox(
              height: size,
              width: x + size,
              child: Stack(
                children: [
                  for (final (i, role) in taken.indexed)
                    Positioned(
                      left: lefts[i],
                      child: PieceView(
                        Piece(color: side.opposite, role: role),
                        set: pieceSet,
                        size: size,
                      ),
                    ),
                ],
              ),
            ),
          ),
        if (diff > 0)
          Semantics(
            label: 'ahead by $diff',
            excludeSemantics: true,
            child: Padding(
              padding: const EdgeInsets.only(left: 4),
              child: Text('+$diff', style: HType.caption.copyWith(fontWeight: FontWeight.w600)),
            ),
          ),
      ],
    );
  }
}

/// One action of a [BoardToolbar].
class ToolItem {
  const ToolItem(this.icon, this.label, this.onTap, {this.strong = false, this.busy = false});
  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  /// The one to press next.
  final bool strong;
  final bool busy;
}

/// The bar under a board: what you can do, each an icon over its name,
/// always in the same place and in reach of a thumb.
class BoardToolbar extends StatelessWidget {
  const BoardToolbar(this.items, {super.key});
  final List<ToolItem> items;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: HColors.surface,
      border: Border(top: BorderSide(color: HColors.hairline)),
    ),
    child: SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: HSpace.x2, vertical: 6),
        child: Row(
          children: [for (final i in items) Expanded(flex: i.strong ? 5 : 4, child: _ToolButton(i))],
        ),
      ),
    ),
  );
}

class _ToolButton extends StatelessWidget {
  const _ToolButton(this.item);
  final ToolItem item;

  @override
  Widget build(BuildContext context) {
    final on = item.onTap != null && !item.busy;
    final color = item.strong ? HColors.onPrimary : (on ? HColors.text : HColors.textTertiary.withValues(alpha: 0.5));
    return MergeSemantics(
      child: Semantics(
        button: true,
        enabled: on,
        child: Material(
          color: item.strong ? HColors.primary : Colors.transparent,
          borderRadius: BorderRadius.circular(HRadius.button),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: on ? item.onTap : null,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 52),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  item.busy
                      ? const SizedBox.square(
                          dimension: 24,
                          child: Padding(padding: EdgeInsets.all(3), child: CircularProgressIndicator(strokeWidth: 2)),
                        )
                      : Icon(item.icon, size: 24, color: color),
                  const SizedBox(height: 2),
                  Text(
                    item.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textScaler: MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.3),
                    style: HType.caption.copyWith(fontSize: 11.5, height: 1.25, color: color),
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
