import 'dart:async';

import 'package:dartchess/dartchess.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:review_core/review_core.dart';

import '../../audio/sounds.dart';
import '../../coach/coach_providers.dart';
import '../../coach/coach_service.dart' show HabitKind, Habits, Lookalike;
import '../../design/design.dart';
import '../../providers.dart';
import '../../session/review_session.dart';
import '../../session/review_track.dart';
import '../../settings/settings.dart';
import '../../settings/settings_controller.dart';
import '../format.dart';
import '../progress/habit_screen.dart';
import '../widgets/board/mini_board.dart';
import 'open_saved.dart';
import '../settings/settings_screen.dart';
import '../widgets/board/chess_board.dart';
import '../widgets/board/pieces.dart';
import '../widgets/eval_widgets.dart';
import 'at_your_level.dart';
import 'explore_engine.dart';

enum _Mode { game, explore, best, retry }

/// Move-by-move review: the board first, a two-line coach strip above it,
/// player strips with clocks and material, the move strip and Best /
/// Retry / Next. Dragging a piece explores with the engine.
class ReviewScreen extends ConsumerStatefulWidget {
  const ReviewScreen({super.key, this.gameId, this.initialPly = 0, this.keyMovesOnly = false});

  /// The game to show, when it is still being opened; otherwise the one in
  /// the review session.
  final String? gameId;
  final int initialPly;

  /// Next jumps between key moves only.
  final bool keyMovesOnly;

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
  // Out of sight, the live search would go on for nobody.
  late final AppLifecycleListener _lifecycle;
  late final _track = ReviewTrack.of(_id ?? '');
  bool _tracked = false, _reminded = false;
  final _moveList = ScrollController();
  final _focus = FocusNode();

  // Move chips grow with the system text size, so long moves stay legible.
  double get _itemWidth => MediaQuery.textScalerOf(context).scale(80).clamp(80.0, 150.0);
  double get _listHeight => MediaQuery.textScalerOf(context).scale(40).clamp(40.0, 68.0);

  /// Another review may be opened on top of this one; the session is its
  /// own until the player is back here.
  late final String? _id;

