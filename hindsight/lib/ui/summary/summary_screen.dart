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

/// The game report: who played better, where the game turned, and the
/// way into the move-by-move review. Details live in sheets.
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
    Navigator.push(context, MaterialPageRoute<void>(builder: (_) => ReviewScreen(initialPly: ply, keyMovesOnly: keyMoves)));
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

    final hero = _AccuracyHero(
      game: game,
      review: review,
      reviewSide: side,
      onPick: (p) => ref.read(reviewSessionProvider.notifier).setReviewSide(p),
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
      height: 112,
      phaseMarks: [?review.split.middle, ?review.split.end],
    );
    final keyMoves = _keyMoves(review);
    final mistakes = _openingMistakes(s, review, config);
    final losing = s.stage == SessionStage.done ? _losingOpening(s.id, review, side) : null;
    final details = <Widget>[
      _Highlights(
        review: review,
        side: side,
        onTap: (cls) => _openClass(review, side, cls),
        onAll: () => _showAllMoves(review, game),
      ),
      if (keyMoves.isNotEmpty) ...[
        const SizedBox(height: HSpace.x8),
        const Padding(padding: EdgeInsets.symmetric(horizontal: 4), child: HOverline('Key moves')),
        const SizedBox(height: HSpace.x2),
        HGroup(children: [
          for (final m in keyMoves)
            _KeyMoveRow(move: m, settings: settings, config: config, onTap: () => _openReview(m.ply)),
        ]),
      ],
      const SizedBox(height: HSpace.x8),
      const Padding(padding: EdgeInsets.symmetric(horizontal: 4), child: HOverline('Phases')),
      const SizedBox(height: HSpace.x2),
      _PhaseStrip(review: review, side: side, onTap: (phase) => _showPhase(review, game, phase)),
      const SizedBox(height: HSpace.x8),
      const Padding(padding: EdgeInsets.symmetric(horizontal: 4), child: HOverline('Opening')),
      const SizedBox(height: HSpace.x2),
      HGroup(children: [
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
            semanticLabel: '${m.san}, ${m.kind.label}. Better ${m.options.take(2).map((o) => o.san).join(' or ')}. '
                'It cost ${(m.loss * 100).round()}% of the expected score.',
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute<void>(
                builder: (_) => OpeningMistakeScreen(lesson: OpeningLesson.mistake(side, game, m, id: s.id), fromGame: true),
              ),
            ),
          ),
        if (losing != null)
          HRow(
            leading: const SizedBox(width: 28, child: Icon(HIcons.trendDown, size: 22, color: HColors.danger)),
            title: losing.title,
            subtitle: 'See what to change, or what to play instead',
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute<void>(builder: (_) => OpeningDetailScreen(side: side, name: losing.record.name)),
            ),
          ),
      ]),
    ];

    final topSection = <Widget>[
      if (s.stale && !s.analysing) ...[
        _StaleNote(onRerun: () => ref.read(reviewSessionProvider.notifier).rerun()),
        const SizedBox(height: HSpace.x4),
      ],
      hero,
      const SizedBox(height: HSpace.x6),
      coach,
      const SizedBox(height: HSpace.x6),
      graph,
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
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(
                  child: ListView(padding: EdgeInsets.fromLTRB(margin, HSpace.x2, HSpace.x4, 120), children: topSection),
                ),
                Expanded(
                  child: ListView(padding: EdgeInsets.fromLTRB(HSpace.x4, HSpace.x2, margin, 120), children: details),
                ),
              ]),
            ),
          )
        : Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: ListView(
                padding: EdgeInsets.fromLTRB(margin, HSpace.x2, margin, 128),
                children: [...topSection, const SizedBox(height: HSpace.x8), ...details],
              ),
            ),
          );

    final meta = _meta(game);
    return Scaffold(
      appBar: AppBar(
        leading: HIconButton(HIcons.back, tooltip: 'Back', onPressed: () => Navigator.maybePop(context)),
        title: Column(mainAxisSize: MainAxisSize.min, children: [
          Text('Game report', style: HType.headline),
          if (meta.isNotEmpty) Text(meta, style: HType.caption.copyWith(color: HColors.textTertiary)),
        ]),
        actions: [
          HIconButton(
            HIcons.flip,
            tooltip: 'Review as ${sideName(side.opposite)}',
            onPressed: () => ref.read(reviewSessionProvider.notifier).setReviewSide(side.opposite),
          ),
          PopupMenuButton<String>(
            tooltip: 'More',
            icon: const Icon(HIcons.more, color: HColors.text),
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
      body: Stack(children: [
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
      ]),
    );
  }

  /// The costliest mistakes in the opening, up to five, in game order.
  List<OpeningMistake> _openingMistakes(ReviewSession s, GameReview review, ReviewConfig config) {
    final all = openingMistakes(s.game, review, s.analysis, s.reviewSide, winProbability: config.winProbability, book: s.book);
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
    return [for (final m in moves) if (keep.contains(m)) m];
  }

  String _openingSubtitle(OpeningReport o) {
    final parts = <String>[?o.opening?.eco];
    if (o.lastBookPly != null) parts.add('Theory until move ${(o.lastBookPly! + 1) ~/ 2}');
    return parts.isEmpty ? 'No book moves' : parts.join(' · ');
  }

  void _showAllMoves(GameReview review, ImportedGame game) {
    showHSheet<void>(context, title: 'All moves', builder: (sheet) => _AllMovesSheet(
      review: review,
      game: game,
      onTap: (side, cls) {
        Navigator.pop(sheet);
        _openClass(review, side, cls);
      },
    ));
  }

  void _showPhase(GameReview review, ImportedGame game, GamePhase phase) {
    final start = switch (phase) {
      GamePhase.opening => 0,
      GamePhase.middlegame => review.split.middle,
      GamePhase.endgame => review.split.end,
    };
    showHSheet<void>(context, title: phase.label, builder: (sheet) => _PhaseSheet(
      review: review,
      game: game,
      phase: phase,
      onOpen: start == null
          ? null
          : () {
              Navigator.pop(sheet);
              _openReview(start == 0 ? 0 : start - 1);
            },
    ));
  }

  void _showOpening(GameReview review, ImportedGame game) {
    final o = review.opening;
    showHSheet<void>(context, title: o.title, subtitle: o.opening?.eco, builder: (sheet) => _OpeningSheet(
      review: review,
      game: game,
      onOpen: o.firstNonBookPly == null
          ? null
          : () {
              Navigator.pop(sheet);
              _openReview(o.firstNonBookPly!);
            },
    ));
  }
}

// ---------------------------------------------------------------------------
// Hero

class _AccuracyHero extends StatelessWidget {
  const _AccuracyHero({required this.game, required this.review, required this.reviewSide, required this.onPick});

  final ImportedGame game;
  final GameReview review;
  final Side reviewSide;
  final ValueChanged<Side> onPick;

  @override
  Widget build(BuildContext context) {
    final result = game.result.replaceAll('1/2', '½');
    return Column(children: [
      const HOverline('Accuracy'),
      const SizedBox(height: HSpace.x3),
      IntrinsicHeight(
        child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Expanded(
            child: _PlayerColumn(game: game, review: review, side: Side.white, selected: reviewSide == Side.white, onTap: () => onPick(Side.white)),
          ),
          SizedBox(
            width: 40,
            child: Center(
              child: Semantics(
                label: 'Result $result',
                excludeSemantics: true,
                child: Text(result == '*' ? '–' : result, style: HType.callout.copyWith(color: HColors.textTertiary)),
              ),
            ),
          ),
          Expanded(
            child: _PlayerColumn(game: game, review: review, side: Side.black, selected: reviewSide == Side.black, onTap: () => onPick(Side.black)),
          ),
        ]),
      ),
    ]);
  }
}

