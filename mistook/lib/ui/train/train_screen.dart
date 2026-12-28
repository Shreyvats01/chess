import 'package:dartchess/dartchess.dart' show Side;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../coach/coach_providers.dart';
import '../../coach/coach_service.dart';
import '../../coach/opening_advice.dart';
import '../../coach/strategy.dart';
import '../../design/design.dart';
import '../../downloads/downloads.dart';
import '../downloads/extra_status.dart';
import '../settings/puzzle_library_screen.dart';
import 'checks_screen.dart';
import 'drill_screen.dart';
import 'drill_widgets.dart';
import 'endgame_screen.dart';
import 'openings_screen.dart';
import 'playouts_screen.dart';
import 'strategy_screen.dart';

/// Train: free practice by mode or theme, and the skill path.
class TrainScreen extends ConsumerWidget {
  const TrainScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final today = ref.watch(todayProvider);
    final path = ref.watch(pathProvider);
    final best = ref.watch(rushBestProvider).value ?? 0;
    final endgames = ref.watch(endgamesProvider).value;
    final playouts = ref.watch(playoutsProvider).value;
    final checks = ref.watch(checkRecordProvider).value;
    final strategy = ref.watch(strategyDoneProvider).value?.length ?? 0;
    final leaks = ref.watch(openingLeakCountProvider).value;
    final advice = [for (final side in Side.values) ...?ref.watch(openingAdviceProvider(side)).value]
      ..sort((a, b) => (b.record.expected - b.record.points).compareTo(a.record.expected - a.record.points));
    final margin = HSpace.margin(context);
    final t = today.value;
    final hasPuzzles = t?.hasPuzzles ?? true;
    return Scaffold(
      appBar: AppBar(
        centerTitle: false,
        titleSpacing: margin,
        title: Text('Train', style: HType.title2),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: ListView(
            padding: EdgeInsets.fromLTRB(margin, HSpace.x2, margin, HSpace.x12),
            children: [
              if (!hasPuzzles) ...[const LibraryNeededCard(), const SizedBox(height: HSpace.x6)],
              HFelt(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Puzzles at your level', style: HType.title2.copyWith(color: HColors.onFelt)),
                    const SizedBox(height: 2),
                    Text(
                      t == null ? 'Picked for you, one after another' : 'Puzzle rating ${t.rating.round()}',
                      style: HType.body.copyWith(color: HColors.onFeltSoft),
                    ),
                    const SizedBox(height: HSpace.x4),
                    HButton(
                      'Solve puzzles',
                      icon: HIcons.puzzle,
                      kind: HButtonKind.onFelt,
                      expand: true,
                      onPressed: hasPuzzles
                          ? () => openDrills(context, ref, const TrainDrills(TrainKind.adaptive, 'Puzzles'))
                          : null,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: HSpace.x8),
              HGroup(
                label: 'Openings',
                children: [
                  HRow(
                    leading: const _ModeIcon(HIcons.book),
                    title: 'Your openings',
                    subtitle: leaks == null || leaks == 0
                        ? 'Lines to learn, and your own games'
                        : '$leaks ${leaks == 1 ? 'move costs' : 'moves cost'} you points',
                    onTap: () =>
                        Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const OpeningsScreen())),
                  ),
                  if (advice.isNotEmpty)
                    HRow(
                      leading: const _ModeIcon(HIcons.trendDown),
                      title: 'Try another opening',
                      subtitle:
                          'As ${advice.first.side == Side.white ? 'White' : 'Black'}, you keep losing in the ${advice.first.record.name}',
                      onTap: () => Navigator.push(
                        context,
                        MaterialPageRoute<void>(builder: (_) => OpeningsScreen(side: advice.first.side)),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: HSpace.x8),
              HGroup(
                label: 'Practice',
                children: [
                  HRow(
                    leading: const _ModeIcon(HIcons.retry),
                    title: 'Review',
                    subtitle: t == null
                        ? 'Positions you missed, when they are due'
                        : (t.dueCards == 0 ? 'Nothing due right now' : '${t.dueCards} due now'),
                    onTap: () => openDrills(context, ref, const TrainDrills(TrainKind.review, 'Review')),
                  ),
                  HRow(
                    leading: const _ModeIcon(HIcons.lightning),
                    title: 'Puzzle Rush',
                    subtitle: 'Three minutes, three mistakes  ·  Best $best',
                    onTap: hasPuzzles ? () => openDrills(context, ref, const RushDrills()) : null,
                  ),
                  HRow(
                    leading: const _ModeIcon(HIcons.warning),
                    title: 'Blunder check',
                    subtitle: checks == null || checks.total == 0
                        ? 'Is this move safe? Which of these two?'
                        : '${checks.right} of ${checks.total} right so far',
                    onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const ChecksScreen())),
                  ),
                  HRow(
                    leading: const _ModeIcon(HIcons.timer),
                    title: 'Against the clock',
                    subtitle:
                        'Five decisions in 90 seconds${checks == null || checks.best == 0 ? '' : '  ·  Best ${checks.best}'}',
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute<void>(builder: (_) => const ChecksScreen(timed: true)),
                    ),
                  ),
                  HRow(
                    leading: const _ModeIcon(HIcons.list),
                    title: 'By theme',
                    subtitle: 'Forks, pins, mates, endgames …',
                    onTap: hasPuzzles
                        ? () => Navigator.push(
                            context,
                            MaterialPageRoute<void>(builder: (_) => const ThemePickerScreen()),
                          )
                        : null,
                  ),
                ],
              ),
              const SizedBox(height: HSpace.x8),
              HGroup(
                label: 'Study',
                children: [
                  HRow(
                    leading: const _ModeIcon(HIcons.compass),
                    title: 'Strategy',
                    subtitle: strategy == 0 ? 'Plans, weak squares, good trades' : '$strategy of 12 lessons done',
                    onTap: () =>
                        Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const StrategyScreen())),
                  ),
                  HRow(
                    leading: const _ModeIcon(HIcons.crown),
                    title: 'Endgames',
                    subtitle: _endgameLine(endgames),
                    onTap: () =>
                        Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const EndgamesScreen())),
                  ),
                  HRow(
                    leading: const _ModeIcon(HIcons.play),
                    title: 'Play it out',
                    subtitle: _playoutLine(playouts),
                    onTap: () =>
                        Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const PlayoutsScreen())),
                  ),
                ],
              ),
              const SizedBox(height: HSpace.x8),
              const Padding(padding: EdgeInsets.symmetric(horizontal: 4), child: HOverline('Skill path')),
              const SizedBox(height: HSpace.x1),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Text('Short lessons, ordered by what will help you most.', style: HType.caption),
              ),
              const SizedBox(height: HSpace.x3),
              path.when(
                loading: () => const Center(child: CircularProgressIndicator()),
                error: (e, _) => Text(coachErrorText(e), style: HType.callout),
                data: (units) => PathList(units: units, enabled: hasPuzzles),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

String _endgameLine(List<EndgameView>? list) {
  if (list == null || list.isEmpty) return 'Basic mates, king and pawn, rook endings';
  final due = list.where((e) => e.due).length;
  final stars = list.fold<int>(0, (n, e) => n + e.stars);
  final earned = '$stars of ${3 * list.length} stars';
  return due == 0 ? 'Mates, pawn and rook endings  ·  $earned' : '$due due again  ·  $earned';
}

String _playoutLine(List<PlayoutView>? list) {
  final due = list?.where((p) => p.due).length ?? 0;
  final fresh = list?.where((p) => p.attempts == 0).length ?? 0;
  if (due > 0) return '$due due again  ·  From your own games';
  return fresh == 0 ? 'Wins that got away, from your own games' : '$fresh from your own games, where they turned';
}

class _ModeIcon extends StatelessWidget {
  const _ModeIcon(this.icon);
  final IconData icon;

  @override
  Widget build(BuildContext context) => Container(
    width: 40,
    height: 40,
    decoration: BoxDecoration(color: HColors.accentSoft, borderRadius: BorderRadius.circular(HRadius.button)),
    child: Icon(icon, size: 20, color: HColors.accent),
  );
}

/// The skill path: one row per unit, with stars for practice solved.
class PathList extends ConsumerWidget {
  const PathList({super.key, required this.units, this.enabled = true, this.limit});
  final List<PathUnit> units;
  final bool enabled;
  final int? limit;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final shown = limit == null ? units : units.take(limit!).toList();
    return HGroup(
      children: [
        for (final u in shown)
          HRow(
            leading: _UnitBadge(unit: u),
            title: u.unit.title,
            subtitle: [
              if (u.recommended) 'Recommended',
              u.complete ? 'Done' : (u.step == 0 ? u.unit.summary : 'In progress'),
            ].join('  ·  '),
            trailing: Stars(u.stars),
            onTap: enabled ? () => startLesson(context, ref, u) : null,
          ),
      ],
    );
  }
}

