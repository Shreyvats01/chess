import 'package:dartchess/dartchess.dart' show Board;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../coach/coach_providers.dart';
import '../../coach/coach_service.dart';
import '../../design/design.dart';
import '../../settings/settings_controller.dart';
import '../review/open_saved.dart';
import '../widgets/board/mini_board.dart';
import 'emblem.dart';
import 'training.dart';

/// One badge: how far the player is, what counts, the whole ladder with
/// what earned each step, and a way to work on it now.
class BadgeScreen extends ConsumerWidget {
  const BadgeScreen(this.id, {super.key});
  final String id;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final badges = ref.watch(badgesProvider);
    return Scaffold(
      appBar: AppBar(
        leading: HIconButton(HIcons.back, tooltip: 'Back', onPressed: () => Navigator.maybePop(context)),
      ),
      body: switch (badges) {
        AsyncValue(:final value?) => BadgePage(
          badge: value.firstWhere((b) => b.id == id),
          onTrain: () => trainForBadge(context, ref, id),
        ),
        AsyncValue(:final error?) => Center(child: Text(coachErrorText(error), style: HType.callout)),
        _ => const Center(child: CircularProgressIndicator()),
      },
    );
  }
}

class BadgePage extends StatelessWidget {
  const BadgePage({super.key, required this.badge, required this.onTrain});
  final BadgeView badge;
  final VoidCallback onTrain;