  @override
  void initState() {
    super.initState();
    _id = widget.gameId ?? ref.read(reviewSessionProvider)?.id;
    _lifecycle = AppLifecycleListener(onHide: _engine.stop, onShow: () {
      if (_mode == _Mode.explore) _analyseLine();
    });
    _track.see(_ply);
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollMoveList(animate: false));
  }

  /// Tells the coach once the review was gone through to the end, or the
  /// player what is left of it.
  Future<void> _follow() async {
    final s = _session;
    final review = s.review;
    if (_tracked || review == null || s.id != _id || !_track.seenAll(review)) return;
    final left = _track.left(review, s.reviewSide);
    if (left.isNotEmpty && _reminded) return;
    left.isEmpty ? _tracked = true : _reminded = true;
    try {
      final coach = ref.read(coachProvider);
      if (left.isEmpty) {
        if (!await coach.markReviewed(s.id) || !mounted) return;
        refreshCoach(ref);
        if (await ref.read(badgesShownProvider.future) && mounted) {
          _say(const SnackBar(content: Text('Reviewed to the end.')));
        }
      } else if (await coach.reviewOpen(s.id) && mounted) {
        _say(SnackBar(
          content: Text(left.length == 1 ? 'One mistake of yours is left to try again.' : '${left.length} mistakes of yours are left to try again.'),
          action: SnackBarAction(label: 'Show', onPressed: () {
            if (mounted) _go(left.first, sound: false);
          }),
        ));
      }
    } catch (e) {
      debugPrint('The review of ${s.id} was not marked: $e');
    }
  }

  void _say(SnackBar bar) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(bar);

  @override
  void dispose() {
    _bestTimer?.cancel();
    _lifecycle.dispose();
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
    if (target == _ply && _mode == _Mode.game) return;
    _leaveLine();
    if (sound && _settings.sound && target == _ply + 1 && target > 0) {
      game.plies[target - 1].san.contains('x') ? Sounds.instance.capture() : Sounds.instance.move();
    }
    final review = _session.review;
    if (target > 0 && review != null) {
      final cls = review.moves[target - 1].moveClass;
      if (cls == MoveClass.brilliant) {
        Haptics.brilliant();
      } else if (cls == MoveClass.blunder || cls == MoveClass.mistake || cls == MoveClass.miss) {
        Haptics.error();
      } else {
        Haptics.step();
      }
    }
    setState(() => _ply = target);
    _scrollMoveList();
    _track.see(target);
    unawaited(_follow());
  }

  void _scrollMoveList({bool animate = true}) {
    if (!_moveList.hasClients) return;
    final offset = ((_ply - 1) * _itemWidth - _moveList.position.viewportDimension / 2 + _itemWidth / 2)
        .clamp(0.0, _moveList.position.maxScrollExtent);
    if (animate && !HMotion.reduced(context)) {
      _moveList.animateTo(offset, duration: const Duration(milliseconds: 220), curve: Curves.easeOutCubic);
    } else {
      _moveList.jumpTo(offset);
    }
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
      // From Best, keep exploring from what is on the board.
      if (_mode != _Mode.best) {
        _base = _ply;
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

  bool _canBest(ReviewSession s) => _ply > 0 && (s.analysis.at(_ply - 1)?.lines.isNotEmpty ?? false);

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

    // The verdict on the move, with the reply to it.
    PositionEval? answer;
    if (uci == m.bestUci) {
      answer = PositionEval(eval: m.evalBefore);
    } else {
      for (final pe in [s.analysis.full[_base], s.analysis.quick[_base]]) {
        if (pe?.lineFor(uci) case EngineLine(:final eval, pv: [_, final reply, ...final rest])) {
          answer = PositionEval(eval: eval, lines: [EngineLine(uci: reply, eval: eval, pv: [reply, ...rest])]);
          break;
        }
      }
      answer ??= await _engine.evaluate(after, startFen: _startFen, moves: [..._ucisTo(_base), uci]);
      _engine.stop();
    }
    final userEval = answer?.eval;
    if (!mounted || _mode != _Mode.retry) return;
    if (userEval == null) {
      setState(() => _retryMessage = 'Could not evaluate that move.');
      return;
    }
    _track.tried(_ply);
    unawaited(_follow());
    final loss = (ep(m.evalBefore) - ep(userEval)).clamp(0.0, 1.0);
    final correct = loss <= config.classification.excellent;
    if (_settings.sound) correct ? Sounds.instance.correct() : Sounds.instance.wrong();
    correct ? Haptics.brilliant() : Haptics.error();
    final best = m.bestUci == null ? null : parseUciMove(before, m.bestUci!);
    final punishment = correct ? null : punish(before: before, played: move, after: answer!, solutions: [?best]);
    setState(() {
      _retryCorrect = correct;
      _live = LiveAnalysis(eval: userEval);
      if (punishment?.reply case final reply?) _line = [move, reply];
      _retryMessage = correct
          ? '${sanOfUci(before, uci)} keeps ${formatEvalShort(userEval)}.'
          : '${punishment?.text ?? '${sanOfUci(before, uci)} gives ${formatEvalShort(userEval)}.'} Try again.';
    });
    if (!correct) {
      await Future<void>.delayed(Duration(milliseconds: punishment?.reply == null ? 900 : 1600));
      if (mounted && _mode == _Mode.retry) {
        setState(() {
          _line = [];
          _live = null;
        });
      }
    }
  }

  // ---- build helpers ------------------------------------------------------

  Duration? _clockAt(Side side) {
    Duration? last;
    final plies = _session.game.plies;
    for (var i = 0; i < _ply && i < plies.length; i++) {
      if (plies[i].side == side && plies[i].clock != null) last = plies[i].clock;
    }
    return last;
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

  List<int> _keys(GameReview review) => review.keyMoments.where((k) => k >= 1).toList();

  void _next(GameReview review, ImportedGame game) {
    if (widget.keyMovesOnly) {
      final next = _keys(review).where((k) => k > _ply).firstOrNull;
      if (next == null) {
        Navigator.maybePop(context);
      } else {
        _go(next, sound: next == _ply + 1);
      }
      return;
    }
    if (_ply >= game.plies.length) {
      Navigator.maybePop(context);
    } else {
      _go(_ply + 1);
    }
  }

  void _openCoachSheet(GameReview review, ImportedGame game, AppSettings settings, ReviewConfig config) {
    final m = _ply > 0 ? review.moves[_ply - 1] : null;
    if (_mode == _Mode.game && m == null) return;
    final session = _session;
    showHSheet<void>(context, builder: (sheet) => _CoachSheet(
      mode: _mode,
      move: m,
      live: _live,
      livePosition: _mode == _Mode.game ? game.positions[_ply] : _linePosition(),
      evalText: (e) => evalLabel(e, settings.evalFormat, config),
      canBest: _canBest(session),
      canRetry: m != null && m.moveClass.canRetry,
      habits: m == null || _mode != _Mode.game ? null : _HabitNotes(
        game: session.id,
        ply: _ply,
        onHabit: (key) {
          Navigator.pop(sheet);
          Navigator.push(context, MaterialPageRoute<void>(builder: (_) => HabitScreen(habitKey: key)));
        },
        onAlike: (l) {
          Navigator.pop(sheet);
          unawaited(openSavedReview(context, ref, l.game, ply: l.ply));
        },
      ),
      level: switch ((m, review.ratingsUsed[m?.side])) {
        (final m?, final rating?) when _mode == _Mode.game && m.moveClass != MoveClass.book =>
          AtYourLevel(
            before: game.positions[_ply - 1],
            played: m.uci,
            best: m.bestUci,
            rating: rating,
            candidates: [
              for (final l in session.analysis.quick[_ply - 1]?.lines ?? const <EngineLine>[])
                (
                  l.uci,
                  l.eval.expectedPoints(
                    m.side,
                    k: ref.read(reviewConfigProvider).winProbability.k,
                    cpClamp: ref.read(reviewConfigProvider).winProbability.cpClamp,
                  ),
                ),
            ],
          ),
        _ => null,
      },
      onBest: () {
        Navigator.pop(sheet);
        _showBest();
      },
      onRetry: () {
        Navigator.pop(sheet);
        _startRetry();
      },
    ));
  }

  // ---- build --------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(reviewSessionProvider);
    final settings = ref.watch(settingsProvider);
    final config = ref.watch(reviewConfigProvider);
    final review = s?.review;
    if (s == null || review == null || s.id != _id) {
      final failed = s != null && s.id == _id && s.stage == SessionStage.error;
      return Scaffold(
        appBar: AppBar(leading: HIconButton(HIcons.back, tooltip: 'Back', onPressed: () => Navigator.maybePop(context))),
        body: Center(
          child: failed
              ? Padding(
                  padding: const EdgeInsets.all(HSpace.x8),
                  child: Text('This review could not be opened. ${s.error ?? ''}', style: HType.body, textAlign: TextAlign.center),
                )
              : const CircularProgressIndicator(),
        ),
      );
    }
    final game = s.game;
    _ply = _ply.clamp(0, game.plies.length);
    final orientation = _orientation ?? s.reviewSide;
    final inLine = _mode != _Mode.game;
    final position = inLine ? _linePosition() : game.positions[_ply];
    final move = _ply > 0 ? review.moves[_ply - 1] : null;
    final lastMove = inLine
        ? (_line.isEmpty ? (_base > 0 ? game.plies[_base - 1].move : null) : _line.last)
        : (_ply > 0 ? game.plies[_ply - 1].move : null);
    String evalText(Eval e) => evalLabel(e, settings.evalFormat, config);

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
      if (bm != null) arrows.add(BoardArrow(bm.from, _displayTo(position, bm), color: HColors.exploreArrow));
    }

    final evalNow = inLine
        ? (_live?.eval ?? (_line.isEmpty ? review.evals[_base] : null) ?? review.evals[_ply])
        : review.evals[_ply];

    final board = ClipRRect(
      borderRadius: BorderRadius.circular(HRadius.board),
      child: ChessBoard(
        position: position,
        orientation: orientation,
        theme: settings.boardTheme,
        pieceSet: settings.pieceSet,
        coordinates: settings.coordinates,
        lastMove: lastMove,
        arrows: arrows,
        animate: !HMotion.reduced(context),
        badge: !inLine && settings.badgesOnBoard && move != null
            ? BoardBadge(_displayTo(game.positions[_ply - 1], game.plies[_ply - 1].move), move.moveClass, key: _ply)
            : null,
        onMove: (_mode == _Mode.retry && _line.isNotEmpty) || _mode == _Mode.best ? null : _onBoardMove,
        onLongPress: () => setState(() => _orientation = orientation.opposite),
        semanticLabel: _ply == 0
            ? 'Starting position'
            : 'Position after ${game.plies[_ply - 1].numberedSan}, ${sideName(position.turn)} to move',
      ),
    );
    final boardWithBar = Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      EvalBar(eval: evalNow, config: config, orientation: orientation),
      const SizedBox(width: 6),
      Expanded(child: board),
    ]);

    PlayerStrip strip(Side side) => PlayerStrip(
      player: game.player(side),
      side: side,
      clock: _clockAt(side),
      toMove: position.turn == side,
      board: position.board,
      pieceSet: settings.pieceSet,
    );

    Widget coachFor({int lines = 2}) => _CoachStrip(
      key: ValueKey(('coach', _mode, _ply)),
      detailLines: lines,
      mode: _mode,
      move: move,
      openingTitle: review.opening.opening == null ? null : review.opening.title,
      live: _live,
      line: _line,
      linePosition: inLine ? game.positions[_base] : null,
      livePosition: position,
      retryMessage: _retryMessage,
      retryCorrect: _retryCorrect,
      evalText: evalText,
      onTap: () => _openCoachSheet(review, game, settings, config),
    );

    final keys = _keys(review);
    final prevKey = keys.where((k) => k < _ply).lastOrNull;
    final nextKey = keys.where((k) => k > _ply).firstOrNull;
    final atEnd = widget.keyMovesOnly ? nextKey == null : _ply >= game.plies.length;

    final actions = _ActionRow(
      mode: _mode,
      canBack: inLine || _ply > 0,
      canBest: _canBest(s),
      canRetry: move != null && move.moveClass.canRetry,
      nextLabel: atEnd ? 'Done' : 'Next',
      onBack: inLine ? _lineBack : () => _go(widget.keyMovesOnly ? (prevKey ?? 0) : _ply - 1, sound: false),
      onBest: _showBest,
      onRetry: _startRetry,
      onNext: () => _next(review, game),
      onBackToGame: _backToGame,
    );

    final moveList = _MoveStrip(
      review: review,
      game: game,
      keyPlies: keys.toSet(),
      selected: inLine ? -1 : _ply,
      controller: _moveList,
      itemWidth: _itemWidth,
      onTap: (p) => _go(p, sound: false),
    );

    final keyIndex = keys.indexOf(_ply);
    final title = _mode == _Mode.explore
        ? 'Exploring'
        : widget.keyMovesOnly && keyIndex >= 0
        ? 'Key move ${keyIndex + 1} of ${keys.length}'
        : _ply == 0
        ? 'Start'
        : 'Move ${game.plies[_ply - 1].moveNumber}';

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
          leading: HIconButton(HIcons.back, tooltip: 'Back', onPressed: () => Navigator.maybePop(context)),
          title: Text(title, style: HType.headline),
          actions: [
            _KeyStepper(
              onPrev: prevKey == null ? null : () => _go(prevKey, sound: false),
              onNext: nextKey == null ? null : () => _go(nextKey, sound: false),
            ),
            PopupMenuButton<String>(
              tooltip: 'More',
              icon: const Icon(HIcons.more, color: HColors.text),
              onSelected: (v) {
                if (v == 'flip') setState(() => _orientation = orientation.opposite);
                if (v == 'first') _go(0, sound: false);
                if (v == 'last') _go(game.plies.length, sound: false);
                if (v == 'settings') Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const SettingsScreen()));
              },
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'flip', child: Text('Flip board')),
                PopupMenuItem(value: 'first', child: Text('Go to start')),
                PopupMenuItem(value: 'last', child: Text('Go to end')),
                PopupMenuItem(value: 'settings', child: Text('Settings')),
              ],
            ),
            const SizedBox(width: 4),
          ],
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(2),
            child: s.analysing
                ? Semantics(label: s.progress?.label ?? 'Refining analysis', child: LinearProgressIndicator(value: s.progress?.fraction, minHeight: 2))
                : const SizedBox(height: 2),
          ),
        ),
        body: SafeArea(
          top: false,
          child: LayoutBuilder(builder: (context, c) {
            final margin = HSpace.margin(context);
            final landscape = c.maxWidth > c.maxHeight && c.maxWidth >= 640;
            if (landscape) {
              final boardSize = (c.maxHeight - 2 * PlayerStrip.heightFor(context) - HSpace.x2 - HSpace.x3).clamp(200.0, c.maxWidth * 0.56);
              return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Padding(
                  padding: EdgeInsets.fromLTRB(margin, HSpace.x2, HSpace.x4, HSpace.x3),
                  child: SizedBox(
                    width: boardSize + 14,
                    child: Column(children: [
                      strip(orientation.opposite),
                      SizedBox(height: boardSize, child: boardWithBar),
                      strip(orientation),
                    ]),
                  ),
                ),
                Expanded(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(0, HSpace.x2, margin, HSpace.x3),
                    child: Column(children: [
                      Expanded(child: SingleChildScrollView(child: _coachSwitcher(coachFor(lines: 8)))),
                      const SizedBox(height: HSpace.x2),
                      SizedBox(height: _listHeight, child: moveList),
                      const SizedBox(height: HSpace.x3),
                      EvalGraph(
                        evals: review.evals,
                        classes: [for (final m in review.moves) m.moveClass],
                        selectedPly: _ply,
                        height: 44,
                        radius: 8,
                        onSelect: (p) => _go(p, sound: false),
                      ),
                      const SizedBox(height: HSpace.x3),
                      actions,
                    ]),
                  ),
                ),
              ]);
            }
            return Column(children: [
              Padding(
                padding: EdgeInsets.fromLTRB(margin, HSpace.x2, margin, HSpace.x2),
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onHorizontalDragEnd: (d) {
                    final v = d.primaryVelocity ?? 0;
                    if (v < -200) _next(review, game);
                    if (v > 200) inLine ? _lineBack() : _go(_ply - 1, sound: false);
                  },
                  child: _coachSwitcher(coachFor()),
                ),
              ),
              Expanded(
                child: LayoutBuilder(builder: (context, bc) {
                  final stripHeight = PlayerStrip.heightFor(context);
                  // The board takes what is left after the strips and the move list.
                  final side = (bc.maxWidth - 2 * HSpace.x3 - 14)
                      .clamp(120.0, (bc.maxHeight - 2 * stripHeight - HSpace.x2 - _listHeight).clamp(120.0, double.infinity));
                  return Column(children: [
                    SizedBox(
                      width: side + 14,
                      child: Column(children: [
                        Padding(padding: const EdgeInsets.only(left: 14), child: strip(orientation.opposite)),
                        SizedBox(height: side, child: boardWithBar),
                        Padding(padding: const EdgeInsets.only(left: 14), child: strip(orientation)),
                      ]),
                    ),
                    const SizedBox(height: HSpace.x2),
                    SizedBox(height: _listHeight, child: moveList),
                  ]);
                }),
              ),
              Padding(padding: EdgeInsets.fromLTRB(margin, HSpace.x2, margin, HSpace.x3), child: actions),
            ]);
          }),
        ),
      ),
    );
  }

  Widget _coachSwitcher(Widget coach) => AnimatedSwitcher(
    duration: HMotion.of(context, HMotion.coach),
    switchInCurve: Curves.easeOutCubic,
    transitionBuilder: (child, a) => FadeTransition(
      opacity: a,
      child: SlideTransition(position: Tween(begin: const Offset(0, 0.08), end: Offset.zero).animate(a), child: child),
    ),
    layoutBuilder: (current, previous) => Stack(alignment: Alignment.topCenter, children: [...previous, ?current]),
    child: coach,
  );
}

