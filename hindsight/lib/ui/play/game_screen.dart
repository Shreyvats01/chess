import 'dart:async';

import 'package:dartchess/dartchess.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:review_core/review_core.dart';

import '../../audio/sounds.dart';
import '../../design/design.dart';
import '../../play/game_record.dart';
import '../../play/play_controller.dart';
import '../../providers.dart';
import '../../settings/settings_controller.dart';
import '../import/import_flow.dart';
import '../widgets/board/chess_board.dart';
import 'clock_view.dart';

/// A game against the bot: the board, both clocks, the moves, and what you
/// can do (take back, offer a draw, resign). When it ends, the result and
/// the way to its review.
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
    if (s == null) {
      return Scaffold(appBar: AppBar(), body: const Center(child: CircularProgressIndicator()));
    }
    final settings = ref.watch(settingsProvider);
    final orientation = _flipped ? s.you.opposite : s.you;
    final board = ChessBoard(
      position: s.position,
      orientation: orientation,
      theme: settings.boardTheme,
      pieceSet: settings.pieceSet,
      coordinates: settings.coordinates,
      lastMove: s.lastMove,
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
      if (s.error != null) ...[
        const SizedBox(height: HSpace.x3),
        _Banner(
          icon: HIcons.warning,
          text: s.error!,
          action: HButton('Try again', kind: HButtonKind.ghost, compact: true, onPressed: _play.retry),
        ),
      ],
      const SizedBox(height: HSpace.x3),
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
