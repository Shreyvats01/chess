import 'package:dartchess/dartchess.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:review_core/review_core.dart' show parseUciMove;

import '../../design/design.dart';
import '../../ml/mind_service.dart';

/// What people of the mover's rating play here, from the coach brain: the
/// most likely moves, how many would have played the move you did, and how
/// hard the best move is to find at that level. Nothing without the brain.
class AtYourLevel extends ConsumerStatefulWidget {
  const AtYourLevel({super.key, required this.before, required this.played, required this.best, required this.rating});

  /// The position the move was played in.
  final Position before;
  final String played;
  final String? best;
  final int rating;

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
          lines.add('Your ${_san(widget.played)}: ${_pct(played)} of them. The best, ${_san(best)}: ${_pct(b)}'
              '${b < 0.15 ? ', a hard find at this level' : b >= 0.5 ? ', which most of them find' : ''}.');
        } else {
          lines.add('${_pct(played)} of them play ${_san(widget.played)}'
              '${played < 0.15 ? ': a hard find at this level' : ''}.');
        }
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const SizedBox(height: HSpace.x5),
          HOverline('At your level'),
          const SizedBox(height: HSpace.x2),
          Text(lines.join(' '), style: HType.body.copyWith(color: HColors.textSecondary)),
        ]);
      },
    );
  }
}