class _PlayerColumn extends StatelessWidget {
  const _PlayerColumn({required this.game, required this.review, required this.side, required this.selected, required this.onTap});

  final ImportedGame game;
  final GameReview review;
  final Side side;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = game.player(side);
    final summary = review.side(side);
    final acc = summary.accuracy;
    final r = summary.gameRating;
    final outcome = outcomeFor(game.result, side);
    return Semantics(
      button: !selected,
      selected: selected,
      label: '${sideName(side)}, ${playerName(p)}${p.rating == null ? '' : ', rated ${p.rating}'}. '
          'Accuracy ${acc == null ? 'not available' : acc.toStringAsFixed(1)}. '
          '${r == null ? '' : 'Played like ${r.rating}. '}${selected ? 'Reviewing these moves.' : 'Tap to review these moves.'}',
      excludeSemantics: true,
      child: AnimatedContainer(
        duration: HMotion.of(context, const Duration(milliseconds: 200)),
        decoration: BoxDecoration(
          color: selected ? HColors.surface : Colors.transparent,
          borderRadius: BorderRadius.circular(HRadius.card),
          border: Border.all(color: selected ? HColors.hairlineStrong : Colors.transparent),
        ),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: BorderRadius.circular(HRadius.card),
            onTap: selected ? null : onTap,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(HSpace.x3, HSpace.x4, HSpace.x3, HSpace.x4),
              child: Column(children: [
                Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  SideSwatch(side),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      playerName(p),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: HType.callout.copyWith(fontWeight: FontWeight.w600, color: selected ? HColors.text : HColors.textSecondary),
                    ),
                  ),
                ]),
                const SizedBox(height: 2),
                Text(
                  [if (p.rating != null) '${p.rating}', if (outcome != GameOutcome.unknown) outcome.label].join(' · '),
                  style: HType.caption.copyWith(color: HColors.textTertiary),
                ),
                const SizedBox(height: HSpace.x3),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: acc == null
                      ? Text('—', style: HType.display.copyWith(color: HColors.textTertiary))
                      : CountUp(
                          value: acc,
                          format: (v) => v.toStringAsFixed(1),
                          style: HType.display.copyWith(color: selected ? HColors.text : HColors.textSecondary),
                        ),
                ),
                const SizedBox(height: HSpace.x1),
                if (r != null)
                  Tooltip(
                    triggerMode: TooltipTriggerMode.tap,
                    message: 'Game Rating ${r.rating}. 80% range ${r.lowRounded}–${r.highRounded}, from ${r.scoringMoves} moves.',
                    child: Text('Played like ${r.rating}', textAlign: TextAlign.center, style: HType.caption),
                  )
                else
                  Text('Too few moves to rate', textAlign: TextAlign.center, style: HType.caption.copyWith(color: HColors.textTertiary)),
              ]),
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
  Widget build(BuildContext context) => Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
    const HindsightMark(size: 32),
    const SizedBox(width: HSpace.x3),
    Expanded(
      child: AnimatedSize(
        duration: HMotion.of(context, HMotion.coach),
        alignment: Alignment.topCenter,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(
            padding: const EdgeInsets.only(top: 5),
            child: Text(open && rest.isNotEmpty ? '$lead $rest' : lead, style: HType.body),
          ),
          if (rest.isNotEmpty)
            Semantics(
              button: true,
              child: InkWell(
                onTap: onToggle,
                borderRadius: BorderRadius.circular(6),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Text(open ? 'Show less' : 'Read more', style: HType.callout.copyWith(color: HColors.textSecondary)),
                ),
              ),
            ),
        ]),
      ),
    ),
  ]);
}

