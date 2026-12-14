import 'dart:async';

import 'package:dartchess/dartchess.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../audio/sounds.dart';
import '../../coach/coach_providers.dart';
import '../../coach/coach_service.dart';
import '../../coach/endgame_controller.dart';
import '../../design/design.dart';
import '../../engine/engine_leases.dart';
import '../../play/position_judge.dart';
import '../../session/review_session.dart';
import '../../settings/settings_controller.dart';
import '../widgets/board/chess_board.dart';
import 'drill_widgets.dart';

/// The endgame drills by group, with your best stars on each.
class EndgamesScreen extends ConsumerWidget {
  const EndgamesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final list = ref.watch(endgamesProvider);
    final margin = HSpace.margin(context);
    return Scaffold(
      appBar: AppBar(
        leading: HIconButton(HIcons.back, tooltip: 'Back', onPressed: () => Navigator.maybePop(context)),
        title: Text('Endgames', style: HType.headline),
      ),
      body: list.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => DrillProblem(message: coachErrorText(e), onRetry: () => ref.invalidate(endgamesProvider)),
        data: (all) {
          final groups = <String, List<EndgameView>>{};
          for (final e in all) {
            groups.putIfAbsent(e.group, () => []).add(e);
          }
          return Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: ListView(padding: EdgeInsets.fromLTRB(margin, HSpace.x2, margin, HSpace.x12), children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Text(
                    'The defence is perfect: exact tables for king and queen, rook or pawn against king, '
                    'and Stockfish for the rest. Every move is checked, so a slip is caught where it happens.',
                    style: HType.caption,
                  ),
                ),
                const SizedBox(height: HSpace.x4),
                for (final MapEntry(key: group, value: items) in groups.entries) ...[
                  HGroup(label: group, children: [
                    for (final e in items)
                      HRow(
                        leading: _GoalIcon(e),
                        title: e.title,
                        subtitle: [
                          if (e.due) 'Due again',
                          e.attempts == 0 ? e.about : '${e.attempts} ${e.attempts == 1 ? 'try' : 'tries'}',
                        ].join('  ·  '),
                        trailing: Stars(e.stars),
                        onTap: () => openEndgame(context, ref, e),
                      ),
                  ]),
                  const SizedBox(height: HSpace.x6),
                ],
              ]),
            ),
          );
        },
      ),
    );
  }
}

class _GoalIcon extends StatelessWidget {
  const _GoalIcon(this.e);
  final EndgameView e;

  @override
  Widget build(BuildContext context) => Container(
    width: 40,
    height: 40,
    decoration: BoxDecoration(
      color: HColors.overlay,
      borderRadius: BorderRadius.circular(HRadius.button),
      border: e.due ? Border.all(color: HColors.text, width: 1.5) : null,
    ),
    child: Icon(e.goal == EndgameGoal.win ? HIcons.crown : HIcons.flag, size: 20, color: HColors.text),
  );
}

/// Opens one endgame drill, then refreshes the stars and skills.
Future<void> openEndgame(BuildContext context, WidgetRef ref, EndgameView def) async {
  await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => EndgameDrillScreen(def: def)));
  refreshCoach(ref);
}

/// Plays one endgame drill against perfect defence and records the result
/// with the coach (stars, the spaced schedule and the skill).
class EndgameDrillScreen extends ConsumerStatefulWidget {
  const EndgameDrillScreen({super.key, required this.def});
  final EndgameView def;

  @override
  ConsumerState<EndgameDrillScreen> createState() => _EndgameDrillScreenState();
}

class _EndgameDrillScreenState extends ConsumerState<EndgameDrillScreen> {
  static const _lease = 'endgame';

  EndgameController? _c;
  Drill? _drill;
  DrillFeedback? _feedback;
  Object? _error;
  bool _recorded = false;
  EndgameStatus? _lastStatus;
  final _watch = Stopwatch();

  late final CoachService _coach = ref.read(coachProvider);
  EngineLeases? _leases;
  ReviewSessionController? _review;

  bool get _engine => widget.def.judge == EndgameJudge.engine;
  bool get _sound => ref.read(settingsProvider).sound;

  @override
  void initState() {
    super.initState();
    unawaited(_start());
  }

