import 'dart:async';

import 'package:dartchess/dartchess.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:review_core/review_core.dart';

import '../../audio/sounds.dart';
import '../../providers.dart';
import '../../session/review_session.dart';
import '../../settings/settings.dart';
import '../../settings/settings_controller.dart';
import '../../theme/palette.dart';
import '../widgets/board/chess_board.dart';
import '../widgets/class_badge.dart';
import '../widgets/eval_widgets.dart';
import 'explore_engine.dart';

enum _Mode { game, explore, best, retry }

/// Move-by-move review with the board, eval bar, coach panel, Best /
/// Retry / Next, the move list, a scrubbable graph strip and Explore.
class ReviewScreen extends ConsumerStatefulWidget {
  const ReviewScreen({super.key, this.initialPly = 0});
  final int initialPly;

  @override
  ConsumerState<ReviewScreen> createState() => _ReviewScreenState();
}

class _ReviewScreenState extends ConsumerState<ReviewScreen> {
  late int _ply = widget.initialPly;
  Side? _orientation;
  _Mode _mode = _Mode.game;
  int _base = 0;
  List<NormalMove> _line = [];
  LiveAnalysis? _live;
  String? _retryMessage;
  bool? _retryCorrect;
  Timer? _bestTimer;
  late final ExploreEngine _engine = ExploreEngine(ref)..onUpdate = (a) {
    if (mounted) setState(() => _live = a);
  };
  final _moveList = ScrollController();
  final _focus = FocusNode();

  // Move chips grow with the system text size, so long moves stay legible.
  double get _itemWidth => MediaQuery.textScalerOf(context).scale(92).clamp(92.0, 170.0);
  double get _listHeight => MediaQuery.textScalerOf(context).scale(44).clamp(44.0, 76.0);

  @override
  void dispose() {
    _bestTimer?.cancel();
    _engine.stop();
    _moveList.dispose();
    _focus.dispose();
    super.dispose();
  }

  ReviewSession get _session => ref.read(reviewSessionProvider)!;
  AppSettings get _settings => ref.read(settingsProvider);

  // ---- navigation ---------------------------------------------------------

  void _go(int ply, {bool sound = true}) {
    final game = _session.game;
    final target = ply.clamp(0, game.plies.length);
    _leaveLine();
    if (sound && _settings.sound && target == _ply + 1 && target > 0) {
      game.plies[target - 1].san.contains('x') ? Sounds.instance.capture() : Sounds.instance.move();
    }
    setState(() => _ply = target);
    _scrollMoveList();
  }

