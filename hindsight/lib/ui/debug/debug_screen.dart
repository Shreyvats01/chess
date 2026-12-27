import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:review_core/review_core.dart';

import '../../design/design.dart';
import '../../session/review_session.dart';

/// Engine details: every position's evaluation from both passes, the best
/// and second-best moves and the depth reached.
class DebugScreen extends ConsumerWidget {
  const DebugScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(reviewSessionProvider);
    if (s == null) return const Scaffold(body: Center(child: Text('No game loaded.')));
    final game = s.game;
    final a = s.analysis;
    String line(PositionEval? e, int i) {
      if (e == null) return '…';
      final pos = game.positions[i];
      final best = e.lines.isEmpty ? '—' : sanOfUci(pos, e.lines.first.uci);
      final second = e.lines.length > 1 ? '${sanOfUci(pos, e.lines[1].uci)} ${formatEvalShort(e.lines[1].eval)}' : '';
      return '${formatEval(e.eval).padRight(7)} d${e.depth.toString().padRight(3)} $best${second.isEmpty ? '' : '  ·  2nd $second'}';
    }

    final mono = HType.monoBody.copyWith(fontSize: 12);
    return Scaffold(
      appBar: AppBar(
        leading: HIconButton(HIcons.back, tooltip: 'Back', onPressed: () => Navigator.maybePop(context)),
        title: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('Engine details'),
            Text(
              '${a.fullCount} of ${a.length} positions refined',
              style: HType.caption.copyWith(color: HColors.textTertiary),
            ),
          ],
        ),
      ),
      body: ListView.separated(
        padding: EdgeInsets.symmetric(horizontal: HSpace.margin(context), vertical: HSpace.x2),
        itemCount: a.length,
        separatorBuilder: (_, _) => const Divider(),
        itemBuilder: (context, i) {
          final label = i == 0 ? 'Start' : game.plies[i - 1].numberedSan;
          final cls = s.review != null && i > 0 ? s.review!.moves[i - 1].moveClass : null;
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: HSpace.x2),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 96,
                  child: Row(
                    children: [
                      if (cls != null) ...[ClassDot(cls), const SizedBox(width: 6)],
                      Flexible(
                        child: Text(label, style: HType.callout.copyWith(fontWeight: FontWeight.w600)),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('quick  ${line(a.quick[i], i)}', style: mono),
                      Text('full   ${line(a.full[i], i)}', style: mono.copyWith(color: HColors.textSecondary)),
                      if (cls != null) Text(cls.label, style: HType.caption),
                    ],
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}
