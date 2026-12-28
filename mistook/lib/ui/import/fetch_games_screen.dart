import 'dart:async';

import 'package:dartchess/dartchess.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:review_core/review_core.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../data/online_games.dart';
import '../../session/batch_analyzer.dart';
import '../../design/design.dart';
import '../../notifications/background_work.dart';
import '../../notifications/notices.dart';
import '../../providers.dart';
import '../../settings/settings_controller.dart';
import 'import_flow.dart';

/// Recent games for a username on one site. Tapping a game reviews it.
class FetchGamesScreen extends ConsumerStatefulWidget {
  const FetchGamesScreen({super.key, required this.site});
  final GameSite site;

  @override
  ConsumerState<FetchGamesScreen> createState() => _FetchGamesScreenState();
}

class _FetchGamesScreenState extends ConsumerState<FetchGamesScreen> {
  late final SharedPreferences _prefs = ref.read(sharedPreferencesProvider);
  late final _username = TextEditingController(text: _prefs.getString('fetch.user.${widget.site.name}') ?? '');
  List<OnlineGame>? _games;
  String? _error;
  bool _loading = false;
  String _fetchedFor = '';

  String get _siteName => widget.site == GameSite.chessCom ? 'Chess.com' : 'Lichess';

  @override
  void initState() {
    super.initState();
    _username.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _username.dispose();
    super.dispose();
  }