  void _scrollMoveList() {
    if (!_moveList.hasClients) return;
    final offset = ((_ply - 1) * _itemWidth - _moveList.position.viewportDimension / 2 + _itemWidth / 2)
        .clamp(0.0, _moveList.position.maxScrollExtent);
    _moveList.animateTo(offset, duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
  }

  void _leaveLine() {
    _bestTimer?.cancel();
    if (_mode != _Mode.game) _engine.stop();
    _mode = _Mode.game;
    _line = [];
    _live = null;
    _retryMessage = null;
    _retryCorrect = null;
  }

  void _backToGame() => setState(_leaveLine);

  List<String> _ucisTo(int index) => [for (final p in _session.game.plies.take(index)) p.uci];
  String get _startFen => _session.game.isStandardStart ? 'startpos' : _session.game.startFen;

  Position _linePosition() {
    var p = _session.game.positions[_base];
    for (final m in _line) {
      p = p.play(m);
    }
    return p;
  }

  List<String> _lineUcis() {
    var p = _session.game.positions[_base];
    final out = <String>[];
    for (final m in _line) {
      out.add(standardUci(p, m));
      p = p.play(m);
    }
    return out;
  }

  // ---- Explore ------------------------------------------------------------

  void _onBoardMove(NormalMove move) {
    if (_mode == _Mode.retry) {
      _retryMove(move);
      return;
    }
    if (_mode != _Mode.explore) {
      _bestTimer?.cancel();
      _base = _mode == _Mode.best ? _base : _ply;
      if (_mode == _Mode.best) {
        // Continue exploring from what is on the board.
      } else {
        _line = [];
      }
      _mode = _Mode.explore;
    }
    final before = _linePosition();
    if (_settings.sound) {
      before.board.pieceAt(move.to) != null ? Sounds.instance.capture() : Sounds.instance.move();
    }
    setState(() {
      _line = [..._line, move];
      _live = null;
    });
    _analyseLine();
  }

  void _analyseLine() {
    unawaited(_engine.analyse(_linePosition(), startFen: _startFen, moves: [..._ucisTo(_base), ..._lineUcis()]));
  }

  void _lineBack() {
    if (_line.isEmpty) return _backToGame();
    setState(() {
      _line = _line.sublist(0, _line.length - 1);
      _live = null;
    });
    if (_mode == _Mode.explore) _analyseLine();
  }

  // ---- Best ---------------------------------------------------------------

  void _showBest() {
    final s = _session;
    if (_ply == 0) return;
    final before = s.analysis.at(_ply - 1);
    final pv = before?.lines.isNotEmpty == true ? before!.lines.first.pv : const <String>[];
    if (pv.isEmpty) return;
    _leaveLine();
    final moves = <NormalMove>[];
    var p = s.game.positions[_ply - 1];
    for (final uci in pv) {
      final m = parseUciMove(p, uci);
      if (m == null) break;
      moves.add(m);
      p = p.play(m);
    }
    setState(() {
      _mode = _Mode.best;
      _base = _ply - 1;
      _line = [];
    });
    var i = 0;
    void step() {
      if (!mounted || _mode != _Mode.best || i >= moves.length) {
        _bestTimer?.cancel();
        return;
      }
      if (_settings.sound) Sounds.instance.move();
      setState(() => _line = [..._line, moves[i++]]);
    }

    step();
    _bestTimer = Timer.periodic(const Duration(milliseconds: 750), (_) => step());
  }

  // ---- Retry --------------------------------------------------------------

  void _startRetry() {
    _leaveLine();
    setState(() {
      _mode = _Mode.retry;
      _base = _ply - 1;
      _line = [];
    });
  }

  Future<void> _retryMove(NormalMove move) async {
    final s = _session;
    final review = s.review!;
    final m = review.moves[_ply - 1];
    final before = s.game.positions[_base];
    final uci = standardUci(before, move);
    final after = before.play(move);
    setState(() {
      _line = [move];
      _retryMessage = 'Checking…';
      _retryCorrect = null;
    });
    final config = ref.read(reviewConfigProvider);
    final rating = review.ratingsUsed[m.side];
    final k = config.winProbability.kFor(rating, ratingAware: _settings.ratingAware);
    double ep(Eval e) => e.expectedPoints(m.side, k: k, cpClamp: config.winProbability.cpClamp);

    Eval? userEval;
    if (uci == m.bestUci) {
      userEval = m.evalBefore;
    } else {
      for (final pe in [s.analysis.full[_base], s.analysis.quick[_base]]) {
        final hit = pe?.lineFor(uci);
        if (hit != null) {
          userEval = hit.eval;
          break;
        }
      }
      userEval ??= (await _engine.evaluate(after, startFen: _startFen, moves: [..._ucisTo(_base), uci]))?.eval;
      _engine.stop();
    }
    if (!mounted || _mode != _Mode.retry) return;
    if (userEval == null) {
      setState(() => _retryMessage = 'Could not evaluate that move.');
      return;
    }
    final loss = (ep(m.evalBefore) - ep(userEval)).clamp(0.0, 1.0);
    final correct = loss <= config.classification.excellent;
    if (_settings.sound) correct ? Sounds.instance.correct() : Sounds.instance.wrong();
    setState(() {
      _retryCorrect = correct;
      _live = LiveAnalysis(eval: userEval);
      _retryMessage = correct
          ? '${sanOfUci(before, uci)} keeps ${formatEvalShort(userEval!)}.'
          : 'Not quite: ${sanOfUci(before, uci)} gives ${formatEvalShort(userEval!)}. Try again.';
    });
    if (!correct) {
      await Future<void>.delayed(const Duration(milliseconds: 900));
      if (mounted && _mode == _Mode.retry) {
        setState(() {
          _line = [];
          _live = null;
        });
      }
    }
  }

  // ---- build --------------------------------------------------------------

  Duration? _clockAt(Side side) {
    Duration? last;
    final plies = _session.game.plies;
    for (var i = 0; i < _ply && i < plies.length; i++) {
      if (plies[i].side == side && plies[i].clock != null) last = plies[i].clock;
    }
    return last;
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(reviewSessionProvider);
    final settings = ref.watch(settingsProvider);
    final config = ref.watch(reviewConfigProvider);
    final review = s?.review;
    if (s == null || review == null) return const Scaffold(body: Center(child: CircularProgressIndicator()));
    final game = s.game;
    _ply = _ply.clamp(0, game.plies.length);
    final orientation = _orientation ?? s.reviewSide;
    final inLine = _mode != _Mode.game;
    final position = inLine ? _linePosition() : game.positions[_ply];
    final move = _ply > 0 ? review.moves[_ply - 1] : null;
    final lastMove = inLine ? (_line.isEmpty ? (_base > 0 ? game.plies[_base - 1].move : null) : _line.last) : (_ply > 0 ? game.plies[_ply - 1].move : null);

    final showArrow = !inLine &&
        settings.autoBestArrow &&
        move != null &&
        move.bestUci != null &&
        move.bestUci != move.uci &&
        !{MoveClass.best, MoveClass.book, MoveClass.forced, MoveClass.brilliant, MoveClass.great}.contains(move.moveClass);
    final arrows = <BoardArrow>[];
    if (showArrow) {
      final bm = parseUciMove(game.positions[_ply - 1], move.bestUci!);
      if (bm != null) arrows.add(BoardArrow(bm.from, _displayTo(game.positions[_ply - 1], bm)));
    }
    if (_mode == _Mode.explore && _live != null && _live!.lines.isNotEmpty) {
      final bm = parseUciMove(position, _live!.lines.first.uci);
      if (bm != null) arrows.add(BoardArrow(bm.from, _displayTo(position, bm), color: const Color(0x994A90D9)));
    }

    final evalNow = inLine
        ? (_live?.eval ?? (_line.isEmpty ? review.evals[_base] : null) ?? review.evals[_ply])
        : review.evals[_ply];

    final board = ChessBoard(
      position: position,
      orientation: orientation,
      theme: settings.boardTheme,
      pieceSet: settings.pieceSet,
      coordinates: settings.coordinates,
      lastMove: lastMove,
      arrows: arrows,
      badge: !inLine && settings.badgesOnBoard && move != null
          ? BoardBadge(_landingSquare(game.positions[_ply - 1], game.plies[_ply - 1].move), move.moveClass, key: _ply)
          : null,
      onMove: (_mode == _Mode.retry && _line.isNotEmpty) || _mode == _Mode.best ? null : _onBoardMove,
      semanticLabel: _ply == 0
          ? 'Starting position'
          : 'Position after ${game.plies[_ply - 1].numberedSan}, ${position.turn == Side.white ? 'White' : 'Black'} to move',
    );
    final boardWithBar = Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      EvalBar(eval: evalNow, config: config, orientation: orientation, format: settings.evalFormat),
      const SizedBox(width: 6),
      Expanded(child: board),
    ]);

