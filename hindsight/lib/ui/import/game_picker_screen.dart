import 'package:material_ui/material_ui.dart';
import 'package:review_core/review_core.dart';

import '../../theme/palette.dart';
import '../summary/summary_screen.dart' show displayDate;

/// Lists the games in a multi-game PGN file.
class GamePickerScreen extends StatelessWidget {
  const GamePickerScreen({super.key, required this.games});
  final List<PgnGameSummary> games;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text('${games.length} games in this file')),
    body: ListView.separated(
      itemCount: games.length,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (context, i) {
        final g = games[i];
        return ListTile(
          title: Text('${g.white} vs ${g.black}'),
          subtitle: Text([g.event, displayDate(g.date)].whereType<String>().where((s) => s.isNotEmpty && s != '?').join(' · '),
              style: const TextStyle(color: Palette.textMuted)),
          trailing: Text(g.result, style: const TextStyle(fontWeight: FontWeight.w700)),
          onTap: () => Navigator.pop(context, g),
        );
      },
    ),
  );
}
