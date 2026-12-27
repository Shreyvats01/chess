import 'dart:async';
import 'dart:math' as math;

import 'package:dartchess/dartchess.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:review_core/review_core.dart';

import '../../audio/sounds.dart';
import '../../coach/coach_service.dart' show Lookalike;
import '../../design/design.dart';
import '../../play/game_coach.dart';
import '../../play/game_record.dart';
import '../../play/play_controller.dart';
import '../../play/play_setup.dart';
import '../../providers.dart';
import '../../settings/settings_controller.dart';
import '../import/import_flow.dart';
import '../train/drill_widgets.dart';
import '../widgets/board/chess_board.dart';
import '../widgets/board/mini_board.dart';
import '../widgets/board_frame.dart';
import '../widgets/eval_widgets.dart' show HindsightMark;
import 'clock_view.dart';

/// A game against the bot. The board takes the full width of a phone, with
/// each player's name, captures and clock against it, the moves on a line
/// above and the actions in a bar below. The coach speaks between the board
/// and the bar, so that the board never moves. Focus mode leaves the board
/// and the clocks alone on the screen.
class GameScreen extends ConsumerStatefulWidget {
  const GameScreen({super.key});

  @override
  ConsumerState<GameScreen> createState() => _GameScreenState();
}

class _GameScreenState extends ConsumerState<GameScreen> {
  late final AppLifecycleListener _lifecycle;
  late final PlayController _play = ref.read(playControllerProvider.notifier);
  bool _flipped = false;
  late bool _focus = ref.read(settingsProvider).focusPlay;