    final top = _PlayerBar(
      player: orientation == Side.white ? game.black : game.white,
      side: orientation.opposite,
      clock: _clockAt(orientation.opposite),
      toMove: position.turn == orientation.opposite,
    );
    final bottom = _PlayerBar(
      player: orientation == Side.white ? game.white : game.black,
      side: orientation,
      clock: _clockAt(orientation),
      toMove: position.turn == orientation,
    );

    final panel = _CoachPanel(
      mode: _mode,
      move: move,
      ply: _ply,
      review: review,
      game: game,
      settings: settings,
      config: config,
      live: _live,
      livePosition: position,
      line: _line,
      linePosition: inLine ? game.positions[_base] : null,
      retryMessage: _retryMessage,
      retryCorrect: _retryCorrect,
    );

    final buttons = _ActionButtons(
      mode: _mode,
      canBest: move != null && (s.analysis.at(_ply - 1)?.lines.isNotEmpty ?? false),
      canRetry: move != null && move.moveClass.canRetry,
      canNext: _ply < game.plies.length,
      onBest: _showBest,
      onRetry: _startRetry,
      onNext: () => _go(_ply + 1),
      onBackToGame: _backToGame,
    );

    final moveList = _MoveList(
      review: review,
      game: game,
      selected: inLine ? -1 : _ply,
      controller: _moveList,
      itemWidth: _itemWidth,
      onTap: (p) => _go(p, sound: false),
    );