// ---------------------------------------------------------------------------
// Coach

class _CoachStrip extends StatelessWidget {
  const _CoachStrip({
    super.key,
    required this.mode,
    required this.move,
    required this.openingTitle,
    required this.live,
    required this.line,
    required this.linePosition,
    required this.livePosition,
    required this.retryMessage,
    required this.retryCorrect,
    required this.evalText,
    required this.onTap,
    this.detailLines = 2,
  });

  final _Mode mode;
  final MoveReview? move;
  final String? openingTitle;

  /// Lines of explanation shown before the text is cut (more in landscape).
  final int detailLines;
  final LiveAnalysis? live;
  final List<NormalMove> line;
  final Position? linePosition;
  final Position livePosition;
  final String? retryMessage;
  final bool? retryCorrect;
  final String Function(Eval) evalText;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final m = move;
    Widget leading;
    String headline;
    String? detail;
    String? trailing;
    switch (mode) {
      case _Mode.explore:
        final l = live;
        leading = const _IconDisc(HIcons.compass);
        headline = l?.eval == null ? 'Exploring' : 'Exploring · ${evalText(l!.eval!)}';
        detail = l?.error ??
            (l == null || l.lines.isEmpty
                ? 'Thinking…'
                : 'Engine: ${numberedLine(livePosition, sanLine(livePosition, l.lines.first.pv, max: 5))}');
        trailing = l == null || l.depth == 0 ? null : 'depth ${l.depth}';
      case _Mode.best:
        leading = const ClassBadge(MoveClass.best, size: 32);
        headline = m?.bestSan == null ? 'Best line' : 'Best was ${m!.bestSan}';
        detail = m?.bestLine;
      case _Mode.retry:
        leading = retryCorrect == true ? const ClassBadge(MoveClass.best, size: 32) : const _IconDisc(HIcons.retry);
        headline = retryCorrect == true ? 'Correct' : 'Find a better move for ${sideName(m!.side)}';
        detail = retryMessage ?? 'Play a move on the board.';
      case _Mode.game:
        if (m == null) {
          leading = const HindsightMark(size: 32);
          headline = 'Starting position';
          detail = openingTitle ?? 'Tap Next to step through the game.';
        } else {
          leading = ClassBadge(m.moveClass, size: 32);
          headline = m.headline;
          final rest = m.comment.startsWith(m.headline)
              ? m.comment.substring(m.headline.length).replaceFirst(RegExp(r'^[.!]\s*'), '')
              : m.comment;
          detail = rest.isEmpty ? null : rest;
          trailing = '${evalText(m.evalBefore)} → ${evalText(m.evalAfter)}';
        }
    }
    final tappable = !(mode == _Mode.game && m == null);
    return Semantics(
      liveRegion: true,
      button: tappable,
      hint: tappable ? 'Opens the full explanation' : null,
      child: Material(
        color: HColors.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(HRadius.card), side: const BorderSide(color: HColors.hairline)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: tappable ? onTap : null,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(HSpace.x3, HSpace.x3, HSpace.x3, HSpace.x3),
            child: Row(children: [
              leading,
              const SizedBox(width: HSpace.x3),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                  Row(children: [
                    Expanded(child: Text(headline, maxLines: 1, overflow: TextOverflow.ellipsis, style: HType.headline)),
                    if (trailing != null) ...[
                      const SizedBox(width: HSpace.x2),
                      Text(trailing, style: HType.caption.copyWith(color: HColors.textTertiary)),
                    ],
                  ]),
                  if (detail != null) ...[
                    const SizedBox(height: 2),
                    Text(detail, maxLines: detailLines, overflow: TextOverflow.ellipsis, style: HType.callout.copyWith(color: HColors.textSecondary, fontWeight: FontWeight.w400)),
                  ],
                ]),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

class _IconDisc extends StatelessWidget {
  const _IconDisc(this.icon);
  final IconData icon;

  @override
  Widget build(BuildContext context) => Container(
    width: 32,
    height: 32,
    decoration: const BoxDecoration(color: HColors.overlay, shape: BoxShape.circle),
    child: Icon(icon, size: 18, color: HColors.text),
  );
}

/// The expanded explanation: why, the best move and its line, live engine
/// lines while exploring.
class _CoachSheet extends StatelessWidget {
  const _CoachSheet({
    required this.mode,
    required this.move,
    required this.live,
    required this.livePosition,
    required this.evalText,
    required this.canBest,
    required this.canRetry,
    required this.onBest,
    required this.onRetry,
    this.level,
    this.habits,
  });

  /// The player's habits this move belongs to.
  final Widget? habits;

  final _Mode mode;
  final MoveReview? move;
  final LiveAnalysis? live;

  /// What people at the mover's rating play here (with the coach brain).
  final Widget? level;
  final Position livePosition;
  final String Function(Eval) evalText;
  final bool canBest, canRetry;
  final VoidCallback onBest, onRetry;

  @override
  Widget build(BuildContext context) {
    final m = move;
    if (mode == _Mode.explore) {
      final l = live;
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('Engine lines', style: HType.title2),
        const SizedBox(height: HSpace.x3),
        if (l == null || l.lines.isEmpty) Text('Thinking…', style: HType.body.copyWith(color: HColors.textSecondary)),
        if (l != null)
          for (final e in l.lines)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: HSpace.x2),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SizedBox(width: 64, child: Text(evalText(e.eval), style: HType.headline)),
                Expanded(child: Text(numberedLine(livePosition, sanLine(livePosition, e.pv, max: 10)), style: HType.body)),
              ]),
            ),
      ]);
    }
    if (m == null) return const SizedBox.shrink();
    final playedBest = m.bestUci == null || m.bestUci == m.uci;
    final rest = m.comment.startsWith(m.headline)
        ? m.comment.substring(m.headline.length).replaceFirst(RegExp(r'^[.!]\s*'), '')
        : m.comment;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        ClassBadge(m.moveClass, size: 36),
        const SizedBox(width: HSpace.x3),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(m.headline, style: HType.title2),
            Text('${numberedMove(m)} · ${evalText(m.evalBefore)} → ${evalText(m.evalAfter)}', style: HType.caption),
          ]),
        ),
      ]),
      if (rest.isNotEmpty) ...[
        const SizedBox(height: HSpace.x4),
        Text(rest, style: HType.body),
      ],
      if (!playedBest && m.bestLine.isNotEmpty && m.moveClass != MoveClass.book) ...[
        const SizedBox(height: HSpace.x5),
        const HOverline('Best line'),
        const SizedBox(height: HSpace.x2),
        Text(m.bestLine, style: HType.body.copyWith(color: HColors.textSecondary)),
      ],
      ?habits,
      ?level,
      const SizedBox(height: HSpace.x6),
      Row(children: [
        if (canBest && !playedBest) Expanded(child: HButton('Show best', icon: HIcons.play, kind: HButtonKind.ghost, onPressed: onBest)),
        if (canBest && !playedBest && canRetry) const SizedBox(width: HSpace.x3),
        if (canRetry) Expanded(child: HButton('Retry', icon: HIcons.retry, onPressed: onRetry)),
      ]),
    ]);
  }
}

