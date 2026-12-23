import 'dart:async';

import 'package:dartchess/dartchess.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:review_core/review_core.dart';

import '../../audio/sounds.dart';
import '../../coach/coach_service.dart' show Lookalike;
import '../../design/design.dart';
import '../../play/game_coach.dart';
import '../../play/game_record.dart';
import '../../play/play_controller.dart';
import '../../providers.dart';
import '../../settings/settings_controller.dart';
import '../import/import_flow.dart';
import '../train/drill_widgets.dart';
import '../widgets/board/chess_board.dart';
import '../widgets/board/mini_board.dart';
import 'clock_view.dart';

/// A game against the bot: the board, both clocks, the moves, and what you
/// can do (take back, offer a draw, resign), with the coach's help: the
/// blunder check, hints and a word on each move. When it ends, the result
/// and the way to its review.
class GameScreen extends ConsumerStatefulWidget {
  const GameScreen({super.key});

  @override
  ConsumerState<GameScreen> createState() => _GameScreenState();
}

class _GameScreenState extends ConsumerState<GameScreen> {
  late final AppLifecycleListener _lifecycle;
  late final PlayController _play = ref.read(playControllerProvider.notifier);
  bool _flipped = false;
  final _moves = ScrollController();

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onHide: _play.pauseClock, onShow: _play.resumeClock);
    _play.resumeClock();
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    // The game waits, clock stopped, until you come back to it.
    _play.pauseClock();
    _moves.dispose();
    super.dispose();
  }

  void _onMove(NormalMove move) {
    final s = ref.read(playControllerProvider);
    if (s == null || !s.yourTurn) return;
    final capture = s.position.board.pieceAt(move.to) != null;
    if (ref.read(settingsProvider).sound) capture ? Sounds.instance.capture() : Sounds.instance.move();
    unawaited(_play.move(move));
  }

  Future<bool> _confirm(String title, String body, String action) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: HColors.raised,
        title: Text(title, style: HType.headline),
        content: Text(body, style: HType.body),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: Text(action)),
        ],
      ),
    );
    return ok ?? false;
  }

  Future<void> _resign() async {
    if (await _confirm('Resign?', 'The game counts as a loss, and goes to your review.', 'Resign')) _play.resign();
  }

  void _offerDraw() {
    final accepted = _play.offerDraw();
    if (!accepted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('The bot declined the draw. Play on.')));
    }
  }

  Future<void> _review(PlayState s) async {
    final id = s.reviewId;
    if (id == null) return;
    final saved = await ref.read(reviewStoreProvider).load(id);
    if (saved == null || !mounted) return;
    await startReview(context, ref, importPgn(saved.pgn), side: s.you);
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(playControllerProvider);
    ref.listen(playControllerProvider.select((s) => s?.moves.length), (prev, next) {
      final st = ref.read(playControllerProvider);
      if (st != null && next != null && prev != null && next > prev && st.position.turn == st.you) {
        final last = st.moves.last;
        if (ref.read(settingsProvider).sound) last.san.contains('x') ? Sounds.instance.capture() : Sounds.instance.move();
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_moves.hasClients) _moves.jumpTo(_moves.position.maxScrollExtent);
      });
    });
    ref.listen(playControllerProvider.select((s) => s?.outcome), (prev, next) {
      if (prev == null && next != null) Haptics.brilliant();
    });
    ref.listen(playControllerProvider.select((s) => s?.pending?.verdict), (prev, next) {
      if (prev == null && next != null) Haptics.error();
    });
    if (s == null) {
      return Scaffold(appBar: AppBar(), body: const Center(child: CircularProgressIndicator()));
    }
    final settings = ref.watch(settingsProvider);
    final orientation = _flipped ? s.you.opposite : s.you;
    final threat = s.pending?.verdict?.threat;
    final threatMove = threat == null ? null : Move.parse(threat);
    final hint = s.hint;
    final board = ChessBoard(
      position: s.board,
      orientation: orientation,
      theme: settings.boardTheme,
      pieceSet: settings.pieceSet,
      coordinates: settings.coordinates,
      lastMove: s.lastMove,
      marks: [if (hint != null && s.hintLevel >= 2) hint.move.from],
      arrows: [
        if (threatMove is NormalMove) BoardArrow(threatMove.from, threatMove.to, color: HColors.danger),
        if (hint != null && s.hintLevel >= 3) BoardArrow(hint.move.from, hint.move.to),
      ],
      onMove: s.yourTurn ? _onMove : null,
      onLongPress: () => setState(() => _flipped = !_flipped),
      semanticLabel: 'Game board, you play ${s.you == Side.white ? 'White' : 'Black'}',
    );
    final top = _PlayerBar(
      name: s.botName,
      rating: s.setup.botRating,
      side: orientation.opposite,
      state: s,
      thinking: s.botThinking && s.position.turn != s.you,
    );
    final bottom = _PlayerBar(name: 'You', side: orientation, state: s, thinking: false);
    final panel = Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
      _MoveStrip(moves: s.moves, controller: _moves),
      if (s.pending?.verdict case final verdict?) ...[
        const SizedBox(height: HSpace.x3),
        _Warning(verdict: verdict, habit: s.pending?.habit, onKeep: () => unawaited(_play.keepMove()), onTakeBack: _play.retractMove),
      ] else if (s.checking) ...[
        const SizedBox(height: HSpace.x3),
        Text('Checking your move…', style: HType.caption),
      ],
      if (s.comment case final line? when s.pending == null) ...[
        const SizedBox(height: HSpace.x3),
        _CoachComment(line: line),
      ],
      if (s.recall case final past? when s.yourTurn) ...[
        const SizedBox(height: HSpace.x3),
        SeenBefore(past: past),
      ],
      if (hint != null && s.hintLevel >= 1 && s.yourTurn) ...[
        const SizedBox(height: HSpace.x3),
        Callout(icon: HIcons.lightbulb, title: 'Hint', text: hint.idea),
      ],
      if (s.notice != null) ...[
        const SizedBox(height: HSpace.x3),
        Text(s.notice!, style: HType.caption),
      ],
      if (s.error != null) ...[
        const SizedBox(height: HSpace.x3),
        _Banner(
          icon: HIcons.warning,
          text: s.error!,
          action: HButton('Try again', kind: HButtonKind.ghost, compact: true, onPressed: _play.retry),
        ),
      ],
      const SizedBox(height: HSpace.x3),
      if (!s.over && s.setup.guidance.givesHints && s.yourTurn) ...[
        HButton(
          switch (s.hintLevel) {
            0 => 'Get a hint',
            1 => 'Show the piece',
            2 => 'Show the move',
            _ => 'No more hints',
          },
          kind: HButtonKind.ghost,
          icon: HIcons.lightbulb,
          loading: s.hintLoading,
          onPressed: s.canHint ? () => unawaited(_play.hint()) : null,
        ),
        const SizedBox(height: HSpace.x2),
      ],
      if (s.over) _Result(state: s, onReview: () => _review(s), onDone: () => Navigator.maybePop(context)) else _Actions(
        state: s,
        onTakeBack: () => unawaited(_play.takeBack()),
        onDraw: _offerDraw,
        onResign: _resign,
      ),
    ]);
    return Scaffold(
      appBar: AppBar(
        leading: HIconButton(HIcons.close, tooltip: 'Leave', onPressed: () => Navigator.maybePop(context)),
        title: Text('${s.setup.control.kind} · ${s.setup.control.label}', style: HType.headline),
        actions: [
          HIconButton(HIcons.flip, tooltip: 'Flip the board', onPressed: () => setState(() => _flipped = !_flipped)),
          SizedBox(width: HSpace.margin(context) - 12),
        ],
      ),
      body: SafeArea(
        child: LayoutBuilder(builder: (context, c) {
          final margin = HSpace.margin(context);
          final wide = c.maxWidth > c.maxHeight * 1.1 && c.maxWidth >= 720;
          if (wide) {
            return Padding(
              padding: EdgeInsets.all(margin),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                ConstrainedBox(constraints: BoxConstraints(maxWidth: c.maxHeight - 2 * margin), child: board),
                const SizedBox(width: HSpace.x6),
                Expanded(
                  child: SingleChildScrollView(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      top,
                      const SizedBox(height: HSpace.x3),
                      bottom,
                      const SizedBox(height: HSpace.x4),
                      panel,
                    ]),
                  ),
                ),
              ]),
            );
          }
          return ListView(padding: EdgeInsets.fromLTRB(margin, HSpace.x2, margin, HSpace.x4), children: [
            top,
            const SizedBox(height: HSpace.x2),
            Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 560), child: board)),
            const SizedBox(height: HSpace.x2),
            bottom,
            const SizedBox(height: HSpace.x3),
            panel,
          ]);
        }),
      ),
    );
  }
}

