import 'package:dartchess/dartchess.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:review_core/review_core.dart';

import '../../providers.dart';
import '../../session/review_session.dart';
import '../../theme/palette.dart';
import '../debug/debug_screen.dart';
import '../review/review_screen.dart';
import '../widgets/class_badge.dart';
import '../widgets/eval_widgets.dart';

/// Review Summary: header, overview, graph, accuracy, classification
/// table, Game Rating, phase grades, opening report and Start Review.
class SummaryScreen extends ConsumerStatefulWidget {
  const SummaryScreen({super.key});

  @override
  ConsumerState<SummaryScreen> createState() => _SummaryScreenState();
}

class _SummaryScreenState extends ConsumerState<SummaryScreen> {
  final Map<(Side, MoveClass), int> _cycle = {};

  void _openReview(int ply) {
    Navigator.push(context, MaterialPageRoute<void>(builder: (_) => ReviewScreen(initialPly: ply)));
  }

  void _tapCount(GameReview review, Side side, MoveClass cls) {
    final next = review.nextOfClass(side, cls, after: _cycle[(side, cls)] ?? 0);
    if (next == null) return;
    _cycle[(side, cls)] = next;
    _openReview(next);
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(reviewSessionProvider);
    final review = s?.review;
    if (s == null || review == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final config = ref.watch(reviewConfigProvider);
    final game = s.game;
    final wide = MediaQuery.sizeOf(context).width > 760;
    final sections = <Widget>[
      _Header(game: game),
      const SizedBox(height: 14),
      CoachBubble(child: Text(review.overview, style: const TextStyle(fontSize: 15.5, height: 1.35))),
      const SizedBox(height: 16),
      ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: EvalGraph(
          evals: review.evals,
          classes: [for (final m in review.moves) m.moveClass],
          onSelect: _openReview,
          height: 120,
          phaseMarks: [?review.split.middle, ?review.split.end],
        ),
      ),
      const SizedBox(height: 18),
      _AccuracyRow(review: review),
      const SizedBox(height: 14),
      _ClassificationTable(review: review, onTap: (side, cls) => _tapCount(review, side, cls)),
      const SizedBox(height: 14),
      _RatingRow(review: review),
      const SizedBox(height: 14),
      _PhaseRow(review: review),
      const SizedBox(height: 14),
      _OpeningCard(review: review, game: game, config: config),
    ];
    return Scaffold(
      appBar: AppBar(
        title: const Text('Game Review'),
        actions: [
          IconButton(
            tooltip: 'Review as ${s.reviewSide == Side.white ? 'Black' : 'White'}',
            icon: const Icon(Icons.swap_vert_rounded),
            onPressed: () => ref.read(reviewSessionProvider.notifier).setReviewSide(s.reviewSide.opposite),
          ),
          PopupMenuButton<String>(
            onSelected: (v) {
              if (v == 'debug') Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const DebugScreen()));
              if (v == 'rerun') ref.read(reviewSessionProvider.notifier).rerun();
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'rerun', child: Text('Re-run analysis')),
              PopupMenuItem(value: 'debug', child: Text('Engine details')),
            ],
          ),
        ],
        bottom: s.analysing
            ? PreferredSize(
                preferredSize: const Size.fromHeight(3),
                child: LinearProgressIndicator(value: s.progress?.fraction, minHeight: 3, backgroundColor: Palette.surface),
              )
            : null,
      ),
      body: SafeArea(
        child: Column(
          children: [
            if (s.analysing && s.progress != null)
              _Banner(
                icon: Icons.auto_awesome_rounded,
                text: '${s.progress!.label}. The summary updates as the engine digs deeper.',
              ),
            if (s.stale && !s.analysing)
              _Banner(
                icon: Icons.history_rounded,
                text: 'Analysed with different engine settings.',
                action: TextButton(
                  onPressed: () => ref.read(reviewSessionProvider.notifier).rerun(),
                  child: const Text('Re-run'),
                ),
              ),
            Expanded(
              child: Center(
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: wide ? 1100 : 640),
                  child: wide
                      ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Expanded(child: ListView(padding: const EdgeInsets.all(16), children: sections.sublist(0, 7))),
                          Expanded(child: ListView(padding: const EdgeInsets.all(16), children: sections.sublist(7))),
                        ])
                      : ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 16), children: sections),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton(onPressed: () => _openReview(0), child: const Text('Start Review')),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({required this.icon, required this.text, this.action});
  final IconData icon;
  final String text;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    color: Palette.surface,
    padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
    child: Row(children: [
      Icon(icon, size: 18, color: Palette.accent),
      const SizedBox(width: 10),
      Expanded(child: Text(text, style: const TextStyle(color: Palette.textMuted, fontSize: 13))),
      ?action,
    ]),
  );
}