class _StaleNote extends StatelessWidget {
  const _StaleNote({required this.onRerun});
  final VoidCallback onRerun;

  @override
  Widget build(BuildContext context) => HSurface(
    padding: const EdgeInsets.fromLTRB(HSpace.x4, HSpace.x1, HSpace.x1, HSpace.x1),
    child: Row(children: [
      const Icon(HIcons.info, size: 18, color: HColors.textSecondary),
      const SizedBox(width: HSpace.x3),
      Expanded(child: Text('Reviewed with older engine settings.', style: HType.callout.copyWith(color: HColors.textSecondary))),
      HButton('Re-run', kind: HButtonKind.text, compact: true, onPressed: onRerun),
    ]),
  );
}

// ---------------------------------------------------------------------------
// Highlights

class _Highlights extends StatelessWidget {
  const _Highlights({required this.review, required this.side, required this.onTap, required this.onAll});

  final GameReview review;
  final Side side;
  final ValueChanged<MoveClass> onTap;
  final VoidCallback onAll;

  static const shown = [
    MoveClass.brilliant,
    MoveClass.great,
    MoveClass.best,
    MoveClass.inaccuracy,
    MoveClass.mistake,
    MoveClass.miss,
    MoveClass.blunder,
  ];

  @override
  Widget build(BuildContext context) {
    final counts = review.side(side).counts;
    final chips = [for (final c in shown) if ((counts[c] ?? 0) > 0) (c, counts[c]!)];
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.only(left: 4),
        child: HOverline(
          '${sideName(side)}\'s moves',
          trailing: HButton('All moves', kind: HButtonKind.text, compact: true, onPressed: onAll),
        ),
      ),
      if (chips.isEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Text('No standout moves.', style: HType.callout.copyWith(color: HColors.textSecondary)),
        )
      else
        Wrap(spacing: HSpace.x2, runSpacing: HSpace.x2, children: [
          for (final (cls, n) in chips) _ClassChip(cls: cls, count: n, onTap: () => onTap(cls)),
        ]),
    ]);
  }
}

