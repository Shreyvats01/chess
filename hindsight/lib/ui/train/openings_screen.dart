import 'dart:async';

import 'package:dartchess/dartchess.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:review_core/review_core.dart' show OpeningMistakeKind, epdOf;

import '../../audio/sounds.dart';
import '../../coach/coach_providers.dart';
import '../../coach/chosen_lines.dart';
import '../../coach/coach_service.dart';
import '../../coach/opening_advice.dart';
import '../../coach/opening_lesson.dart';
import '../../coach/opening_trainer.dart';
import '../../coach/repertoire.dart';
import '../../design/design.dart';
import '../../providers.dart';
import '../../settings/settings_controller.dart';
import '../widgets/board/chess_board.dart';
import 'chosen_openings.dart';
import 'drill_widgets.dart';
import 'opening_detail_screen.dart';
import 'opening_suggestion_screen.dart';

/// Your openings, from your own games: how each one does, which to change,
/// what goes wrong in them and what to play instead, and practice against
/// the moves your opponents actually play.
class OpeningsScreen extends ConsumerStatefulWidget {
  const OpeningsScreen({super.key, this.side = Side.white});

  /// The side shown first.
  final Side side;

  @override
  ConsumerState<OpeningsScreen> createState() => _OpeningsScreenState();
}

class _OpeningsScreenState extends ConsumerState<OpeningsScreen> {
  late Side _side = widget.side;
  (int, int)? _backfill;
  bool _allRecords = false;

  static const _shownRecords = 6;

