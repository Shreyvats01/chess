import 'package:material_ui/material_ui.dart';
import 'package:review_core/review_core.dart';

import '../../design/design.dart';
import '../format.dart';

/// Lists the games in a multi-game PGN file.
class GamePickerScreen extends StatelessWidget {
  const GamePickerScreen({super.key, required this.games});
  final List<PgnGameSummary> games;

  @override
  Widget build(BuildContext context) {
    final margin = HSpace.margin(context);
    return Scaffold(
      appBar: AppBar(
        leading: HIconButton(HIcons.back, tooltip: 'Back', onPressed: () => Navigator.maybePop(context)),
        title: Text('${games.length} games'),
      ),
      body: SafeArea(
        top: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListView.builder(
              padding: EdgeInsets.fromLTRB(margin - HSpace.x2, HSpace.x2, margin - HSpace.x2, HSpace.x8),
              itemCount: games.length,
              itemBuilder: (context, i) {
                final g = games[i];
                final meta = [
                  g.event,
                  displayDate(g.date),
                ].whereType<String>().where((s) => s.isNotEmpty && s != '?').join(' · ');
                return InkWell(
                  borderRadius: BorderRadius.circular(HRadius.button),
                  onTap: () => Navigator.pop(context, g),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: HSpace.x2, vertical: HSpace.x3),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '${g.white} vs ${g.black}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: HType.body.copyWith(fontWeight: FontWeight.w500),
                              ),
                              if (meta.isNotEmpty) ...[
                                const SizedBox(height: 2),
                                Text(meta, maxLines: 1, overflow: TextOverflow.ellipsis, style: HType.caption),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(width: HSpace.x3),
                        Text(
                          g.result.replaceAll('1/2', '½'),
                          style: HType.callout.copyWith(color: HColors.textSecondary),
                        ),
                        const SizedBox(width: HSpace.x2),
                        Icon(HIcons.chevron, size: 16, color: HColors.textTertiary),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
