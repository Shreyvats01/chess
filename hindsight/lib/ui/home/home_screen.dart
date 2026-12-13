import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:review_core/review_core.dart';

import '../../data/review_store.dart';
import '../../providers.dart';
import '../../settings/settings_controller.dart';
import '../../theme/palette.dart';
import '../import/fetch_games_screen.dart';
import '../import/import_flow.dart';
import '../import/paste_pgn_screen.dart';
import '../settings/settings_screen.dart';
import '../summary/summary_screen.dart' show displayDate;
import '../widgets/eval_widgets.dart';

class HomeScreen extends ConsumerWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final recent = ref.watch(recentReviewsProvider);
    final engineKey = ref.watch(settingsProvider.select((s) => s.engineKey));
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 16,
        title: const Row(children: [
          HindsightMark(size: 30),
          SizedBox(width: 10),
          Text('Hindsight', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 22)),
        ]),
        actions: [
          IconButton(
            tooltip: 'Advanced settings',
            icon: const Icon(Icons.settings_rounded),
            onPressed: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const SettingsScreen())),
          ),
        ],
      ),
      body: SafeArea(
        child: CustomScrollView(
          slivers: [
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              sliver: SliverList.list(children: [
                const Text('Review a finished game', style: TextStyle(color: Palette.textMuted, fontSize: 15)),
                const SizedBox(height: 12),
                _ImportCard(
                  icon: Icons.content_paste_rounded,
                  title: 'Paste PGN',
                  subtitle: 'Paste a game in PGN notation',
                  onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const PastePgnScreen())),
                ),
                const SizedBox(height: 10),
                _ImportCard(
                  icon: Icons.folder_open_rounded,
                  title: 'Open a .pgn file',
                  subtitle: 'From your files, or share one to Hindsight',
                  onTap: () => openPgnFile(context, ref),
                ),
                const SizedBox(height: 10),
                _ImportCard(
                  icon: Icons.person_search_rounded,
                  title: 'Fetch by username',
                  subtitle: 'Recent games from Chess.com or Lichess',
                  onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const FetchGamesScreen())),
                ),
                const SizedBox(height: 28),
                const Text('Recent reviews', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                const SizedBox(height: 6),
              ]),
            ),
            recent.when(
              loading: () => const SliverToBoxAdapter(child: Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()))),
              error: (e, _) => SliverToBoxAdapter(child: Padding(padding: const EdgeInsets.all(16), child: Text('$e'))),
              data: (rows) => rows.isEmpty
                  ? const SliverToBoxAdapter(
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(16, 12, 16, 24),
                        child: Text('Reviews you open appear here and reopen instantly, even offline.',
                            style: TextStyle(color: Palette.textMuted)),
                      ),
                    )
                  : SliverList.builder(
                      itemCount: rows.length,
                      itemBuilder: (context, i) => _RecentTile(row: rows[i], stale: rows[i].engineKey != engineKey),
                    ),
            ),
            const SliverToBoxAdapter(child: SizedBox(height: 24)),
          ],
        ),
      ),
    );
  }
}

class _ImportCard extends StatelessWidget {
  const _ImportCard({required this.icon, required this.title, required this.subtitle, required this.onTap});
  final IconData icon;
  final String title, subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Card(
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Row(children: [
          Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(color: Palette.accent.withValues(alpha: 0.18), borderRadius: BorderRadius.circular(14)),
            child: Icon(icon, color: Palette.accent, size: 28),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
              const SizedBox(height: 3),
              Text(subtitle, style: const TextStyle(color: Palette.textMuted)),
            ]),
          ),
          const Icon(Icons.chevron_right_rounded, color: Palette.textMuted),
        ]),
      ),
    ),
  );
}

class _RecentTile extends ConsumerWidget {
  const _RecentTile({required this.row, required this.stale});
  final StoredReview row;
  final bool stale;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    String player(String n, int? r) => r == null ? n : '$n ($r)';
    String acc(double? a) => a == null ? '—' : a.toStringAsFixed(1);
    final date = displayDate(row.date) ?? '${row.updatedAt.year}-${row.updatedAt.month.toString().padLeft(2, '0')}-${row.updatedAt.day.toString().padLeft(2, '0')}';
    return Dismissible(
      key: ValueKey(row.id),
      direction: DismissDirection.endToStart,
      background: Container(
        color: const Color(0xFFB3261E),
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 24),
        child: const Icon(Icons.delete_rounded),
      ),
      onDismissed: (_) async {
        await ref.read(reviewStoreProvider).delete(row.id);
        ref.invalidate(recentReviewsProvider);
      },
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
        title: Text('${player(row.white, row.whiteRating)} vs ${player(row.black, row.blackRating)}',
            maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text(
          [
            date,
            'Accuracy ${acc(row.whiteAccuracy)} · ${acc(row.blackAccuracy)}',
            if (!row.complete) 'unfinished',
            if (stale && row.complete) 'older engine settings',
          ].join('  ·  '),
          style: const TextStyle(color: Palette.textMuted),
        ),
        trailing: Text(row.result, style: const TextStyle(fontWeight: FontWeight.w800)),
        onTap: () async {
          try {
            final game = importPgn(row.pgn);
            await startReview(context, ref, game, side: row.reviewSide);
          } on PgnImportException catch (e) {
            if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
          }
        },
      ),
    );
  }
}
