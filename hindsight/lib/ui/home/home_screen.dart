import 'package:dartchess/dartchess.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:review_core/review_core.dart';

import '../../data/online_games.dart';
import '../../data/review_store.dart';
import '../../design/design.dart';
import '../../providers.dart';
import '../../settings/settings_controller.dart';
import '../import/enter_game_screen.dart';
import '../import/fetch_games_screen.dart';
import '../import/import_flow.dart';
import '../import/paste_pgn_screen.dart';
import '../settings/settings_screen.dart';
import '../widgets/board/mini_board.dart';

/// The Review tab: your latest review up top, earlier ones below, and one
/// way to start a new review.
class HomeScreen extends ConsumerWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final recent = ref.watch(recentReviewsProvider);
    final margin = HSpace.margin(context);
    return Scaffold(
      appBar: AppBar(
        centerTitle: false,
        titleSpacing: margin,
        title: Text('Review', style: HType.title2),
        actions: [
          HIconButton(
            HIcons.settings,
            tooltip: 'Settings',
            onPressed: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const SettingsScreen())),
          ),
          SizedBox(width: margin - 12),
        ],
      ),
      body: Stack(
        children: [
          Positioned.fill(
            child: recent.when(
              loading: () => const SizedBox.shrink(),
              error: (e, _) => Center(child: Text('$e', style: HType.callout)),
              data: (rows) => rows.isEmpty ? const _EmptyState() : _ReviewList(rows: rows),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [HColors.bg.withValues(alpha: 0), HColors.bg],
                  stops: [0, 0.4],
                ),
              ),
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: EdgeInsets.fromLTRB(margin, HSpace.x8, margin, HSpace.x3),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 560),
                      child: HButton(
                        'New review',
                        icon: HIcons.plus,
                        expand: true,
                        onPressed: () => showNewReviewSheet(context, ref),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The ways in: on the board, paste, file, Chess.com, Lichess.
Future<void> showNewReviewSheet(BuildContext context, WidgetRef ref) {
  void go(Widget screen) => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => screen));
  Widget icon(IconData i) => Container(
    width: 40,
    height: 40,
    decoration: BoxDecoration(color: HColors.accentSoft, borderRadius: BorderRadius.circular(HRadius.button)),
    child: Icon(i, size: 20, color: HColors.accent),
  );
  return showHSheet<void>(
    context,
    title: 'New review',
    subtitle: 'Bring in a finished game.',
    builder: (sheet) => HGroup(
      children: [
        HRow(
          leading: icon(HIcons.horse),
          title: 'Enter it on the board',
          subtitle: 'Move by move, no connection needed',
          onTap: () {
            Navigator.pop(sheet);
            go(const EnterGameScreen());
          },
        ),
        HRow(
          leading: icon(HIcons.paste),
          title: 'Paste PGN',
          subtitle: 'From your clipboard',
          onTap: () {
            Navigator.pop(sheet);
            go(const PastePgnScreen());
          },
        ),
        HRow(
          leading: icon(HIcons.file),
          title: 'Open a file',
          subtitle: '.pgn from your files',
          onTap: () {
            Navigator.pop(sheet);
            openPgnFile(context, ref);
          },
        ),
        HRow(
          leading: icon(HIcons.globe),
          title: 'From Chess.com',
          subtitle: 'Recent games by username. Needs a connection',
          onTap: () {
            Navigator.pop(sheet);
            go(const FetchGamesScreen(site: GameSite.chessCom));
          },
        ),
        HRow(
          leading: icon(HIcons.globe),
          title: 'From Lichess',
          subtitle: 'Recent games by username. Needs a connection',
          onTap: () {
            Navigator.pop(sheet);
            go(const FetchGamesScreen(site: GameSite.lichess));
          },
        ),
      ],
    ),
  );
}

class _EmptyState extends ConsumerWidget {
  const _EmptyState();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = ref.watch(settingsProvider.select((s) => s.boardTheme));
    final pieces = ref.watch(settingsProvider.select((s) => s.pieceSet));
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(HSpace.x8, 0, HSpace.x8, 120),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Opacity(
              opacity: 0.9,
              child: MiniBoard(board: Board.standard, theme: theme, pieceSet: pieces, size: 168, radius: 10),
            ),
            const SizedBox(height: HSpace.x8),
            Text('Review your games', textAlign: TextAlign.center, style: HType.title1),
            const SizedBox(height: HSpace.x2),
            Text(
              'See where the game turned and learn from every move. Everything runs on this device.',
              textAlign: TextAlign.center,
              style: HType.body.copyWith(color: HColors.textSecondary),
            ),
          ],
        ),
      ),
    );
  }
}

class _ReviewList extends ConsumerWidget {
  const _ReviewList({required this.rows});
  final List<StoredReview> rows;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final margin = HSpace.margin(context);
    final latest = rows.first;
    final rest = rows.skip(1).toList();
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640),
        child: CustomScrollView(
          slivers: [
            SliverPadding(
              padding: EdgeInsets.fromLTRB(margin, HSpace.x2, margin, 0),
              sliver: SliverList.list(
                children: [
                  const Padding(padding: EdgeInsets.only(left: 4), child: HOverline('Latest')),
                  const SizedBox(height: HSpace.x2),
                  _LatestCard(row: latest),
                  if (rest.isNotEmpty) ...[
                    const SizedBox(height: HSpace.x8),
                    const Padding(padding: EdgeInsets.only(left: 4), child: HOverline('Earlier')),
                    const SizedBox(height: HSpace.x1),
                  ],
                ],
              ),
            ),
            SliverPadding(
              padding: EdgeInsets.symmetric(horizontal: margin - HSpace.x2),
              sliver: SliverList.builder(
                itemCount: rest.length,
                itemBuilder: (context, i) => _RecentRow(row: rest[i]),
              ),
            ),
            const SliverToBoxAdapter(child: SizedBox(height: 120)),
          ],
        ),
      ),
    );
  }
}