/// The habits a move belongs to, and how many mistakes like it came before.
@visibleForTesting
List<({String key, String label, int before})> habitsAt(Habits habits, String game, int ply) => [
  for (final h in habits.habits)
    // Their mistakes are listed the latest first; one the blunder check
    // stopped is not the move that was played.
    if (h.moments.indexWhere((m) => m.game == game && m.ply == ply && !m.caught) case final i when i >= 0)
      (key: h.key, label: h.kind == HabitKind.missed ? h.label : '${h.label} (what this move allowed)', before: h.misses - 1 - i),
];

/// The habit a move worked against, by taking a chance the player tends to
/// miss.
@visibleForTesting
({String key, String title, String subtitle})? habitHeldAt(Habits habits, String game, int ply) {
  for (final h in habits.habits) {
    for (final t in h.taken) {
      if (t.game != game || t.ply != ply) continue;
      final noun = h.noun.replaceRange(0, 1, h.noun[0].toUpperCase());
      return (
        key: h.key,
        title: 'You took this chance',
        subtitle: t.streak == 1 ? '$noun: the first since you last missed one.' : '$noun: ${t.streak} chances in a row.',
      );
    }
  }
  return null;
}

class _HabitNotes extends ConsumerWidget {
  const _HabitNotes({required this.game, required this.ply, required this.onHabit, required this.onAlike});
  final String game;
  final int ply;
  final void Function(String key) onHabit;
  final void Function(Lookalike l) onAlike;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final habits = ref.watch(habitsProvider).value;
    final notes = habits == null ? const <({String key, String label, int before})>[] : habitsAt(habits, game, ply);
    final held = habits == null ? null : habitHeldAt(habits, game, ply);
    if (notes.isEmpty && held == null) return const SizedBox.shrink();
    final settings = ref.watch(settingsProvider);
    final alike = {for (final l in ref.watch(lookalikesProvider((game: game, ply: ply))).value ?? const <Lookalike>[]) l.key: l};
    return Padding(
      padding: const EdgeInsets.only(top: HSpace.x5),
      child: HGroup(label: 'One of your habits', children: [
        if (held != null)
          HRow(
            leading: const Icon(HIcons.check, size: 20, color: HColors.textSecondary),
            title: held.title,
            subtitle: held.subtitle,
            onTap: () => onHabit(held.key),
          ),
        for (final n in notes) ...[
          HRow(
            leading: const Icon(HIcons.repeat, size: 20, color: HColors.textSecondary),
            title: n.label,
            subtitle: switch (n.before) {
              0 => 'This was the first time.',
              1 => 'You had done this once before.',
              final k => 'You had done this $k times before.',
            },
            onTap: () => onHabit(n.key),
          ),
          if (alike[n.key] case final l?)
            HRow(
              leading: MiniBoard.fen(
                l.fen,
                orientation: l.fen.split(' ').elementAtOrNull(1) == 'b' ? Side.black : Side.white,
                theme: settings.boardTheme,
                pieceSet: settings.pieceSet,
                size: 44,
              ),
              title: 'Most like this one',
              subtitle: [
                'Move ${(l.ply + 1) ~/ 2}${l.opponent == null ? '' : ' against ${l.opponent}'}',
                relativeDate(DateTime.fromMillisecondsSinceEpoch(l.atMs.toInt())),
              ].join(' · '),
              onTap: () => onAlike(l),
            ),
        ],
      ]),
    );
  }
}