    final strip = EvalGraph(
      evals: review.evals,
      classes: [for (final m in review.moves) m.moveClass],
      selectedPly: _ply,
      height: 34,
      showDots: true,
      onSelect: (p) => _go(p, sound: false),
    );

    final keys = review.keyMoments;
    final prevKey = keys.where((k) => k < _ply).lastOrNull;
    final nextKey = keys.where((k) => k > _ply).firstOrNull;
    final controls = _Controls(
      onFirst: () => _go(0, sound: false),
      onBack: inLine ? _lineBack : () => _go(_ply - 1, sound: false),
      onForward: () => _go(_ply + 1),
      onLast: () => _go(game.plies.length, sound: false),
      onPrevKey: prevKey == null ? null : () => _go(prevKey, sound: false),
      onNextKey: nextKey == null ? null : () => _go(nextKey, sound: false),
      onFlip: () => setState(() => _orientation = orientation.opposite),
    );

    return Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: (node, e) {
        if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
        if (e.logicalKey == LogicalKeyboardKey.arrowRight) {
          _go(_ply + 1);
          return KeyEventResult.handled;
        }
        if (e.logicalKey == LogicalKeyboardKey.arrowLeft) {
          inLine ? _lineBack() : _go(_ply - 1, sound: false);
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(_ply == 0 ? 'Review' : 'Move ${game.plies[_ply - 1].moveNumber}'),
          bottom: s.analysing
              ? PreferredSize(
                  preferredSize: const Size.fromHeight(3),
                  child: LinearProgressIndicator(value: s.progress?.fraction, minHeight: 3, backgroundColor: Palette.surface),
                )
              : null,
        ),
        body: SafeArea(
          child: LayoutBuilder(builder: (context, c) {
            final landscape = c.maxWidth > c.maxHeight && c.maxWidth >= 700;
            if (landscape) {
              final boardSize = (c.maxHeight - 96).clamp(240.0, c.maxWidth * 0.58);
              return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: SizedBox(
                    width: boardSize + 28,
                    child: Column(children: [top, SizedBox(height: boardSize, child: boardWithBar), bottom]),
                  ),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(0, 12, 12, 12),
                    child: Column(children: [
                      Expanded(child: SingleChildScrollView(child: panel)),
                      buttons,
                      const SizedBox(height: 8),
                      SizedBox(height: _listHeight + 2, child: moveList),
                      const SizedBox(height: 6),
                      strip,
                      controls,
                    ]),
                  ),
                ),
              ]);
            }
            return Column(children: [
              Padding(padding: const EdgeInsets.symmetric(horizontal: 10), child: top),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: c.maxWidth - 12 > c.maxHeight * 0.56 ? c.maxHeight * 0.56 : c.maxWidth),
                  child: AspectRatio(aspectRatio: 1.04, child: boardWithBar),
                ),
              ),
              Padding(padding: const EdgeInsets.symmetric(horizontal: 10), child: bottom),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: panel,
                ),
              ),
              Padding(padding: const EdgeInsets.symmetric(horizontal: 12), child: buttons),
              const SizedBox(height: 6),
              SizedBox(height: _listHeight, child: moveList),
              strip,
              controls,
            ]);
          }),
        ),
      ),
    );
  }

  /// Arrow target for display: castling points at the king's square.
  Square _displayTo(Position p, NormalMove m) {
    final piece = p.board.pieceAt(m.from);
    final target = p.board.pieceAt(m.to);
    if (piece?.role == Role.king && target != null && target.color == piece!.color) {
      return Square.fromCoords(File(m.to.file.value > m.from.file.value ? 6 : 2), m.from.rank);
    }
    return m.to;
  }

  Square _landingSquare(Position before, NormalMove m) => _displayTo(before, m);
}