/// Final positions for list thumbnails, parsed once per review.
final Map<String, Board> _boardCache = {};

Board _finalBoard(StoredReview row) => _boardCache.putIfAbsent(row.id, () {
  try {
    return importPgn(row.pgn).positions.last.board;
  } catch (_) {
    return Board.standard;
  }
});

Future<void> _open(BuildContext context, WidgetRef ref, StoredReview row) async {
  try {
    final game = importPgn(row.pgn);
    await startReview(context, ref, game, side: row.reviewSide);
  } on PgnImportException catch (e) {
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
  }
}

String _when(StoredReview row) => relativeDate(row.updatedAt);

class _LatestCard extends ConsumerWidget {
  const _LatestCard({required this.row});
  final StoredReview row;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    final me = row.reviewSide;
    final myName = me == Side.white ? row.white : row.black;
    final them = me == Side.white ? row.black : row.white;
    final theirRating = me == Side.white ? row.blackRating : row.whiteRating;
    final acc = me == Side.white ? row.whiteAccuracy : row.blackAccuracy;
    final outcome = outcomeFor(row.result, me);
    return Semantics(
      button: true,
      label:
          '$myName versus $them, ${outcome.label}. Accuracy ${acc?.toStringAsFixed(1) ?? 'not available'}. Open review.',
      excludeSemantics: true,
      child: HSurface(
        onTap: () => _open(context, ref, row),
        padding: const EdgeInsets.all(HSpace.x3),
        child: Row(
          children: [
            MiniBoard(
              board: _finalBoard(row),
              orientation: me,
              theme: settings.boardTheme,
              pieceSet: settings.pieceSet,
              size: 112,
            ),
            const SizedBox(width: HSpace.x4),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('vs $them', maxLines: 1, overflow: TextOverflow.ellipsis, style: HType.headline),
                  const SizedBox(height: 2),
                  Row(
                    children: [
                      ResultMark(outcome),
                      Flexible(
                        child: Text(
                          [if (theirRating != null) '  ·  $theirRating', '  ·  ${_when(row)}'].join(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: HType.caption,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: HSpace.x3),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: [
                      Text(acc == null ? '—' : acc.toStringAsFixed(1), style: HType.title1),
                      const SizedBox(width: 6),
                      Text('accuracy', style: HType.caption),
                    ],
                  ),
                  const SizedBox(height: HSpace.x1),
                  Row(
                    children: [
                      Text(
                        row.complete ? 'Open report' : 'Continue analysis',
                        style: HType.callout.copyWith(color: HColors.textSecondary),
                      ),
                      const SizedBox(width: 4),
                      Icon(HIcons.chevron, size: 14, color: HColors.textSecondary),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RecentRow extends ConsumerWidget {
  const _RecentRow({required this.row});
  final StoredReview row;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    final me = row.reviewSide;
    final myName = me == Side.white ? row.white : row.black;
    final them = me == Side.white ? row.black : row.white;
    final acc = me == Side.white ? row.whiteAccuracy : row.blackAccuracy;
    final outcome = outcomeFor(row.result, me);
    final stale = row.engineKey != settings.engineKey;
    return Dismissible(
      key: ValueKey(row.id),
      direction: DismissDirection.endToStart,
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: HSpace.x6),
        decoration: BoxDecoration(
          color: HColors.danger.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(HRadius.button),
        ),
        child: Icon(HIcons.trash, color: HColors.danger),
      ),
      onDismissed: (_) async {
        await ref.read(reviewStoreProvider).delete(row.id);
        _boardCache.remove(row.id);
        ref.invalidate(recentReviewsProvider);
      },
      child: Semantics(
        button: true,
        label:
            '$myName versus $them, ${outcome.label}, ${_when(row)}. Accuracy ${acc?.toStringAsFixed(1) ?? 'not available'}.',
        excludeSemantics: true,
        child: InkWell(
          borderRadius: BorderRadius.circular(HRadius.button),
          onTap: () => _open(context, ref, row),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: HSpace.x2, vertical: HSpace.x2),
            child: Row(
              children: [
                MiniBoard(
                  board: _finalBoard(row),
                  orientation: me,
                  theme: settings.boardTheme,
                  pieceSet: settings.pieceSet,
                  size: 44,
                  radius: 4,
                ),
                const SizedBox(width: HSpace.x3),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'vs $them',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: HType.body.copyWith(fontWeight: FontWeight.w500),
                      ),
                      const SizedBox(height: 2),
                      Row(
                        children: [
                          ResultMark(outcome),
                          Flexible(
                            child: Text(
                              [
                                '  ·  ${_when(row)}',
                                if (!row.complete) '  ·  unfinished' else if (stale) '  ·  older engine',
                              ].join(),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: HType.caption,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: HSpace.x3),
                Text(acc == null ? '—' : acc.toStringAsFixed(1), style: HType.headline),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