  /// The move being looked back at; null while the game itself is shown.
  int? _view;
  final _moves = ScrollController();

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onHide: _play.pauseClock, onShow: _play.resumeClock);
    _play.resumeClock();
    if (_focus) _fillScreen(true);
  }

  /// In focus mode the phone's own bars go too.
  void _fillScreen(bool on) =>
      unawaited(SystemChrome.setEnabledSystemUIMode(on ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge));

  void _setFocus(bool on) {
    if (_focus == on) return;
    _fillScreen(on);
    setState(() {
      _focus = on;
      _view = null;
    });
  }

  /// Steps through the moves played; the last one is the game again.
  void _look(PlayState s, int ply) {
    Haptics.step();
    setState(() => _view = ply >= s.moves.length ? null : ply.clamp(0, s.moves.length));
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    // The game waits, clock stopped, until you come back to it.
    _play.pauseClock();
    if (_focus) _fillScreen(false);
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

  void _options(PlayState s) {
    showHSheet<void>(
      context,
      title: 'Options',
      builder: (sheet) {
        void act(VoidCallback f) {
          Navigator.pop(sheet);
          f();
        }

        return HGroup(
          children: [
            HRow(
              leading: Icon(HIcons.focus, size: 22, color: HColors.text),
              title: 'Focus mode',
              subtitle: 'The board and the clocks, nothing else',
              chevron: false,
              onTap: () => act(() => _setFocus(true)),
            ),
            HRow(
              leading: Icon(HIcons.flip, size: 22, color: HColors.text),
              title: 'Flip the board',
              chevron: false,
              onTap: () => act(() => setState(() => _flipped = !_flipped)),
            ),
            HRow(
              leading: Icon(HIcons.handshake, size: 22, color: s.canOfferDraw ? HColors.text : HColors.textTertiary),
              title: 'Offer a draw',
              subtitle: s.canOfferDraw ? null : (s.moves.length < 20 ? 'After ten moves' : 'Declined a moment ago'),
              chevron: false,
              onTap: s.canOfferDraw ? () => act(_offerDraw) : null,
            ),
            HRow(
              leading: Icon(HIcons.flag, size: 22, color: HColors.danger),
              title: 'Resign',
              destructive: true,
              chevron: false,
              onTap: s.over ? null : () => act(_resign),
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(playControllerProvider);
    ref.listen(playControllerProvider.select((s) => s?.moves.length), (prev, next) {
      final st = ref.read(playControllerProvider);
      if (st != null && next != null && prev != null && next > prev && st.position.turn == st.you) {
        final last = st.moves.last;
        if (ref.read(settingsProvider).sound) {
          last.san.contains('x') ? Sounds.instance.capture() : Sounds.instance.move();
        }
      }
      // A move was played or taken back: the game is what counts again.
      if (prev != next) _view = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_moves.hasClients) _moves.jumpTo(_moves.position.maxScrollExtent);
      });
    });
    ref.listen(playControllerProvider.select((s) => s?.outcome), (prev, next) {
      if (prev != null || next == null) return;
      Haptics.brilliant();
      _setFocus(false);
    });
    ref.listen(playControllerProvider.select((s) => s?.pending?.verdict), (prev, next) {
      if (prev == null && next != null) Haptics.error();
    });
    if (s == null) {
      return Scaffold(
        appBar: AppBar(),
        body: const Center(child: CircularProgressIndicator()),
      );
    }
    final settings = ref.watch(settingsProvider);
    final orientation = _flipped ? s.you.opposite : s.you;
    final threat = s.pending?.verdict?.threat;
    final threatMove = threat == null ? null : Move.parse(threat);
    final hint = s.hint;
    final view = _view;
    final shown = view == null ? s.board : (view == 0 ? Chess.initial : s.moves[view - 1].after);
    final board = ChessBoard(
      position: shown,
      orientation: orientation,
      theme: settings.boardTheme,
      pieceSet: settings.pieceSet,
      coordinates: settings.coordinates && !_focus,
      lastMove: view == null ? s.lastMove : (view == 0 ? null : s.moves[view - 1].move),
      marks: [if (view == null && hint != null && s.hintLevel >= 2) hint.move.from],
      arrows: [
        if (view == null && threatMove is NormalMove) BoardArrow(threatMove.from, threatMove.to, color: HColors.danger),
        if (view == null && hint != null && s.hintLevel >= 3) BoardArrow(hint.move.from, hint.move.to),
      ],
      onMove: s.yourTurn && view == null ? _onMove : null,
      onLongPress: () => setState(() => _flipped = !_flipped),
      semanticLabel: 'Game board, you play ${s.you == Side.white ? 'White' : 'Black'}',
    );
    Widget bar(Side side) => side == s.you
        ? _PlayerBar(
            name: 'You',
            icon: HIcons.user,
            side: side,
            state: s,
            board: shown.board,
            pieceSet: settings.pieceSet,
            bare: _focus,
          )
        : _PlayerBar(
            name: s.botName,
            icon: s.setup.opponent == Opponent.coach ? HIcons.robot : HIcons.horse,
            rating: s.setup.botRating,
            side: side,
            state: s,
            board: shown.board,
            pieceSet: settings.pieceSet,
            thinking: s.botThinking && s.position.turn != s.you,
            bare: _focus,
          );

    // What waits for an answer, over the coach's place and the bar.
    final Widget? dock = s.over
        ? _Result(
            key: const ValueKey('result'),
            state: s,
            onReview: () => _review(s),
            onDone: () => Navigator.maybePop(context),
          )
        : switch (s.pending?.verdict) {
            final verdict? => _Warning(
              key: const ValueKey('warning'),
              verdict: verdict,
              habit: s.pending?.habit,
              onKeep: () => unawaited(_play.keepMove()),
              onTakeBack: _play.retractMove,
            ),
            null => null,
          };

    // The coach's place under the board.
    final words = <Widget>[
      if (s.checking) Text('Checking your move…', style: HType.caption),
      if (s.error != null)
        _Banner(
          icon: HIcons.warning,
          text: s.error!,
          action: HButton('Try again', kind: HButtonKind.ghost, compact: true, onPressed: _play.retry),
        ),
      if (hint != null && s.hintLevel >= 1 && s.yourTurn)
        Callout(icon: HIcons.lightbulb, title: 'Hint', text: hint.idea),
      if (s.recall case final past? when s.yourTurn) SeenBefore(past: past),
      if (s.comment case final line? when s.pending == null) _CoachComment(line: line),
      if (s.notice != null) Text(s.notice!, style: HType.caption),
    ];
    final coach = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (i, w) in words.indexed) ...[if (i > 0) const SizedBox(height: HSpace.x2), w],
      ],
    );

    final at = view ?? s.moves.length;
    final toolbar = BoardToolbar([
      ToolItem(HIcons.menu, 'Options', s.over ? null : () => _options(s)),
      if (s.setup.guidance.takebacks)
        ToolItem(HIcons.undo, 'Take back', s.canTakeBack ? () => unawaited(_play.takeBack()) : null),
      if (s.setup.guidance.givesHints)
        ToolItem(
          HIcons.lightbulb,
          switch (s.hintLevel) {
            1 => 'The piece',
            2 => 'The move',
            _ => 'Hint',
          },
          s.canHint && view == null ? () => unawaited(_play.hint()) : null,
          busy: s.hintLoading,
        ),
      ToolItem(HIcons.back, 'Back', at > 0 ? () => _look(s, at - 1) : null),
      ToolItem(HIcons.forward, 'Forward', view != null ? () => _look(s, at + 1) : null),
    ]);
    final moveLine = _MoveStrip(moves: s.moves, controller: _moves, at: at, onTap: (ply) => _look(s, ply));

    return PopScope(
      // Going back leaves focus mode first, never the game by accident.
      canPop: !_focus,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _setFocus(false);
      },
      child: Scaffold(
        appBar: _focus
            ? null
            : AppBar(
                leading: HIconButton(HIcons.close, tooltip: 'Leave', onPressed: () => Navigator.maybePop(context)),
                title: Text('${s.setup.control.kind} · ${s.setup.control.label}', style: HType.headline),
                actions: [
                  if (!s.over) HIconButton(HIcons.focus, tooltip: 'Focus mode', onPressed: () => _setFocus(true)),
                  const SizedBox(width: HSpace.x2),
                ],
              ),
        body: LayoutBuilder(
          builder: (context, c) {
            final wide = c.maxWidth > c.maxHeight * 1.1 && c.maxWidth >= 640;
            final body = wide
                ? _wide(c, board, bar, orientation, coach, moveLine, toolbar)
                : _tall(c, s, board, bar, orientation, words.isEmpty ? null : coach, moveLine, toolbar);
            return Stack(
              children: [
                Positioned.fill(child: body),
                Positioned(
                  left: wide ? null : 0,
                  right: 0,
                  bottom: 0,
                  width: wide ? math.max(320, c.maxWidth - c.maxHeight) : null,
                  child: AnimatedSwitcher(
                    duration: HMotion.of(context, HMotion.sheet),
                    switchInCurve: HMotion.emphasized,
                    transitionBuilder: (child, a) => SlideTransition(
                      position: Tween(begin: const Offset(0, 1), end: Offset.zero).animate(a),
                      child: child,
                    ),
                    child: dock ?? const SizedBox.shrink(),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  /// The way out of focus mode, faint enough to forget.
  Widget get _leaveFocus => Center(
    child: HIconButton(
      HIcons.unfocus,
      tooltip: 'Leave focus mode',
      color: HColors.textTertiary,
      onPressed: () => _setFocus(false),
    ),
  );

  Widget _tall(
    BoxConstraints c,
    PlayState s,
    Widget board,
    Widget Function(Side) bar,
    Side orientation,
    Widget? coach,
    Widget moveLine,
    Widget toolbar,
  ) {
    final barHeight = _PlayerBar.heightFor(context, bare: _focus);
    if (_focus) {
      final size = math.min(c.maxWidth, c.maxHeight - 2 * barHeight - 2 * 56);
      return SafeArea(
        child: Column(
          children: [
            const Spacer(),
            SizedBox(width: size, child: bar(orientation.opposite)),
            SizedBox.square(dimension: size, child: board),
            SizedBox(width: size, child: bar(orientation)),
            const Spacer(),
            SizedBox(height: 56, child: _leaveFocus),
          ],
        ),
      );
    }
    final help = s.setup.guidance != Guidance.off;
    return Column(
      children: [
        moveLine,
        Expanded(
          child: LayoutBuilder(
            builder: (context, b) {
              // With the coach's help there is always room for a line or two.
              final size = math.min(b.maxWidth, b.maxHeight - 2 * barHeight - (help ? 72 : 0)).clamp(160.0, 720.0);
              final frame = [
                SizedBox(width: size, child: bar(orientation.opposite)),
                SizedBox.square(dimension: size, child: board),
                SizedBox(width: size, child: bar(orientation)),
              ];
              if (!help) return Column(mainAxisAlignment: MainAxisAlignment.center, children: frame);
              return Column(
                children: [
                  ...frame,
                  Expanded(
                    child: Container(
                      width: double.infinity,
                      margin: const EdgeInsets.fromLTRB(HSpace.x3, HSpace.x1, HSpace.x3, HSpace.x3),
                      decoration: BoxDecoration(
                        color: HColors.surface,
                        borderRadius: BorderRadius.circular(HRadius.card),
                        border: Border.all(color: HColors.hairline),
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(HRadius.card),
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.symmetric(horizontal: HSpace.x4, vertical: HSpace.x3),
                          child: coach ?? _CoachIdle(s.setup.guidance),
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
        toolbar,
      ],
    );
  }

  Widget _wide(
    BoxConstraints c,
    Widget board,
    Widget Function(Side) bar,
    Side orientation,
    Widget coach,
    Widget moveLine,
    Widget toolbar,
  ) {
    final size = math.min(c.maxHeight - (_focus ? 0 : HSpace.x4), c.maxWidth - 280);
    final square = SizedBox.square(dimension: size, child: board);
    if (_focus) {
      return SafeArea(
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            square,
            const SizedBox(width: HSpace.x4),
            SizedBox(
              width: 220,
              child: Column(
                children: [bar(orientation.opposite), const Spacer(), _leaveFocus, const Spacer(), bar(orientation)],
              ),
            ),
          ],
        ),
      );
    }
    return SafeArea(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(width: HSpace.x4),
          square,
          const SizedBox(width: HSpace.x4),
          Expanded(
            child: Column(
              children: [
                bar(orientation.opposite),
                moveLine,
                Expanded(
                  child: SingleChildScrollView(padding: const EdgeInsets.all(HSpace.x3), child: coach),
                ),
                bar(orientation),
                toolbar,
              ],
            ),
          ),
        ],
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
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          MiniBoard.fen(past.fen, orientation: turn, theme: settings.boardTheme, pieceSet: settings.pieceSet, size: 88),
          const SizedBox(width: HSpace.x3),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Seen this before?', style: HType.caption),
                const SizedBox(height: 2),
                Text('This looks like $game ($when). You missed a chance there. What was it?', style: HType.body),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// A player against the board: name and rating, what they have taken, and
/// their clock. In focus mode only the clock is left.
class _PlayerBar extends StatelessWidget {
  const _PlayerBar({
    required this.name,
    required this.icon,
    this.rating,
    required this.side,
    required this.state,
    required this.board,
    required this.pieceSet,
    this.thinking = false,
    this.bare = false,
  });

  final String name;
  final IconData icon;
  final int? rating;
  final Side side;
  final PlayState state;
  final Board board;
  final int pieceSet;
  final bool thinking, bare;

  static double heightFor(BuildContext context, {bool bare = false}) =>
      MediaQuery.textScalerOf(context).scale(bare ? 52 : 56).clamp(bare ? 52 : 56, 80);

  @override
  Widget build(BuildContext context) {
    final clock = state.clock;
    return SizedBox(
      height: heightFor(context, bare: bare),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: HSpace.x3),
        child: Row(
          children: [
            if (bare)
              Semantics(label: name, child: SideSwatch(side))
            else
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: side == Side.white ? HColors.whiteSide : HColors.blackSide,
                  borderRadius: BorderRadius.circular(HRadius.chip),
                  border: Border.all(color: HColors.hairlineStrong),
                ),
                child: Icon(icon, size: 20, color: side == Side.white ? HPalette.light.text : Colors.white),
              ),
            const SizedBox(width: HSpace.x3),
            Expanded(
              child: bare
                  ? const SizedBox.shrink()
                  : Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                name,
                                style: HType.callout.copyWith(fontWeight: FontWeight.w600),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            if (rating != null) ...[const SizedBox(width: 6), Text('$rating', style: HType.caption)],
                          ],
                        ),
                        CapturedPieces(board: board, side: side, pieceSet: pieceSet, size: 17),
                      ],
                    ),
            ),
            if (thinking) ...[
              const SizedBox.square(dimension: 14, child: CircularProgressIndicator(strokeWidth: 2)),
              const SizedBox(width: HSpace.x3),
            ],
            if (clock != null) ClockView(clock: clock, side: side),
          ],
        ),
      ),
    );
  }
}

/// The moves so far, in one scrolling line. Tapping one shows the board
/// after it.
class _MoveStrip extends StatelessWidget {
  const _MoveStrip({required this.moves, required this.controller, required this.at, required this.onTap});

  final List<PlayedMove> moves;
  final ScrollController controller;

  /// How many moves the board shows.
  final int at;
  final void Function(int ply) onTap;

  @override
  Widget build(BuildContext context) {
    final items = <Widget>[];
    for (var i = 0; i < moves.length; i++) {
      final m = moves[i];
      final before = i == 0 ? null : moves[i - 1].after;
      final white = m.after.turn == Side.black;
      if (white || i == 0) {
        final n = white ? m.after.fullmoves : (before?.fullmoves ?? m.after.fullmoves - 1);
        items.add(
          Padding(
            padding: const EdgeInsets.only(left: HSpace.x3, right: 2),
            child: Text(white ? '$n.' : '$n...', style: HType.caption.copyWith(color: HColors.textTertiary)),
          ),
        );
      }
      final current = i == at - 1;
      items.add(
        Semantics(
          button: true,
          selected: current,
          child: InkWell(
            borderRadius: BorderRadius.circular(6),
            onTap: () => onTap(i + 1),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
              decoration: BoxDecoration(
                color: current ? HColors.accentSoft : null,
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                m.san,
                style: HType.callout.copyWith(
                  color: current ? HColors.accent : HColors.textSecondary,
                  fontWeight: current ? FontWeight.w600 : null,
                ),
              ),
            ),
          ),
        ),
      );
    }
    return Container(
      height: MediaQuery.textScalerOf(context).scale(40).clamp(40, 64),
      width: double.infinity,
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: HColors.hairline)),
      ),
      child: moves.isEmpty
          ? Center(
              child: Text(
                'Long-press the board to flip it',
                style: HType.caption.copyWith(color: HColors.textTertiary),
              ),
            )
          : ListView(
              controller: controller,
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: HSpace.x1),
              children: [for (final w in items) Center(child: w)],
            ),
    );
  }
}

/// A panel that rises over the bottom of the board screen.
class _Dock extends StatelessWidget {
  const _Dock({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
    decoration: BoxDecoration(
      color: HColors.isDark ? HColors.raised : HColors.surface,
      borderRadius: const BorderRadius.vertical(top: Radius.circular(HRadius.sheet)),
      border: Border(top: BorderSide(color: HColors.hairline)),
      boxShadow: const [BoxShadow(color: Color(0x1F06120D), blurRadius: 28, offset: Offset(0, -6))],
    ),
    child: SafeArea(
      top: false,
      child: Padding(padding: const EdgeInsets.all(HSpace.x5), child: child),
    ),
  );
}

class _Result extends StatelessWidget {
  const _Result({super.key, required this.state, required this.onReview, required this.onDone});

  final PlayState state;
  final VoidCallback onReview, onDone;

  @override
  Widget build(BuildContext context) {
    final o = state.outcome!;
    final score = o.scoreFor(state.you);
    final color = score == 1 ? HColors.win : (score == 0 ? HColors.loss : HColors.draw);
    return _Dock(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(score == 1 ? HIcons.trophy : (score == 0 ? HIcons.flag : HIcons.checkCircle), color: color),
              const SizedBox(width: HSpace.x3),
              Expanded(child: Text(o.describe(state.you), style: HType.title2)),
            ],
          ),
          const SizedBox(height: HSpace.x2),
          Text(
            state.reviewId == null
                ? 'Saving the game…'
                : 'Saved to your reviews. Your coach turns your mistakes into training.',
            style: HType.body.copyWith(color: HColors.textSecondary),
          ),
          if (_help(state) case final help?) ...[
            const SizedBox(height: HSpace.x2),
            Text(help, style: HType.body.copyWith(color: HColors.textSecondary)),
          ],
          const SizedBox(height: HSpace.x4),
          Row(
            children: [
              Expanded(
                child: HButton('Done', kind: HButtonKind.ghost, onPressed: onDone),
              ),
              const SizedBox(width: HSpace.x3),
              Expanded(
                flex: 2,
                child: HButton('Game review', icon: HIcons.review, onPressed: state.reviewId == null ? null : onReview),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// What the coach's help amounted to, for the result card.
String? _help(PlayState s) {
  String times(int n, String one) => n == 1 ? 'one $one' : '$n ${one}s';
  final parts = [
    if (s.caught > 0)
      'The blunder check stopped ${times(s.caught, 'move')}; you will practise ${s.caught == 1 ? 'that position' : 'those positions'}.',
    if (s.hintsUsed > 0) 'You used ${times(s.hintsUsed, 'hint')}.',
  ];
  return parts.isEmpty ? null : parts.join(' ');
}

/// The blunder check stopped your move: why, and what to do about it.
class _Warning extends StatelessWidget {
  const _Warning({super.key, required this.verdict, required this.onKeep, required this.onTakeBack, this.habit});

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
      child: _Dock(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ExcludeSemantics(
              child: Row(
                children: [
                  Icon(HIcons.warning, size: 20, color: HColors.danger),
                  const SizedBox(width: HSpace.x3),
                  Expanded(child: Text('Blunder check', style: HType.headline)),
                ],
              ),
            ),
            const SizedBox(height: HSpace.x2),
            ExcludeSemantics(child: Text(reason, style: HType.body)),
            if (habit case final habit?) ...[
              const SizedBox(height: HSpace.x2),
              ExcludeSemantics(
                child: Row(
                  children: [
                    Icon(HIcons.repeat, size: 16, color: HColors.textSecondary),
                    const SizedBox(width: HSpace.x2),
                    Expanded(
                      child: Text(
                        'One of your habits: $habit.',
                        style: HType.callout.copyWith(color: HColors.textSecondary),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: HSpace.x4),
            Row(
              children: [
                Expanded(
                  child: HButton('Play ${verdict.san}', kind: HButtonKind.ghost, onPressed: onKeep),
                ),
                const SizedBox(width: HSpace.x3),
                Expanded(child: HButton('Take it back', onPressed: onTakeBack)),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// What the coach is there for, while there is nothing to say.
class _CoachIdle extends StatelessWidget {
  const _CoachIdle(this.guidance);
  final Guidance guidance;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const HindsightMark(size: 28),
      const SizedBox(width: HSpace.x3),
      Expanded(
        child: Padding(
          padding: const EdgeInsets.only(top: 3),
          child: Text(
            guidance.givesHints
                ? 'Take your time. You hear from me before a move that loses material, and Hint is there when you are stuck.'
                : 'Take your time. You hear from me before a move that loses material.',
            style: HType.body.copyWith(color: HColors.textSecondary),
          ),
        ),
      ),
    ],
  );
}

/// The coach's word on your last move.
class _CoachComment extends StatelessWidget {
  const _CoachComment({required this.line});

  final CoachLine line;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ExcludeSemantics(child: ClassBadge(line.moveClass, size: 24)),
        const SizedBox(width: HSpace.x3),
        Expanded(child: Text(line.text, style: HType.body)),
      ],
    ),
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
    child: Row(
      children: [
        Icon(icon, size: 18, color: HColors.danger),
        const SizedBox(width: HSpace.x3),
        Expanded(child: Text(text, style: HType.body)),
        if (action != null) ...[const SizedBox(width: HSpace.x2), action!],
      ],
    ),
  );
}
