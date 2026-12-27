import 'dart:async';

import 'package:dartchess/dartchess.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../audio/sounds.dart';
import '../../coach/board_drill.dart';
import '../../coach/coach_providers.dart';
import '../../coach/coach_service.dart';
import '../../design/design.dart';
import '../../engine/engine_leases.dart';
import '../../session/review_session.dart';
import '../../settings/settings_controller.dart';
import '../widgets/board/chess_board.dart';
import 'drill_widgets.dart';

/// Plays a drill on a board of its own, and records the result with the
/// coach (the spaced schedule and the skill).
class BoardDrillScreen<C extends BoardDrill> extends ConsumerStatefulWidget {
  const BoardDrillScreen({
    super.key,
    required this.title,
    required this.board,
    required this.engine,
    required this.open,
    required this.onRecorded,
    required this.info,
  });

  final String title;

  /// What the board is called: "Endgame board".
  final String board;

  /// It needs Stockfish: background reviews wait.
  final bool engine;

  /// Starts an attempt.
  final Future<(Drill, C)> Function() open;
  final VoidCallback onRecorded;

  /// What stands beside the board (see [BoardDrillInfo]).
  final Widget Function(C controller, DrillFeedback? feedback) info;

  @override
  ConsumerState<BoardDrillScreen<C>> createState() => _BoardDrillScreenState<C>();
}

class _BoardDrillScreenState<C extends BoardDrill> extends ConsumerState<BoardDrillScreen<C>> {
  static const _lease = 'board drill';

  C? _c;
  Drill? _drill;
  DrillFeedback? _feedback;
  Object? _error;
  bool _recorded = false;
  BoardDrillStatus? _lastStatus;

  EngineLeases? _leases;
  ReviewSessionController? _review;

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
      final (d, c) = await widget.open();
      if (!mounted) return c.dispose();
      if (widget.engine && _leases == null) {
        // Keep the engine free for this drill: background reviews wait.
        final leases = ref.read(engineLeasesProvider.notifier);
        final review = ref.read(reviewSessionProvider.notifier);
        leases.acquire(_lease);
        review.pause(_lease);
        _leases = leases;
        _review = review;
      }
      c.addListener(_changed);
      _c?.dispose();
      setState(() {
        _c = c;
        _drill = d;
        _lastStatus = null;
      });
      await c.begin();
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
        case BoardDrillStatus.slipped:
          Haptics.error();
          if (_sound) Sounds.instance.wrong();
        case BoardDrillStatus.done when c.success:
          Haptics.step();
          if (_sound) Sounds.instance.correct();
        default:
      }
    }
    if (c.finished && !_recorded) {
      _recorded = true;
      unawaited(_record(c));
    }
    setState(() {});
  }

  Future<void> _record(C c) async {
    final d = _drill;
    if (d == null) return;
    try {
      final fb = await ref.read(coachProvider).record(d, success: c.success, ms: c.ms, hints: c.recordHints);
      if (!mounted) return;
      setState(() => _feedback = fb);
      widget.onRecorded();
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
    if (mounted &&
        _sound &&
        c.lastMove != before &&
        c.position.turn == c.player &&
        c.status == BoardDrillStatus.playing) {
      Sounds.instance.move();
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = _c;
    final length = c?.length;
    return Scaffold(
      appBar: AppBar(
        leading: HIconButton(HIcons.close, tooltip: 'Close', onPressed: () => Navigator.maybePop(context)),
        title: Text(widget.title, style: HType.headline),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(3),
          child: c == null || length == null || c.finished
              ? const SizedBox(height: 3)
              : LinearProgressIndicator(
                  value: (c.moves / length).clamp(0, 1).toDouble(),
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
      semanticLabel: '${widget.board}, you play ${c.player == Side.white ? 'White' : 'Black'}',
    );
    final info = widget.info(c, _feedback);
    final actions = BoardDrillActions(controller: c, onRetry: _start, onDone: () => Navigator.maybePop(context));
    return LayoutBuilder(
      builder: (context, box) {
        final wide = box.maxWidth > box.maxHeight * 1.1 && box.maxWidth >= 720;
        final margin = HSpace.margin(context);
        if (wide) {
          return Padding(
            padding: EdgeInsets.all(margin),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: box.maxHeight - 2 * margin),
                  child: board,
                ),
                const SizedBox(width: HSpace.x6),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(child: SingleChildScrollView(child: info)),
                      actions,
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
            Expanded(
              child: ListView(
                padding: EdgeInsets.fromLTRB(margin, HSpace.x2, margin, HSpace.x4),
                children: [
                  Center(
                    child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 560), child: board),
                  ),
                  const SizedBox(height: HSpace.x4),
                  info,
                ],
              ),
            ),
            Padding(padding: EdgeInsets.fromLTRB(margin, 0, margin, HSpace.x3), child: actions),
          ],
        );
      },
    );
  }
}