  @override
  Widget build(BuildContext context) {
    final rep = ref.watch(repertoireProvider(_side));
    final advice = ref.watch(openingAdviceProvider(_side)).value ?? const [];
    final records = ref.watch(openingRecordsProvider(_side)).value ?? const [];
    final played = rep.value?.isEmpty == false;
    final margin = HSpace.margin(context);
    return Scaffold(
      appBar: AppBar(
        leading: HIconButton(HIcons.back, tooltip: 'Back', onPressed: () => Navigator.maybePop(context)),
        title: Text('Your openings', style: HType.headline),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: ListView(
            padding: EdgeInsets.fromLTRB(margin, HSpace.x2, margin, HSpace.x12),
            children: [
              Row(
                children: [
                  for (final s in Side.values) ...[
                    Expanded(
                      child: ChoiceChip(
                        label: Center(child: Text(s == Side.white ? 'As White' : 'As Black')),
                        selected: _side == s,
                        onSelected: (_) => setState(() {
                          _side = s;
                          _allRecords = false;
                        }),
                      ),
                    ),
                    if (s == Side.white) const SizedBox(width: HSpace.x2),
                  ],
                ],
              ),
              const SizedBox(height: HSpace.x4),
              for (final a in advice.take(2)) ...[OpeningAdviceCard(advice: a), const SizedBox(height: HSpace.x6)],
              if (records.isNotEmpty) ...[
                HGroup(
                  label: 'How your openings do',
                  footer: 'Your share of the points. Tap one for its mistakes, its games and practice.',
                  children: [
                    for (final r in _allRecords ? records : records.take(_shownRecords))
                      OpeningRecordRow(side: _side, record: r),
                    if (!_allRecords && records.length > _shownRecords)
                      HRow(
                        title: 'Show all ${records.length}',
                        chevron: false,
                        onTap: () => setState(() => _allRecords = true),
                      ),
                  ],
                ),
                const SizedBox(height: HSpace.x6),
              ],
              // With games of your own, what to fix in them comes first.
              if (!played) ...[ChosenOpeningsCard(side: _side), const SizedBox(height: HSpace.x6)],
              ...rep.when(
                loading: () => [const Center(child: CircularProgressIndicator())],
                error: (e, _) => [Text(coachErrorText(e), style: HType.callout)],
                data: _content,
              ),
              if (played) ...[const SizedBox(height: HSpace.x6), ChosenOpeningsCard(side: _side)],
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _content(Repertoire rep) {
    final backfill = _backfill;
    if (rep.isEmpty) {
      return [
        HSurface(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('No games as ${_side == Side.white ? 'White' : 'Black'} yet', style: HType.headline),
              const SizedBox(height: HSpace.x1),
              Text(
                'Your openings fill in from the games the coach learns from: the first twelve moves of each, yours and your '
                'opponents\'. Play a game, or review your own.',
                style: HType.caption,
              ),
              const SizedBox(height: HSpace.x3),
              if (backfill != null)
                Text('Reading your reviewed games: ${backfill.$1} of ${backfill.$2}', style: HType.callout)
              else
                HButton('Read my reviewed games', kind: HButtonKind.ghost, icon: HIcons.retry, onPressed: _runBackfill),
            ],
          ),
        ),
      ];
    }
    final leaks = rep.leaks;
    return [
      Text(
        '${rep.games} ${rep.games == 1 ? 'game' : 'games'}  ·  ${rep.positions} positions  ·  '
        '${leaks.isEmpty ? 'no leaks' : '${leaks.length} ${leaks.length == 1 ? 'leak' : 'leaks'}'}',
        style: HType.caption,
      ),
      const SizedBox(height: HSpace.x3),
      HButton(
        'Practise your lines',
        icon: HIcons.play,
        expand: true,
        onPressed: () =>
            Navigator.push(context, MaterialPageRoute<void>(builder: (_) => OpeningLineScreen(side: _side))),
      ),
      const SizedBox(height: HSpace.x6),
      if (leaks.isNotEmpty) ...[_kinds(leaks), const SizedBox(height: HSpace.x6)],
      HGroup(
        label: 'Where you lose points',
        footer: leaks.isEmpty
            ? 'None so far: in your games, your moves here cost less than 5% of your expected score.'
            : 'Moves of yours that cost at least 5% of your expected score on average, by game. Tap one to see what to play instead.',
        children: [for (final l in leaks.take(12)) OpeningLessonRow(leak: l, lesson: _lessons[l])],
      ),
    ];
  }

  Map<RepertoireLeak, OpeningLesson> get _lessons => ref.watch(openingLessonsProvider(_side)).value ?? const {};

  /// The mistakes by kind, what costs most first.
  Widget _kinds(List<RepertoireLeak> leaks) {
    final by = <OpeningMistakeKind, List<RepertoireLeak>>{};
    for (final l in leaks) {
      by.putIfAbsent(l.kind, () => []).add(l);
    }
    double cost(OpeningMistakeKind k) => by[k]!.fold(0, (sum, l) => sum + l.cost);
    final kinds = by.keys.toList()..sort((a, b) => cost(b).compareTo(cost(a)));
    final total = kinds.fold<double>(0, (sum, k) => sum + cost(k));
    return HGroup(
      label: 'What goes wrong',
      footer: 'Each kind\'s share of what your opening mistakes cost.',
      children: [
        for (final k in kinds)
          HRow(
            title: k.label,
            subtitle: '${by[k]!.length} ${by[k]!.length == 1 ? 'move' : 'moves'}',
            value: '${(cost(k) / total * 100).round()}%',
            onTap: () => showHSheet<void>(
              context,
              title: k.label,
              builder: (_) => _KindSheet(side: _side, kind: k),
            ),
          ),
      ],
    );
  }

  Future<void> _runBackfill() async {
    setState(() => _backfill = (0, 0));
    try {
      await backfillHistory(
        ref,
        onProgress: (done, total) {
          if (mounted) setState(() => _backfill = (done, total));
        },
      );
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(coachErrorText(e))));
    }
    if (mounted) setState(() => _backfill = null);
  }
}

/// The player's costly moves of one kind, and how to avoid them.
class _KindSheet extends ConsumerWidget {
  const _KindSheet({required this.side, required this.kind});
  final Side side;
  final OpeningMistakeKind kind;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final leaks =
        ref.watch(repertoireProvider(side)).value?.leaks.where((l) => l.kind == kind) ?? const <RepertoireLeak>[];
    final lessons = ref.watch(openingLessonsProvider(side)).value ?? const {};
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(kind.advice, style: HType.body),
        const SizedBox(height: HSpace.x4),
        HGroup(
          children: [for (final l in leaks.take(12)) OpeningLessonRow(leak: l, lesson: lessons[l])],
        ),
      ],
    );
  }
}

/// Line practice: you play your side from the start; the opponent answers
/// with what your opponents actually played.
class OpeningLineScreen extends ConsumerStatefulWidget {
  const OpeningLineScreen({super.key, required this.side, this.chosen = false, this.start = const [], this.title});
  final Side side;

  /// The moves (SAN) played before the practice begins, to practise one
  /// opening, and its name.
  final List<String> start;
  final String? title;

  /// The lines that were chosen to learn, and not those of the games.
  final bool chosen;

  @override
  ConsumerState<OpeningLineScreen> createState() => _OpeningLineScreenState();
}

class _OpeningLineScreenState extends ConsumerState<OpeningLineScreen> {
  OpeningLineTrainer? _t;
  Object? _error;
  late final CoachService _coach = ref.read(coachProvider);
  final _watch = Stopwatch();

  bool get _sound => ref.read(settingsProvider).sound;