class _PlayerBar extends StatelessWidget {
  const _PlayerBar({required this.player, required this.side, required this.clock, required this.toMove});
  final PlayerInfo player;
  final Side side;
  final Duration? clock;
  final bool toMove;

  String _fmt(Duration d) {
    final h = d.inHours, m = d.inMinutes % 60, s = d.inSeconds % 60;
    final tenth = d.inHours == 0 && d.inMinutes == 0 && d.inSeconds < 20 ? '.${(d.inMilliseconds % 1000) ~/ 100}' : '';
    return h > 0
        ? '$h:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}'
        : '$m:${s.toString().padLeft(2, '0')}$tenth';
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: Row(children: [
      Container(
        width: 26,
        height: 26,
        decoration: BoxDecoration(
          color: side == Side.white ? Colors.white : const Color(0xFF151515),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: Palette.outline),
        ),
      ),
      const SizedBox(width: 10),
      Expanded(
        child: Text.rich(
          TextSpan(children: [
            TextSpan(text: [?player.title, player.name].join(' '), style: const TextStyle(fontWeight: FontWeight.w700)),
            if (player.rating != null) TextSpan(text: '  (${player.rating})', style: const TextStyle(color: Palette.textMuted)),
          ]),
          overflow: TextOverflow.ellipsis,
        ),
      ),
      if (clock != null)
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            color: toMove ? (side == Side.white ? Colors.white : const Color(0xFF151515)) : Palette.surfaceHigh,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(
            _fmt(clock!),
            style: TextStyle(
              fontFeatures: const [FontFeature.tabularFigures()],
              fontWeight: FontWeight.w700,
              color: toMove && side == Side.white ? Colors.black : Palette.text,
            ),
          ),
        ),
    ]),
  );
}

class _CoachPanel extends StatelessWidget {
  const _CoachPanel({
    required this.mode,
    required this.move,
    required this.ply,
    required this.review,
    required this.game,
    required this.settings,
    required this.config,
    required this.live,
    required this.livePosition,
    required this.line,
    required this.linePosition,
    required this.retryMessage,
    required this.retryCorrect,
  });

  final _Mode mode;
  final MoveReview? move;
  final int ply;
  final GameReview review;
  final ImportedGame game;
  final AppSettings settings;
  final ReviewConfig config;
  final LiveAnalysis? live;
  final Position livePosition;
  final List<NormalMove> line;
  final Position? linePosition;
  final String? retryMessage;
  final bool? retryCorrect;

  String _eval(Eval e) => evalLabel(e, settings.evalFormat, config);

  String _lineSan(Position start, List<String> ucis, {int max = 8}) {
    final buf = <String>[];
    var p = start;
    var number = p.fullmoves;
    for (final uci in ucis.take(max)) {
      final m = parseUciMove(p, uci);
      if (m == null) break;
      final (next, san) = p.makeSan(m);
      if (p.turn == Side.white) {
        buf.add('$number.$san');
      } else {
        buf.add(buf.isEmpty ? '$number...$san' : san);
        number++;
      }
      p = next;
    }
    return buf.join(' ');
  }