/// A reminder of a past mistake that the position looks like. It shows the
/// old position but not the move: remembering that is the exercise.
class SeenBefore extends ConsumerWidget {
  const SeenBefore({super.key, required this.past});
  final Lookalike past;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    final when = relativeDate(DateTime.fromMillisecondsSinceEpoch(past.atMs.toInt()));
    final turn = past.fen.split(' ').elementAtOrNull(1) == 'b' ? Side.black : Side.white;
    final game = past.opponent == null ? 'one of your games' : 'your game against ${past.opponent}';
    return HSurface(
      padding: const EdgeInsets.all(HSpace.x3),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        MiniBoard.fen(past.fen, orientation: turn, theme: settings.boardTheme, pieceSet: settings.pieceSet, size: 88),
        const SizedBox(width: HSpace.x3),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Seen this before?', style: HType.caption),
            const SizedBox(height: 2),
            Text('This looks like $game ($when). You missed a chance there. What was it?', style: HType.body),
          ]),
        ),
      ]),
    );
  }
}

class _PlayerBar extends StatelessWidget {
  const _PlayerBar({required this.name, this.rating, required this.side, required this.state, required this.thinking});

  final String name;
  final int? rating;
  final Side side;
  final PlayState state;
  final bool thinking;

  @override
  Widget build(BuildContext context) {
    final clock = state.clock;
    return Row(children: [
      SideSwatch(side),
      const SizedBox(width: HSpace.x2),
      Expanded(
        child: Row(children: [
          Flexible(child: Text(name, style: HType.headline, overflow: TextOverflow.ellipsis)),
          if (rating != null) ...[
            const SizedBox(width: HSpace.x2),
            Text('$rating', style: HType.callout.copyWith(color: HColors.textSecondary)),
          ],
          if (thinking) ...[
            const SizedBox(width: HSpace.x3),
            const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
          ],
        ]),
      ),
      if (clock != null) ClockView(clock: clock, side: side),
    ]);
  }
}

