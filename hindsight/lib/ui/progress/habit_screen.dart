import 'dart:async';

import 'package:dartchess/dartchess.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../coach/coach_providers.dart';
import '../../coach/coach_service.dart';
import '../../design/design.dart';
import '../../settings/settings_controller.dart';
import '../review/open_saved.dart';
import '../train/drill_screen.dart';
import '../widgets/board/mini_board.dart';
import 'habits_group.dart';
import 'progress_screen.dart' show Sparkline;

/// Starts a short session on a habit.
Future<void> trainHabit(BuildContext context, WidgetRef ref, Habit h) async {
  try {
    final s = await ref.read(coachProvider).startHabit(h.key);
    if (!context.mounted) return;
    await openDrills(context, ref, SessionDrills(s.id.toInt(), h.label));
  } catch (e) {
    if (context.mounted) _say(context, coachErrorText(e));
  }
}

void _say(BuildContext context, String text) =>
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

/// One habit: where it stands, how it has gone, what to do about it, and
/// the games it comes from.
class HabitScreen extends ConsumerWidget {
  const HabitScreen({super.key, required this.habitKey});
  final String habitKey;

  Future<void> _forget(BuildContext context, WidgetRef ref, Habit h) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: HColors.raised,
        title: Text('Forget this habit?', style: HType.headline),
        content: Text(
          'The coach stops counting the ${h.misses} mistakes behind it and drops its reviews. '
          'If it happens again in new games, it comes back.',
          style: HType.body,
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Forget')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await ref.read(coachProvider).forgetHabit(h.key);
      refreshCoach(ref);
      ref.invalidate(gameHabitsProvider);
      if (context.mounted) await Navigator.maybePop(context);
    } catch (e) {
      if (context.mounted) _say(context, coachErrorText(e));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final habits = ref.watch(habitsProvider);
    final h = habits.value?.habits.where((h) => h.key == habitKey).firstOrNull;
    final hasPuzzles = ref.watch(todayProvider).value?.hasPuzzles ?? true;
    return Scaffold(
      appBar: AppBar(
        leading: HIconButton(HIcons.back, tooltip: 'Back', onPressed: () => Navigator.maybePop(context)),
        title: const Text('Habit'),
      ),
      body: SafeArea(
        child: h != null
            ? HabitView(
                habit: h,
                hasPuzzles: hasPuzzles,
                onTrain: () => trainHabit(context, ref, h),
                onForget: () => _forget(context, ref, h),
                onMoment: (m) => unawaited(openSavedReview(context, ref, m.game, ply: m.ply)),
              )
            : habits.isLoading
            ? const Center(child: CircularProgressIndicator())
            : Center(
                child: Padding(
                  padding: const EdgeInsets.all(HSpace.x8),
                  child: Text(
                    habits.hasError ? coachErrorText(habits.error!) : 'This is no longer one of your habits.',
                    style: HType.body,
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
      ),
    );
  }
}

/// A habit's page, from the coach's [Habit].
class HabitView extends ConsumerWidget {
  const HabitView({
    super.key,
    required this.habit,
    required this.onTrain,
    required this.onForget,
    required this.onMoment,
    this.hasPuzzles = true,
  });

  final Habit habit;
  final bool hasPuzzles;
  final VoidCallback onTrain, onForget;
  final void Function(HabitMoment m) onMoment;

  static String _pct(double v) => '${(v * 100).round()}%';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final h = habit;
    final margin = HSpace.margin(context);
    final settings = ref.watch(settingsProvider);
    final missed = h.kind == HabitKind.missed;
    final causes = [...h.causes]..sort((a, b) => b.count.compareTo(a.count));
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: ListView(
                padding: EdgeInsets.fromLTRB(margin, HSpace.x2, margin, HSpace.x6),
                children: [
                  Align(alignment: AlignmentDirectional.centerStart, child: HabitChip(h)),
                  const SizedBox(height: HSpace.x2),
                  Text(h.label, style: HType.title1),
                  const SizedBox(height: HSpace.x2),
                  Text([h.progressLine, if (h.detail.isNotEmpty) h.detail].join(' '), style: HType.body),
                  const SizedBox(height: HSpace.x6),
                  HSurface(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(missed ? 'Missed lately' : 'Happened lately', style: HType.caption),
                        const SizedBox(height: HSpace.x1),
                        Text(
                          '${h.recentMisses} of ${h.recentChances} ${missed ? 'chances' : 'games'}',
                          style: HType.title2,
                        ),
                        if (h.curve.length >= 2) ...[
                          const SizedBox(height: HSpace.x4),
                          Semantics(
                            label: 'From ${_pct(h.curve.first)} of the time to ${_pct(h.curve.last)}.',
                            child: Sparkline(
                              values: h.curve,
                              height: 72,
                              range: (0, [...h.curve, h.target].reduce((a, b) => a > b ? a : b)),
                              target: h.target,
                            ),
                          ),
                        ],
                        const SizedBox(height: HSpace.x2),
                        Text(
                          h.status == HabitStatus.fixed
                              ? 'The coach called it fixed on ${relativeDate(DateTime.fromMillisecondsSinceEpoch(h.statusMs.toInt()))}, '
                                    'and watches for it to come back.'
                              : 'It counts as fixed once the coach has seen enough to be sure it is under ${_pct(h.target)}, the dashed line.',
                          style: HType.caption,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: HSpace.x6),
                  HGroup(
                    label: missed ? 'What gave it away' : 'What to do about it',
                    children: [
                      Padding(
                        padding: const EdgeInsets.all(HSpace.x4),
                        child: Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: Text(h.advice, style: HType.body),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: HSpace.x6),
                  HGroup(
                    label: 'In numbers',
                    children: [
                      HRow(
                        title: missed ? 'Chances so far' : 'Games so far',
                        value: '${h.chances}  ·  ${missed ? '${h.misses} missed' : 'happened ${h.misses}×'}',
                      ),
                      if (h.peerRate case final peers?) HRow(title: 'Players at your level miss', value: _pct(peers)),
                      HRow(title: 'What it costs you now', value: '${h.cost.toStringAsFixed(2)} points a game'),
                      for (final c in causes)
                        HRow(
                          title: switch (c.cause) {
                            Cause.timeTrouble => 'Short of time',
                            Cause.rushed => 'Moved much faster than usual',
                            Cause.overlooked => 'Most at your level see it',
                            Cause.blindSpot => 'Had time, did not see it',
                          },
                          value: '${c.count} of ${h.misses}',
                        ),
                    ],
                  ),
                  if (h.moments.isNotEmpty) ...[
                    const SizedBox(height: HSpace.x6),
                    const Padding(padding: EdgeInsets.symmetric(horizontal: 4), child: HOverline('From your games')),
                    const SizedBox(height: HSpace.x2),
                    SizedBox(
                      height: 120 + MediaQuery.textScalerOf(context).scale(40),
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: h.moments.length,
                        separatorBuilder: (_, _) => const SizedBox(width: HSpace.x3),
                        itemBuilder: (context, i) {
                          final m = h.moments[i];
                          final when = relativeDate(DateTime.fromMillisecondsSinceEpoch(m.atMs.toInt()));
                          final turn = m.fen.split(' ').elementAtOrNull(1) == 'b' ? Side.black : Side.white;
                          final what = m.caught ? 'Blunder check' : 'Move ${(m.ply + 1) ~/ 2}';
                          return Semantics(
                            button: true,
                            label: '$when, $what. Open the game.',
                            excludeSemantics: true,
                            child: GestureDetector(
                              onTap: () => onMoment(m),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  MiniBoard.fen(
                                    m.fen,
                                    orientation: turn,
                                    theme: settings.boardTheme,
                                    pieceSet: settings.pieceSet,
                                    size: 120,
                                  ),
                                  const SizedBox(height: HSpace.x1),
                                  Text(when, style: HType.caption),
                                  Text(what, style: HType.caption.copyWith(color: HColors.textTertiary)),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                  const SizedBox(height: HSpace.x6),
                  HGroup(
                    children: [HRow(title: 'Forget this habit', destructive: true, chevron: false, onTap: onForget)],
                  ),
                ],
              ),
            ),
            Padding(
              padding: EdgeInsets.fromLTRB(margin, 0, margin, HSpace.x3),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (!hasPuzzles) ...[
                    Text(
                      'Add a puzzle library to practise this in new positions too.',
                      style: HType.caption,
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: HSpace.x2),
                  ],
                  HButton('Train this', icon: HIcons.target, expand: true, onPressed: onTrain),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
