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
import 'level.dart';
import 'week.dart';

extension MomentsText on Moments {
  /// The level, where the pawn became a queen on the way to it. The steps
  /// between are told where a session ends.
  LevelNews? get queen => level?.promoted ?? false ? level : null;

  int get count =>
      news.length + months.length + finds.length + records.length + (queen == null ? 0 : 1) + (streak == null ? 0 : 1);
  bool get isEmpty => count == 0;

  /// More than steps within a piece: worth a screen of its own.
  bool get big =>
      first ||
      months.isNotEmpty ||
      finds.isNotEmpty ||
      records.isNotEmpty ||
      queen != null ||
      streak != null ||
      news.any((n) => n.newPiece);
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
    final shown = ref.watch(badgesShownProvider).value ?? false;
    final m = ref.watch(momentsProvider).value;
    if (m == null || m.isEmpty || !shown) return const SizedBox.shrink();
    final top = m.news.firstOrNull;
    final (Widget picture, String title) = switch (m) {
      _ when top != null => (BadgeEmblem(top.id, top.rank, size: 44), newsLine(top)),
      Moments(:final streak?) => (const _Disc(HIcons.flameFill), daysInARow(streak)),
      Moments(:final queen?) => (const PromotionPicture(size: 44, moves: false), 'Level ${queen.to.level}'),
      Moments(months: [final month, ...]) => (
        MonthEmblem(month, size: 44),
        '${monthNames[month.month - 1]} ${month.year}',
      ),
      Moments(finds: [final find, ...]) => (FindEmblem(find.id, size: 44), find.title),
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
  const _Disc(this.icon, {this.size = 44});
  final IconData icon;
  final double size;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(color: HColors.raised, shape: BoxShape.circle),
    child: Icon(icon, size: size / 2, color: HColors.text),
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
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final n in steps.take(_shown))
          Padding(
            padding: const EdgeInsets.only(top: HSpace.x3),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                BadgeEmblem(n.id, n.rank, size: 40),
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
  if (m == null || (m.isEmpty && m.level == null) || !(ref.read(badgesShownProvider).value ?? false)) return;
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
    final one =
        !m.first && m.count == 1 && (m.queen != null || m.streak != null || (m.news.firstOrNull?.newPiece ?? false));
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
                Expanded(child: one ? _One.of(m) : _Many(m)),
                Padding(
                  padding: EdgeInsets.fromLTRB(margin, HSpace.x3, margin, margin),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (one && m.news.isNotEmpty) ...[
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

/// One thing that was earned: its picture, which completes itself as it
/// appears, and what it says of the player.
class _One extends StatelessWidget {
  const _One({required this.picture, this.over, required this.title, required this.said, required this.next});

  factory _One.of(Moments m) {
    if (m.news.firstOrNull case final n?) {
      return _One(
        picture: (v) => BadgeEmblem(n.id, n.rank, size: 208, filled: v),
        over: n.name,
        title: n.rank.label,
        said: n.said,
        next: n.toNext,
      );
    }
    if (m.queen case final q?) {
      return _One(
        // It moves by itself.
        picture: (_) => const PromotionPicture(),
        over: 'Level ${q.to.level}',
        title: q.to.made == 1 ? 'Your first queen' : 'A new queen',
        said: q.to.made == 1
            ? 'Everything you train moves a pawn. This one reached the eighth rank.'
            : 'Your pawn reached the eighth rank. That makes ${q.to.made} queens.',
        next: 'The next one sets off on the ${'abcdefgh'[q.to.file % 8]}-file.',
      );
    }
    final n = m.streak!;
    return _One(
      picture: (v) => _StreakPicture(days: n, filled: v),
      title: daysInARow(n),
      said: 'That many days running, you made room for chess.',
      next: 'A day you miss does not undo what you learned in them.',
    );
  }

  /// Drawn with how far its entrance is, from 0 to 1.
  final Widget Function(double) picture;
  final String? over;
  final String title, said, next;

  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      padding: EdgeInsets.symmetric(horizontal: HSpace.margin(context)),
      child: Column(
        children: [
          TweenAnimationBuilder<double>(
            tween: Tween(begin: 0, end: 1),
            duration: HMotion.of(context, HMotion.countUp),
            curve: HMotion.emphasized,
            builder: (context, v, _) => Transform.scale(scale: 0.9 + 0.1 * v, child: picture(v)),
          ),
          const SizedBox(height: HSpace.x8),
          if (over case final over?) ...[
            Text(over, style: HType.headline.copyWith(color: HColors.textSecondary)),
            const SizedBox(height: HSpace.x1),
          ],
          Semantics(
            header: true,
            child: Text(title, style: HType.title1, textAlign: TextAlign.center),
          ),
          const SizedBox(height: HSpace.x3),
          Text(said, style: HType.body, textAlign: TextAlign.center),
          const SizedBox(height: HSpace.x1),
          Text(
            next,
            style: HType.body.copyWith(color: HColors.textSecondary),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    ),
  );
}

class _StreakPicture extends StatelessWidget {
  const _StreakPicture({required this.days, required this.filled});
  final int days;
  final double filled;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: SizedBox.square(
      dimension: 176,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Icon(HIcons.flameFill, size: 176, color: HColors.brass),
          Positioned(
            bottom: 34,
            child: Text(
              '${(days * filled).round()}',
              textScaler: TextScaler.noScaling,
              style: HType.title1.copyWith(color: HColors.onBrass, fontSize: 44, height: 1.1),
            ),
          ),
        ],
      ),
    ),
  );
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
        if (m.streak != null || m.queen != null) ...[
          HGroup(
            label: 'Your training',
            children: [
              if (m.streak case final n?)
                HRow(leading: const _Disc(HIcons.flameFill, size: 52), title: daysInARow(n), subtitle: 'Your streak'),
              if (m.queen case final q?)
                HRow(
                  leading: const PromotionPicture(size: 52, moves: false),
                  title: 'Level ${q.to.level}',
                  subtitle: q.to.queensLine,
                ),
            ],
          ),
          const SizedBox(height: HSpace.x6),
        ],
        if (m.news.isNotEmpty) ...[
          HGroup(
            label: 'Badges',
            children: [
              for (final n in m.news)
                HRow(
                  leading: BadgeEmblem(n.id, n.rank, size: 56),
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
  const FindsGroup(this.finds, {super.key, this.label = 'Found in your games', this.footer});
  final List<Find> finds;
  final String label;
  final String? footer;

  @override
  Widget build(BuildContext context, WidgetRef ref) => HGroup(
    label: label,
    footer: footer,
    children: [
      for (final f in finds)
        HRow(
          leading: FindEmblem(f.id, size: 52),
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