/// The moves so far, in one scrolling line.
class _MoveStrip extends StatelessWidget {
  const _MoveStrip({required this.moves, required this.controller});

  final List<PlayedMove> moves;
  final ScrollController controller;

  @override
  Widget build(BuildContext context) {
    if (moves.isEmpty) {
      return Text('Your move. Long-press the board to flip it.', style: HType.caption);
    }
    final items = <Widget>[];
    for (var i = 0; i < moves.length; i++) {
      final m = moves[i];
      final before = i == 0 ? null : moves[i - 1].after;
      final white = m.after.turn == Side.black;
      if (white || i == 0) {
        final n = white ? m.after.fullmoves : (before?.fullmoves ?? m.after.fullmoves - 1);
        items.add(Padding(
          padding: const EdgeInsets.only(left: HSpace.x2, right: HSpace.x1),
          child: Text(white ? '$n.' : '$n...', style: HType.caption),
        ));
      }
      final last = i == moves.length - 1;
      items.add(Padding(
        padding: const EdgeInsets.symmetric(horizontal: 3),
        child: Text(m.san, style: HType.callout.copyWith(color: last ? HColors.text : HColors.textSecondary)),
      ));
    }
    return SizedBox(
      height: 28,
      child: ListView(controller: controller, scrollDirection: Axis.horizontal, children: [
        for (final w in items) Center(child: w),
      ]),
    );
  }
}

class _Actions extends StatelessWidget {
  const _Actions({required this.state, required this.onTakeBack, required this.onDraw, required this.onResign});

  final PlayState state;
  final VoidCallback onTakeBack, onDraw, onResign;

  @override
  Widget build(BuildContext context) {
    final s = state;
    return Row(children: [
      if (s.setup.guidance.takebacks) ...[
        Expanded(
          child: HButton('Take back', kind: HButtonKind.ghost, onPressed: s.canTakeBack ? onTakeBack : null),
        ),
        const SizedBox(width: HSpace.x2),
      ],
      Expanded(child: HButton('Draw', kind: HButtonKind.ghost, onPressed: s.canOfferDraw ? onDraw : null)),
      const SizedBox(width: HSpace.x2),
      Expanded(child: HButton('Resign', kind: HButtonKind.ghost, onPressed: s.over ? null : onResign)),
    ]);
  }
}

class _Result extends StatelessWidget {
  const _Result({required this.state, required this.onReview, required this.onDone});

  final PlayState state;
  final VoidCallback onReview, onDone;

