import 'package:dartchess/dartchess.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../coach/chosen_lines.dart';
import '../../coach/opening_advice.dart';
import '../../coach/repertoire.dart';
import '../../data/book_repository.dart';
import '../../design/design.dart';
import '../../settings/settings_controller.dart';
import '../format.dart';
import '../widgets/board/chess_board.dart';
import 'openings_screen.dart';

/// An opening that keeps losing, and what to try instead.
class OpeningAdviceCard extends StatelessWidget {
  const OpeningAdviceCard({super.key, required this.advice, this.showTitle = true});
  final OpeningAdvice advice;
  final bool showTitle;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      HSurface(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(HIcons.trendDown, size: 22, color: HColors.danger),
            const SizedBox(width: HSpace.x3),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (showTitle) ...[Text(advice.title, style: HType.headline), const SizedBox(height: HSpace.x1)],
                  Text(advice.text, style: HType.callout.copyWith(color: HColors.textSecondary)),
                ],
              ),
            ),
          ],
        ),
      ),
      const SizedBox(height: HSpace.x3),
      if (advice.suggestions.isEmpty)
        Text(
          'There is no ready-made opening to suggest against this first move. Your mistakes in it are the place to start.',
          style: HType.caption,
        )
      else
        HGroup(
          label: 'Try instead',
          children: [
            for (final s in advice.suggestions)
              HRow(
                title: suggestionTitle(advice, s),
                subtitle: suggestionReason(advice, s),
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => OpeningSuggestionScreen(advice: advice, suggestion: s),
                  ),
                ),
              ),
          ],
        ),
    ],
  );
}

/// "The Caro-Kann", or "2.c3 against the Sicilian Defense".
String suggestionTitle(OpeningAdvice a, OpeningSuggestion s) => switch (s.kind) {
  SuggestionKind.change => s.system.name,
  SuggestionKind.improve => 'Stay with it, but play ${s.move}',
};

/// Why it is suggested, in a few words.
String suggestionReason(OpeningAdvice a, OpeningSuggestion s) => [
  if (s.kind == SuggestionKind.improve) 'Instead of your ${s.instead}',
  if (s.record case final r? when r.judged > 0) 'You have ${halves(r.points)} of ${r.judged} with it',
  if (s.results case final r?) '${(r.score(a.side) * 100).round()}% at your level',
  if (s.kind == SuggestionKind.change) ...[s.system.style.label, s.system.study],
].join('  ·  ');

/// A suggested opening on the board: its lines, what to play for, and a way
/// to start learning it.
class OpeningSuggestionScreen extends ConsumerStatefulWidget {
  const OpeningSuggestionScreen({super.key, required this.advice, required this.suggestion});
  final OpeningAdvice advice;
  final OpeningSuggestion suggestion;

  @override
  ConsumerState<OpeningSuggestionScreen> createState() => _OpeningSuggestionScreenState();
}

class _OpeningSuggestionScreenState extends ConsumerState<OpeningSuggestionScreen> {
  /// The lines to show: those the suggestion is about, or all of them.
  late final List<List<String>> _lines = () {
    final s = widget.suggestion;
    final about = s.line.join(' ');
    bool goesThere(List<String> l) => '${l.join(' ')} '.startsWith('$about ');
    final first = s.system.lines.where(goesThere).toList();
    return s.kind == SuggestionKind.improve ? first : [...first, ...s.system.lines.where((l) => !goesThere(l))];
  }();
  late List<String> _line = _lines.firstOrNull ?? widget.suggestion.line;
  late int _step = widget.suggestion.line.length;
  bool _busy = false;

  LineSlot get _slot => widget.suggestion.system.slot;

