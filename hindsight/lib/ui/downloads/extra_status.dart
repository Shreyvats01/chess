import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../design/design.dart';
import '../../downloads/downloads.dart';

String _title(Extra e, ExtraState s) => switch (s.stage) {
  ExtraStage.waiting => '${e.title} is next',
  ExtraStage.downloading => 'Downloading the ${e.title.toLowerCase()}',
  ExtraStage.building => 'Building the puzzle library',
  ExtraStage.done => '${e.title} is ready',
  ExtraStage.failed => '${e.title}: the download stopped',
};

/// How far one download is, with a way to stop it or try again.
class ExtraStatus extends ConsumerWidget {
  const ExtraStatus(this.extra, {super.key});
  final Extra extra;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(downloadsProvider.select((d) => d[extra]));
    if (s == null) return const SizedBox.shrink();
    final downloads = ref.read(downloadsProvider.notifier);
    return HSurface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                switch (s.stage) {
                  ExtraStage.done => HIcons.checkCircleFill,
                  ExtraStage.failed => HIcons.warning,
                  _ => HIcons.database,
                },
                size: 20,
                color: switch (s.stage) {
                  ExtraStage.done => HColors.win,
                  ExtraStage.failed => HColors.danger,
                  _ => HColors.text,
                },
              ),
              const SizedBox(width: HSpace.x2),
              Expanded(child: Text(_title(extra, s), style: HType.headline)),
              HIconButton(
                HIcons.close,
                tooltip: s.active ? 'Stop' : 'Dismiss',
                size: 18,
                onPressed: () => s.active ? downloads.cancel(extra) : downloads.dismiss(extra),
              ),
            ],
          ),
          if (s.stage != ExtraStage.done) ...[const SizedBox(height: HSpace.x1), Text(s.detail, style: HType.caption)],
          if (s.active && s.stage != ExtraStage.waiting) ...[
            const SizedBox(height: HSpace.x3),
            LinearProgressIndicator(
              value: s.fraction,
              minHeight: 4,
              color: HColors.win,
              backgroundColor: HColors.overlay,
              semanticsLabel: _title(extra, s),
            ),
          ],
          if (s.stage == ExtraStage.failed) ...[
            const SizedBox(height: HSpace.x3),
            HButton('Try again', kind: HButtonKind.ghost, onPressed: () => downloads.retry(extra)),
          ],
        ],
      ),
    );
  }
}

/// The downloads under way, for Today.
class ExtraCards extends ConsumerWidget {
  const ExtraCards({super.key, this.skip});

  /// One that is shown elsewhere on the page.
  final Extra? skip;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final shown = ref.watch(
      downloadsProvider.select(
        (d) => [
          for (final e in Extra.values)
            if (e != skip && d[e] != null) e.index,
        ].join(),
      ),
    );
    return Column(
      children: [
        for (final e in Extra.values)
          if (shown.contains('${e.index}')) ...[ExtraStatus(e), const SizedBox(height: HSpace.x4)],
      ],
    );
  }
}
