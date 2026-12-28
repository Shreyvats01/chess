import 'package:dartchess/dartchess.dart';
import 'package:material_ui/material_ui.dart';
import 'package:review_core/review_core.dart';

import '../../design/design.dart';

/// The engine's best lines from a position: the evaluation in a tag of the
/// colour that is better, then the moves. Tapping one plays it through.
class EngineLines extends StatelessWidget {
  const EngineLines({
    super.key,
    required this.lines,
    required this.position,
    required this.evalText,
    this.depth,
    this.error,
    this.onTap,
  });

  final List<EngineLine> lines;
  final Position position;
  final String Function(Eval) evalText;
  final int? depth;
  final String? error;
  final void Function(EngineLine line)? onTap;

  @override
  Widget build(BuildContext context) {
    if (lines.isEmpty) {
      return Center(
        child: Text(error ?? (position.isGameOver ? 'The game is over here.' : 'Thinking…'), style: HType.caption),
      );
    }
    return ListView(
      padding: EdgeInsets.zero,
      children: [
        for (final (i, l) in lines.indexed)
          Semantics(
            button: onTap != null,
            child: InkWell(
              borderRadius: BorderRadius.circular(HRadius.chip),
              onTap: onTap == null ? null : () => onTap!(l),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: [
                    _Tag(l.eval, evalText(l.eval)),
                    const SizedBox(width: HSpace.x2),
                    Expanded(
                      child: Text(
                        numberedLine(position, sanLine(position, l.pv, max: 10)),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: HType.callout.copyWith(color: i == 0 ? HColors.text : HColors.textSecondary),
                      ),
                    ),
                    if (i == 0 && depth != null && depth! > 0) ...[
                      const SizedBox(width: HSpace.x2),
                      Text('depth $depth', style: HType.caption.copyWith(color: HColors.textTertiary)),
                    ],
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _Tag extends StatelessWidget {
  const _Tag(this.eval, this.text);
  final Eval eval;
  final String text;

  @override
  Widget build(BuildContext context) {
    final white = eval.pawnsFor(Side.white, mateCap: 20) >= 0;
    return Container(
      constraints: const BoxConstraints(minWidth: 48),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: white ? HColors.whiteSide : HColors.blackSide,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: HColors.hairlineStrong),
      ),
      child: Text(
        text,
        style: HType.caption.copyWith(fontWeight: FontWeight.w700, color: white ? HPalette.light.text : Colors.white),
      ),
    );
  }
}
