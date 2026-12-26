import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../coach/coach_providers.dart';
import '../../coach/coach_service.dart';
import '../../data/online_games.dart';
import '../../design/design.dart';
import '../badges/moments.dart';
import '../badges/quests_card.dart';
import '../import/enter_game_screen.dart';
import '../import/fetch_games_screen.dart';
import '../plan/plan_card.dart';
import '../settings/settings_screen.dart';
import '../shell/shell.dart';
import '../badges/training.dart';
import '../train/drill_screen.dart';
import '../train/train_screen.dart';
import '../widgets/eval_widgets.dart' show HindsightMark;
import 'batch_card.dart';

/// Today: what the coach suggests now, the daily session, and the habit
/// loop (streak, XP, goal).
class TodayScreen extends ConsumerWidget {
  const TodayScreen({super.key});

  Future<void> _start(BuildContext context, WidgetRef ref, int minutes) async {
    try {
      final s = await ref.read(coachProvider).startSession(budgetMin: minutes);
      if (!context.mounted) return;
      await openDrills(context, ref, SessionDrills(s.id.toInt(), 'Today'));
    } catch (e) {
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(coachErrorText(e))));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final today = ref.watch(todayProvider);
    final plan = ref.watch(planProvider);
    final margin = HSpace.margin(context);
    return Scaffold(
      appBar: AppBar(
        centerTitle: false,
        titleSpacing: margin,
        title: Row(mainAxisSize: MainAxisSize.min, children: [
          const HindsightMark(size: 28),
          const SizedBox(width: 10),
          Text('Today', style: HType.title2),
        ]),
        actions: [
          if (today.value case final t? when t.badgesShown && t.streak.current > 0) _StreakChip(streak: t.streak.current, met: t.goalMet),
          HIconButton(
            HIcons.settings,
            tooltip: 'Settings',
            onPressed: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const SettingsScreen())),
          ),
          SizedBox(width: margin - 12),
        ],
      ),
      body: today.when(
        // Both at once, so that the page does not jump.
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text(coachErrorText(e), style: HType.callout)),
        data: (t) => plan.isLoading && !plan.hasValue && !plan.hasError ? const Center(child: CircularProgressIndicator()) : RefreshIndicator(
          onRefresh: () async => refreshCoach(ref),
          child: TodayView(
            today: t,
            onStart: (m) => _start(context, ref, m),
            onContinue: (id) => openDrills(context, ref, SessionDrills(id, 'Today')),
            onReview: () => openDrills(context, ref, const TrainDrills(TrainKind.review, 'Review')),
            onImport: (site) => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => FetchGamesScreen(site: site))),
            onPlay: () => showTab(context, ref, Tabs.play),
            news: const MomentsCard(padding: EdgeInsets.only(bottom: HSpace.x4)),
            quests: const QuestsCard(),
            plan: switch (plan.value) {
              final p? => PlanCard(plan: p),
              null => null,
            },
            offer: plan.hasValue && plan.value == null && t.placementDone ? const PlanOffer() : null,
          ),
        ),
      ),
    );
  }
}

/// Today's content, from the coach's [Today].
class TodayView extends StatelessWidget {
  const TodayView({
    super.key,
    required this.today,
    required this.onStart,
    required this.onContinue,
    required this.onReview,
    required this.onImport,
    this.onPlay,
    this.news,
    this.quests,
    this.plan,
    this.offer,
  });

  final Today today;
  final void Function(int minutes) onStart;
  final void Function(int sessionId) onContinue;
  final VoidCallback onReview;
  final void Function(GameSite site) onImport;
  final VoidCallback? onPlay;

  /// Something that was earned, and today's quests.
  final Widget? news, quests;

  /// Where the plan is; without one, the offer to make one.
  final Widget? plan, offer;

