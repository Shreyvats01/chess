import 'package:dartchess/dartchess.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:review_core/review_core.dart';

import '../../coach/coach_providers.dart';
import '../../coach/coach_service.dart';
import '../../coach/opening_lesson.dart';
import '../../design/design.dart';
import '../../settings/settings_controller.dart';
import '../review/open_saved.dart';
import '../widgets/board/chess_board.dart';
import 'drill_screen.dart';

/// One opening mistake: what was played and what it runs into, what could
/// have been played instead, each to look at on the board, and practice.
class OpeningMistakeScreen extends ConsumerStatefulWidget {
  const OpeningMistakeScreen({super.key, required this.lesson, this.fromGame = false});
  final OpeningLesson lesson;

  /// Opened from the review of its game, so there is no need to go there.
  final bool fromGame;

  @override
  ConsumerState<OpeningMistakeScreen> createState() => _OpeningMistakeScreenState();
}

class _OpeningMistakeScreenState extends ConsumerState<OpeningMistakeScreen> {
  /// The move looked at (UCI); null for the position before it.
  String? _shown;
  int _step = 0;
  bool _busy = false;

  OpeningLesson get _l => widget.lesson;

  /// The moves shown on the board, from the lesson's position.
  List<String> get _line => switch (_shown) {
    null => const [],
    final u when u == _l.playedUci => [u, ..._l.reply],
    final u => [u],
  };

  void _show(String uci) => setState(() {
    _shown = _shown == uci ? null : uci;
    _step = _shown == null ? 0 : 1;
  });

  Future<void> _practise() async {
    setState(() => _busy = true);
    void say(String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
    try {
      final d = await lessonDrill(ref.read(coachProvider), _l);
      if (!mounted) return;
      if (d == null) {
        say('There is no drill for this move yet.');
      } else {
        await openDrills(context, ref, ListDrills([d], 'Your openings'));
      }
    } catch (e) {
      if (mounted) say(coachErrorText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    final results = ref.watch(optionResultsProvider(_l)).value ?? const {};
    final margin = HSpace.margin(context);
    final line = _line;
    var position = _l.position;
    NormalMove? last;
    for (final u in line.take(_step)) {
      final m = parseUciMove(position, u);
      if (m == null) break;
      position = position.play(m);
      last = m;
    }
    final played = parseUciMove(_l.position, _l.playedUci);
    final best = _l.options.isEmpty ? null : parseUciMove(_l.position, _l.options.first.uci);
    final next = _step > 0 && _step < line.length ? parseUciMove(position, line[_step]) : null;
    return Scaffold(
      appBar: AppBar(
        leading: HIconButton(HIcons.back, tooltip: 'Back', onPressed: () => Navigator.maybePop(context)),
        title: Text(_l.kind.label, style: HType.headline),
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: ListView(
                    padding: EdgeInsets.fromLTRB(margin, HSpace.x2, margin, HSpace.x6),
                    children: [
                      ChessBoard(
                        position: position,
                        orientation: _l.side,
                        theme: settings.boardTheme,
                        pieceSet: settings.pieceSet,
                        coordinates: settings.coordinates,
                        lastMove: last,
                        arrows: [
                          if (_step == 0) ...[
                            if (played != null) BoardArrow(played.from, played.to, color: HColors.danger),
                            if (best != null) BoardArrow(best.from, best.to),
                          ] else if (next != null)
                            BoardArrow(next.from, next.to, color: HColors.exploreArrow),
                        ],
                        semanticLabel: 'The position in which you played ${_l.playedSan}',
                      ),
                      const SizedBox(height: HSpace.x2),
                      _steps(line),
                      const SizedBox(height: HSpace.x3),
                      Text(_l.title, style: HType.headline),
                      const SizedBox(height: HSpace.x1),
                      Text(_l.text, style: HType.body),
                      const SizedBox(height: HSpace.x6),
                      HGroup(
                        label: 'What you played',
                        children: [
                          _MoveRow(
                            san: _l.playedSan,
                            label: _l.reply.isEmpty ? _l.kind.label : 'It runs into ${_replyText()}',
                            color: HColors.danger,
                            result: results[_l.playedUci],
                            selected: _shown == _l.playedUci,
                            onTap: () => _show(_l.playedUci),
                          ),
                        ],
                      ),
                      const SizedBox(height: HSpace.x6),
                      if (_l.options.isNotEmpty)
                        HGroup(
                          label: 'What to play instead',
                          footer:
                              'Tap a move to see it on the board.'
                              '${results.isEmpty ? '' : ' The percentage is what players of about your level score after it.'}',
                          children: [
                            for (final (i, o) in _l.options.indexed)
                              _MoveRow(
                                san: o.san,
                                label: o.label,
                                color: i == 0 ? HColors.win : HColors.text,
                                result: results[o.uci],
                                selected: _shown == o.uci,
                                onTap: () => _show(o.uci),
                              ),
                          ],
                        ),
                      const SizedBox(height: HSpace.x6),
                      HSurface(
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(HIcons.lightbulb, size: 20, color: HColors.accent),
                            const SizedBox(width: HSpace.x3),
                            Expanded(child: Text(_l.kind.advice, style: HType.callout)),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: EdgeInsets.fromLTRB(margin, 0, margin, HSpace.x3),
                  child: Row(
                    children: [
                      if (_l.game != null && !widget.fromGame) ...[
                        Expanded(
                          child: HButton(
                            'See the game',
                            kind: HButtonKind.ghost,
                            onPressed: () => openSavedReview(context, ref, _l.game!, ply: _l.ply ?? 0),
                          ),
                        ),
                        const SizedBox(width: HSpace.x3),
                      ],
                      Expanded(
                        child: HButton('Practise', icon: HIcons.play, loading: _busy, onPressed: _practise),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// "3...g6 4.Qf3 Nf6".
  String _replyText() {
    final after = _l.position.play(parseUciMove(_l.position, _l.playedUci)!);
    return numberedLine(after, sanLine(after, _l.reply, max: 3));
  }

  /// Steps through a line of more than one move.
  Widget _steps(List<String> line) {
    if (line.length < 2) {
      return SizedBox(
        height: 44,
        child: Center(
          child: Text(
            _step == 0 ? 'Red: what you played. Green: the best move.' : 'Tap the move again to go back.',
            style: HType.caption,
          ),
        ),
      );
    }
    return SizedBox(
      height: 44,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          HIconButton(
            HIcons.back,
            tooltip: 'Previous move',
            onPressed: _step > 0 ? () => setState(() => _step--) : null,
          ),
          const SizedBox(width: HSpace.x4),
          Text('What follows', style: HType.caption),
          const SizedBox(width: HSpace.x4),
          HIconButton(
            HIcons.forward,
            tooltip: 'Next move',
            onPressed: _step < line.length ? () => setState(() => _step++) : null,
          ),
        ],
      ),
    );
  }
}

class _MoveRow extends StatelessWidget {
  const _MoveRow({
    required this.san,
    required this.label,
    required this.color,
    required this.result,
    required this.selected,
    required this.onTap,
  });
  final String san, label;
  final Color color;
  final String? result;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    selected: selected,
    child: HRow(
      leading: SizedBox(
        width: 56,
        child: Text(san, style: HType.headline.copyWith(color: color)),
      ),
      title: label,
      value: result,
      chevron: false,
      trailing: Icon(
        selected ? HIcons.checkCircle : HIcons.eye,
        size: 18,
        color: selected ? HColors.text : HColors.textTertiary,
      ),
      onTap: onTap,
    ),
  );
}