  @override
  void dispose() {
    _c?.dispose();
    final leases = _leases, review = _review;
    if (leases != null && review != null) {
      // Providers cannot change while the tree is being torn down.
      scheduleMicrotask(() {
        leases.release(_lease);
        review.resume(_lease);
      });
    }
    super.dispose();
  }

  Future<void> _start() async {
    setState(() {
      _error = null;
      _feedback = null;
      _recorded = false;
    });
    try {
      final d = await _coach.endgameDrill(widget.def.id);
      if (!mounted) return;
      if (_engine && _leases == null) {
        // Keep the engine free for this drill: background reviews wait.
        final leases = ref.read(engineLeasesProvider.notifier);
        final review = ref.read(reviewSessionProvider.notifier);
        leases.acquire(_lease);
        review.pause(_lease);
        _leases = leases;
        _review = review;
      }
      final c = EndgameController(
        def: widget.def,
        probe: _coach.probe,
        judge: _engine ? ref.read(positionJudgeProvider)() : null,
      )..addListener(_changed);
      _c?.dispose();
      setState(() {
        _c = c;
        _drill = d;
        _lastStatus = null;
      });
      await c.begin();
      _watch
        ..reset()
        ..start();
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  void _changed() {
    final c = _c;
    if (c == null || !mounted) return;
    if (c.status != _lastStatus) {
      _lastStatus = c.status;
      switch (c.status) {
        case EndgameStatus.slipped:
          Haptics.error();
          if (_sound) Sounds.instance.wrong();
        case EndgameStatus.done when c.success:
          Haptics.step();
          if (_sound) Sounds.instance.correct();
        default:
      }
    }
    if (c.finished && !_recorded) {
      _recorded = true;
      _watch.stop();
      unawaited(_record(c));
    }
    setState(() {});
  }

  Future<void> _record(EndgameController c) async {
    final d = _drill;
    if (d == null) return;
    try {
      final fb = await _coach.record(d, success: c.success, ms: _watch.elapsedMilliseconds, hints: c.recordHints);
      if (!mounted) return;
      setState(() => _feedback = fb);
      ref.invalidate(endgamesProvider);
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  Future<void> _onMove(NormalMove move) async {
    final c = _c;
    if (c == null || !c.yourTurn) return;
    final before = c.lastMove;
    final played = c.play(move);
    if (_sound) Sounds.instance.move();
    await played;
    // The reply, if there was one.
    if (mounted && _sound && c.lastMove != before && c.position.turn == c.player && c.status == EndgameStatus.playing) {
      Sounds.instance.move();
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = _c;
    final limit = c?.limit ?? widget.def.hold;
    return Scaffold(
      appBar: AppBar(
        leading: HIconButton(HIcons.close, tooltip: 'Close', onPressed: () => Navigator.maybePop(context)),
        title: Text(widget.def.title, style: HType.headline),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(3),
          child: c == null || limit == null || c.finished
              ? const SizedBox(height: 3)
              : LinearProgressIndicator(
                  value: (c.moves / limit).clamp(0, 1).toDouble(),
                  minHeight: 3,
                  color: HColors.win,
                  backgroundColor: HColors.raised,
                ),
        ),
      ),
      body: SafeArea(child: _body()),
    );
  }

  Widget _body() {
    if (_error != null) return DrillProblem(message: coachErrorText(_error!), onRetry: _start);
    final c = _c;
    if (c == null) return const Center(child: CircularProgressIndicator());
    final settings = ref.watch(settingsProvider);
    final hint = c.hint;
    final board = ChessBoard(
      position: c.position,
      orientation: c.player,
      theme: settings.boardTheme,
      pieceSet: settings.pieceSet,
      coordinates: settings.coordinates,
      lastMove: c.lastMove,
      marks: [if (hint != null) hint.from],
      arrows: [if (hint != null && c.hintLevel >= 2) BoardArrow(hint.from, hint.to)],
      onMove: c.yourTurn ? _onMove : null,
      semanticLabel: 'Endgame board, you play ${c.player == Side.white ? 'White' : 'Black'}',
    );
    final info = EndgameInfo(controller: c, feedback: _feedback);
    final actions = EndgameActions(
      controller: c,
      onRetry: _start,
      onDone: () => Navigator.maybePop(context),
    );
    return LayoutBuilder(builder: (context, box) {
      final wide = box.maxWidth > box.maxHeight * 1.1 && box.maxWidth >= 720;
      final margin = HSpace.margin(context);
      if (wide) {
        return Padding(
          padding: EdgeInsets.all(margin),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            ConstrainedBox(constraints: BoxConstraints(maxWidth: box.maxHeight - 2 * margin), child: board),
            const SizedBox(width: HSpace.x6),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Expanded(child: SingleChildScrollView(child: info)),
                actions,
              ]),
            ),
          ]),
        );
      }
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Expanded(
          child: ListView(padding: EdgeInsets.fromLTRB(margin, HSpace.x2, margin, HSpace.x4), children: [
            Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 560), child: board)),
            const SizedBox(height: HSpace.x4),
            info,
          ]),
        ),
        Padding(padding: EdgeInsets.fromLTRB(margin, 0, margin, HSpace.x3), child: actions),
      ]);
    });
  }
}