// ---------------------------------------------------------------------------
// Players

/// Name, rating, captured material and the clock at this move.
class PlayerStrip extends StatelessWidget {
  const PlayerStrip({
    super.key,
    required this.player,
    required this.side,
    required this.clock,
    required this.toMove,
    required this.board,
    required this.pieceSet,
  });

  final PlayerInfo player;
  final Side side;
  final Duration? clock;
  final bool toMove;
  final Board board;
  final int pieceSet;

  /// Grows with the system text size.
  static double heightFor(BuildContext context) => MediaQuery.textScalerOf(context).scale(40).clamp(40.0, 60.0);

  static const _start = {Role.pawn: 8, Role.knight: 2, Role.bishop: 2, Role.rook: 2, Role.queen: 1};
  static const _value = {Role.pawn: 1, Role.knight: 3, Role.bishop: 3, Role.rook: 5, Role.queen: 9};

  @override
  Widget build(BuildContext context) {
    final counts = {for (final s in Side.values) s: <Role, int>{}};
    for (final (_, p) in board.pieces) {
      counts[p.color]![p.role] = (counts[p.color]![p.role] ?? 0) + 1;
    }
    int material(Side s) => [for (final e in _value.entries) e.value * (counts[s]![e.key] ?? 0)].fold(0, (a, b) => a + b);
    final diff = material(side) - material(side.opposite);
    // Opponent pieces this side has taken.
    final taken = [
      for (final role in const [Role.queen, Role.rook, Role.bishop, Role.knight, Role.pawn])
        for (var i = 0; i < (_start[role]! - (counts[side.opposite]![role] ?? 0)).clamp(0, 8); i++) role,
    ];
    return SizedBox(
      height: heightFor(context),
      child: Row(children: [
        SideSwatch(side, size: 14),
        const SizedBox(width: HSpace.x2),
        Flexible(
          child: Text.rich(
            TextSpan(children: [
              TextSpan(text: playerName(player), style: HType.callout.copyWith(fontWeight: FontWeight.w600)),
              if (player.rating != null) TextSpan(text: '  ${player.rating}', style: HType.caption.copyWith(color: HColors.textTertiary)),
            ]),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        const SizedBox(width: HSpace.x2),
        if (taken.isNotEmpty)
          ExcludeSemantics(
            child: SizedBox(
              height: 16,
              width: 10.0 * taken.length + 6,
              child: Stack(children: [
                for (var i = 0; i < taken.length; i++)
                  Positioned(
                    left: i * 10.0,
                    child: PieceView(Piece(color: side.opposite, role: taken[i]), set: pieceSet, size: 16),
                  ),
              ]),
            ),
          ),
        if (diff > 0) Text(' +$diff', style: HType.caption.copyWith(color: HColors.textSecondary)),
        const Spacer(),
        if (clock != null)
          Semantics(
            label: '${sideName(side)} clock ${formatClock(clock!)}',
            excludeSemantics: true,
            child: AnimatedContainer(
              duration: HMotion.of(context, const Duration(milliseconds: 160)),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: toMove ? HColors.text : HColors.surface,
                borderRadius: BorderRadius.circular(HRadius.chip),
                border: Border.all(color: toMove ? HColors.text : HColors.hairline),
              ),
              child: Text(
                formatClock(clock!),
                style: HType.callout.copyWith(fontWeight: FontWeight.w600, color: toMove ? HColors.onPrimary : HColors.textSecondary),
              ),
            ),
          ),
      ]),
    );
  }
}

// ---------------------------------------------------------------------------
// Controls

class _KeyStepper extends StatelessWidget {
  const _KeyStepper({required this.onPrev, required this.onNext});
  final VoidCallback? onPrev, onNext;

