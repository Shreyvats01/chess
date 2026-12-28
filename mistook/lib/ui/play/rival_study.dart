import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../coach/coach_service.dart' show coachErrorText;
import '../../data/online_games.dart';
import '../../design/design.dart';
import '../../ml/mind_service.dart';
import '../../play/rival.dart';
import '../../providers.dart';

/// Games a rival needs before the coach brain will imitate them.
const minRivalGames = 20;

/// Picks and studies a rival: their recent public games are fetched, their
/// moves read, and the coach brain measures how they play.
class RivalStudyCard extends ConsumerStatefulWidget {
  const RivalStudyCard({super.key, required this.rival});

  /// The rival studied with the installed model, if any.
  final MindRival? rival;

  @override
  ConsumerState<RivalStudyCard> createState() => _RivalStudyCardState();
}

class _RivalStudyCardState extends ConsumerState<RivalStudyCard> {
  final _name = TextEditingController();
  GameSite _site = GameSite.lichess;
  bool _editing = false;
  String? _stage;
  String? _error;
  double _progress = 0;
  Timer? _poll;

  @override
  void dispose() {
    _poll?.cancel();
    _name.dispose();
    super.dispose();
  }

  Future<void> _study() async {
    final name = _name.text.trim();
    if (name.isEmpty) return setState(() => _error = 'Enter their username.');
    setState(() {
      _error = null;
      _stage = 'Fetching their games…';
      _progress = 0;
    });
    final mind = ref.read(mindProvider);
    // Kept for after the study, which can outlive this card.
    final container = ProviderScope.containerOf(context, listen: false);
    try {
      final games = await ref.read(onlineGamesClientProvider).recentGames(_site, name, count: rivalGames);
      final study = studyRival(games, name, ref.read(reviewConfigProvider).phases);
      if (study.games < minRivalGames) {
        throw OnlineGamesException(
          'Found ${study.games} of their games; the coach brain needs $minRivalGames to imitate someone.',
        );
      }
      if (!mounted) return;
      setState(() => _stage = 'Studying ${study.games} games…');
      _poll?.cancel();
      _poll = Timer.periodic(const Duration(milliseconds: 400), (_) async {
        final p = await mind.progress();
        if (mounted) setState(() => _progress = p);
      });
      await mind.rival(
        name: name,
        site: _site == GameSite.lichess ? 'Lichess' : 'Chess.com',
        moves: study.moves,
        openings: study.openings,
      );
      container.invalidate(mindRivalProvider);
      if (mounted) setState(() => _editing = false);
    } catch (e) {
      if (mounted) setState(() => _error = e is OnlineGamesException ? e.message : coachErrorText(e));
    } finally {
      _poll?.cancel();
      if (mounted) setState(() => _stage = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final rival = widget.rival;
    final busy = _stage != null;
    if (rival != null && !_editing && !busy) {
      return HGroup(
        label: 'Rival',
        footer: _error,
        children: [
          HRow(title: rival.name, subtitle: '${rival.site} · ${rival.games} games studied', chevron: false),
          HRow(title: 'Study someone else', onTap: () => setState(() => _editing = true)),
        ],
      );
    }
    return HSurface(
      child: Padding(
        padding: const EdgeInsets.all(HSpace.x4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Who is your rival?', style: HType.headline),
            const SizedBox(height: HSpace.x2),
            Text(
              'Their last $rivalGames public games are read and the coach brain learns how they play. '
              'Nothing about you is sent.',
              style: HType.caption,
            ),
            const SizedBox(height: HSpace.x3),
            Wrap(
              spacing: HSpace.x2,
              children: [
                for (final s in GameSite.values)
                  ChoiceChip(
                    label: Text(s == GameSite.lichess ? 'Lichess' : 'Chess.com'),
                    selected: _site == s,
                    onSelected: busy ? null : (_) => setState(() => _site = s),
                  ),
              ],
            ),
            const SizedBox(height: HSpace.x3),
            TextField(
              controller: _name,
              enabled: !busy,
              autocorrect: false,
              decoration: const InputDecoration(labelText: 'Username'),
              onSubmitted: (_) => unawaited(_study()),
            ),
            const SizedBox(height: HSpace.x3),
            if (busy) ...[
              Text(_stage!, style: HType.caption),
              const SizedBox(height: HSpace.x2),
              LinearProgressIndicator(value: _progress > 0 ? _progress : null),
              const SizedBox(height: HSpace.x2),
              HButton('Stop', kind: HButtonKind.ghost, onPressed: () => unawaited(ref.read(mindProvider).cancel())),
            ] else
              HButton('Study their games', expand: true, onPressed: () => unawaited(_study())),
            if (_error != null) ...[
              const SizedBox(height: HSpace.x2),
              Text(_error!, style: HType.caption.copyWith(color: HColors.danger)),
            ],
          ],
        ),
      ),
    );
  }
}