class _Header extends StatelessWidget {
  const _Header({required this.game});
  final ImportedGame game;

  @override
  Widget build(BuildContext context) {
    Widget player(PlayerInfo p, Side side, CrossAxisAlignment align) => Expanded(
      child: Column(crossAxisAlignment: align, children: [
        Row(mainAxisSize: MainAxisSize.min, children: [
          if (side == Side.white) const _SideDot(white: true),
          if (side == Side.white) const SizedBox(width: 6),
          Flexible(
            child: Text(
              [?p.title, p.name].join(' '),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: side == Side.white ? TextAlign.start : TextAlign.end,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
            ),
          ),
          if (side == Side.black) const SizedBox(width: 6),
          if (side == Side.black) const _SideDot(white: false),
        ]),
        Text(p.rating?.toString() ?? 'Unrated', style: const TextStyle(color: Palette.textMuted)),
      ]),
    );
    final meta = [game.timeControlLabel, displayDate(game.date)].whereType<String>().where((x) => x.isNotEmpty).join(' · ');
    return Column(children: [
      Row(children: [
        player(game.white, Side.white, CrossAxisAlignment.start),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Text(game.result.replaceAll('1/2', '½'), style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
        ),
        player(game.black, Side.black, CrossAxisAlignment.end),
      ]),
      if (meta.isNotEmpty) ...[
        const SizedBox(height: 4),
        Text(meta, style: const TextStyle(color: Palette.textMuted, fontSize: 13)),
      ],
    ]);
  }
}

class _SideDot extends StatelessWidget {
  const _SideDot({required this.white});
  final bool white;
  @override
  Widget build(BuildContext context) => Container(
    width: 12,
    height: 12,
    decoration: BoxDecoration(
      color: white ? Colors.white : const Color(0xFF111111),
      shape: BoxShape.circle,
      border: Border.all(color: Palette.outline),
    ),
  );
}

class _Section extends StatelessWidget {
  const _Section({required this.child, this.title});
  final Widget child;
  final String? title;
  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (title != null) ...[
          Text(title!, style: const TextStyle(color: Palette.textMuted, fontWeight: FontWeight.w600)),
          const SizedBox(height: 10),
        ],
        child,
      ]),
    ),
  );
}

class _AccuracyRow extends StatelessWidget {
  const _AccuracyRow({required this.review});
  final GameReview review;

  @override
  Widget build(BuildContext context) {
    Widget big(double? acc, bool white) => Expanded(
      child: Semantics(
        label: '${white ? 'White' : 'Black'} accuracy ${acc == null ? 'not available' : acc.toStringAsFixed(1)}',
        excludeSemantics: true,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 12),
          decoration: BoxDecoration(
            color: white ? const Color(0xFFF2F2F0) : const Color(0xFF151517),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: Palette.outline),
          ),
          child: Column(children: [
            Text(acc == null ? '—' : acc.toStringAsFixed(1),
                style: TextStyle(fontSize: 30, fontWeight: FontWeight.w800, color: white ? Colors.black : Colors.white)),
            Text(white ? 'White' : 'Black', style: TextStyle(color: white ? Colors.black54 : Colors.white60)),
          ]),
        ),
      ),
    );
    return _Section(
      title: 'Accuracy',
      child: Row(children: [big(review.white.accuracy, true), const SizedBox(width: 12), big(review.black.accuracy, false)]),
    );
  }
}

class _ClassificationTable extends StatelessWidget {
  const _ClassificationTable({required this.review, required this.onTap});
  final GameReview review;
  final void Function(Side side, MoveClass cls) onTap;

  static const rows = [
    MoveClass.brilliant, MoveClass.great, MoveClass.best, MoveClass.excellent, MoveClass.good,
    MoveClass.book, MoveClass.inaccuracy, MoveClass.mistake, MoveClass.miss, MoveClass.blunder,
  ];