  @override
  Widget build(BuildContext context) {
    final m = move;
    Widget body;
    switch (mode) {
      case _Mode.explore:
        final l = live;
        body = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Icon(Icons.explore_rounded, color: Palette.accent, size: 20),
            const SizedBox(width: 8),
            const Text('Exploring', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
            const Spacer(),
            if (l?.eval != null)
              Text('${_eval(l!.eval!)}  ·  depth ${l.depth}', style: const TextStyle(color: Palette.textMuted)),
          ]),
          const SizedBox(height: 6),
          Text(_lineSan(linePosition!, [for (final mv in line) mv.uci]), style: const TextStyle(color: Palette.textMuted)),
          const SizedBox(height: 6),
          if (l?.error != null) Text(l!.error!, style: const TextStyle(color: Color(0xFFFF8A80))),
          if (l == null) const Text('Thinking…', style: TextStyle(color: Palette.textMuted)),
          if (l != null)
            for (final engineLine in l.lines)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  SizedBox(
                    width: 56,
                    child: Text(_eval(engineLine.eval), style: const TextStyle(fontWeight: FontWeight.w800)),
                  ),
                  Expanded(child: Text(_lineSan(livePosition, engineLine.pv), maxLines: 2, overflow: TextOverflow.ellipsis)),
                ]),
              ),
        ]);
      case _Mode.best:
        body = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Row(children: [
            ClassBadge(MoveClass.best, size: 26),
            SizedBox(width: 10),
            Text('Best line', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
          ]),
          const SizedBox(height: 8),
          Text(m == null ? '' : 'Best was ${m.bestLine}'),
        ]);
      case _Mode.retry:
        body = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(
              retryCorrect == true ? Icons.check_circle_rounded : Icons.replay_rounded,
              color: retryCorrect == true ? Palette.of(MoveClass.best) : Palette.accent,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                retryCorrect == true ? 'Correct!' : 'Find a better move for ${m!.side == Side.white ? 'White' : 'Black'}',
                style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
              ),
            ),
          ]),
          if (retryMessage != null) ...[
            const SizedBox(height: 8),
            Semantics(liveRegion: true, child: Text(retryMessage!)),
          ],
        ]);
      case _Mode.game:
        if (m == null) {
          final name = review.opening.opening?.name;
          body = Text(
            'Starting position${name == null ? '' : ' · ${review.opening.title}'}. Press Next to step through the game.',
            style: const TextStyle(height: 1.35),
          );
        } else {
          final rest = m.comment.startsWith(m.headline) ? m.comment.substring(m.headline.length).replaceFirst(RegExp(r'^[.!]\s*'), '') : m.comment;
          final playedBest = m.bestUci == null || m.bestUci == m.uci;
          body = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              ClassBadge(m.moveClass, size: 28),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  m.headline,
                  style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16.5, color: Palette.of(m.moveClass)),
                ),
              ),
              Text('${_eval(m.evalBefore)} → ${_eval(m.evalAfter)}',
                  style: const TextStyle(color: Palette.textMuted, fontFeatures: [FontFeature.tabularFigures()])),
            ]),
            if (rest.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(rest, style: const TextStyle(height: 1.35)),
            ],
            if (!playedBest && m.bestLine.isNotEmpty && m.moveClass != MoveClass.book) ...[
              const SizedBox(height: 8),
              Text('Best was ${m.bestLine}', style: const TextStyle(color: Palette.textMuted)),
            ],
          ]);
        }
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: CoachBubble(child: AnimatedSize(duration: const Duration(milliseconds: 150), child: body)),
    );
  }
}

class _ActionButtons extends StatelessWidget {
  const _ActionButtons({
    required this.mode,
    required this.canBest,
    required this.canRetry,
    required this.canNext,
    required this.onBest,
    required this.onRetry,
    required this.onNext,
    required this.onBackToGame,
  });

  final _Mode mode;
  final bool canBest, canRetry, canNext;
  final VoidCallback onBest, onRetry, onNext, onBackToGame;