  @override
  Widget build(BuildContext context) => Container(
    height: 36,
    decoration: BoxDecoration(
      color: HColors.surface,
      borderRadius: BorderRadius.circular(18),
      border: Border.all(color: HColors.hairline),
    ),
    child: Row(mainAxisSize: MainAxisSize.min, children: [
      _stepButton(HIcons.back, 'Previous key move', onPrev),
      const Icon(HIcons.starFill, size: 14, color: HColors.textSecondary),
      _stepButton(HIcons.forward, 'Next key move', onNext),
    ]),
  );

  Widget _stepButton(IconData icon, String tooltip, VoidCallback? onTap) => Tooltip(
    message: tooltip,
    child: Semantics(
      button: true,
      enabled: onTap != null,
      label: tooltip,
      excludeSemantics: true,
      child: InkResponse(
        onTap: onTap,
        radius: 20,
        child: SizedBox(
          width: 40,
          height: 36,
          child: Icon(icon, size: 16, color: onTap == null ? HColors.textTertiary.withValues(alpha: 0.5) : HColors.text),
        ),
      ),
    ),
  );
}

class _ActionRow extends StatelessWidget {
  const _ActionRow({
    required this.mode,
    required this.canBack,
    required this.canBest,
    required this.canRetry,
    required this.nextLabel,
    required this.onBack,
    required this.onBest,
    required this.onRetry,
    required this.onNext,
    required this.onBackToGame,
  });