  @override
  void initState() {
    super.initState();
    unawaited(_start());
  }

  @override
  void dispose() {
    _t?.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    setState(() => _error = null);
    try {
      final lines = widget.chosen ? lineBook(widget.side, await ref.read(chosenOpeningsProvider.future)) : null;
      final rep = lines != null
          ? Repertoire(widget.side, const [])
          : await ref.read(repertoireProvider(widget.side).future);
      if (!mounted) return;
      final books = ref.read(bookRepositoryProvider);
      final t = OpeningLineTrainer(
        repertoire: rep,
        lines: lines,
        start: widget.start,
        book: (p) => books.movesFrom(epdOf(p)),
        onJudged: _judged,
      )..addListener(_changed);
      _t?.dispose();
      setState(() => _t = t);
      _watch
        ..reset()
        ..start();
      await t.begin();
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  /// A position with a card for one of your costly moves: the answer
  /// counts as that card's review.
  Future<void> _judged(Position at, bool right) async {
    final ms = _watch.elapsedMilliseconds;
    _watch
      ..reset()
      ..start();
    try {
      final t = _t;
      if (widget.chosen && !right && t != null && t.before != null) {
        await _coach.lineMissed(widget.side, fen: t.before!.fen, previous: t.lastMove!.uci, moves: t.lines!.at(at));
      }
      final d = await _coach.openingDrill(widget.side, at.fen, line: widget.chosen);
      if (d != null) {
        await _coach.record(d, success: right, ms: ms, hints: 0);
        if (mounted) refreshCoach(ref);
      }
    } catch (_) {
      // The practice goes on without the card.
    }
    if (!right) {
      Haptics.error();
      if (_sound) Sounds.instance.wrong();
    }
  }

  Future<void> _onMove(NormalMove move) async {
    final t = _t;
    if (t == null) return;
    final before = t.sans.length;
    await t.play(move);
    if (_sound && t.sans.length > before) Sounds.instance.move();
  }

  @override
  Widget build(BuildContext context) {
    final t = _t;
    return Scaffold(
      appBar: AppBar(
        leading: HIconButton(HIcons.close, tooltip: 'Close', onPressed: () => Navigator.maybePop(context)),
        title: Text(
          widget.title ?? 'Your lines as ${widget.side == Side.white ? 'White' : 'Black'}',
          style: HType.headline,
        ),
      ),
      body: SafeArea(
        child: _error != null
            ? DrillProblem(message: coachErrorText(_error!), onRetry: _start)
            : t == null
            ? const Center(child: CircularProgressIndicator())
            : _body(t),
      ),
    );
  }

  Widget _body(OpeningLineTrainer t) {
    final settings = ref.watch(settingsProvider);
    final shown = t.shown;
    final margin = HSpace.margin(context);
    final color = switch (t.tone) {
      LineTone.good => HColors.win,
      LineTone.bad => HColors.danger,
      LineTone.neutral => HColors.text,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: ListView(
            padding: EdgeInsets.fromLTRB(margin, HSpace.x2, margin, HSpace.x4),
            children: [
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 560),
                  child: ChessBoard(
                    position: t.position,
                    orientation: widget.side,
                    theme: settings.boardTheme,
                    pieceSet: settings.pieceSet,
                    coordinates: settings.coordinates,
                    lastMove: t.lastMove,
                    arrows: [if (shown != null) BoardArrow(shown.from, shown.to)],
                    onMove: t.yourTurn ? _onMove : null,
                    semanticLabel: 'Opening board, you play ${widget.side == Side.white ? 'White' : 'Black'}',
                  ),
                ),
              ),
              const SizedBox(height: HSpace.x4),
              Text(t.sans.isEmpty ? 'Start position' : formatLine(t.sans), style: HType.caption),
              const SizedBox(height: HSpace.x2),
              Semantics(
                liveRegion: true,
                child: Text(t.message, style: HType.headline.copyWith(color: color)),
              ),
              const SizedBox(height: HSpace.x2),
              Text('${t.right} of ${t.asked} right first time', style: HType.caption),
            ],
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(margin, 0, margin, HSpace.x3),
          child: t.status == LineStatus.done
              ? Row(
                  children: [
                    Expanded(
                      child: HButton('Again', kind: HButtonKind.ghost, icon: HIcons.retry, onPressed: _start),
                    ),
                    const SizedBox(width: HSpace.x3),
                    Expanded(child: HButton('Done', onPressed: () => Navigator.maybePop(context))),
                  ],
                )
              : HButton('End', kind: HButtonKind.ghost, expand: true, onPressed: () => Navigator.maybePop(context)),
        ),
      ],
    );
  }
}
