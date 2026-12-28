import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../coach/coach_providers.dart';
import '../../coach/coach_service.dart';
import '../../design/design.dart';
import 'badge_art.dart';
import 'badge_screen.dart';
import 'emblem.dart';
import 'level.dart';
import 'moments.dart';
import 'sealed_screen.dart';

/// The badges nearest to a new piece first; those with none left to reach
/// come last.
List<BadgeView> nearestFirst(List<BadgeView> badges) {
  final all = [...badges];
  // List.sort may swap equals: the ladder's own order decides then.
  final at = {for (final (i, b) in badges.indexed) b.id: i};
  all.sort((a, b) {
    final by = (b.towardPiece ?? -1).compareTo(a.towardPiece ?? -1);
    return by != 0 ? by : at[a.id]!.compareTo(at[b.id]!);
  });
  return all;
}

void _open(BuildContext context, String id) =>
    Navigator.push(context, MaterialPageRoute<void>(builder: (_) => BadgeScreen(id)));

/// Progress › Badges: the two nearest to a new piece, and the way to the
/// rest.
class BadgesSection extends ConsumerWidget {
  const BadgesSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!(ref.watch(badgesShownProvider).value ?? false)) return const SizedBox.shrink();
    final badges = ref.watch(badgesProvider).value;
    // Kept in place while it loads, so the page does not jump.
    if (badges == null) return const SizedBox(height: 240);
    final started = badges.where((b) => b.step > 0).length;
    final level = ref.watch(todayProvider).value?.level;
    return Padding(
      padding: const EdgeInsets.only(bottom: HSpace.x8),
      child: HGroup(
        label: 'Level and badges',
        children: [
          if (level != null)
            Container(
              alignment: AlignmentDirectional.centerStart,
              padding: const EdgeInsets.all(HSpace.x4),
              child: LevelView(level),
            ),
          for (final b in nearestFirst(badges).take(2)) BadgeRow(b, near: true, onTap: () => _open(context, b.id)),
          HRow(
            title: 'All badges',
            subtitle: 'Months, records, finds and sealed moves',
            value: '$started of ${badges.length} started',
            onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const BadgesScreen())),
          ),
        ],
      ),
    );
  }
}

class BadgeRow extends StatelessWidget {
  const BadgeRow(this.badge, {super.key, required this.onTap, this.near = false});
  final BadgeView badge;

  /// Says what is left, where that is little, rather than what there is.
  final bool near;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final b = badge;
    return Semantics(
      button: true,
      label: b.spoken,
      excludeSemantics: true,
      onTap: onTap,
      child: HRow(
        leading: BadgeEmblem.of(b, size: 52),
        title: b.name,
        subtitle: b.step == 0 ? b.what : (near ? b.toNext : b.rankLine),
        trailing: SizedBox(width: 56, child: StepBar(b)),
        onTap: onTap,
      ),
    );
  }
}

/// The level, every badge, the months, records, finds and sealed moves.
class BadgesScreen extends ConsumerWidget {
  const BadgesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final badges = ref.watch(badgesProvider);
    final rest = ref.watch(trophiesProvider).value;
    return Scaffold(
      appBar: AppBar(
        leading: HIconButton(HIcons.back, tooltip: 'Back', onPressed: () => Navigator.maybePop(context)),
        title: Text('Badges', style: HType.headline),
      ),
      body: switch (badges) {
        AsyncValue(:final value?) => BadgesView(
          badges: value,
          months: rest?.months ?? const [],
          records: rest?.records ?? const [],
          finds: rest?.finds ?? const [],
          album: rest?.album,
          level: ref.watch(todayProvider).value?.level,
          onOpen: (id) => _open(context, id),
        ),
        AsyncValue(:final error?) => Center(child: Text(coachErrorText(error), style: HType.callout)),
        _ => const Center(child: CircularProgressIndicator()),
      },
    );
  }
}

class BadgesView extends StatelessWidget {
  const BadgesView({
    super.key,
    required this.badges,
    required this.months,
    required this.records,
    required this.finds,
    required this.onOpen,
    this.album,
    this.level,
  });
  final List<BadgeView> badges;
  final List<MonthView> months;
  final List<Record> records;
  final List<Find> finds;
  final Album? album;
  final XpLevel? level;
  final void Function(String id) onOpen;