/// Beside the board: the goal and the count, the verdict on the last move,
/// the result once it is over, and what helps.
class BoardDrillInfo extends StatelessWidget {
  const BoardDrillInfo({
    super.key,
    required this.controller,
    required this.feedback,
    required this.caption,
    required this.callout,
    this.stars,
  });

  final BoardDrill controller;
  final DrillFeedback? feedback;
  final String caption;
  final Widget callout;

  /// Earned with it, if it gives any.
  final int? stars;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final color = switch (c.tone) {
      DrillTone.good => HColors.win,
      DrillTone.bad => HColors.danger,
      DrillTone.neutral => HColors.text,
    };
    final fb = feedback, earned = stars;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(caption, style: HType.caption),
        const SizedBox(height: HSpace.x2),
        Semantics(
          liveRegion: true,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(c.message, style: HType.headline.copyWith(color: color)),
              ),
              if (c.busy || c.status == BoardDrillStatus.loading)
                const Padding(
                  padding: EdgeInsets.only(left: HSpace.x2, top: 4),
                  child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                ),
            ],
          ),
        ),
        if (c.finished) ...[
          const SizedBox(height: HSpace.x3),
          if (earned != null) ...[Stars(earned, size: 22), const SizedBox(height: HSpace.x2)],
          Text(c.summary, style: HType.body),
          if (fb != null) ...[const SizedBox(height: HSpace.x3), FeedbackRow(feedback: fb)],
        ],
        const SizedBox(height: HSpace.x4),
        callout,
      ],
    );
  }
}

/// The buttons under the board, by the state of the drill.
class BoardDrillActions extends StatelessWidget {
  const BoardDrillActions({super.key, required this.controller, required this.onRetry, required this.onDone});
  final BoardDrill controller;
  final VoidCallback onRetry, onDone;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    switch (c.status) {
      case BoardDrillStatus.done || BoardDrillStatus.ended:
        return HPair(
          HButton('Try again', kind: HButtonKind.ghost, icon: HIcons.retry, onPressed: onRetry),
          HButton('Done', onPressed: onDone),
        );
      case BoardDrillStatus.slipped:
        return HPair(
          HButton('End here', kind: HButtonKind.ghost, onPressed: c.busy ? null : c.giveUp),
          HButton('Take it back', icon: HIcons.undo, onPressed: c.canTakeBack ? c.takeBack : null),
        );
      case BoardDrillStatus.unavailable:
        return HButton('Done', kind: HButtonKind.ghost, expand: true, onPressed: onDone);
      case BoardDrillStatus.loading || BoardDrillStatus.playing:
        final hintLabel = switch (c.hintLevel) {
          0 => 'Show the piece',
          1 => 'Show the move',
          _ => 'No more hints',
        };
        return HPair(
          HButton(hintLabel, kind: HButtonKind.ghost, icon: HIcons.lightbulb, onPressed: c.canHint ? c.showHint : null),
          HButton(
            'Take back',
            kind: HButtonKind.ghost,
            icon: HIcons.undo,
            onPressed: c.canTakeBack ? c.takeBack : null,
          ),
        );
    }
  }
}