  @override
  Widget build(BuildContext context) {
    final t = today;
    final margin = HSpace.margin(context);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640),
        child: ListView(padding: EdgeInsets.fromLTRB(margin, HSpace.x2, margin, HSpace.x12), children: [
          Text(t.coachLine, style: HType.title1),
          const SizedBox(height: HSpace.x6),
          _HabitRow(today: t),
          const SizedBox(height: HSpace.x6),
          ?news,
          const BatchCard(),
          if (!t.hasPuzzles) ...[
            const LibraryNeededCard(),
            const SizedBox(height: HSpace.x4),
          ],
          if (plan != null) ...[
            plan!,
            const SizedBox(height: HSpace.x4),
          ],
          _SessionCard(today: t, onStart: onStart, onContinue: onContinue),
          if (t.dueCards > 0 && (t.session?.done ?? true)) ...[
            const SizedBox(height: HSpace.x4),
            HGroup(children: [
              HRow(
                leading: const Icon(HIcons.retry, color: HColors.text),
                title: '${t.dueCards} ${t.dueCards == 1 ? 'position is' : 'positions are'} due for review',
                subtitle: 'Spaced repetition: each comes back just before you would forget it',
                onTap: onReview,
              ),
            ]),
          ],
          if (offer != null) ...[
            const SizedBox(height: HSpace.x4),
            offer!,
          ],
          const SizedBox(height: HSpace.x8),
          if (quests != null && t.badgesShown) ...[
            quests!,
            const SizedBox(height: HSpace.x8),
          ],
          if (t.games == 0) ...[
            _GamesCard(onImport: onImport, onPlay: onPlay),
            const SizedBox(height: HSpace.x8),
          ],
          _WeeklyCard(weekly: t.weekly, games: t.games),
        ]),
      ),
    );
  }
}

class _StreakChip extends StatelessWidget {
  const _StreakChip({required this.streak, required this.met});
  final int streak;
  final bool met;

  @override
  Widget build(BuildContext context) => Semantics(
    label: '$streak day streak',
    excludeSemantics: true,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: HSpace.x2),
      child: Row(children: [
        Icon(met ? HIcons.flameFill : HIcons.flame, size: 20, color: met ? const Color(0xFFF08A24) : HColors.textSecondary),
        const SizedBox(width: 4),
        Text('$streak', style: HType.headline),
      ]),
    ),
  );
}

/// The streak in a line. One that ended is not a zero: there is what brings
/// it back, or what stays.
String _streakLine(Today t) {
  String days(int n) => '$n ${n == 1 ? 'day' : 'days'}';
  final trained = '${days(t.daysMet)} trained in all';
  if (!t.badgesShown) return trained;
  if (t.repair case final r?) {
    return 'Your ${r.days}-day streak ended. ${r.xpLeft} XP today brings it back.';
  }
  if (t.streak.current == 0) {
    return t.daysMet == 0 ? 'Reach it to start a streak' : 'Best streak ${days(t.streak.best)}  ·  $trained';
  }
  return [
    '${t.streak.current}-day streak',
    'best ${t.streak.best}',
    if (t.freezes > 0) '${t.freezes} ${t.freezes == 1 ? 'freeze' : 'freezes'} saved',
  ].join('  ·  ');
}

class _HabitRow extends StatelessWidget {
  const _HabitRow({required this.today});
  final Today today;

  @override
  Widget build(BuildContext context) {
    final t = today;
    final goal = t.goalXp.toInt();
    final xp = t.xpToday.toInt();
    return HSurface(
      child: Row(children: [
        GoalRing(xp: xp, goal: goal, size: 72),
        const SizedBox(width: HSpace.x4),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(t.goalMet ? 'Daily goal reached' : '${math.max(0, goal - xp)} XP to your daily goal', style: HType.headline),
            const SizedBox(height: HSpace.x1),
            Text(
              _streakLine(t),
              style: HType.caption,
            ),
            const SizedBox(height: HSpace.x1),
            Text('Puzzle rating ${t.rating.round()}${t.ratingRd > 150 ? ' (provisional)' : ''}', style: HType.caption),
          ]),
        ),
      ]),
    );
  }
}

/// XP toward the daily goal as a ring.
class GoalRing extends StatelessWidget {
  const GoalRing({super.key, required this.xp, required this.goal, this.size = 64});
  final int xp, goal;
  final double size;