class _ClassChip extends StatelessWidget {
  const _ClassChip({required this.cls, required this.count, required this.onTap});
  final MoveClass cls;
  final int count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: '$count ${cls.label}. Open the first one.',
    excludeSemantics: true,
    child: Material(
      color: HColors.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(HRadius.button), side: const BorderSide(color: HColors.hairline)),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(HSpace.x2, HSpace.x2, HSpace.x3, HSpace.x2),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            ClassBadge(cls, size: 22),
            const SizedBox(width: HSpace.x2),
            Text('$count', style: HType.headline.copyWith(fontSize: 15)),
            const SizedBox(width: 5),
            Text(cls.label, style: HType.callout.copyWith(color: HColors.textSecondary)),
          ]),
        ),
      ),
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

class _PhaseStrip extends StatelessWidget {
  const _PhaseStrip({required this.review, required this.side, required this.onTap});
  final GameReview review;
  final Side side;
  final ValueChanged<GamePhase> onTap;

  @override
  Widget build(BuildContext context) => Row(children: [
    for (final phase in GamePhase.values) ...[
      if (phase != GamePhase.opening) const SizedBox(width: HSpace.x2),
      Expanded(
        child: _PhaseCell(grade: review.side(side).phases[phase] ?? const PhaseGrade.none(), phase: phase, onTap: () => onTap(phase)),
      ),
    ],
  ]);
}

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
    decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: HColors.hairlineStrong, width: 1.5)),
    child: accuracy == null
        ? null
        : Text(
            '${accuracy!.round()}',
            textScaler: TextScaler.noScaling,
            style: HType.caption.copyWith(fontSize: size * 0.36, color: HColors.text, fontWeight: FontWeight.w600),
          ),
  );
}