/// Starts a unit's lesson: the concept, two examples, then practice.
Future<void> startLesson(BuildContext context, WidgetRef ref, PathUnit u) async {
  try {
    final s = await ref.read(coachProvider).startLesson(u.unit.skill);
    if (!context.mounted) return;
    await openDrills(context, ref, SessionDrills(s.id.toInt(), u.unit.title));
  } catch (e) {
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(coachErrorText(e))));
  }
}

class _UnitBadge extends StatelessWidget {
  const _UnitBadge({required this.unit});
  final PathUnit unit;

  @override
  Widget build(BuildContext context) {
    final color = unit.complete ? HColors.win : (unit.recommended ? HColors.accent : HColors.textTertiary);
    return Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: unit.complete ? HColors.win.withValues(alpha: 0.14) : HColors.overlay,
        border: Border.all(color: unit.recommended && !unit.complete ? HColors.accent : HColors.hairline, width: 1.5),
      ),
      child: Icon(unit.complete ? HIcons.check : HIcons.cap, size: 18, color: color),
    );
  }
}

/// Every teaching theme with puzzles in the library.
class ThemePickerScreen extends ConsumerWidget {
  const ThemePickerScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final themes = ref.watch(themesProvider);
    final margin = HSpace.margin(context);
    return Scaffold(
      appBar: AppBar(
        leading: HIconButton(HIcons.back, tooltip: 'Back', onPressed: () => Navigator.maybePop(context)),
        title: Text('By theme', style: HType.headline),
      ),
      body: themes.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text(coachErrorText(e), style: HType.callout)),
        data: (list) => Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListView(
              padding: EdgeInsets.fromLTRB(margin, HSpace.x2, margin, HSpace.x12),
              children: [
                HGroup(
                  children: [
                    for (final t in list)
                      HRow(
                        title: t.name,
                        subtitle: t.about,
                        value: _count(t.puzzles),
                        onTap: () => openDrills(context, ref, TrainDrills(TrainKind.theme, t.name, key: t.key)),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  static String _count(int n) => n >= 1000 ? '${(n / 1000).toStringAsFixed(n >= 10000 ? 0 : 1)}k' : '$n';
}

/// Shown when the app has no puzzles yet: where to get them, or how far
/// they are.
class LibraryNeededCard extends ConsumerWidget {
  const LibraryNeededCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      ref.watch(downloadsProvider.select((d) => d.containsKey(Extra.puzzles)))
      ? const ExtraStatus(Extra.puzzles)
      : _offer(context);

  Widget _offer(BuildContext context) => HSurface(
    onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const PuzzleLibraryScreen())),
    child: Row(
      children: [
        Icon(HIcons.database, size: 24, color: HColors.text),
        const SizedBox(width: HSpace.x3),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Get the puzzle library', style: HType.headline),
              const SizedBox(height: 2),
              Text(
                'Millions of rated puzzles from Lichess, free. Downloaded once, then everything runs offline.',
                style: HType.caption,
              ),
            ],
          ),
        ),
        Icon(HIcons.chevron, size: 16, color: HColors.textTertiary),
      ],
    ),
  );
}
