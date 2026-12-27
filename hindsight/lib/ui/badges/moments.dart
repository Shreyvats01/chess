import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../audio/sounds.dart';
import '../../coach/coach_providers.dart';
import '../../coach/coach_service.dart';
import '../../design/design.dart';
import '../../settings/settings_controller.dart';
import '../review/open_saved.dart';
import 'badge_screen.dart';
import 'emblem.dart';

extension MomentsText on Moments {
  int get count => news.length + months.length + finds.length + records.length;
  bool get isEmpty => count == 0;

  /// More than steps within a piece: worth a screen of its own.
  bool get big => first || months.isNotEmpty || finds.isNotEmpty || records.isNotEmpty || news.any((n) => n.newPiece);
}

/// "Closer: 12. 10 more to Bishop."
String newsLine(BadgeNews n) => n.newPiece ? '${n.name}: ${n.rank.label}' : '${n.name}: ${n.value}. ${n.toNext}';

/// Shows [m] and marks it seen.
Future<void> openMoments(BuildContext context, Moments m) =>
    Navigator.push(context, MaterialPageRoute<void>(fullscreenDialog: true, builder: (_) => MomentsScreen(m)));

/// One line where the player is anyway: something new was earned. Nothing
/// when there is not, or when badges are hidden.
class MomentsCard extends ConsumerWidget {
  const MomentsCard({super.key, this.padding = EdgeInsets.zero});

  /// Around the card, when there is one.
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final m = ref.watch(momentsProvider).value;
    if (m == null || m.isEmpty || !(ref.watch(badgesShownProvider).value ?? false)) return const SizedBox.shrink();
    final top = m.news.firstOrNull;
    final (Widget picture, String title) = switch (m) {
      _ when top != null => (BadgeEmblem(top.rank, size: 44), newsLine(top)),
      Moments(months: [final month, ...]) => (
        MonthEmblem(month, size: 44),
        '${monthNames[month.month - 1]} ${month.year}',
      ),
      Moments(finds: [final find, ...]) => (const _Disc(HIcons.sparkle), find.title),
      _ => (const _Disc(HIcons.trophy), '${m.records.first.title}: ${m.records.first.value}'),
    };
    return Padding(
      padding: padding,
      child: HGroup(
        children: [
          HRow(
            leading: picture,
            title: m.first ? 'What you had already earned' : title,
            subtitle: m.first
                ? 'From your games and training so far'
                : switch (m.count - 1) {
                    0 => 'New',
                    final n => 'New, and $n more',
                  },
            onTap: () => openMoments(context, m),
          ),
        ],
      ),
    );
  }
}

class _Disc extends StatelessWidget {
  const _Disc(this.icon);
  final IconData icon;

  @override
  Widget build(BuildContext context) => Container(
    width: 44,
    height: 44,
    decoration: BoxDecoration(color: HColors.raised, shape: BoxShape.circle),
    child: Icon(icon, size: 22, color: HColors.text),
  );
}

/// The steps a session earned, below its result.
class MomentsLines extends ConsumerWidget {
  const MomentsLines({super.key});

  static const _shown = 3;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final m = ref.watch(momentsProvider).value;
    if (m == null || m.first || !(ref.watch(badgesShownProvider).value ?? false)) return const SizedBox.shrink();
    // New pieces have their screen next.
    final steps = m.news.where((n) => !n.newPiece).toList();
    if (steps.isEmpty) return const SizedBox.shrink();
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final n in steps.take(_shown))
          Padding(
            padding: const EdgeInsets.only(top: HSpace.x3),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                BadgeEmblem(n.rank, size: 32),
                const SizedBox(width: HSpace.x3),
                Flexible(child: Text(newsLine(n), style: HType.callout)),
              ],
            ),
          ),
        if (steps.length > _shown)
          Padding(
            padding: const EdgeInsets.only(top: HSpace.x3),
            child: Text('and ${steps.length - _shown} more', style: HType.caption),
          ),
      ],
    );
  }
}

/// The end of a session: shows what deserves a screen, and marks as seen
/// what [MomentsLines] told.
Future<void> finishMoments(BuildContext context, WidgetRef ref) async {
  final m = ref.read(momentsProvider).value;
  if (m == null || m.isEmpty || !(ref.read(badgesShownProvider).value ?? false)) return;
  if (m.big) {
    await openMoments(context, m);
  } else {
    await ref.read(coachProvider).seeMoments();
    if (context.mounted) ref.invalidate(momentsProvider);
  }
}

/// What was earned: one new piece fills the screen, several things are a
/// list. Never one screen after another.
class MomentsScreen extends ConsumerStatefulWidget {
  const MomentsScreen(this.moments, {super.key});
  final Moments moments;

  @override
  ConsumerState<MomentsScreen> createState() => _MomentsScreenState();
}

class _MomentsScreenState extends ConsumerState<MomentsScreen> {
  @override
  void initState() {
    super.initState();
    unawaited(_seen());
    if (widget.moments.first || !widget.moments.big) return;
    Haptics.error();
    if (ref.read(settingsProvider).sound) Sounds.instance.badge();
  }

  Future<void> _seen() async {
    try {
      await ref.read(coachProvider).seeMoments();
      if (mounted) ref.invalidate(momentsProvider);
    } catch (e) {
      debugPrint('The news of badges was not marked as seen: $e');
    }
  }

