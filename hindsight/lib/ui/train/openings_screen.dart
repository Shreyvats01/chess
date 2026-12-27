import 'dart:async';

import 'package:dartchess/dartchess.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:review_core/review_core.dart' show epdOf;

import '../../audio/sounds.dart';
import '../../coach/coach_providers.dart';
import '../../coach/chosen_lines.dart';
import '../../coach/coach_service.dart';
import '../../coach/opening_trainer.dart';
import '../../coach/repertoire.dart';
import '../../design/design.dart';
import '../../providers.dart';
import '../../settings/settings_controller.dart';
import '../widgets/board/chess_board.dart';
import 'chosen_openings.dart';
import 'drill_screen.dart';
import 'drill_widgets.dart';

/// Your openings, from your own games: where you lose points, and line
/// practice against the moves your opponents actually play.
class OpeningsScreen extends ConsumerStatefulWidget {
  const OpeningsScreen({super.key});

  @override
  ConsumerState<OpeningsScreen> createState() => _OpeningsScreenState();
}

class _OpeningsScreenState extends ConsumerState<OpeningsScreen> {
  Side _side = Side.white;
  (int, int)? _backfill;

  @override
  Widget build(BuildContext context) {
    final rep = ref.watch(repertoireProvider(_side));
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
                        onSelected: (_) => setState(() => _side = s),
                      ),
                    ),
                    if (s == Side.white) const SizedBox(width: HSpace.x2),
                  ],
                ],
              ),
              const SizedBox(height: HSpace.x4),
              ChosenOpeningsCard(side: _side),
              const SizedBox(height: HSpace.x6),
              ...rep.when(
                loading: () => [const Center(child: CircularProgressIndicator())],
                error: (e, _) => [Text(coachErrorText(e), style: HType.callout)],
                data: _content,
              ),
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
      HGroup(
        label: 'Where you lose points',
        footer: leaks.isEmpty
            ? 'None so far: in your games, your moves here cost less than 5% of your expected score.'
            : 'Moves of yours that cost at least 5% of your expected score on average. Tap one to practise it.',
        children: [
          for (final l in leaks.take(12))
            HRow(
              title: l.text,
              subtitle: [
                'About ${(l.move.avgLoss * 100).round()}% a game',
                '${l.move.games} ${l.move.games == 1 ? 'game' : 'games'}',
                if (l.bestSan != null) 'better ${l.bestSan}',
              ].join('  ·  '),
              onTap: () => _drill(l),
            ),
        ],
      ),
    ];
  }

  Future<void> _drill(RepertoireLeak l) async {
    try {
      final d = await ref.read(coachProvider).openingDrill(_side, l.position.fen);
      if (!mounted) return;
      if (d == null) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No card for this move yet.')));
        return;
      }
      await openDrills(context, ref, ListDrills([d], 'Your openings'));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(coachErrorText(e))));
    }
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

/// Line practice: you play your side from the start; the opponent answers
/// with what your opponents actually played.
class OpeningLineScreen extends ConsumerStatefulWidget {
  const OpeningLineScreen({super.key, required this.side, this.chosen = false});
  final Side side;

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
        title: Text('Your lines as ${widget.side == Side.white ? 'White' : 'Black'}', style: HType.headline),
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