  @override
  Widget build(BuildContext context) {
    final labelWidth = MediaQuery.textScalerOf(context).scale(92).clamp(92.0, 190.0);
    Widget count(Side side, MoveClass cls) {
      final n = review.side(side).counts[cls] ?? 0;
      return SizedBox(
        width: 64,
        child: Semantics(
          button: n > 0,
          label: '${side == Side.white ? 'White' : 'Black'}: $n ${cls.label}',
          excludeSemantics: true,
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: n > 0 ? () => onTap(side, cls) : null,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Text('$n',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                    color: n > 0 ? Palette.of(cls) : Palette.textMuted.withValues(alpha: 0.5),
                  )),
            ),
          ),
        ),
      );
    }

    return _Section(
      child: Column(children: [
        for (final cls in rows)
          Row(children: [
            count(Side.white, cls),
            Expanded(
              child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                ClassBadge(cls, size: 22),
                const SizedBox(width: 10),
                // Grows with the system text size so labels never break mid-word.
                SizedBox(
                  width: labelWidth,
                  child: Text(cls.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 15)),
                ),
              ]),
            ),
            count(Side.black, cls),
          ]),
      ]),
    );
  }
}

class _RatingRow extends StatelessWidget {
  const _RatingRow({required this.review});
  final GameReview review;

  @override
  Widget build(BuildContext context) {
    Widget rating(RatingEstimate? r) => Expanded(
      child: Column(children: [
        Text(r == null ? '—' : '${r.rating}', style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w800)),
        Text(r == null ? 'Too few moves' : '${r.lowRounded}–${r.highRounded}',
            style: const TextStyle(color: Palette.textMuted, fontSize: 12.5)),
      ]),
    );
    return _Section(
      title: 'Game Rating',
      child: Row(children: [rating(review.white.gameRating), rating(review.black.gameRating)]),
    );
  }
}

class _PhaseRow extends StatelessWidget {
  const _PhaseRow({required this.review});
  final GameReview review;

  @override
  Widget build(BuildContext context) {
    Widget cell(Side side, GamePhase phase) {
      final g = review.side(side).phases[phase] ?? const PhaseGrade.none();
      final text = g.accuracy == null
          ? '${phase.label}: no moves'
          : '${phase.label} accuracy ${g.accuracy!.toStringAsFixed(1)}%'
                '${g.performance == null ? '' : ' · performance ${g.performance!.round()}'}';
      return Tooltip(
        message: text,
        triggerMode: TooltipTriggerMode.tap,
        child: Semantics(
          label: '${side == Side.white ? 'White' : 'Black'} ${phase.label}: ${g.icon?.label ?? 'no grade'}. $text',
          excludeSemantics: true,
          child: Padding(padding: const EdgeInsets.all(4), child: PhaseIcon(g.icon, size: 28)),
        ),
      );
    }

    return _Section(
      child: Column(children: [
        for (final phase in GamePhase.values)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(children: [
              SizedBox(width: 64, child: Center(child: cell(Side.white, phase))),
              Expanded(child: Text(phase.label, textAlign: TextAlign.center, style: const TextStyle(fontSize: 15))),
              SizedBox(width: 64, child: Center(child: cell(Side.black, phase))),
            ]),
          ),
      ]),
    );
  }
}

class _OpeningCard extends StatelessWidget {
  const _OpeningCard({required this.review, required this.game, required this.config});
  final GameReview review;
  final ImportedGame game;
  final ReviewConfig config;

  @override
  Widget build(BuildContext context) {
    final o = review.opening;
    final lines = <String>[
      if (o.opening != null) o.opening!.eco,
      'Book moves: White ${o.whiteBookMoves}, Black ${o.blackBookMoves}',
      if (o.firstNonBookPly != null && o.leftBookFirst != null)
        '${o.leftBookFirst == Side.white ? 'White' : 'Black'} left book first with '
            '${game.plies[o.firstNonBookPly! - 1].numberedSan}'
            '${o.firstNonBookClass == null ? '' : ' (${o.firstNonBookClass!.label})'}',
      if (o.mostPlayed != null) 'Most played here: ${o.mostPlayed!.san}',
      'At the end of theory: ${o.evalWords}',
    ];
    return _Section(
      title: 'Opening',
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const ClassBadge(MoveClass.book, size: 26),
          const SizedBox(width: 10),
          Expanded(child: Text(o.title, style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w700))),
        ]),
        const SizedBox(height: 8),
        for (final l in lines)
          Padding(
            padding: const EdgeInsets.only(top: 3),
            child: Text(l, style: const TextStyle(color: Palette.textMuted)),
          ),
      ]),
    );
  }
}

/// "2024.03.17" → "2024-03-17"; partial PGN dates keep only the known part
/// ("1997.??.??" → "1997").
String? displayDate(String? pgnDate) {
  if (pgnDate == null) return null;
  final parts = pgnDate.split('.');
  final known = <String>[];
  for (final p in parts) {
    if (p.contains('?') || p.isEmpty) break;
    known.add(p);
  }
  return known.isEmpty ? null : known.join('-');
}
