import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:review_core/review_core.dart';

import '../../session/review_session.dart';
import '../../theme/palette.dart';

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

    return Scaffold(
      appBar: AppBar(title: Text('Engine details · ${a.fullCount}/${a.length} refined')),
      body: ListView.builder(
        itemCount: a.length,
        itemBuilder: (context, i) {
          final label = i == 0 ? 'Start' : game.plies[i - 1].numberedSan;
          final cls = s.review != null && i > 0 ? s.review!.moves[i - 1].moveClass.label : '';
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SizedBox(width: 92, child: Text(label, style: const TextStyle(fontWeight: FontWeight.w700))),
              Expanded(
                child: DefaultTextStyle.merge(
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12.5),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('quick  ${line(a.quick[i], i)}'),
                    Text('full   ${line(a.full[i], i)}', style: const TextStyle(color: Palette.textMuted)),
                    if (cls.isNotEmpty) Text(cls, style: const TextStyle(color: Palette.accent)),
                  ]),
                ),
              ),
            ]),
          );
        },
      ),
    );
  }
}
