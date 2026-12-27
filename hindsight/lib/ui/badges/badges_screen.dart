import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../coach/coach_providers.dart';
import '../../coach/coach_service.dart';
import '../../design/design.dart';
import 'badge_screen.dart';
import 'emblem.dart';
import 'moments.dart';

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
    return Padding(
      padding: const EdgeInsets.only(bottom: HSpace.x8),
      child: HGroup(
        label: 'Badges',
        children: [
          for (final b in nearestFirst(badges).take(2)) BadgeRow(b, near: true, onTap: () => _open(context, b.id)),
          HRow(
            title: 'All badges',
            subtitle: 'Months, records and finds',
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
        leading: BadgeEmblem(b.rank, size: 48),
        title: b.name,
        subtitle: b.step == 0 ? b.what : (near ? b.toNext : b.rankLine),
        trailing: SizedBox(width: 56, child: StepBar(b)),
        onTap: onTap,
      ),
    );
  }
}

/// Every badge, the months, records and finds.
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
  });
  final List<BadgeView> badges;
  final List<MonthView> months;
  final List<Record> records;
  final List<Find> finds;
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
            if (near.isNotEmpty) ...[
              const Padding(padding: EdgeInsets.symmetric(horizontal: 4), child: HOverline('Closest to a new piece')),
              const SizedBox(height: HSpace.x2),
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
            HGroup(
              label: near.isEmpty ? 'All badges' : 'The others',
              footer: 'Badges here measure your chess, not your time. Whatever you earned stays.',
              children: [
                for (final b in badges)
                  if (!near.contains(b)) BadgeRow(b, onTap: () => onOpen(b.id)),
              ],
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
            if (finds.isNotEmpty) ...[const SizedBox(height: HSpace.x8), FindsGroup(finds)],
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
            BadgeEmblem(b.rank, size: 84),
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
