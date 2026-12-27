import 'package:dartchess/dartchess.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:review_core/review_core.dart';

import '../../coach/game_learner.dart';
import '../../coach/opening_advice.dart';
import '../../coach/opening_lesson.dart';
import '../../design/design.dart';
import '../../providers.dart';
import '../../session/review_session.dart';
import '../../settings/settings.dart';
import '../../settings/settings_controller.dart';
import '../badges/moments.dart';
import '../debug/debug_screen.dart';
import '../format.dart';
import '../review/review_screen.dart';
import '../train/opening_detail_screen.dart';
import '../train/opening_mistake_screen.dart';
import 'learn_card.dart';
import '../widgets/eval_widgets.dart';

export '../format.dart' show displayDate;

/// The game report: the coach's word on the game, where it turned, both
/// players' accuracy and moves side by side, and the way into the
/// move-by-move review.
class SummaryScreen extends ConsumerStatefulWidget {
  const SummaryScreen({super.key});

  @override
  ConsumerState<SummaryScreen> createState() => _SummaryScreenState();
}

class _SummaryScreenState extends ConsumerState<SummaryScreen> {
  final Map<(Side, MoveClass), int> _cycle = {};
  bool _overviewOpen = false;

  /// Another review may be opened on top of this one's.
  late final String? _id;

  @override
  void initState() {
    super.initState();
    _id = ref.read(reviewSessionProvider)?.id;
  }