  @override
  Widget build(BuildContext context) {
    final f = goal <= 0 ? 1.0 : (xp / goal).clamp(0.0, 1.0);
    return Semantics(
      label: '$xp of $goal XP today',
      excludeSemantics: true,
      child: SizedBox.square(
        dimension: size,
        child: Stack(alignment: Alignment.center, children: [
          SizedBox.square(
            dimension: size,
            child: TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: f),
              duration: HMotion.of(context, HMotion.countUp),
              curve: Curves.easeOutCubic,
              builder: (context, v, _) => CircularProgressIndicator(
                value: v,
                strokeWidth: 7,
                strokeCap: StrokeCap.round,
                color: f >= 1 ? HColors.win : const Color(0xFFF2C230),
                backgroundColor: HColors.overlay,
              ),
            ),
          ),
          Column(mainAxisSize: MainAxisSize.min, children: [
            Text('$xp', style: HType.headline),
            Text('/ $goal', style: HType.caption.copyWith(fontSize: 10)),
          ]),
        ]),
      ),
    );
  }
}

class _SessionCard extends StatefulWidget {
  const _SessionCard({required this.today, required this.onStart, required this.onContinue});
  final Today today;
  final void Function(int minutes) onStart;
  final void Function(int sessionId) onContinue;

  @override
  State<_SessionCard> createState() => _SessionCardState();
}

class _SessionCardState extends State<_SessionCard> {
  late int _minutes = widget.today.budgetMin;

  @override
  void didUpdateWidget(_SessionCard old) {
    super.didUpdateWidget(old);
    // A plan or a setting changed the usual length.
    if (old.today.budgetMin != widget.today.budgetMin) _minutes = widget.today.budgetMin;
  }

  /// A plan can ask for half an hour.
  List<int> get _lengths => widget.today.budgetMin >= 30 ? const [10, 20, 30] : const [5, 10, 20];

  @override
  Widget build(BuildContext context) {
    final t = widget.today;
    final s = t.session;
    if (s != null && !s.done) {
      return HSurface(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text('Today\'s session', style: HType.headline)),
            Text('${s.step} of ${s.steps}', style: HType.caption),
          ]),
          const SizedBox(height: HSpace.x3),
          LinearProgressIndicator(
            value: s.steps == 0 ? 0 : s.step / s.steps,
            minHeight: 4,
            color: HColors.win,
            backgroundColor: HColors.overlay,
          ),
          const SizedBox(height: HSpace.x3),
          // One put off for today is gone from the list.
          for (final b in s.blocks)
            if (b.count > 0) BlockRow(block: b),
          const SizedBox(height: HSpace.x3),
          HButton('Continue', icon: HIcons.play, expand: true, onPressed: () => widget.onContinue(s.id.toInt())),
        ]),
      );
    }
    final done = s != null && s.done;
    return HSurface(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(done ? HIcons.checkCircleFill : HIcons.sun, size: 22, color: done ? HColors.win : HColors.text),
          const SizedBox(width: HSpace.x2),
          Expanded(child: Text(done ? 'Session done  ·  +${s.xp} XP' : 'Today\'s session', style: HType.headline)),
        ]),
        const SizedBox(height: HSpace.x2),
        Text(
          done
              ? 'Want more? Your coach can build another one.'
              : switch (t.placementDone) {
                  false => 'First, ten puzzles to find your level. Then your coach builds sessions for you.',
                  // Long enough for a game (the planner's GAME_BUDGET).
                  _ when _minutes >= 20 => 'Reviews, one skill, endgames and openings. Every other day, a game.',
                  _ => 'Built for you: reviews, one skill to focus on, endgames and openings.',
                },
          style: HType.body.copyWith(color: HColors.textSecondary),
        ),
        const SizedBox(height: HSpace.x4),
        Row(children: [
          for (final (i, m) in _lengths.indexed) ...[
            if (i > 0) const SizedBox(width: HSpace.x2),
            Expanded(
              child: ChoiceChip(
                label: Center(child: Text('$m min')),
                selected: _minutes == m,
                onSelected: (_) => setState(() => _minutes = m),
              ),
            ),
          ],
        ]),
        const SizedBox(height: HSpace.x4),
        HButton(
          done ? 'Another session' : 'Start',
          icon: HIcons.play,
          expand: true,
          onPressed: t.hasPuzzles || t.dueCards > 0 ? () => widget.onStart(_minutes) : null,
        ),
      ]),
    );
  }
}

/// One block of a session plan, with its "why".
class BlockRow extends StatelessWidget {
  const BlockRow({super.key, required this.block});
  final BlockView block;

