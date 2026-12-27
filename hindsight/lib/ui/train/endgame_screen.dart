import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../coach/coach_providers.dart';
import '../../coach/coach_service.dart';
import '../../coach/endgame_controller.dart';
import '../../design/design.dart';
import '../../play/position_judge.dart';
import 'board_drill_screen.dart';
import 'drill_widgets.dart';

/// The endgame drills by group, with your best stars on each.
class EndgamesScreen extends ConsumerWidget {
  const EndgamesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final list = ref.watch(endgamesProvider);
    final margin = HSpace.margin(context);
    return Scaffold(
      appBar: AppBar(
        leading: HIconButton(HIcons.back, tooltip: 'Back', onPressed: () => Navigator.maybePop(context)),
        title: Text('Endgames', style: HType.headline),
      ),
      body: list.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => DrillProblem(message: coachErrorText(e), onRetry: () => ref.invalidate(endgamesProvider)),
        data: (all) {
          final groups = <String, List<EndgameView>>{};
          for (final e in all) {
            groups.putIfAbsent(e.group, () => []).add(e);
          }
          return Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: ListView(
                padding: EdgeInsets.fromLTRB(margin, HSpace.x2, margin, HSpace.x12),
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Text(
                      'The defence is perfect: exact tables for king and queen, rook or pawn against king, '
                      'and Stockfish for the rest. Every move is checked, so a slip is caught where it happens.',
                      style: HType.caption,
                    ),
                  ),
                  const SizedBox(height: HSpace.x4),
                  for (final MapEntry(key: group, value: items) in groups.entries) ...[
                    HGroup(
                      label: group,
                      children: [
                        for (final e in items)
                          HRow(
                            leading: _GoalIcon(e),
                            title: e.title,
                            subtitle: [
                              if (e.due) 'Due again',
                              e.attempts == 0 ? e.about : '${e.attempts} ${e.attempts == 1 ? 'try' : 'tries'}',
                            ].join('  ·  '),
                            trailing: Stars(e.stars),
                            onTap: () => openEndgame(context, ref, e),
                          ),
                      ],
                    ),
                    const SizedBox(height: HSpace.x6),
                  ],
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _GoalIcon extends StatelessWidget {
  const _GoalIcon(this.e);
  final EndgameView e;

  @override
  Widget build(BuildContext context) => Container(
    width: 40,
    height: 40,
    decoration: BoxDecoration(
      color: HColors.overlay,
      borderRadius: BorderRadius.circular(HRadius.button),
      border: e.due ? Border.all(color: HColors.text, width: 1.5) : null,
    ),
    child: Icon(e.goal == EndgameGoal.win ? HIcons.crown : HIcons.flag, size: 20, color: HColors.text),
  );
}

/// Opens one endgame drill, then refreshes the stars and skills.
Future<void> openEndgame(BuildContext context, WidgetRef ref, EndgameView def) async {
  await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => EndgameDrillScreen(def: def)));
  refreshCoach(ref);
}

/// Plays one endgame drill against perfect defence and records the result
/// with the coach (stars, the spaced schedule and the skill).
class EndgameDrillScreen extends ConsumerWidget {
  const EndgameDrillScreen({super.key, required this.def});
  final EndgameView def;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final engine = def.judge == EndgameJudge.engine;
    return BoardDrillScreen<EndgameController>(
      title: def.title,
      board: 'Endgame board',
      engine: engine,
      open: () async {
        final coach = ref.read(coachProvider);
        final drill = await coach.endgameDrill(def.id);
        final judge = engine ? ref.read(positionJudgeProvider)() : null;
        return (drill, EndgameController(def: def, probe: coach.probe, judge: judge));
      },
      onRecorded: () => ref.invalidate(endgamesProvider),
      info: (c, feedback) => EndgameInfo(controller: c, feedback: feedback),
    );
  }
}

/// Beside the board: the goal and the count, the verdict on the last
/// move, the method, and the result once it is over.
class EndgameInfo extends StatelessWidget {
  const EndgameInfo({super.key, required this.controller, required this.feedback});
  final EndgameController controller;
  final DrillFeedback? feedback;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final def = c.def;
    final count = c.winGoal
        ? 'Move ${c.moves}${c.limit == null ? '' : ' of ${c.limit}'}'
        : 'Held ${c.moves} of ${def.hold} moves';
    return BoardDrillInfo(
      controller: c,
      feedback: feedback,
      caption: [c.winGoal ? 'Win' : 'Hold the draw', def.skillName, count].join('  ·  '),
      stars: c.success ? c.stars : null,
      callout: Callout(icon: HIcons.lightbulb, title: 'The method', text: def.idea),
    );
  }
}