  void _openReview(int ply, {bool keyMoves = false}) {
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => ReviewScreen(initialPly: ply, keyMovesOnly: keyMoves),
      ),
    );
  }

  void _openClass(GameReview review, Side side, MoveClass cls) {
    final next = review.nextOfClass(side, cls, after: _cycle[(side, cls)] ?? 0);
    if (next == null) return;
    _cycle[(side, cls)] = next;
    _openReview(next);
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(reviewSessionProvider);
    final review = s?.review;
    if (s == null || review == null || s.id != _id) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final settings = ref.watch(settingsProvider);
    final config = ref.watch(reviewConfigProvider);
    final game = s.game;
    final side = s.reviewSide;
    final margin = HSpace.margin(context);
    final wide = MediaQuery.sizeOf(context).width >= 840;

    final table = _ScoreTable(
      game: game,
      review: review,
      side: side,
      onPick: (p) => ref.read(reviewSessionProvider.notifier).setReviewSide(p),
      onClass: (side, cls) => _openClass(review, side, cls),
      onPhase: (phase) => _showPhase(review, game, phase),
    );
    final (lead, rest) = firstSentence(review.overview);
    final coach = _CoachLine(
      lead: lead,
      rest: rest,
      open: _overviewOpen,
      onToggle: () => setState(() => _overviewOpen = !_overviewOpen),
    );
    final graph = EvalGraph(
      evals: review.evals,
      classes: [for (final m in review.moves) m.moveClass],
      onSelect: _openReview,
      height: 96,
      radius: HRadius.button,
      phaseMarks: [?review.split.middle, ?review.split.end],
    );
    final keyMoves = _keyMoves(review);
    final mistakes = _openingMistakes(s, review, config);
    final losing = s.stage == SessionStage.done ? _losingOpening(s.id, review, side) : null;
    final details = <Widget>[
      if (keyMoves.isNotEmpty) ...[
        const Padding(padding: EdgeInsets.symmetric(horizontal: 4), child: HOverline('Key moves')),
        const SizedBox(height: HSpace.x2),
        HGroup(
          children: [
            for (final m in keyMoves)
              _KeyMoveRow(move: m, settings: settings, config: config, onTap: () => _openReview(m.ply)),
          ],
        ),
        const SizedBox(height: HSpace.x8),
      ],
      const Padding(padding: EdgeInsets.symmetric(horizontal: 4), child: HOverline('Opening')),
      const SizedBox(height: HSpace.x2),
      HGroup(
        children: [
          HRow(
            leading: const ClassBadge(MoveClass.book, size: 28),
            title: review.opening.title,
            subtitle: _openingSubtitle(review.opening),
            onTap: () => _showOpening(review, game),
          ),
          for (final m in mistakes)
            HRow(
              leading: ClassBadge(m.moveClass, size: 28),
              title: m.san,
              subtitle: '${m.kind.label}  ·  better ${m.options.take(2).map((o) => o.san).join(' or ')}',
              value: '−${(m.loss * 100).round()}%',
              semanticLabel:
                  '${m.san}, ${m.kind.label}. Better ${m.options.take(2).map((o) => o.san).join(' or ')}. '
                  'It cost ${(m.loss * 100).round()}% of the expected score.',
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) =>
                      OpeningMistakeScreen(lesson: OpeningLesson.mistake(side, game, m, id: s.id), fromGame: true),
                ),
              ),
            ),
          if (losing != null)
            HRow(
              leading: SizedBox(width: 28, child: Icon(HIcons.trendDown, size: 22, color: HColors.danger)),
              title: losing.title,
              subtitle: 'See what to change, or what to play instead',
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => OpeningDetailScreen(side: side, name: losing.record.name),
                ),
              ),
            ),
        ],
      ),
    ];

    final topSection = <Widget>[
      if (s.stale && !s.analysing) ...[
        _StaleNote(onRerun: () => ref.read(reviewSessionProvider.notifier).rerun()),
        const SizedBox(height: HSpace.x4),
      ],
      coach,
      const SizedBox(height: HSpace.x4),
      graph,
      const SizedBox(height: HSpace.x4),
      table,
      if (s.stage == SessionStage.done && !s.stale) ...[
        const SizedBox(height: HSpace.x6),
        LearnCard(session: s),
        const MomentsCard(padding: EdgeInsets.only(top: HSpace.x4)),
      ],
    ];

    final Widget body = wide
        ? Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1120),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: ListView(
                      padding: EdgeInsets.fromLTRB(margin, HSpace.x2, HSpace.x4, 120),
                      children: topSection,
                    ),
                  ),
                  Expanded(
                    child: ListView(padding: EdgeInsets.fromLTRB(HSpace.x4, HSpace.x2, margin, 120), children: details),
                  ),
                ],
              ),
            ),
          )
        : Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: ListView(
                padding: EdgeInsets.fromLTRB(margin, HSpace.x2, margin, 128),
                children: [
                  ...topSection,
                  const SizedBox(height: HSpace.x8),
                  ...details,
                ],
              ),
            ),
          );

    final meta = _meta(game);
    return Scaffold(
      appBar: AppBar(
        leading: HIconButton(HIcons.back, tooltip: 'Back', onPressed: () => Navigator.maybePop(context)),
        title: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Game report', style: HType.headline),
            if (meta.isNotEmpty) Text(meta, style: HType.caption.copyWith(color: HColors.textTertiary)),
          ],
        ),
        actions: [
          HIconButton(
            HIcons.flip,
            tooltip: 'Review as ${sideName(side.opposite)}',
            onPressed: () => ref.read(reviewSessionProvider.notifier).setReviewSide(side.opposite),
          ),
          PopupMenuButton<String>(
            tooltip: 'More',
            icon: Icon(HIcons.more, color: HColors.text),
            onSelected: (v) {
              if (v == 'debug') Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const DebugScreen()));
              if (v == 'rerun') ref.read(reviewSessionProvider.notifier).rerun();
              if (v == 'pgn') {
                Clipboard.setData(ClipboardData(text: game.pgn));
                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('PGN copied')));
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'pgn', child: Text('Copy PGN')),
              PopupMenuItem(value: 'rerun', child: Text('Re-run analysis')),
              PopupMenuItem(value: 'debug', child: Text('Engine details')),
            ],
          ),
          const SizedBox(width: 4),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(2),
          child: s.analysing
              ? Semantics(
                  label: s.progress?.label ?? 'Refining analysis',
                  child: LinearProgressIndicator(value: s.progress?.fraction, minHeight: 2),
                )
              : const SizedBox(height: 2),
        ),
      ),
      body: Stack(
        children: [
          Positioned.fill(child: body),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: _BottomActions(
              onStart: () => _openReview(0),
              onKeyMoves: review.keyMoments.isEmpty ? null : () => _openReview(review.keyMoments.first, keyMoves: true),
            ),
          ),
        ],
      ),
    );
  }

  /// The costliest mistakes in the opening, up to five, in game order.
  List<OpeningMistake> _openingMistakes(ReviewSession s, GameReview review, ReviewConfig config) {
    final all = openingMistakes(
      s.game,
      review,
      s.analysis,
      s.reviewSide,
      winProbability: config.winProbability,
      book: s.book,
    );
    if (all.length <= 5) return all;
    final keep = ([...all]..sort((a, b) => b.loss.compareTo(a.loss))).take(5).toSet();
    return all.where(keep.contains).toList();
  }

  /// The advice on this game's opening, if it is the player's own game and
  /// they keep losing with it.
  OpeningAdvice? _losingOpening(String id, GameReview review, Side side) {
    final name = review.opening.opening?.name;
    if (name == null || ref.watch(learnedSideProvider(id)).value != side) return null;
    final advice = ref.watch(openingAdviceProvider(side)).value ?? const [];
    return advice.where((a) => a.record.name == openingFamily(name)).firstOrNull;
  }

  String _meta(ImportedGame game) =>
      [game.timeControlLabel, displayDate(game.date)].whereType<String>().where((x) => x.isNotEmpty).join(' · ');

  /// Up to five turning points, in game order (book moves left out).
  List<MoveReview> _keyMoves(GameReview review) {
    final moves = [
      for (final p in review.keyMoments)
        if (p >= 1 && p <= review.moves.length && review.moves[p - 1].moveClass != MoveClass.book) review.moves[p - 1],
    ];
    if (moves.length <= 5) return moves;
    final top = [...moves]..sort((a, b) => b.epLoss.compareTo(a.epLoss));
    final keep = top.take(5).toSet();
    return [
      for (final m in moves)
        if (keep.contains(m)) m,
    ];
  }

  String _openingSubtitle(OpeningReport o) {
    final parts = <String>[?o.opening?.eco];
    if (o.lastBookPly != null) parts.add('Theory until move ${(o.lastBookPly! + 1) ~/ 2}');
    return parts.isEmpty ? 'No book moves' : parts.join(' · ');
  }

  void _showPhase(GameReview review, ImportedGame game, GamePhase phase) {
    final start = switch (phase) {
      GamePhase.opening => 0,
      GamePhase.middlegame => review.split.middle,
      GamePhase.endgame => review.split.end,
    };
    showHSheet<void>(
      context,
      title: phase.label,
      builder: (sheet) => _PhaseSheet(
        review: review,
        game: game,
        phase: phase,
        onOpen: start == null
            ? null
            : () {
                Navigator.pop(sheet);
                _openReview(start == 0 ? 0 : start - 1);
              },
      ),
    );
  }

  void _showOpening(GameReview review, ImportedGame game) {
    final o = review.opening;
    showHSheet<void>(
      context,
      title: o.title,
      subtitle: o.opening?.eco,
      builder: (sheet) => _OpeningSheet(
        review: review,
        game: game,
        onOpen: o.firstNonBookPly == null
            ? null
            : () {
                Navigator.pop(sheet);
                _openReview(o.firstNonBookPly!);
              },
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Both players, side by side

/// Accuracy, the moves by class, the rating the game was worth and the
/// phases: White on the left, Black on the right. A number opens the first
/// of those moves, and again the next one.
class _ScoreTable extends StatefulWidget {
  const _ScoreTable({
    required this.game,
    required this.review,
    required this.side,
    required this.onPick,
    required this.onClass,
    required this.onPhase,
  });

  final ImportedGame game;
  final GameReview review;

  /// The player under review.
  final Side side;
  final ValueChanged<Side> onPick;
  final void Function(Side side, MoveClass cls) onClass;
  final ValueChanged<GamePhase> onPhase;

  @override
  State<_ScoreTable> createState() => _ScoreTableState();
}

class _ScoreTableState extends State<_ScoreTable> {
  bool _all = false;

  static const _main = [
    MoveClass.brilliant,
    MoveClass.great,
    MoveClass.best,
    MoveClass.inaccuracy,
    MoveClass.mistake,
    MoveClass.miss,
    MoveClass.blunder,
  ];
  static const _every = [
    MoveClass.brilliant,
    MoveClass.great,
    MoveClass.best,
    MoveClass.excellent,
    MoveClass.good,
    MoveClass.book,
    MoveClass.inaccuracy,
    MoveClass.mistake,
    MoveClass.miss,
    MoveClass.blunder,
  ];

  @override
  Widget build(BuildContext context) {
    final review = widget.review;
    // Wide enough for a rating; the names in the middle need the rest.
    const width = 92.0;

    Widget row(Widget white, Widget middle, Widget black) => Row(
      children: [
        SizedBox(width: width, child: white),
        Expanded(child: middle),
        SizedBox(width: width, child: black),
      ],
    );

    Widget count(Side side, MoveClass cls) {
      final n = review.side(side).counts[cls] ?? 0;
      return Semantics(
        button: n > 0,
        label: '${sideName(side)}: $n ${cls.label}',
        excludeSemantics: true,
        child: InkWell(
          borderRadius: BorderRadius.circular(HRadius.chip),
          onTap: n > 0 ? () => widget.onClass(side, cls) : null,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              '$n',
              textAlign: TextAlign.center,
              style: HType.headline.copyWith(
                color: n > 0 ? HColors.ofClassText(cls) : HColors.textTertiary.withValues(alpha: 0.6),
              ),
            ),
          ),
        ),
      );
    }

    Widget phase(Side side, GamePhase p) {
      final g = review.side(side).phases[p] ?? const PhaseGrade.none();
      return Center(child: g.icon == null ? _EmptyMark(size: 24, accuracy: g.accuracy) : ClassBadge(g.icon!, size: 24));
    }

    Widget rating(Side side) {
      final r = review.side(side).gameRating;
      return Semantics(
        label: r == null
            ? '${sideName(side)}: too few moves to rate'
            : '${sideName(side)} played like ${r.rating}, 80% range ${r.lowRounded} to ${r.highRounded}',
        excludeSemantics: true,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Column(
            children: [
              Text(r == null ? '—' : '${r.rating}', style: HType.headline),
              if (r != null)
                Text('${r.lowRounded}–${r.highRounded}', style: HType.caption.copyWith(color: HColors.textTertiary)),
            ],
          ),
        ),
      );
    }

    final middle = HType.callout.copyWith(color: HColors.textSecondary);
    return HSurface(
      padding: const EdgeInsets.symmetric(horizontal: HSpace.x2, vertical: HSpace.x4),
      child: Column(
        children: [
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final side in const [Side.white, Side.black]) ...[
                  if (side == Side.black) const SizedBox(width: HSpace.x2),
                  Expanded(
                    child: _Player(
                      game: widget.game,
                      review: review,
                      side: side,
                      selected: widget.side == side,
                      onTap: () => widget.onPick(side),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: HSpace.x3),
          for (final cls in _all ? _every : _main)
            row(
              count(Side.white, cls),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  ClassBadge(cls, size: 22),
                  const SizedBox(width: HSpace.x2),
                  Flexible(
                    child: Text(cls.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: HType.callout),
                  ),
                ],
              ),
              count(Side.black, cls),
            ),
          HButton(
            _all ? 'Fewer' : 'All moves',
            kind: HButtonKind.text,
            compact: true,
            onPressed: () => setState(() => _all = !_all),
          ),
          const Divider(indent: HSpace.x3, endIndent: HSpace.x3),
          const SizedBox(height: HSpace.x3),
          row(rating(Side.white), Text('Played like', textAlign: TextAlign.center, style: middle), rating(Side.black)),
          const SizedBox(height: HSpace.x2),
          for (final p in GamePhase.values)
            Semantics(
              button: true,
              label: '${p.label}. Opens the details.',
              child: InkWell(
                borderRadius: BorderRadius.circular(HRadius.chip),
                onTap: () => widget.onPhase(p),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: row(
                    phase(Side.white, p),
                    Text(p.label, textAlign: TextAlign.center, style: middle),
                    phase(Side.black, p),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// A player and their accuracy; the one under review stands on green.
class _Player extends StatelessWidget {
  const _Player({
    required this.game,
    required this.review,
    required this.side,
    required this.selected,
    required this.onTap,
  });

  final ImportedGame game;
  final GameReview review;
  final Side side;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = game.player(side);
    final acc = review.side(side).accuracy;
    final outcome = outcomeFor(game.result, side);
    final ink = selected ? HColors.onFelt : HColors.text;
    final soft = selected ? HColors.onFeltSoft : HColors.textSecondary;
    return Semantics(
      button: !selected,
      selected: selected,
      label:
          '${sideName(side)}, ${playerName(p)}${p.rating == null ? '' : ', rated ${p.rating}'}. '
          'Accuracy ${acc == null ? 'not available' : acc.toStringAsFixed(1)}. '
          '${selected ? 'Reviewing these moves.' : 'Tap to review these moves.'}',
      excludeSemantics: true,
      child: Material(
        color: selected ? HColors.felt : HColors.raised,
        borderRadius: BorderRadius.circular(HRadius.button),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: selected ? null : onTap,
          child: Padding(
            padding: const EdgeInsets.all(HSpace.x3),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    SideSwatch(side),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        playerName(p),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: HType.callout.copyWith(fontWeight: FontWeight.w600, color: ink),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: HSpace.x2),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: acc == null
                      ? Text('—', style: HType.display.copyWith(fontSize: 40, height: 1.1, color: soft))
                      : CountUp(
                          value: acc,
                          format: (v) => v.toStringAsFixed(1),
                          style: HType.display.copyWith(fontSize: 40, height: 1.1, color: ink),
                        ),
                ),
                Text('accuracy', style: HType.caption.copyWith(color: soft)),
                const SizedBox(height: HSpace.x1),
                Text(
                  [if (p.rating != null) '${p.rating}', if (outcome != GameOutcome.unknown) outcome.label].join(' · '),
                  style: HType.caption.copyWith(color: soft),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Coach

class _CoachLine extends StatelessWidget {
  const _CoachLine({required this.lead, required this.rest, required this.open, required this.onToggle});

  final String lead, rest;
  final bool open;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const HindsightMark(size: 40),
      const SizedBox(width: HSpace.x3),
      Expanded(
        child: AnimatedSize(
          duration: HMotion.of(context, HMotion.coach),
          alignment: Alignment.topCenter,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  open && rest.isNotEmpty ? '$lead $rest' : lead,
                  style: HType.headline.copyWith(fontWeight: FontWeight.w500),
                ),
              ),
              if (rest.isNotEmpty)
                Semantics(
                  button: true,
                  child: InkWell(
                    onTap: onToggle,
                    borderRadius: BorderRadius.circular(6),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Text(
                        open ? 'Show less' : 'Read more',
                        style: HType.callout.copyWith(color: HColors.accent),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    ],
  );
}

class _StaleNote extends StatelessWidget {
  const _StaleNote({required this.onRerun});
  final VoidCallback onRerun;

  @override
  Widget build(BuildContext context) => HSurface(
    padding: const EdgeInsets.fromLTRB(HSpace.x4, HSpace.x1, HSpace.x1, HSpace.x1),
    child: Row(
      children: [
        Icon(HIcons.info, size: 18, color: HColors.textSecondary),
        const SizedBox(width: HSpace.x3),
        Expanded(
          child: Text(
            'Reviewed with older engine settings.',
            style: HType.callout.copyWith(color: HColors.textSecondary),
          ),
        ),
        HButton('Re-run', kind: HButtonKind.text, compact: true, onPressed: onRerun),
      ],
    ),
  );
}

// ---------------------------------------------------------------------------
// Key moves

class _KeyMoveRow extends StatelessWidget {
  const _KeyMoveRow({required this.move, required this.settings, required this.config, required this.onTap});

  final MoveReview move;
  final AppSettings settings;
  final ReviewConfig config;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    String e(Eval x) => evalLabel(x, settings.evalFormat, config);
    return HRow(
      semanticLabel: '${numberedMove(move)}, ${move.moveClass.label}. ${keyPhrase(move)}.',
      leading: ClassBadge(move.moveClass, size: 28),
      title: numberedMove(move),
      subtitle: keyPhrase(move),
      value: '${e(move.evalBefore)} → ${e(move.evalAfter)}',
      onTap: onTap,
    );
  }
}

// ---------------------------------------------------------------------------
// Phases

/// Shown when a phase has no grade: its accuracy in a ring, or an empty
/// ring when the game never reached it.
class _EmptyMark extends StatelessWidget {
  const _EmptyMark({this.size = 28, this.accuracy});
  final double size;
  final double? accuracy;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      border: Border.all(color: HColors.hairlineStrong, width: 1.5),
    ),
    child: accuracy == null
        ? null
        : Text(
            '${accuracy!.round()}',
            textScaler: TextScaler.noScaling,
            style: HType.caption.copyWith(fontSize: size * 0.36, color: HColors.text, fontWeight: FontWeight.w600),
          ),
  );
}

// ---------------------------------------------------------------------------
// Pinned actions

class _BottomActions extends StatelessWidget {
  const _BottomActions({required this.onStart, required this.onKeyMoves});
  final VoidCallback onStart;
  final VoidCallback? onKeyMoves;

  @override
  Widget build(BuildContext context) {
    final margin = HSpace.margin(context);
    return DecoratedBox(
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
              constraints: const BoxConstraints(maxWidth: 600),
              child: Row(
                children: [
                  if (onKeyMoves != null) ...[
                    HButton('Key moves', icon: HIcons.star, kind: HButtonKind.ghost, onPressed: onKeyMoves),
                    const SizedBox(width: HSpace.x3),
                  ],
                  Expanded(child: HButton('Start review', expand: true, onPressed: onStart)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Sheets

class _PhaseSheet extends StatelessWidget {
  const _PhaseSheet({required this.review, required this.game, required this.phase, required this.onOpen});
  final GameReview review;
  final ImportedGame game;
  final GamePhase phase;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final summary = review.phaseSummaries.where((p) => p.phase == phase).firstOrNull;
    Widget player(Side side) {
      final g = review.side(side).phases[phase] ?? const PhaseGrade.none();
      final line = summary?.lines[side];
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: HSpace.x4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (g.icon == null) _EmptyMark(size: 32, accuracy: g.accuracy) else ClassBadge(g.icon!, size: 32),
            const SizedBox(width: HSpace.x3),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      SideSwatch(side, size: 10),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          playerName(game.player(side)),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: HType.headline,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    g.accuracy == null
                        ? (g.allBook ? 'All book moves' : 'No moves in this phase')
                        : [
                            'Accuracy ${g.accuracy!.toStringAsFixed(1)}',
                            if (g.performance != null) 'played like ${g.performance!.round()}',
                          ].join(' · '),
                    style: HType.callout.copyWith(color: HColors.textSecondary),
                  ),
                  if (line != null && line.isNotEmpty) ...[
                    const SizedBox(height: HSpace.x2),
                    Text(line, style: HType.body),
                  ],
                ],
              ),
            ),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        player(Side.white),
        const Divider(),
        player(Side.black),
        if (onOpen != null) ...[
          const SizedBox(height: HSpace.x4),
          HButton('Review this phase', kind: HButtonKind.ghost, expand: true, onPressed: onOpen),
        ],
      ],
    );
  }
}

class _OpeningSheet extends StatelessWidget {
  const _OpeningSheet({required this.review, required this.game, required this.onOpen});
  final GameReview review;
  final ImportedGame game;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final o = review.opening;
    final rows = <(String, String)>[
      ('Book moves', 'White ${o.whiteBookMoves} · Black ${o.blackBookMoves}'),
      if (o.firstNonBookPly != null && o.leftBookFirst != null)
        (
          'Left theory',
          '${sideName(o.leftBookFirst!)}, ${game.plies[o.firstNonBookPly! - 1].numberedSan}'
              '${o.firstNonBookClass == null ? '' : ' (${o.firstNonBookClass!.label.toLowerCase()})'}',
        ),
      if (o.mostPlayed != null) ('Most played here', o.mostPlayed!.san),
      ('End of theory', o.evalWords),
    ];
    final labelWidth = MediaQuery.textScalerOf(context).scale(128).clamp(128.0, 200.0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (k, v) in rows)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: HSpace.x3),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: labelWidth,
                  child: Text(k, style: HType.callout.copyWith(color: HColors.textSecondary)),
                ),
                Expanded(child: Text(v, style: HType.body)),
              ],
            ),
          ),
        if (onOpen != null) ...[
          const SizedBox(height: HSpace.x4),
          HButton('Review from here', kind: HButtonKind.ghost, expand: true, onPressed: onOpen),
        ],
      ],
    );
  }
}