  Future<void> _turnOff() async {
    await ref.read(coachProvider).showBadges(false);
    if (!mounted) return;
    ref.invalidate(badgesShownProvider);
    refreshCoach(ref);
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('Hidden. Settings › Coach shows them again.')));
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.moments;
    final margin = HSpace.margin(context);
    final one = !m.first && m.count == 1 && m.news.isNotEmpty && m.news.first.newPiece;
    return Scaffold(
      appBar: AppBar(
        leading: HIconButton(HIcons.close, tooltip: 'Close', onPressed: () => Navigator.maybePop(context)),
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: one ? _One(m.news.first) : _Many(m)),
                Padding(
                  padding: EdgeInsets.fromLTRB(margin, HSpace.x3, margin, margin),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (one) ...[
                        HButton(
                          'What earned it',
                          kind: HButtonKind.ghost,
                          expand: true,
                          onPressed: () => showProof(
                            context,
                            id: m.news.first.id,
                            step: m.news.first.step,
                            title: m.news.first.name,
                          ),
                        ),
                        const SizedBox(height: HSpace.x3),
                      ],
                      if (m.first) ...[
                        HButton('Hide badges', kind: HButtonKind.text, expand: true, onPressed: _turnOff),
                        const SizedBox(height: HSpace.x2),
                      ],
                      HButton('Done', expand: true, onPressed: () => Navigator.maybePop(context)),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A new piece: its picture, whose rim closes as it appears, and what it
/// says of the player.
class _One extends StatelessWidget {
  const _One(this.news);
  final BadgeNews news;

  @override
  Widget build(BuildContext context) {
    final n = news;
    return Center(
      child: SingleChildScrollView(
        padding: EdgeInsets.symmetric(horizontal: HSpace.margin(context)),
        child: Column(
          children: [
            TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: 1),
              duration: HMotion.of(context, HMotion.countUp),
              curve: HMotion.emphasized,
              builder: (context, v, _) => Transform.scale(
                scale: 0.9 + 0.1 * v,
                child: BadgeEmblem(n.rank, size: 176, filled: v),
              ),
            ),
            const SizedBox(height: HSpace.x8),
            Text(n.name, style: HType.headline.copyWith(color: HColors.textSecondary)),
            const SizedBox(height: HSpace.x1),
            Semantics(
              header: true,
              child: Text(n.rank.label, style: HType.title1, textAlign: TextAlign.center),
            ),
            const SizedBox(height: HSpace.x3),
            Text(n.said, style: HType.body, textAlign: TextAlign.center),
            const SizedBox(height: HSpace.x1),
            Text(
              n.toNext,
              style: HType.body.copyWith(color: HColors.textSecondary),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}

class _Many extends ConsumerWidget {
  const _Many(this.m);
  final Moments m;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final margin = HSpace.margin(context);
    return ListView(
      padding: EdgeInsets.fromLTRB(margin, 0, margin, HSpace.x4),
      children: [
        Semantics(
          header: true,
          child: Text(m.first ? 'What you had already earned' : 'New for you', style: HType.title1),
        ),
        if (m.first) ...[
          const SizedBox(height: HSpace.x2),
          Text(
            'Badges here measure your chess, not your time. These come from the games and training the coach already knew.',
            style: HType.body.copyWith(color: HColors.textSecondary),
          ),
        ],
        const SizedBox(height: HSpace.x6),
        if (m.news.isNotEmpty) ...[
          HGroup(
            label: 'Badges',
            children: [
              for (final n in m.news)
                HRow(
                  leading: BadgeEmblem(n.rank, size: 52),
                  title: '${n.name}: ${n.rank.label}',
                  subtitle: n.said,
                  onTap: () => showProof(context, id: n.id, step: n.step, title: n.name),
                ),
            ],
          ),
          const SizedBox(height: HSpace.x6),
        ],
        if (m.months.isNotEmpty) ...[
          HGroup(
            label: 'Months',
            children: [
              for (final x in m.months)
                HRow(
                  leading: MonthEmblem(x, size: 52),
                  title: '${monthNames[x.month - 1]} ${x.year}',
                  subtitle: '${x.points} quests done',
                ),
            ],
          ),
          const SizedBox(height: HSpace.x6),
        ],
        if (m.finds.isNotEmpty) ...[
          FindsGroup(m.finds, label: m.first ? 'Found in your games' : 'Found in a game of yours'),
          const SizedBox(height: HSpace.x6),
        ],
        if (m.records.isNotEmpty) RecordsGroup(m.records, label: 'New records'),
      ],
    );
  }
}

/// Rare things that happened in the player's games.
class FindsGroup extends ConsumerWidget {
  const FindsGroup(this.finds, {super.key, this.label = 'Found in your games'});
  final List<Find> finds;
  final String label;

  @override
  Widget build(BuildContext context, WidgetRef ref) => HGroup(
    label: label,
    children: [
      for (final f in finds)
        HRow(
          leading: const _Disc(HIcons.sparkle),
          title: f.title,
          subtitle: f.text,
          onTap: () => openSavedReview(context, ref, f.game, ply: f.ply),
        ),
    ],
  );
}

class RecordsGroup extends ConsumerWidget {
  const RecordsGroup(this.records, {super.key, this.label = 'Records'});
  final List<Record> records;
  final String label;

  @override
  Widget build(BuildContext context, WidgetRef ref) => HGroup(
    label: label,
    children: [
      for (final r in records)
        HRow(
          title: r.title,
          subtitle: r.detail.isEmpty ? null : r.detail,
          value: r.value,
          onTap: switch (r.game) {
            null => null,
            final id => () => openSavedReview(context, ref, id),
          },
        ),
    ],
  );
}