  @override
  Widget build(BuildContext context) {
    final b = badge;
    final margin = HSpace.margin(context);
    final next = b.next;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640),
        child: ListView(
          padding: EdgeInsets.fromLTRB(margin, 0, margin, HSpace.x12),
          children: [
            MergeSemantics(
              child: Column(
                children: [
                  BadgeEmblem.of(b, size: 148),
                  const SizedBox(height: HSpace.x4),
                  Semantics(
                    header: true,
                    child: Text(b.name, style: HType.title1, textAlign: TextAlign.center),
                  ),
                  const SizedBox(height: HSpace.x1),
                  Text(
                    b.said.isEmpty ? '${b.what}.' : b.said,
                    style: HType.body.copyWith(color: HColors.textSecondary),
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            ),
            const SizedBox(height: HSpace.x6),
            HSurface(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(child: Text(b.rankLine, style: HType.headline)),
                      if (next != null)
                        Text('${b.value} of $next', style: HType.callout.copyWith(color: HColors.textSecondary)),
                    ],
                  ),
                  if (next != null) ...[const SizedBox(height: HSpace.x3), ExcludeSemantics(child: StepBar(b))],
                  const SizedBox(height: HSpace.x3),
                  Text(b.toNext, style: HType.callout.copyWith(color: HColors.textSecondary)),
                ],
              ),
            ),
            const SizedBox(height: HSpace.x4),
            HButton(trainingFor(b.id), icon: HIcons.play, expand: true, onPressed: onTrain),
            const SizedBox(height: HSpace.x8),
            const Padding(padding: EdgeInsets.symmetric(horizontal: 4), child: HOverline('What counts')),
            const SizedBox(height: HSpace.x2),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Text(b.rule, style: HType.body),
            ),
            const SizedBox(height: HSpace.x8),
            HGroup(
              label: 'The ladder',
              footer: b.earned.isEmpty ? null : 'Tap a piece to see what earned it.',
              children: [
                for (final piece in BadgePiece.values) _LadderRow(badge: b, piece: piece),
                if (b.ladder.length > _kingSteps) _CrownRow(badge: b),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Steps from the first pawn to the full king.
const _kingSteps = 18;

/// How far the player is toward the next step.
class StepBar extends StatelessWidget {
  const StepBar(this.badge, {super.key});
  final BadgeView badge;

  @override
  Widget build(BuildContext context) {
    final b = badge;
    final from = b.step == 0 ? 0 : b.ladder[b.step - 1];
    final to = b.next ?? from + 1;
    return ClipRRect(
      borderRadius: BorderRadius.circular(3),
      child: LinearProgressIndicator(
        value: to <= from ? 1 : ((b.value - from) / (to - from)).clamp(0.0, 1.0),
        minHeight: 6,
        color: HColors.brass,
        backgroundColor: HColors.overlay,
      ),
    );
  }
}

class _LadderRow extends StatelessWidget {
  const _LadderRow({required this.badge, required this.piece});
  final BadgeView badge;
  final BadgePiece piece;

  @override
  Widget build(BuildContext context) {
    final b = badge;
    final first = 3 * piece.index + 1;
    final done = (b.step - first + 1).clamp(0, 3);
    final needs = [for (var s = first; s < first + 3 && s <= b.ladder.length; s++) b.ladder[s - 1]];
    if (needs.isEmpty) return const SizedBox.shrink();
    final last = b.earned.where((s) => s.step >= first && s.step < first + 3).lastOrNull;
    final rank = Rank(piece: piece, thirds: done, crowns: 0);
    return HRow(
      leading: done == 0
          ? Opacity(opacity: 0.4, child: BadgeEmblem(b.id, Rank(piece: piece, thirds: 0, crowns: 0), size: 44))
          : BadgeEmblem(b.id, rank, size: 44),
      title: piece.label,
      subtitle: 'at ${needs.join(', ')}',
      value: switch (last) {
        null => null,
        final s => relativeDate(DateTime.fromMillisecondsSinceEpoch(s.atMs)),
      },
      semanticLabel: '${piece.label}, $done of ${needs.length} steps',
      onTap: last == null
          ? null
          : () => showProof(context, id: b.id, step: last.step, title: '${b.name}: ${piece.label}'),
    );
  }
}

class _CrownRow extends StatelessWidget {
  const _CrownRow({required this.badge});
  final BadgeView badge;

  @override
  Widget build(BuildContext context) {
    final crowns = badge.step - _kingSteps;
    return HRow(
      leading: Opacity(
        opacity: crowns > 0 ? 1 : 0.4,
        child: BadgeEmblem(
          badge.id,
          Rank(piece: BadgePiece.king, thirds: 3, crowns: crowns < 1 ? 1 : crowns),
          size: 44,
        ),
      ),
      title: 'Crowns',
      subtitle: crowns > 0
          ? '$crowns so far, the next at ${badge.next ?? badge.value}'
          : 'The first at ${badge.ladder.last}',
    );
  }
}

/// What earned a step: the games, puzzles or positions, each to look at
/// again where that is possible.
Future<void> showProof(BuildContext context, {required String id, required int step, required String title}) =>
    showHSheet<void>(
      context,
      title: title,
      subtitle: 'What earned this step',
      builder: (_) => _Proof(id: id, step: step),
    );

class _Proof extends ConsumerStatefulWidget {
  const _Proof({required this.id, required this.step});
  final String id;
  final int step;

  @override
  ConsumerState<_Proof> createState() => _ProofState();
}

class _ProofState extends ConsumerState<_Proof> {
  late final _items = ref.read(coachProvider).badgeProof(widget.id, widget.step);

  @override
  Widget build(BuildContext context) {
    final board = ref.watch(settingsProvider.select((s) => (theme: s.boardTheme, set: s.pieceSet)));
    return FutureBuilder(
      future: _items,
      builder: (context, snap) {
        if (snap.hasError) return Text(coachErrorText(snap.error!), style: HType.callout);
        final items = snap.data;
        if (items == null) return const SizedBox(height: 96, child: Center(child: CircularProgressIndicator()));
        if (items.isEmpty) return Text('This one was counted before the coach kept what earned it.', style: HType.body);
        return HGroup(
          children: [
            for (final i in items)
              HRow(
                leading: switch (i.fen) {
                  null => null,
                  final fen => MiniBoard(
                    board: Board.parseFen(fen.split(' ').first),
                    theme: board.theme,
                    pieceSet: board.set,
                    size: 52,
                  ),
                },
                title: i.title,
                subtitle: [
                  if (i.detail.isNotEmpty) i.detail,
                  if (i.atMs case final at?) relativeDate(DateTime.fromMillisecondsSinceEpoch(at)),
                ].join('  ·  '),
                onTap: switch (i.game) {
                  null => null,
                  final game => () => openSavedReview(context, ref, game),
                },
              ),
          ],
        );
      },
    );
  }
}