  @override
  Widget build(BuildContext context) {
    final margin = HSpace.margin(context);
    final near = nearestFirst(badges).where((b) => b.towardPiece != null).take(2).toList();
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640),
        child: ListView(
          padding: EdgeInsets.fromLTRB(margin, HSpace.x2, margin, HSpace.x12),
          children: [
            if (level case final l?) ...[HSurface(child: LevelView(l)), const SizedBox(height: HSpace.x8)],
            if (near.isNotEmpty) ...[
              const Padding(padding: EdgeInsets.symmetric(horizontal: 4), child: HOverline('Closest to a new piece')),
              const SizedBox(height: HSpace.x2),
              // Large text has one below the other.
              if (MediaQuery.textScalerOf(context).scale(1) > 1.4)
                for (final (i, b) in near.indexed)
                  Padding(
                    padding: EdgeInsets.only(top: i > 0 ? HSpace.x3 : 0),
                    child: SizedBox(
                      width: double.infinity,
                      child: _NearCard(b, onTap: () => onOpen(b.id)),
                    ),
                  )
              else
                IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final (i, b) in near.indexed) ...[
                        if (i > 0) const SizedBox(width: HSpace.x3),
                        Expanded(child: _NearCard(b, onTap: () => onOpen(b.id))),
                      ],
                    ],
                  ),
                ),
              const SizedBox(height: HSpace.x8),
            ],
            for (final family in BadgeFamily.values)
              if (badges.where((b) => BadgeFamily.of(b.id) == family) case final list when list.isNotEmpty) ...[
                Padding(padding: const EdgeInsets.symmetric(horizontal: 4), child: HOverline(family.label)),
                const SizedBox(height: HSpace.x3),
                _Shelf(list.toList(), onOpen: onOpen),
                const SizedBox(height: HSpace.x8),
              ],
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Text(
                'Badges here measure your chess, not your time. Whatever you earned stays.',
                style: HType.caption.copyWith(color: HColors.textTertiary),
              ),
            ),
            if (months.isNotEmpty) ...[
              const SizedBox(height: HSpace.x8),
              const Padding(padding: EdgeInsets.symmetric(horizontal: 4), child: HOverline('Months')),
              const SizedBox(height: HSpace.x3),
              Wrap(
                spacing: HSpace.x4,
                runSpacing: HSpace.x4,
                children: [
                  for (final m in months.reversed)
                    SizedBox(
                      width: 76,
                      child: Column(
                        children: [
                          MonthEmblem(m, size: 72),
                          const SizedBox(height: HSpace.x1),
                          ExcludeSemantics(
                            child: Text(
                              monthNames[m.month - 1],
                              style: HType.caption,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ],
            if (records.isNotEmpty) ...[const SizedBox(height: HSpace.x8), RecordsGroup(records)],
            if (finds.isNotEmpty) ...[
              const SizedBox(height: HSpace.x8),
              FindsGroup(
                finds,
                footer:
                    'Rare things turn up by themselves. ${{for (final f in finds) f.id}.length} of $findKinds kinds so far.',
              ),
            ],
            if (album case final a? when a.moves.isNotEmpty) ...[const SizedBox(height: HSpace.x8), AlbumGroup(a)],
          ],
        ),
      ),
    );
  }
}

/// Badges side by side, each with its picture, name and rank.
class _Shelf extends StatelessWidget {
  const _Shelf(this.badges, {required this.onOpen});
  final List<BadgeView> badges;
  final void Function(String id) onOpen;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, c) {
      // Large text needs the room of a whole row for two.
      final columns = switch (MediaQuery.textScalerOf(context).scale(1)) {
        > 1.4 => 2,
        _ => c.maxWidth >= 520 ? 4 : 3,
      };
      final width = (c.maxWidth - HSpace.x3 * (columns - 1)) / columns;
      return Wrap(
        spacing: HSpace.x3,
        runSpacing: HSpace.x5,
        children: [
          for (final b in badges)
            SizedBox(
              width: width,
              child: _ShelfTile(b, onTap: () => onOpen(b.id)),
            ),
        ],
      );
    },
  );
}

class _ShelfTile extends StatelessWidget {
  const _ShelfTile(this.badge, {required this.onTap});
  final BadgeView badge;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final b = badge;
    return Semantics(
      button: true,
      label: b.spoken,
      excludeSemantics: true,
      onTap: onTap,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(HRadius.card),
        child: Column(
          children: [
            BadgeEmblem.of(b, size: 84),
            const SizedBox(height: HSpace.x2),
            Text(b.name, style: HType.callout, textAlign: TextAlign.center),
            Text(b.rankLine, style: HType.caption, textAlign: TextAlign.center),
            const SizedBox(height: HSpace.x2),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: HSpace.x4),
              child: StepBar(b),
            ),
          ],
        ),
      ),
    );
  }
}

class _NearCard extends StatelessWidget {
  const _NearCard(this.badge, {required this.onTap});
  final BadgeView badge;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final b = badge;
    return Semantics(
      button: true,
      label: b.spoken,
      excludeSemantics: true,
      onTap: onTap,
      child: HSurface(
        onTap: onTap,
        child: Column(
          children: [
            BadgeEmblem.of(b, size: 104),
            const SizedBox(height: HSpace.x3),
            Text(b.name, style: HType.headline, textAlign: TextAlign.center),
            const SizedBox(height: 2),
            Text(b.toNext, style: HType.caption, textAlign: TextAlign.center),
          ],
        ),
      ),
    );
  }
}