  final _Mode mode;
  final bool canBack, canBest, canRetry;
  final String nextLabel;
  final VoidCallback onBack, onBest, onRetry, onNext, onBackToGame;

  @override
  Widget build(BuildContext context) {
    final back = SizedBox(
      width: 52,
      child: HButton('', icon: HIcons.back, kind: HButtonKind.ghost, semanticLabel: 'Previous move', onPressed: canBack ? onBack : null),
    );
    if (mode != _Mode.game) {
      return LayoutBuilder(builder: (context, c) {
        final icons = c.maxWidth >= MediaQuery.textScalerOf(context).scale(440);
        return Row(children: [
          back,
          const SizedBox(width: HSpace.x2),
          if (mode == _Mode.retry && canBest) ...[
            Expanded(child: HButton('Show answer', icon: icons ? HIcons.eye : null, kind: HButtonKind.ghost, onPressed: onBest)),
            const SizedBox(width: HSpace.x2),
          ],
          Expanded(child: HButton('Back to game', icon: icons ? HIcons.undo : null, onPressed: onBackToGame)),
        ]);
      });
    }
    return LayoutBuilder(builder: (context, c) {
      // Icons only when the ghost buttons have room for them.
      final icons = c.maxWidth >= MediaQuery.textScalerOf(context).scale(420);
      // With large text the three buttons share the row equally.
      final large = MediaQuery.textScalerOf(context).scale(10) > 12;
      return Row(children: [
        back,
        const SizedBox(width: HSpace.x2),
        Expanded(flex: 4, child: HButton('Best', icon: icons ? HIcons.star : null, kind: HButtonKind.ghost, onPressed: canBest ? onBest : null)),
        const SizedBox(width: HSpace.x2),
        Expanded(flex: 4, child: HButton('Retry', icon: icons ? HIcons.retry : null, kind: HButtonKind.ghost, onPressed: canRetry ? onRetry : null)),
        const SizedBox(width: HSpace.x2),
        Expanded(flex: large ? 4 : 5, child: HButton(nextLabel, expand: true, onPressed: onNext)),
      ]);
    });
  }
}

class _MoveStrip extends StatelessWidget {
  const _MoveStrip({
    required this.review,
    required this.game,
    required this.keyPlies,
    required this.selected,
    required this.controller,
    required this.itemWidth,
    required this.onTap,
  });