class _PhaseCell extends StatelessWidget {
  const _PhaseCell({required this.grade, required this.phase, required this.onTap});
  final PhaseGrade grade;
  final GamePhase phase;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final icon = grade.icon;
    return Semantics(
      button: true,
      label: '${phase.label}: ${icon?.label ?? (grade.accuracy == null ? 'not reached' : 'accuracy ${grade.accuracy!.round()}')}',
      excludeSemantics: true,
      child: HSurface(
        onTap: onTap,
        padding: const EdgeInsets.symmetric(vertical: HSpace.x4, horizontal: HSpace.x2),
        child: Column(children: [
          if (icon == null) _EmptyMark(accuracy: grade.accuracy) else ClassBadge(icon, size: 28),
          const SizedBox(height: HSpace.x2),
          Text(phase.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: HType.caption),
        ]),
      ),
    );
  }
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
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0x00121110), HColors.bg],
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
              child: Row(children: [
                if (onKeyMoves != null) ...[
                  HButton('Key moves', icon: HIcons.star, kind: HButtonKind.ghost, onPressed: onKeyMoves),
                  const SizedBox(width: HSpace.x3),
                ],
                Expanded(child: HButton('Start review', expand: true, onPressed: onStart)),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Sheets

class _AllMovesSheet extends StatelessWidget {
  const _AllMovesSheet({required this.review, required this.game, required this.onTap});
  final GameReview review;
  final ImportedGame game;
  final void Function(Side side, MoveClass cls) onTap;

  static const rows = [
    MoveClass.brilliant, MoveClass.great, MoveClass.best, MoveClass.excellent, MoveClass.good,
    MoveClass.book, MoveClass.inaccuracy, MoveClass.mistake, MoveClass.miss, MoveClass.blunder,
  ];

  @override
  Widget build(BuildContext context) {
    final colWidth = MediaQuery.textScalerOf(context).scale(64).clamp(64.0, 110.0);
    Widget count(Side side, MoveClass cls) {
      final n = review.side(side).counts[cls] ?? 0;
      return SizedBox(
        width: colWidth,
        child: Semantics(
          button: n > 0,
          label: '${sideName(side)}: $n ${cls.label}',
          excludeSemantics: true,
          child: InkWell(
            borderRadius: BorderRadius.circular(HRadius.chip),
            onTap: n > 0 ? () => onTap(side, cls) : null,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Text(
                '$n',
                textAlign: TextAlign.center,
                style: HType.headline.copyWith(color: n > 0 ? HColors.text : HColors.textTertiary.withValues(alpha: 0.6)),
              ),
            ),
          ),
        ),
      );
    }

    Widget header(Side side) => SizedBox(
      width: colWidth,
      child: Column(children: [
        SideSwatch(side),
        const SizedBox(height: 4),
        Text(game.player(side).name, maxLines: 1, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center, style: HType.caption),
      ]),
    );

    return Column(children: [
      Row(children: [header(Side.white), const Spacer(), header(Side.black)]),
      const SizedBox(height: HSpace.x2),
      const Divider(),
      for (final cls in rows)
        Row(children: [
          count(Side.white, cls),
          Expanded(
            child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              ClassBadge(cls, size: 20),
              const SizedBox(width: HSpace.x2),
              Flexible(child: Text(cls.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: HType.callout)),
            ]),
          ),
          count(Side.black, cls),
        ]),
      const Divider(),
      const SizedBox(height: HSpace.x2),
      _StatLine(
        label: 'Accuracy',
        white: review.white.accuracy?.toStringAsFixed(1) ?? '—',
        black: review.black.accuracy?.toStringAsFixed(1) ?? '—',
      ),
      _StatLine(
        label: 'Game Rating',
        hint: '80% range',
        white: _rating(review.white.gameRating),
        black: _rating(review.black.gameRating),
        whiteHint: _range(review.white.gameRating),
        blackHint: _range(review.black.gameRating),
      ),
    ]);
  }

  static String _rating(RatingEstimate? r) => r == null ? '—' : '${r.rating}';
  static String _range(RatingEstimate? r) => r == null ? '' : '${r.lowRounded}–${r.highRounded}';
}

class _StatLine extends StatelessWidget {
  const _StatLine({required this.label, required this.white, required this.black, this.hint, this.whiteHint = '', this.blackHint = ''});
  final String label, white, black;
  final String? hint;
  final String whiteHint, blackHint;

  @override
  Widget build(BuildContext context) {
    Widget value(String v, String h) => SizedBox(
      width: 96,
      child: Column(children: [
        Text(v, style: HType.headline),
        if (h.isNotEmpty) Text(h, style: HType.caption.copyWith(color: HColors.textTertiary)),
      ]),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: HSpace.x2),
      child: Row(children: [
        value(white, whiteHint),
        Expanded(
          child: Column(children: [
            Text(label, textAlign: TextAlign.center, style: HType.callout.copyWith(color: HColors.textSecondary)),
            if (hint != null) Text(hint!, textAlign: TextAlign.center, style: HType.caption.copyWith(color: HColors.textTertiary)),
          ]),
        ),
        value(black, blackHint),
      ]),
    );
  }
}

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
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (g.icon == null) _EmptyMark(size: 32, accuracy: g.accuracy) else ClassBadge(g.icon!, size: 32),
          const SizedBox(width: HSpace.x3),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                SideSwatch(side, size: 10),
                const SizedBox(width: 6),
                Flexible(child: Text(playerName(game.player(side)), maxLines: 1, overflow: TextOverflow.ellipsis, style: HType.headline)),
              ]),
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
            ]),
          ),
        ]),
      );
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      player(Side.white),
      const Divider(),
      player(Side.black),
      if (onOpen != null) ...[
        const SizedBox(height: HSpace.x4),
        HButton('Review this phase', kind: HButtonKind.ghost, expand: true, onPressed: onOpen),
      ],
    ]);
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
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final (k, v) in rows)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: HSpace.x3),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(width: labelWidth, child: Text(k, style: HType.callout.copyWith(color: HColors.textSecondary))),
            Expanded(child: Text(v, style: HType.body)),
          ]),
        ),
      if (onOpen != null) ...[
        const SizedBox(height: HSpace.x4),
        HButton('Review from here', kind: HButtonKind.ghost, expand: true, onPressed: onOpen),
      ],
    ]);
  }
}
