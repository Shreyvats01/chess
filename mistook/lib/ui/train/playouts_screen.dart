import 'package:dartchess/dartchess.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../coach/coach_providers.dart';
import '../../coach/coach_service.dart';
import '../../coach/playout_controller.dart';
import '../../design/design.dart';
import '../../play/last_setup.dart';
import '../../play/play_controller.dart';
import '../../play/play_setup.dart';
import '../../play/position_judge.dart';
import '../../play/time_control.dart';
import '../../providers.dart';
import '../../settings/settings_controller.dart';
import '../widgets/board/mini_board.dart';
import 'board_drill_screen.dart';
import 'drill_widgets.dart';

extension PlayoutText on PlayoutView {
  /// "Win it against Rival", "Hold it".
  String get title {
    final what = goal == PlayoutGoal.win ? 'Win it' : 'Hold it';
    return opponent == null ? what : '$what against $opponent';
  }

  /// "Move 23 of the game on Dec 12".
  String get where {
    final move = 'Move ${(ply + 1) ~/ 2}';
    final date = atMs == 0 ? null : relativeDate(DateTime.fromMillisecondsSinceEpoch(atMs.toInt()));
    return [move, ?date].join('  ·  ');
  }
}

/// Positions from the player's own games to play on from, by what waits.
class PlayoutsScreen extends ConsumerWidget {
  const PlayoutsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final list = ref.watch(playoutsProvider);
    final margin = HSpace.margin(context);
    return Scaffold(
      appBar: AppBar(
        leading: HIconButton(HIcons.back, tooltip: 'Back', onPressed: () => Navigator.maybePop(context)),
        title: Text('Play it out', style: HType.headline),
      ),
      body: list.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => DrillProblem(message: coachErrorText(e), onRetry: () => ref.invalidate(playoutsProvider)),
        data: (all) => Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListView(
              padding: EdgeInsets.fromLTRB(margin, HSpace.x2, margin, HSpace.x12),
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Text(
                    'Positions from your own games, from the move where they turned. You play on against a bot at your level, '
                    'and every move is checked.',
                    style: HType.caption,
                  ),
                ),
                const SizedBox(height: HSpace.x4),
                if (all.isEmpty)
                  HSurface(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Nothing to play out yet', style: HType.headline),
                        const SizedBox(height: HSpace.x1),
                        Text(
                          'When a win gets away from you, or one move loses a game that was still open, the position waits here. '
                          'Your coach finds them in the games you play or review.',
                          style: HType.callout,
                        ),
                      ],
                    ),
                  ),
                for (final (label, items) in [
                  (
                    'Due again',
                    [
                      for (final p in all)
                        if (p.due) p,
                    ],
                  ),
                  (
                    'New',
                    [
                      for (final p in all)
                        if (p.attempts == 0) p,
                    ],
                  ),
                  (
                    'Played',
                    [
                      for (final p in all)
                        if (p.attempts > 0 && !p.due) p,
                    ],
                  ),
                ])
                  if (items.isNotEmpty) ...[
                    HGroup(label: label, children: [for (final p in items) _Row(p)]),
                    const SizedBox(height: HSpace.x6),
                  ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Row extends ConsumerWidget {
  const _Row(this.p);
  final PlayoutView p;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    final setup = Setup.parseFen(p.fen);
    final begun = SavedPlayout.load(ref.watch(sharedPreferencesProvider))?.id == p.id;
    return HRow(
      leading: MiniBoard(
        board: setup.board,
        orientation: setup.turn,
        theme: settings.boardTheme,
        pieceSet: settings.pieceSet,
        size: 52,
      ),
      title: p.title,
      subtitle: [p.where, if (begun) 'begun' else if (p.attempts > 0) p.passed ? 'went well' : 'not yet'].join('  ·  '),
      onTap: () => openPlayout(context, ref, p),
    );
  }
}

/// Opens one position to play out, then refreshes the skills.
Future<void> openPlayout(BuildContext context, WidgetRef ref, PlayoutView def) async {
  await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => PlayoutScreen(def: def)));
  refreshCoach(ref);
}

/// Plays one position on against a bot at the player's level. Left in the
/// middle, it goes on from there the next time.
class PlayoutScreen extends ConsumerWidget {
  const PlayoutScreen({super.key, required this.def});
  final PlayoutView def;

  @override
  Widget build(BuildContext context, WidgetRef ref) => BoardDrillScreen<PlayoutController>(
    title: def.title,
    board: 'Board',
    engine: true,
    open: () async {
      final drill = await ref.read(coachProvider).playoutDrill(def.id);
      final progress = await ref.read(progressProvider.future);
      final prefs = ref.read(sharedPreferencesProvider);
      final setup = PlaySetup(
        botRating: suggestedBotRating(progress.suggestedBot),
        side: Setup.parseFen(def.fen).turn,
        control: const TimeControl.untimed(),
        guidance: Guidance.off,
      );
      return (
        drill,
        PlayoutController(
          def: def,
          judge: ref.read(positionJudgeProvider)(),
          bot: ref.read(botFactoryProvider)(setup),
          curve: ref.read(reviewConfigProvider).winProbability,
          saved: SavedPlayout.load(prefs),
          onSave: (s) => SavedPlayout.store(prefs, s),
        ),
      );
    },
    onRecorded: () => ref.invalidate(playoutsProvider),
    info: (c, feedback) => BoardDrillInfo(
      controller: c,
      feedback: feedback,
      caption: ['${c.bot.name} ${c.bot.rating}', def.skillName, 'Move ${c.moves} of ${def.moves}'].join('  ·  '),
      callout: Callout(
        icon: HIcons.flag,
        title: c.winGoal ? 'You were winning here' : 'This was still a game',
        text: c.winGoal
            ? 'In your game the win got away. Give mate, or still be clearly ahead after ${def.moves} moves.'
            : 'In your game the next move lost it. Still be in it after ${def.moves} moves, or save a draw.',
      ),
    ),
  );
}