  Future<void> _fetch() async {
    final user = _username.text.trim();
    if (user.isEmpty || _loading) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _loading = true;
      _error = null;
      _games = null;
    });
    await _prefs.setString('fetch.site', widget.site.name);
    await _prefs.setString('fetch.user.${widget.site.name}', user);
    try {
      final games = await ref.read(onlineGamesClientProvider).recentGames(widget.site, user);
      if (!mounted) return;
      setState(() {
        _games = games;
        _fetchedFor = user;
      });
    } catch (e) {
      if (!mounted) return;
      setState(
        () => _error = e is OnlineGamesException
            ? e.message
            : 'Could not load games. Check your connection and try again.',
      );
    } finally {
      if (mounted) setState(() => _loading = false);
    }
    final games = _games;
    if (games == null || games.isEmpty || !mounted || (_prefs.getBool(_firstKey) ?? false)) return;
    await _prefs.setBool(_firstKey, true);
    await _learnAll(games);
  }

  /// Whether games were ever fetched here. The first ones are analysed
  /// without being asked: they are what the coach begins with.
  static const _firstKey = 'fetch.first';

  /// Analyses every listed game in the background and feeds the coach.
  Future<void> _learnAll(List<OnlineGame> games) async {
    final batch = <BatchGame>[];
    for (final g in games) {
      try {
        final game = importPgn(g.pgn);
        batch.add((game: game, side: sideFor(game, _fetchedFor)));
      } on PgnImportException {
        continue;
      }
    }
    if (batch.isEmpty) return;
    final analyzer = ref.read(batchAnalyzerProvider.notifier);
    await askForNotices(ref);
    unawaited(analyzer.run(batch));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Analysing ${batch.length == 1 ? 'your game' : 'your ${batch.length} games'} in the background. '
          '${ref.read(noticePanelProvider).canWork ? 'Today and your notifications show how far it is.' : 'Today shows how far it is.'}',
        ),
      ),
    );
  }

  Future<void> _open(OnlineGame g) async {
    try {
      final game = importPgn(g.pgn);
      await startReview(context, ref, game, username: _fetchedFor);
    } on PgnImportException catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final margin = HSpace.margin(context);
    final games = _games;
    return Scaffold(
      appBar: AppBar(
        leading: HIconButton(HIcons.back, tooltip: 'Back', onPressed: () => Navigator.maybePop(context)),
        title: Text(_siteName),
      ),
      body: SafeArea(
        top: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: CustomScrollView(
              slivers: [
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(margin, HSpace.x2, margin, HSpace.x4),
                  sliver: SliverList.list(
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _username,
                              autocorrect: false,
                              enableSuggestions: false,
                              autofocus: _username.text.isEmpty,
                              textInputAction: TextInputAction.search,
                              onSubmitted: (_) => _fetch(),
                              style: HType.body,
                              decoration: InputDecoration(
                                hintText: 'Username',
                                prefixIcon: Icon(HIcons.user, size: 20, color: HColors.textTertiary),
                              ),
                            ),
                          ),
                          const SizedBox(width: HSpace.x2),
                          HButton('Find', loading: _loading, onPressed: _username.text.trim().isEmpty ? null : _fetch),
                        ],
                      ),
                    ],
                  ),
                ),
                if (_loading) SliverList.builder(itemCount: 6, itemBuilder: (_, _) => const _SkeletonRow()),
                if (_error != null)
                  SliverPadding(
                    padding: EdgeInsets.symmetric(horizontal: margin),
                    sliver: SliverToBoxAdapter(
                      child: Semantics(
                        liveRegion: true,
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(HIcons.warning, size: 18, color: HColors.danger),
                            const SizedBox(width: HSpace.x2),
                            Expanded(child: Text(_error!, style: HType.callout)),
                          ],
                        ),
                      ),
                    ),
                  ),
                if (games != null && games.isEmpty)
                  SliverPadding(
                    padding: EdgeInsets.symmetric(horizontal: margin, vertical: HSpace.x8),
                    sliver: SliverToBoxAdapter(
                      child: Text(
                        'No standard games found for $_fetchedFor.',
                        textAlign: TextAlign.center,
                        style: HType.body.copyWith(color: HColors.textSecondary),
                      ),
                    ),
                  ),
                if (games != null && games.isNotEmpty) ...[
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(margin + 4, HSpace.x2, margin, HSpace.x2),
                    sliver: SliverToBoxAdapter(
                      child: HOverline(
                        'Recent games · $_fetchedFor',
                        trailing: Consumer(
                          builder: (context, ref, _) {
                            final (busy, done, total) = ref.watch(
                              batchAnalyzerProvider.select((b) => (b?.running ?? false, b?.done, b?.total)),
                            );
                            return TextButton(
                              onPressed: busy ? null : () => _learnAll(games),
                              child: Text(busy ? '$done of $total analysed' : 'Learn from all'),
                            );
                          },
                        ),
                      ),
                    ),
                  ),
                  SliverPadding(
                    padding: EdgeInsets.symmetric(horizontal: margin - HSpace.x2),
                    sliver: SliverList.builder(
                      itemCount: games.length,
                      itemBuilder: (context, i) =>
                          _GameRow(game: games[i], username: _fetchedFor, onTap: () => _open(games[i])),
                    ),
                  ),
                ],
                const SliverToBoxAdapter(child: SizedBox(height: HSpace.x8)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _GameRow extends StatelessWidget {
  const _GameRow({required this.game, required this.username, required this.onTap});
  final OnlineGame game;
  final String username;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final me = game.black.toLowerCase() == username.toLowerCase() ? Side.black : Side.white;
    final them = me == Side.white ? game.black : game.white;
    final theirRating = me == Side.white ? game.blackRating : game.whiteRating;
    final outcome = outcomeFor(game.result, me);
    final icon = switch (game.timeControl.toLowerCase()) {
      'bullet' || 'ultrabullet' => HIcons.lightning,
      'blitz' => HIcons.timer,
      'rapid' || 'classical' => HIcons.clock,
      _ => HIcons.hourglass,
    };
    final date = game.endedAt == null ? null : relativeDate(game.endedAt!.toLocal());
    return Semantics(
      button: true,
      label:
          '${outcome.label} as ${me == Side.white ? 'White' : 'Black'} against $them'
          '${theirRating == null ? '' : ', rated $theirRating'}. ${game.timeControl}${date == null ? '' : ', $date'}.',
      excludeSemantics: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(HRadius.button),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: HSpace.x2, vertical: HSpace.x3),
          child: Row(
            children: [
              Container(
                width: 3,
                height: 36,
                decoration: BoxDecoration(color: outcome.color, borderRadius: BorderRadius.circular(2)),
              ),
              const SizedBox(width: HSpace.x3),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(
                            text: 'vs $them',
                            style: HType.body.copyWith(fontWeight: FontWeight.w500),
                          ),
                          if (theirRating != null)
                            TextSpan(
                              text: '  $theirRating',
                              style: HType.caption.copyWith(color: HColors.textTertiary),
                            ),
                        ],
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 3),
                    Row(
                      children: [
                        Icon(icon, size: 14, color: HColors.textTertiary),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            [game.timeControl, outcome.label, ?date].where((x) => x.isNotEmpty).join('  ·  '),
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
              SideSwatch(me),
              const SizedBox(width: HSpace.x2),
              Icon(HIcons.chevron, size: 16, color: HColors.textTertiary),
            ],
          ),
        ),
      ),
    );
  }
}

class _SkeletonRow extends StatelessWidget {
  const _SkeletonRow();

  @override
  Widget build(BuildContext context) {
    Widget bar(double w, double h) => Container(
      width: w,
      height: h,
      decoration: BoxDecoration(color: HColors.surface, borderRadius: BorderRadius.circular(4)),
    );
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: HSpace.margin(context), vertical: HSpace.x3),
      child: Row(
        children: [
          bar(3, 36),
          const SizedBox(width: HSpace.x3),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [bar(140, 14), const SizedBox(height: 8), bar(90, 10)],
          ),
        ],
      ),
    );
  }
}
