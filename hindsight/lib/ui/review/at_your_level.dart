import 'package:dartchess/dartchess.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:review_core/review_core.dart' show parseUciMove;

import '../../design/design.dart';
import '../../ml/mind_service.dart';

/// Expected points a realistic move may give up against the engine's best.
const realisticSlack = 0.05;

/// The engine candidate a player is likeliest to find ([prob]) among those
/// within [realisticSlack] expected points of the best, with what it gives
/// up; null unless it is clearly likelier (1.5 times and at least 10%) than
/// the best itself (Matilda-style: a human prior over engine-sound moves).
(String, double)? realisticMove(List<(String, double)> candidates, double Function(String uci) prob) {
  if (candidates.length < 2) return null;
  final best = candidates.reduce((a, b) => b.$2 > a.$2 ? b : a);
  (String, double)? pick;
  for (final c in candidates) {
    if (best.$2 - c.$2 > realisticSlack) continue;
    if (pick == null || prob(c.$1) > prob(pick.$1)) pick = c;
  }
  if (pick == null || pick.$1 == best.$1) return null;
  final p = prob(pick.$1);
  if (p < 0.1 || p < 1.5 * prob(best.$1)) return null;
  return (pick.$1, best.$2 - pick.$2);
}

/// What people of the mover's rating play here, from the coach brain: the
/// most likely moves, how many would have played the move you did, and how
/// hard the best move is to find at that level. With the engine's
/// [candidates], also the best move a player of that rating could
/// realistically find. Nothing without the brain.
class AtYourLevel extends ConsumerStatefulWidget {
  const AtYourLevel({
    super.key,
    required this.before,
    required this.played,
    required this.best,
    required this.rating,
    this.candidates = const [],
  });

  /// The position the move was played in.
  final Position before;
  final String played;
  final String? best;
  final int rating;

  /// The engine's candidate moves here with the mover's expected points
  /// after each (its MultiPV lines).
  final List<(String, double)> candidates;

  @override
  ConsumerState<AtYourLevel> createState() => _AtYourLevelState();
}

class _AtYourLevelState extends ConsumerState<AtYourLevel> {
  Future<MindPrediction>? _prediction;

  int get _rating => widget.rating.clamp(600, 2600);

  String _san(String uci) {
    final m = parseUciMove(widget.before, uci);
    return m == null ? uci : widget.before.makeSan(m).$2;
  }

  @override
  void didUpdateWidget(AtYourLevel old) {
    super.didUpdateWidget(old);
    if (old.before.fen != widget.before.fen || old.rating != widget.rating) _prediction = null;
  }

  static String _pct(double p) => p < 0.01 ? 'under 1%' : '${(p * 100).round()}%';

  @override
  Widget build(BuildContext context) {
    if (ref.watch(mindInstalledProvider).value == null) return const SizedBox.shrink();
    _prediction ??= ref.read(mindProvider).predict(fen: widget.before.fen, self: _rating, opponent: _rating);
    return FutureBuilder<MindPrediction>(
      future: _prediction,
      builder: (context, snap) {
        final p = snap.data;
        if (snap.hasError) return const SizedBox.shrink();
        if (p == null || p.moves.isEmpty) {
          return Padding(
            padding: const EdgeInsets.only(top: HSpace.x5),
            child: Text('Asking the coach brain…', style: HType.caption.copyWith(color: HColors.textSecondary)),
          );
        }
        double prob(String uci) => p.moves.where((m) => m.uci == uci).firstOrNull?.prob ?? 0;
        final top = p.moves.take(3).map((m) => '${_san(m.uci)} ${_pct(m.prob)}').join(', ');
        final played = prob(widget.played);
        final best = widget.best;
        final lines = <String>['Players at $_rating: $top.'];
        if (best != null && best != widget.played) {
          final b = prob(best);
          lines.add(
            'Your ${_san(widget.played)}: ${_pct(played)} of them. The best, ${_san(best)}: ${_pct(b)}'
            '${b < 0.15
                ? ', a hard find at this level'
                : b >= 0.5
                ? ', which most of them find'
                : ''}.',
          );
        } else {
          lines.add(
            '${_pct(played)} of them play ${_san(widget.played)}'
            '${played < 0.15 ? ': a hard find at this level' : ''}.',
          );
        }
        final realistic = realisticMove(widget.candidates, prob);
        if (realistic != null && best != null && realistic.$1 != best) {
          final (uci, cost) = realistic;
          lines.add(
            'Realistic at this level: ${_san(uci)}, which ${_pct(prob(uci))} of them find, '
            'for ${cost < 0.005 ? 'no loss' : 'only ${(cost * 100).round()}% of a point less than the best'}.',
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SizedBox(height: HSpace.x5),
            HOverline('At your level'),
            const SizedBox(height: HSpace.x2),
            Text(lines.join(' '), style: HType.body.copyWith(color: HColors.textSecondary)),
          ],
        );
      },
    );
  }
}