  @override
  Widget build(BuildContext context) {
    final b = block;
    final finished = b.done >= b.count;
    return InkWell(
      onTap: b.why.isEmpty
          ? null
          : () => showHSheet<void>(context, title: b.title, builder: (_) => Text(b.why, style: HType.body)),
      borderRadius: BorderRadius.circular(HRadius.chip),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(children: [
          Icon(finished ? HIcons.checkCircleFill : _icon(b.kind), size: 18, color: finished ? HColors.win : HColors.textSecondary),
          const SizedBox(width: HSpace.x3),
          Expanded(child: Text(b.title, style: HType.body.copyWith(color: finished ? HColors.textSecondary : HColors.text))),
          Text('${b.done.clamp(0, b.count)}/${b.count}', style: HType.caption),
          if (b.why.isNotEmpty) ...[
            const SizedBox(width: HSpace.x2),
            const Icon(HIcons.info, size: 14, color: HColors.textTertiary),
          ],
        ]),
      ),
    );
  }

  static IconData _icon(BlockKind k) => switch (k) {
    BlockKind.placement => HIcons.gauge,
    BlockKind.warmup => HIcons.sun,
    BlockKind.review => HIcons.retry,
    BlockKind.ownMistakes => HIcons.flag,
    BlockKind.lesson => HIcons.cap,
    BlockKind.focus => HIcons.target,
    BlockKind.mix => HIcons.sparkle,
    BlockKind.habit => HIcons.repeat,
    BlockKind.endgame => HIcons.crown,
    BlockKind.playout => HIcons.play,
    BlockKind.opening => HIcons.book,
    BlockKind.game => HIcons.sword,
    BlockKind.check => HIcons.gauge,
  };
}

class _GamesCard extends StatelessWidget {
  const _GamesCard({required this.onImport, required this.onPlay});
  final void Function(GameSite site) onImport;
  final VoidCallback? onPlay;

  @override
  Widget build(BuildContext context) => HGroup(
    label: 'Learn from your games',
    footer: 'Review a game you played and your coach turns your mistakes into training. '
        'Games you fetch by username count as yours. Only Chess.com and Lichess need a connection.',
    children: [
      if (onPlay != null) HRow(leading: const Icon(HIcons.sword, color: HColors.text), title: 'Play a first game here', onTap: onPlay),
      HRow(leading: const Icon(HIcons.horse, color: HColors.text), title: 'Enter one on the board', onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const EnterGameScreen()))),
      HRow(leading: const Icon(HIcons.globe, color: HColors.text), title: 'From Chess.com', onTap: () => onImport(GameSite.chessCom)),
      HRow(leading: const Icon(HIcons.globe, color: HColors.text), title: 'From Lichess', onTap: () => onImport(GameSite.lichess)),
    ],
  );
}

class _WeeklyCard extends StatelessWidget {
  const _WeeklyCard({required this.weekly, required this.games});
  final Weekly weekly;
  final int games;

  @override
  Widget build(BuildContext context) {
    final w = weekly;
    final change = w.ratingChange.round();
    final improved = w.mostImproved;
    Widget stat(String value, String label) => Expanded(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(value, style: HType.title2),
        Text(label, style: HType.caption),
      ]),
    );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const Padding(padding: EdgeInsets.symmetric(horizontal: 4), child: HOverline('This week')),
      const SizedBox(height: HSpace.x2),
      HSurface(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            stat('${w.activeDays}/7', 'days trained'),
            stat('${w.xp}', 'XP'),
            stat('${w.solved}/${w.puzzles}', 'puzzles solved'),
          ]),
          const SizedBox(height: HSpace.x4),
          Row(children: [
            stat('${w.minutes.round()}', 'minutes'),
            stat('${w.reviews}', 'reviews'),
            stat('${change >= 0 ? '+' : ''}$change', 'puzzle rating'),
          ]),
          if (improved != null && improved.after > improved.before) ...[
            const SizedBox(height: HSpace.x4),
            Row(children: [
              const Icon(HIcons.trendUp, size: 18, color: HColors.win),
              const SizedBox(width: HSpace.x2),
              Expanded(
                child: Text(
                  'Most improved: ${improved.name} (+${(improved.after - improved.before).round()})',
                  style: HType.callout,
                ),
              ),
            ]),
          ],
        ]),
      ),
    ]);
  }
}