  Future<void> _learn() async {
    setState(() => _busy = true);
    try {
      await ref.read(chosenOpeningsProvider.notifier).choose(_slot, widget.suggestion.system.id);
      if (!mounted) return;
      await Navigator.push(
        context,
        MaterialPageRoute<void>(builder: (_) => OpeningLineScreen(side: _slot.side, chosen: true)),
      );
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('That could not be saved. Try again.')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.suggestion;
    final settings = ref.watch(settingsProvider);
    final chosen = ref.watch(chosenOpeningsProvider).value?[_slot];
    final rating = ref.watch(playerRatingProvider).value;
    final margin = HSpace.margin(context);
    final at = positionsAlong(_line.take(_step));
    final last = _step == 0 ? null : at[at.length - 2].parseSan(_line[_step - 1]);
    final name = widget.advice.record.name;
    final reasons = [
      s.kind == SuggestionKind.change
          ? 'It leaves the $name behind.'
          : 'It is still the $name, but with ${s.move} in place of your ${s.instead}.',
      if (s.record case final r?) 'You have made ${halves(r.points)} of ${r.judged} points with it so far.',
      if (s.results case final r?)
        '${widget.advice.side == Side.white ? 'White' : 'Black'} scores ${(r.score(widget.advice.side) * 100).round()}% after ${s.move} '
            'between players rated ${resultBandLabel(resultBand(rating ?? 0))} on Lichess (${groupedNumber(r.games)} games)'
            '${s.now == null ? '' : ', and ${(s.now!.score(widget.advice.side) * 100).round()}% ${s.kind == SuggestionKind.change ? 'in the $name' : 'after ${s.instead}'}'}.',
      '${s.system.style.label}. ${s.system.study}.',
    ];
    return Scaffold(
      appBar: AppBar(
        leading: HIconButton(HIcons.back, tooltip: 'Back', onPressed: () => Navigator.maybePop(context)),
        title: Text(s.system.name, style: HType.headline),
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
                        position: at.last,
                        orientation: _slot.side,
                        theme: settings.boardTheme,
                        pieceSet: settings.pieceSet,
                        coordinates: settings.coordinates,
                        lastMove: last is NormalMove ? last : null,
                        semanticLabel:
                            'The opening, after ${_step == 0 ? 'no moves' : formatLine(_line.take(_step).toList())}',
                      ),
                      const SizedBox(height: HSpace.x2),
                      Row(
                        children: [
                          HIconButton(
                            HIcons.back,
                            tooltip: 'Previous move',
                            onPressed: _step > 0 ? () => setState(() => _step--) : null,
                          ),
                          Expanded(
                            child: Text(
                              _step == 0 ? 'Start position' : formatLine(_line.take(_step).toList()),
                              textAlign: TextAlign.center,
                              style: HType.caption,
                            ),
                          ),
                          HIconButton(
                            HIcons.forward,
                            tooltip: 'Next move',
                            onPressed: _step < _line.length ? () => setState(() => _step++) : null,
                          ),
                        ],
                      ),
                      const SizedBox(height: HSpace.x4),
                      Text(s.system.idea, style: HType.body),
                      const SizedBox(height: HSpace.x6),
                      _Points(label: 'Why this one', points: reasons),
                      if (s.system.plans.isNotEmpty) ...[
                        const SizedBox(height: HSpace.x6),
                        _Points(label: 'What to play for', points: s.system.plans),
                      ],
                      const SizedBox(height: HSpace.x6),
                      HGroup(
                        label: 'The lines',
                        footer: 'Tap a line, then step through it.',
                        children: [
                          for (final l in _lines)
                            HRow(
                              title: formatLine(l),
                              chevron: false,
                              trailing: identical(l, _line)
                                  ? Icon(HIcons.checkBold, size: 18, color: HColors.accent)
                                  : null,
                              onTap: () => setState(() {
                                _line = l;
                                _step = 0;
                              }),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: EdgeInsets.fromLTRB(margin, 0, margin, HSpace.x3),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (chosen != null && chosen.id != s.system.id) ...[
                        Text(
                          'This replaces ${chosen.name} in your lines to learn.',
                          textAlign: TextAlign.center,
                          style: HType.caption,
                        ),
                        const SizedBox(height: HSpace.x2),
                      ],
                      HButton(
                        chosen?.id == s.system.id ? 'Practise it' : 'Learn this opening',
                        icon: HIcons.play,
                        expand: true,
                        loading: _busy,
                        onPressed: _learn,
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
}

class _Points extends StatelessWidget {
  const _Points({required this.label, required this.points});
  final String label;
  final List<String> points;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(padding: const EdgeInsets.fromLTRB(4, 0, 4, HSpace.x2), child: HOverline(label)),
      HSurface(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (i, p) in points.indexed) ...[
              if (i > 0) const SizedBox(height: HSpace.x3),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: Icon(HIcons.check, size: 16, color: HColors.win),
                  ),
                  const SizedBox(width: HSpace.x3),
                  Expanded(child: Text(p, style: HType.callout)),
                ],
              ),
            ],
          ],
        ),
      ),
    ],
  );
}