/// Beside the board: the goal and the count, the verdict on the last
/// move, the method, and the result once it is over.
class EndgameInfo extends StatelessWidget {
  const EndgameInfo({super.key, required this.controller, required this.feedback});
  final EndgameController controller;
  final DrillFeedback? feedback;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final def = c.def;
    final color = switch (c.tone) {
      EndgameTone.good => HColors.win,
      EndgameTone.bad => HColors.danger,
      EndgameTone.neutral => HColors.text,
    };
    final count = c.winGoal
        ? 'Move ${c.moves}${c.limit == null ? '' : ' of ${c.limit}'}'
        : 'Held ${c.moves} of ${def.hold} moves';
    final fb = feedback;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(
        [def.goal == EndgameGoal.win ? 'Win' : 'Hold the draw', def.skillName, count].join('  ·  '),
        style: HType.caption,
      ),
      const SizedBox(height: HSpace.x2),
      Semantics(
        liveRegion: true,
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(child: Text(c.message, style: HType.headline.copyWith(color: color))),
          if (c.busy)
            const Padding(
              padding: EdgeInsets.only(left: HSpace.x2, top: 4),
              child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
            ),
        ]),
      ),
      if (c.finished) ...[
        const SizedBox(height: HSpace.x3),
        if (c.success) ...[
          Stars(c.stars, size: 22),
          const SizedBox(height: HSpace.x2),
        ],
        Text(c.summary, style: HType.body),
        if (fb != null) ...[
          const SizedBox(height: HSpace.x3),
          FeedbackRow(feedback: fb),
        ],
      ],
      const SizedBox(height: HSpace.x4),
      Callout(icon: HIcons.lightbulb, title: 'The method', text: def.idea),
    ]);
  }
}

/// The buttons under the board, by the state of the drill.
class EndgameActions extends StatelessWidget {
  const EndgameActions({super.key, required this.controller, required this.onRetry, required this.onDone});
  final EndgameController controller;
  final VoidCallback onRetry, onDone;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    switch (c.status) {
      case EndgameStatus.done || EndgameStatus.ended:
        return Row(children: [
          Expanded(child: HButton('Try again', kind: HButtonKind.ghost, icon: HIcons.retry, onPressed: onRetry)),
          const SizedBox(width: HSpace.x3),
          Expanded(child: HButton('Done', onPressed: onDone)),
        ]);
      case EndgameStatus.slipped:
        return Row(children: [
          Expanded(child: HButton('End here', kind: HButtonKind.ghost, onPressed: c.busy ? null : c.giveUp)),
          const SizedBox(width: HSpace.x3),
          Expanded(child: HButton('Take it back', icon: HIcons.undo, onPressed: c.canTakeBack ? c.takeBack : null)),
        ]);
      case EndgameStatus.unavailable:
        return HButton('Done', kind: HButtonKind.ghost, expand: true, onPressed: onDone);
      case EndgameStatus.loading || EndgameStatus.playing:
        final hintLabel = switch (c.hintLevel) {
          0 => 'Show the piece',
          1 => 'Show the move',
          _ => 'No more hints',
        };
        return Row(children: [
          Expanded(
            child: HButton(hintLabel, kind: HButtonKind.ghost, icon: HIcons.lightbulb, onPressed: c.canHint ? c.showHint : null),
          ),
          const SizedBox(width: HSpace.x3),
          Expanded(
            child: HButton('Take back', kind: HButtonKind.ghost, icon: HIcons.undo, onPressed: c.canTakeBack ? c.takeBack : null),
          ),
        ]);
    }
  }
}
