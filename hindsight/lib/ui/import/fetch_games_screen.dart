import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:review_core/review_core.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../data/online_games.dart';
import '../../providers.dart';
import '../../settings/settings_controller.dart';
import '../../theme/palette.dart';
import 'import_flow.dart';

/// Fetch by username: the 20 most recent games from Chess.com or Lichess.
class FetchGamesScreen extends ConsumerStatefulWidget {
  const FetchGamesScreen({super.key});

  @override
  ConsumerState<FetchGamesScreen> createState() => _FetchGamesScreenState();
}

class _FetchGamesScreenState extends ConsumerState<FetchGamesScreen> {
  late final SharedPreferences _prefs = ref.read(sharedPreferencesProvider);
  late GameSite _site = GameSite.values.byName(_prefs.getString('fetch.site') ?? GameSite.chessCom.name);
  late final _username = TextEditingController(text: _prefs.getString('fetch.user.${_site.name}') ?? '');
  List<OnlineGame>? _games;
  String? _error;
  bool _loading = false;
  String _fetchedFor = '';

  @override
  void dispose() {
    _username.dispose();
    super.dispose();
  }

  Future<void> _fetch() async {
    final user = _username.text.trim();
    if (user.isEmpty) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _loading = true;
      _error = null;
      _games = null;
    });
    await _prefs.setString('fetch.site', _site.name);
    await _prefs.setString('fetch.user.${_site.name}', user);
    try {
      final games = await ref.read(onlineGamesClientProvider).recentGames(_site, user);
      if (!mounted) return;
      setState(() {
        _games = games;
        _fetchedFor = user;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e is OnlineGamesException ? e.message : 'Could not load games: $e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _open(OnlineGame g) async {
    try {
      final game = importPgn(g.pgn);
      await startReview(context, ref, game, username: _fetchedFor);
    } on PgnImportException catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString())));
    }
  }

  String _date(DateTime? d) =>
      d == null ? '' : '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final games = _games;
    return Scaffold(
      appBar: AppBar(title: const Text('Fetch by username')),
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: Column(children: [
                SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<GameSite>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(value: GameSite.chessCom, label: Text('Chess.com')),
                      ButtonSegment(value: GameSite.lichess, label: Text('Lichess')),
                    ],
                    selected: {_site},
                    onSelectionChanged: (s) => setState(() {
                      _site = s.first;
                      _username.text = _prefs.getString('fetch.user.${_site.name}') ?? _username.text;
                      _games = null;
                    }),
                  ),
                ),
                const SizedBox(height: 12),
                Row(children: [
                  Expanded(
                    child: TextField(
                      controller: _username,
                      autocorrect: false,
                      textInputAction: TextInputAction.search,
                      onSubmitted: (_) => _fetch(),
                      decoration: InputDecoration(
                        labelText: 'Username',
                        filled: true,
                        fillColor: Palette.surface,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  SizedBox(
                    height: 56,
                    child: FilledButton(
                      onPressed: _loading ? null : _fetch,
                      child: _loading
                          ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2.5))
                          : const Text('Fetch'),
                    ),
                  ),
                ]),
              ]),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text(_error!, style: const TextStyle(color: Color(0xFFFF8A80))),
              ),
            if (games != null && games.isEmpty)
              const Padding(padding: EdgeInsets.all(24), child: Text('No standard games found.')),
            if (games != null)
              Expanded(
                child: ListView.separated(
                  itemCount: games.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (context, i) {
                    final g = games[i];
                    String player(String name, int? r) => r == null ? name : '$name ($r)';
                    return ListTile(
                      title: Text('${player(g.white, g.whiteRating)} vs ${player(g.black, g.blackRating)}'),
                      subtitle: Text(
                        [g.timeControl, _date(g.endedAt)].where((s) => s.isNotEmpty).join(' · '),
                        style: const TextStyle(color: Palette.textMuted),
                      ),
                      trailing: Text(g.result, style: const TextStyle(fontWeight: FontWeight.w700)),
                      onTap: () => _open(g),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}
