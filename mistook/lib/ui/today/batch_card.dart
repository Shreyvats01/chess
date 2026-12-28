import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../design/design.dart';
import '../../session/batch_analyzer.dart';

/// Progress of the background "learn from my recent games" run.
class BatchCard extends ConsumerWidget {
  const BatchCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final b = ref.watch(batchAnalyzerProvider);
    if (b == null) return const SizedBox.shrink();
    final notifier = ref.read(batchAnalyzerProvider.notifier);
    final title = b.running
        ? 'Analysing your games  ·  ${b.done + 1 > b.total ? b.total : b.done + 1} of ${b.total}'
        : (b.learned == 0
              ? 'No new games to learn from'
              : 'Learned from ${b.learned} ${b.learned == 1 ? 'game' : 'games'}');
    final body = b.running
        ? 'A quick engine pass, then your mistakes become training. It pauses while you review a game.'
        : (b.error ?? 'Your skill map and today\'s session now use them.');
    return Padding(
      padding: const EdgeInsets.only(bottom: HSpace.x4),
      child: HSurface(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  b.running ? HIcons.gauge : HIcons.checkCircleFill,
                  size: 20,
                  color: b.running ? HColors.text : HColors.win,
                ),
                const SizedBox(width: HSpace.x2),
                Expanded(child: Text(title, style: HType.headline)),
                HIconButton(
                  HIcons.close,
                  tooltip: b.running ? 'Stop' : 'Dismiss',
                  size: 18,
                  onPressed: b.running ? notifier.cancel : notifier.dismiss,
                ),
              ],
            ),
            const SizedBox(height: HSpace.x1),
            Text(body, style: HType.caption),
            if (b.running) ...[
              const SizedBox(height: HSpace.x3),
              LinearProgressIndicator(
                value: b.fraction,
                minHeight: 4,
                color: HColors.win,
                backgroundColor: HColors.overlay,
              ),
            ],
          ],
        ),
      ),
    );
  }
}