  @override
  Widget build(BuildContext context) {
    if (mode != _Mode.game) {
      return Align(
        alignment: Alignment.centerLeft,
        child: ActionChip(
          avatar: const Icon(Icons.undo_rounded, size: 18),
          label: const Text('Back to game'),
          onPressed: onBackToGame,
        ),
      );
    }
    return Row(children: [
      Expanded(
        child: OutlinedButton.icon(
          onPressed: canBest ? onBest : null,
          icon: const Icon(Icons.star_rounded),
          label: const Text('Best'),
        ),
      ),
      const SizedBox(width: 8),
      Expanded(
        child: OutlinedButton.icon(
          onPressed: canRetry ? onRetry : null,
          icon: const Icon(Icons.replay_rounded),
          label: const Text('Retry'),
        ),
      ),
      const SizedBox(width: 8),
      Expanded(
        child: FilledButton(
          style: FilledButton.styleFrom(minimumSize: const Size(64, 44)),
          onPressed: canNext ? onNext : null,
          child: const Text('Next'),
        ),
      ),
    ]);
  }
}

class _MoveList extends StatelessWidget {
  const _MoveList({
    required this.review,
    required this.game,
    required this.selected,
    required this.controller,
    required this.itemWidth,
    required this.onTap,
  });

  final GameReview review;
  final ImportedGame game;
  final int selected;
  final ScrollController controller;
  final double itemWidth;
  final void Function(int ply) onTap;

  @override
  Widget build(BuildContext context) => ListView.builder(
    controller: controller,
    scrollDirection: Axis.horizontal,
    padding: const EdgeInsets.symmetric(horizontal: 8),
    itemCount: game.plies.length,
    itemExtent: itemWidth,
    itemBuilder: (context, i) {
      final ply = i + 1;
      final m = review.moves[i];
      final gp = game.plies[i];
      final active = ply == selected;
      return Semantics(
        button: true,
        selected: active,
        label: spokenMove(gp, m.moveClass),
        excludeSemantics: true,
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => onTap(ply),
          child: Container(
            margin: const EdgeInsets.symmetric(horizontal: 2, vertical: 4),
            decoration: BoxDecoration(
              color: active ? Palette.surfaceHigh : Colors.transparent,
              borderRadius: BorderRadius.circular(8),
              border: active ? Border.all(color: Palette.accent) : null,
            ),
            child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              ClassBadge(m.moveClass, size: 16),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  gp.side == Side.white ? '${gp.moveNumber}.${gp.san}' : gp.san,
                  overflow: TextOverflow.fade,
                  softWrap: false,
                  style: TextStyle(fontWeight: active ? FontWeight.w800 : FontWeight.w500),
                ),
              ),
            ]),
          ),
        ),
      );
    },
  );
}

class _Controls extends StatelessWidget {
  const _Controls({
    required this.onFirst,
    required this.onBack,
    required this.onForward,
    required this.onLast,
    required this.onPrevKey,
    required this.onNextKey,
    required this.onFlip,
  });

  final VoidCallback onFirst, onBack, onForward, onLast, onFlip;
  final VoidCallback? onPrevKey, onNextKey;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
    children: [
      IconButton(tooltip: 'First move', onPressed: onFirst, icon: const Icon(Icons.first_page_rounded)),
      IconButton(tooltip: 'Previous key moment', onPressed: onPrevKey, icon: const Icon(Icons.keyboard_double_arrow_left_rounded)),
      IconButton(tooltip: 'Back', onPressed: onBack, icon: const Icon(Icons.chevron_left_rounded, size: 30)),
      IconButton(tooltip: 'Forward', onPressed: onForward, icon: const Icon(Icons.chevron_right_rounded, size: 30)),
      IconButton(tooltip: 'Next key moment', onPressed: onNextKey, icon: const Icon(Icons.keyboard_double_arrow_right_rounded)),
      IconButton(tooltip: 'Last move', onPressed: onLast, icon: const Icon(Icons.last_page_rounded)),
      IconButton(tooltip: 'Flip board', onPressed: onFlip, icon: const Icon(Icons.screen_rotation_alt_rounded)),
    ],
  );
}