  final GameReview review;
  final ImportedGame game;
  final Set<int> keyPlies;
  final int selected;
  final ScrollController controller;
  final double itemWidth;
  final void Function(int ply) onTap;

  static const _marked = {
    MoveClass.brilliant,
    MoveClass.great,
    MoveClass.inaccuracy,
    MoveClass.mistake,
    MoveClass.miss,
    MoveClass.blunder,
  };

  @override
  Widget build(BuildContext context) => ListView.builder(
    controller: controller,
    scrollDirection: Axis.horizontal,
    padding: EdgeInsets.symmetric(horizontal: HSpace.margin(context) - 4),
    itemCount: game.plies.length,
    itemExtent: itemWidth,
    itemBuilder: (context, i) {
      final ply = i + 1;
      final m = review.moves[i];
      final gp = game.plies[i];
      final active = ply == selected;
      final key = keyPlies.contains(ply);
      return Semantics(
        button: true,
        selected: active,
        label: '${spokenMove(gp, m.moveClass)}${key ? ', key move' : ''}',
        excludeSemantics: true,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2),
          child: Material(
            color: active ? HColors.overlay : Colors.transparent,
            borderRadius: BorderRadius.circular(HRadius.chip),
            child: InkWell(
              borderRadius: BorderRadius.circular(HRadius.chip),
              onTap: () => onTap(ply),
              child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                if (_marked.contains(m.moveClass)) ...[ClassDot(m.moveClass, size: 7), const SizedBox(width: 5)],
                Flexible(
                  child: Text.rich(
                    TextSpan(children: [
                      if (gp.side == Side.white) TextSpan(text: '${gp.moveNumber}.', style: HType.caption.copyWith(color: HColors.textTertiary)),
                      TextSpan(
                        text: gp.san,
                        style: HType.callout.copyWith(
                          color: active ? HColors.text : HColors.textSecondary,
                          fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                        ),
                      ),
                    ]),
                    overflow: TextOverflow.fade,
                    softWrap: false,
                  ),
                ),
                if (key) ...[const SizedBox(width: 3), const Icon(HIcons.starFill, size: 9, color: HColors.textTertiary)],
              ]),
            ),
          ),
        ),
      );
    },
  );
}