  @override
  Widget build(BuildContext context) {
    final o = state.outcome!;
    final score = o.scoreFor(state.you);
    final color = score == 1 ? HColors.win : (score == 0 ? HColors.loss : HColors.draw);
    return HSurface(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Icon(score == 1 ? HIcons.trophy : (score == 0 ? HIcons.flag : HIcons.checkCircle), color: color),
          const SizedBox(width: HSpace.x3),
          Expanded(child: Text(o.describe(state.you), style: HType.title2)),
        ]),
        const SizedBox(height: HSpace.x2),
        Text(
          state.reviewId == null
              ? 'Saving the game…'
              : 'Saved to your reviews. Your coach is going through it now and will turn your mistakes into training.',
          style: HType.body.copyWith(color: HColors.textSecondary),
        ),
        if (_help(state) case final help?) ...[
          const SizedBox(height: HSpace.x2),
          Text(help, style: HType.body.copyWith(color: HColors.textSecondary)),
        ],
        const SizedBox(height: HSpace.x4),
        Row(children: [
          Expanded(child: HButton('Done', kind: HButtonKind.ghost, onPressed: onDone)),
          const SizedBox(width: HSpace.x3),
          Expanded(child: HButton('Review', icon: HIcons.review, onPressed: state.reviewId == null ? null : onReview)),
        ]),
      ]),
    );
  }
}

/// What the coach's help amounted to, for the result card.
String? _help(PlayState s) {
  String times(int n, String one) => n == 1 ? 'one $one' : '$n ${one}s';
  final parts = [
    if (s.caught > 0) 'The blunder check stopped ${times(s.caught, 'move')}; you will practise ${s.caught == 1 ? 'that position' : 'those positions'}.',
    if (s.hintsUsed > 0) 'You used ${times(s.hintsUsed, 'hint')}.',
  ];
  return parts.isEmpty ? null : parts.join(' ');
}

/// The blunder check stopped your move: why, and what to do about it.
class _Warning extends StatelessWidget {
  const _Warning({required this.verdict, required this.onKeep, required this.onTakeBack, this.habit});

  final MoveVerdict verdict;

  /// The habit the move would repeat.
  final String? habit;
  final VoidCallback onKeep, onTakeBack;

  @override
  Widget build(BuildContext context) {
    final reason = verdict.reason.isEmpty ? '${verdict.san} gives away much of your position.' : verdict.reason;
    return Semantics(
      liveRegion: true,
      label: ['Blunder check.', reason, if (habit != null) 'One of your habits: $habit.'].join(' '),
      child: HSurface(
        padding: const EdgeInsets.all(HSpace.x4),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          ExcludeSemantics(
            child: Row(children: [
              const Icon(HIcons.warning, size: 20, color: HColors.danger),
              const SizedBox(width: HSpace.x3),
              Expanded(child: Text('Blunder check', style: HType.headline)),
            ]),
          ),
          const SizedBox(height: HSpace.x2),
          ExcludeSemantics(child: Text(reason, style: HType.body)),
          if (habit case final habit?) ...[
            const SizedBox(height: HSpace.x2),
            ExcludeSemantics(
              child: Row(children: [
                const Icon(HIcons.repeat, size: 16, color: HColors.textSecondary),
                const SizedBox(width: HSpace.x2),
                Expanded(child: Text('One of your habits: $habit.', style: HType.callout.copyWith(color: HColors.textSecondary))),
              ]),
            ),
          ],
          const SizedBox(height: HSpace.x4),
          Row(children: [
            Expanded(child: HButton('Play ${verdict.san}', kind: HButtonKind.ghost, onPressed: onKeep)),
            const SizedBox(width: HSpace.x3),
            Expanded(child: HButton('Take it back', onPressed: onTakeBack)),
          ]),
        ]),
      ),
    );
  }
}

/// The coach's word on your last move.
class _CoachComment extends StatelessWidget {
  const _CoachComment({required this.line});

  final CoachLine line;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      ExcludeSemantics(child: ClassBadge(line.moveClass, size: 20)),
      const SizedBox(width: HSpace.x3),
      Expanded(child: Text(line.text, style: HType.body)),
    ]),
  );
}

class _Banner extends StatelessWidget {
  const _Banner({required this.icon, required this.text, this.action});

  final IconData icon;
  final String text;
  final Widget? action;

  @override
  Widget build(BuildContext context) => HSurface(
    padding: const EdgeInsets.all(HSpace.x3),
    child: Row(children: [
      Icon(icon, size: 18, color: HColors.danger),
      const SizedBox(width: HSpace.x3),
      Expanded(child: Text(text, style: HType.body)),
      if (action != null) ...[const SizedBox(width: HSpace.x2), action!],
    ]),
  );
}
