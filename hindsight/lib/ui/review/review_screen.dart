import 'dart:async';
import 'dart:math' as math;

import 'package:dartchess/dartchess.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:review_core/review_core.dart';

import '../../audio/sounds.dart';
import '../../coach/coach_providers.dart';
import '../../coach/coach_service.dart' show HabitKind, Habits, Lookalike;
import '../../coach/line_words.dart';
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
import '../widgets/board_frame.dart';
import '../widgets/eval_widgets.dart';
import 'at_your_level.dart';
import 'engine_lines.dart';
import 'explore_engine.dart';

enum _Mode {
  game,

  /// The player's own moves, with the engine watching.
  explore,

  /// A line of the engine's, a move at a time.
  line,
  retry,
}

/// Move-by-move review. The coach stays on top and says what each move did;
/// the board takes the full width, its squares tinted by the verdict; the
/// moves and the graph (or the engine's lines) are below it, and a bar with
/// Best, Retry, Follow-up and Next at the bottom. Dragging a piece explores
/// with the engine.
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

  /// The engine's line being walked through, what it shows and its worth.
  List<NormalMove> _full = [];
  String _lineTitle = '';
  Eval? _lineEval;

  /// Retry: the piece to move is marked.
  bool _hinted = false;
  late final ExploreEngine _engine = ExploreEngine(ref)
    ..onUpdate = (a) {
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
    _lifecycle = AppLifecycleListener(
      onHide: _engine.stop,
      onShow: () {
        if (_mode == _Mode.explore) _analyseLine();
      },
    );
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
        final earned = await coach.markReviewed(s.id);
        if (earned == null || !mounted) return;
        refreshCoach(ref);
        if (await ref.read(badgesShownProvider.future) && mounted) {
          final xp = earned.xp.toInt();
          _say(SnackBar(content: Text(xp > 0 ? 'Reviewed to the end. +$xp XP' : 'Reviewed to the end.')));
        }
      } else if (await coach.reviewOpen(s.id) && mounted) {
        _say(
          SnackBar(
            content: Text(
              left.length == 1
                  ? 'One mistake of yours is left to try again.'
                  : '${left.length} mistakes of yours are left to try again.',
            ),
            action: SnackBarAction(
              label: 'Show',
              onPressed: () {
                if (mounted) _go(left.first, sound: false);
              },
            ),
          ),
        );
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
    final offset = ((_ply - 1) * _itemWidth - _moveList.position.viewportDimension / 2 + _itemWidth / 2).clamp(
      0.0,
      _moveList.position.maxScrollExtent,
    );
    if (animate && !HMotion.reduced(context)) {
      _moveList.animateTo(offset, duration: const Duration(milliseconds: 220), curve: Curves.easeOutCubic);
    } else {
      _moveList.jumpTo(offset);
    }
  }

  void _leaveLine() {
    _full = [];
    _hinted = false;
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
      // From a line of the engine's, go on from what is on the board.
      if (_mode != _Mode.line) {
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

  // ---- The engine's lines -------------------------------------------------

  bool _canBest(ReviewSession s) => _ply > 0 && (s.analysis.at(_ply - 1)?.lines.isNotEmpty ?? false);
  bool _canFollow(ReviewSession s) => _ply > 0 && (s.analysis.at(_ply)?.lines.isNotEmpty ?? false);

  /// The best move instead of the one played, and what comes of it.
  void _showBest() => _walk(_ply - 1, 'Best', _session.analysis.at(_ply - 1)?.lines.firstOrNull);

  /// What the move played leads to.
  void _showFollowUp() => _walk(_ply, 'What follows', _session.analysis.at(_ply)?.lines.firstOrNull);

  /// Puts a line on the board to step through, its first move played.
  void _walk(int base, String title, EngineLine? line) {
    if (base < 0 || line == null) return;
    final moves = <NormalMove>[];
    var p = _session.game.positions[base];
    for (final uci in line.pv.take(10)) {
      final m = parseUciMove(p, uci);
      if (m == null) break;
      moves.add(m);
      p = p.play(m);
    }
    if (moves.isEmpty) return;
    _leaveLine();
    _mode = _Mode.line;
    _base = base;
    _full = moves;
    _lineTitle = title;
    _lineEval = line.eval;
    _lineForward();
  }

  void _lineForward() {
    if (_line.length >= _full.length) return;
    final move = _full[_line.length];
    if (_settings.sound) {
      _linePosition().board.pieceAt(move.to) != null ? Sounds.instance.capture() : Sounds.instance.move();
    }
    Haptics.step();
    setState(() => _line = [..._line, move]);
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
      _hinted = false;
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
          answer = PositionEval(
            eval: eval,
            lines: [
              EngineLine(uci: reply, eval: eval, pv: [reply, ...rest]),
            ],
          );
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
    if (_mode == _Mode.line) return;
    final session = _session;
    showHSheet<void>(
      context,
      builder: (sheet) => _CoachSheet(
        mode: _mode,
        move: m,
        live: _live,
        livePosition: _mode == _Mode.game ? game.positions[_ply] : _linePosition(),
        evalText: (e) => evalLabel(e, settings.evalFormat, config),
        canBest: _canBest(session),
        canRetry: m != null && m.moveClass.canRetry,
        habits: m == null || _mode != _Mode.game
            ? null
            : _HabitNotes(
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
          (final m?, final rating?) when _mode == _Mode.game && m.moveClass != MoveClass.book => AtYourLevel(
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
      ),
    );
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
        appBar: AppBar(
          leading: HIconButton(HIcons.back, tooltip: 'Back', onPressed: () => Navigator.maybePop(context)),
        ),
        body: Center(
          child: failed
              ? Padding(
                  padding: const EdgeInsets.all(HSpace.x8),
                  child: Text(
                    'This review could not be opened. ${s.error ?? ''}',
                    style: HType.body,
                    textAlign: TextAlign.center,
                  ),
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

    final showArrow =
        !inLine &&
        settings.autoBestArrow &&
        move != null &&
        move.bestUci != null &&
        move.bestUci != move.uci &&
        !{
          MoveClass.best,
          MoveClass.book,
          MoveClass.forced,
          MoveClass.brilliant,
          MoveClass.great,
        }.contains(move.moveClass);
    final arrows = <BoardArrow>[];
    if (showArrow) {
      final bm = parseUciMove(game.positions[_ply - 1], move.bestUci!);
      if (bm != null) arrows.add(BoardArrow(bm.from, _displayTo(game.positions[_ply - 1], bm)));
    }
    if (_mode == _Mode.line && _line.length < _full.length) {
      final next = _full[_line.length];
      arrows.add(BoardArrow(next.from, _displayTo(position, next), color: HColors.exploreArrow));
    }
    if (_mode == _Mode.explore && _live != null && _live!.lines.isNotEmpty) {
      final bm = parseUciMove(position, _live!.lines.first.uci);
      if (bm != null) arrows.add(BoardArrow(bm.from, _displayTo(position, bm), color: HColors.exploreArrow));
    }

    final evalNow = switch (_mode) {
      _Mode.game => review.evals[_ply],
      _Mode.line => _lineEval ?? review.evals[_base],
      _ => _live?.eval ?? review.evals[_base],
    };
    final hint = _mode == _Mode.retry && _hinted && _line.isEmpty && move?.bestUci != null
        ? parseUciMove(position, move!.bestUci!)
        : null;

    final board = ChessBoard(
      position: position,
      orientation: orientation,
      theme: settings.boardTheme,
      pieceSet: settings.pieceSet,
      coordinates: settings.coordinates,
      lastMove: lastMove,
      // The verdict on the squares themselves, as well as on the badge.
      lastMoveColor: !inLine && move != null && settings.badgesOnBoard
          ? HColors.ofClass(move.moveClass).withValues(alpha: 0.55)
          : null,
      marks: [?hint?.from],
      arrows: arrows,
      animate: !HMotion.reduced(context),
      badge: !inLine && settings.badgesOnBoard && move != null
          ? BoardBadge(_displayTo(game.positions[_ply - 1], game.plies[_ply - 1].move), move.moveClass, key: _ply)
          : null,
      onMove: _mode == _Mode.retry && _line.isNotEmpty ? null : _onBoardMove,
      onLongPress: () => setState(() => _orientation = orientation.opposite),
      semanticLabel: _ply == 0
          ? 'Starting position'
          : 'Position after ${game.plies[_ply - 1].numberedSan}, ${sideName(position.turn)} to move',
    );
    PlayerStrip strip(Side side) => PlayerStrip(
      player: game.player(side),
      side: side,
      clock: _clockAt(side),
      toMove: position.turn == side,
      board: position.board,
      pieceSet: settings.pieceSet,
    );

    Widget coachFor({bool fill = true}) => _CoachStrip(
      key: ValueKey(('coach', _mode, _ply)),
      fill: fill,
      mode: _mode,
      move: move,
      openingTitle: review.opening.opening == null ? null : review.opening.title,
      live: _live,
      line: _line,
      linePosition: inLine ? game.positions[_base] : null,
      full: _full,
      lineTitle: _lineTitle,
      lineEval: _lineEval,
      hinted: _hinted,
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

    final toGame = ToolItem(HIcons.undo, 'To game', _backToGame);
    final next = ToolItem(HIcons.forward, atEnd ? 'Done' : 'Next', () => _next(review, game), strong: true);
    final actions = BoardToolbar(switch (_mode) {
      _Mode.game => [
        ToolItem(
          HIcons.back,
          'Back',
          _ply > 0 ? () => _go(widget.keyMovesOnly ? (prevKey ?? 0) : _ply - 1, sound: false) : null,
        ),
        ToolItem(HIcons.star, 'Best', _canBest(s) ? _showBest : null),
        ToolItem(HIcons.retry, 'Retry', move != null && move.moveClass.canRetry ? _startRetry : null),
        ToolItem(HIcons.followUp, 'Follow-up', _canFollow(s) ? _showFollowUp : null),
        next,
      ],
      _Mode.line => [
        toGame,
        ToolItem(HIcons.back, 'Back', _lineBack),
        _line.length < _full.length
            ? ToolItem(HIcons.forward, 'Forward', _lineForward, strong: true)
            : ToolItem(HIcons.check, 'Got it', _backToGame, strong: true),
      ],
      _Mode.explore => [toGame, ToolItem(HIcons.back, 'Back', _lineBack)],
      _Mode.retry when _retryCorrect == true => [toGame, next],
      _Mode.retry => [
        toGame,
        ToolItem(
          HIcons.lightbulb,
          'Hint',
          _hinted || _line.isNotEmpty || move?.bestUci == null ? null : () => setState(() => _hinted = true),
        ),
        ToolItem(HIcons.eye, 'Answer', _canBest(s) ? _showBest : null),
      ],
    });

    // The engine's best lines from what is on the board.
    final lines = switch (_mode) {
      _Mode.explore => _live?.lines ?? const <EngineLine>[],
      _Mode.game => s.analysis.at(_ply)?.lines ?? const <EngineLine>[],
      _ => const <EngineLine>[],
    };
    final showLines = _mode == _Mode.explore || (_mode == _Mode.game && settings.reviewEngine);
    final graph = EvalGraph(
      evals: review.evals,
      classes: [for (final m in review.moves) m.moveClass],
      selectedPly: inLine ? _base : _ply,
      height: double.infinity,
      radius: 10,
      onSelect: (p) => _go(p, sound: false),
    );
    final under = showLines
        ? EngineLines(
            lines: lines,
            position: position,
            evalText: evalText,
            error: _mode == _Mode.explore ? _live?.error : null,
            depth: _mode == _Mode.explore ? _live?.depth : s.analysis.at(_ply)?.depth,
            onTap: _mode == _Mode.game ? (l) => _walk(_ply, 'The engine\'s line', l) : null,
          )
        : graph;

    final moveList = _MoveStrip(
      review: review,
      game: game,
      keyPlies: keys.toSet(),
      selected: inLine ? -1 : _ply,
      controller: _moveList,
      itemWidth: _itemWidth,
      onTap: (p) => _go(p, sound: false),
    );

    final movesRow = Row(
      children: [
        Expanded(child: moveList),
        HIconButton(
          HIcons.cpu,
          tooltip: settings.reviewEngine ? 'Show the graph' : 'Show the engine\'s lines',
          color: settings.reviewEngine ? HColors.accent : HColors.textTertiary,
          onPressed: () => ref.read(settingsProvider.notifier).update((x) => x.copyWith(reviewEngine: !x.reviewEngine)),
        ),
        const SizedBox(width: HSpace.x1),
      ],
    );

    final keyIndex = keys.indexOf(_ply);
    final title = _mode == _Mode.explore
        ? 'Exploring'
        : _mode == _Mode.line
        ? _lineTitle
        : _mode == _Mode.retry
        ? 'Try again'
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
          _mode == _Mode.line ? _lineForward() : _go(_ply + 1);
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
              icon: Icon(HIcons.more, color: HColors.text),
              onSelected: (v) {
                if (v == 'flip') setState(() => _orientation = orientation.opposite);
                if (v == 'first') _go(0, sound: false);
                if (v == 'last') _go(game.plies.length, sound: false);
                if (v == 'settings') {
                  Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const SettingsScreen()));
                }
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
                ? Semantics(
                    label: s.progress?.label ?? 'Refining analysis',
                    child: LinearProgressIndicator(value: s.progress?.fraction, minHeight: 2),
                  )
                : const SizedBox(height: 2),
          ),
        ),
        body: LayoutBuilder(
          builder: (context, c) {
            final stripHeight = PlayerStrip.heightFor(context);
            final landscape = c.maxWidth > c.maxHeight && c.maxWidth >= 640;
            if (landscape) {
              final side = (c.maxHeight - 2 * stripHeight).clamp(200.0, c.maxWidth * 0.56);
              return SafeArea(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const SizedBox(width: HSpace.x4),
                    SizedBox(
                      width: side + 14,
                      child: Column(
                        children: [
                          strip(orientation.opposite),
                          SizedBox(
                            height: side,
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                EvalBar(eval: evalNow, config: config, orientation: orientation),
                                const SizedBox(width: 6),
                                Expanded(child: board),
                              ],
                            ),
                          ),
                          strip(orientation),
                        ],
                      ),
                    ),
                    const SizedBox(width: HSpace.x4),
                    Expanded(
                      child: Column(
                        children: [
                          const SizedBox(height: HSpace.x2),
                          Expanded(child: SingleChildScrollView(child: _coachSwitcher(coachFor(fill: false)))),
                          SizedBox(height: _listHeight, child: movesRow),
                          SizedBox(height: 84, child: under),
                          const SizedBox(height: HSpace.x2),
                          actions,
                        ],
                      ),
                    ),
                    const SizedBox(width: HSpace.x4),
                  ],
                ),
              );
            }
            return Column(
              children: [
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, b) {
                      const evalHeight = 18.0;
                      final scale = MediaQuery.textScalerOf(context).scale(100) / 100;
                      final coachMin = 104 * scale.clamp(1.0, 1.5);
                      final fixed = 2 * stripHeight + evalHeight + _listHeight + HSpace.x2;
                      // The full width where the screen is tall enough for the coach too.
                      final side = math.min(b.maxWidth, b.maxHeight - fixed - coachMin).clamp(120.0, 720.0);
                      final rest = b.maxHeight - fixed - side;
                      // What is left goes to the coach first, then to the graph.
                      final underHeight = rest < coachMin + 52 ? 0.0 : (rest - coachMin * 1.25).clamp(48.0, 96.0);
                      final coachHeight = math.max(0.0, rest - underHeight);
                      return Column(
                        children: [
                          SizedBox(
                            height: coachHeight,
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(HSpace.x3, HSpace.x1, HSpace.x3, HSpace.x1),
                              child: GestureDetector(
                                behavior: HitTestBehavior.translucent,
                                onHorizontalDragEnd: (d) {
                                  final v = d.primaryVelocity ?? 0;
                                  if (v < -200) _mode == _Mode.line ? _lineForward() : _next(review, game);
                                  if (v > 200) inLine ? _lineBack() : _go(_ply - 1, sound: false);
                                },
                                child: _coachSwitcher(coachFor()),
                              ),
                            ),
                          ),
                          SizedBox(width: side, child: strip(orientation.opposite)),
                          SizedBox(
                            width: side,
                            height: evalHeight,
                            child: EvalStrip(
                              eval: evalNow,
                              config: config,
                              text: evalText(evalNow),
                              height: evalHeight,
                            ),
                          ),
                          SizedBox.square(dimension: side, child: board),
                          SizedBox(width: side, child: strip(orientation)),
                          SizedBox(height: _listHeight, child: movesRow),
                          if (underHeight > 0)
                            Padding(
                              padding: const EdgeInsets.fromLTRB(HSpace.x3, HSpace.x1, HSpace.x3, HSpace.x1),
                              child: SizedBox(height: underHeight, child: under),
                            )
                          else
                            const SizedBox(height: HSpace.x2),
                        ],
                      );
                    },
                  ),
                ),
                actions,
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _coachSwitcher(Widget coach) => AnimatedSwitcher(
    duration: HMotion.of(context, HMotion.coach),
    switchInCurve: Curves.easeOutCubic,
    transitionBuilder: (child, a) => FadeTransition(
      opacity: a,
      child: SlideTransition(
        position: Tween(begin: const Offset(0, 0.08), end: Offset.zero).animate(a),
        child: child,
      ),
    ),
    layoutBuilder: (current, previous) =>
        Stack(alignment: Alignment.topCenter, fit: StackFit.passthrough, children: [...previous, ?current]),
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
    required this.full,
    required this.lineTitle,
    required this.lineEval,
    required this.hinted,
    this.fill = true,
  });

  /// The engine's line being walked through ([line] is how far).
  final List<NormalMove> full;
  final String lineTitle;
  final Eval? lineEval;
  final bool hinted;

  final _Mode mode;
  final MoveReview? move;
  final String? openingTitle;

  /// Takes the height it is given and scrolls inside it.
  final bool fill;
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
        headline = l?.eval == null ? 'Your own line' : standingInWords(l!.eval!);
        detail =
            l?.error ??
            (l == null || l.lines.isEmpty
                ? 'Thinking…'
                : 'Best now: ${numberedLine(livePosition, sanLine(livePosition, l.lines.first.pv, max: 5))}');
      case _Mode.line:
        leading = lineTitle == 'Best' ? const ClassBadge(MoveClass.best, size: 32) : const _IconDisc(HIcons.followUp);
        var before = linePosition!;
        for (final x in line.take(math.max(0, line.length - 1))) {
          before = before.play(x);
        }
        headline = line.isEmpty ? lineTitle : numberedLine(before, [before.makeSan(line.last).$2]);
        final last = line.length == full.length;
        detail = [
          if (line.isEmpty) 'Forward plays the line, a move at a time.' else moveInWords(before, line.last),
          if (last && lineEval != null) standingInWords(lineEval!),
        ].join(' ');
        trailing = '${line.length} of ${full.length}';
      case _Mode.retry:
        leading = retryCorrect == true ? const ClassBadge(MoveClass.best, size: 32) : const _IconDisc(HIcons.retry);
        headline = retryCorrect == true ? 'That is the move' : 'Find a better move for ${sideName(m!.side)}';
        detail =
            retryMessage ??
            (hinted && m?.bestUci != null
                ? 'Move the ${roleName(livePosition.board.pieceAt(Square.fromName(m!.bestUci!.substring(0, 2)))?.role ?? Role.pawn)} that is marked.'
                : 'Play it on the board. Instead of ${m!.san}, what would you do?');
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
    final tappable = mode != _Mode.line && !(mode == _Mode.game && m == null);
    final text = detail == null
        ? const SizedBox.shrink()
        : Text(detail, style: HType.body.copyWith(color: HColors.textSecondary));
    return Semantics(
      liveRegion: true,
      button: tappable,
      hint: tappable ? 'Opens the full explanation' : null,
      child: Material(
        color: HColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(HRadius.card),
          side: BorderSide(color: HColors.hairline),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: tappable ? onTap : null,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(HSpace.x3, HSpace.x3, HSpace.x3, 0),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                leading,
                const SizedBox(width: HSpace.x3),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: fill ? MainAxisSize.max : MainAxisSize.min,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Text(headline, maxLines: 2, overflow: TextOverflow.ellipsis, style: HType.headline),
                          ),
                          if (trailing != null) ...[
                            const SizedBox(width: HSpace.x2),
                            Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: Text(trailing, style: HType.caption.copyWith(color: HColors.textTertiary)),
                            ),
                          ],
                          if (tappable && mode == _Mode.game) ...[
                            const SizedBox(width: HSpace.x1),
                            Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: Icon(HIcons.info, size: 16, color: HColors.textTertiary),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 2),
                      if (fill)
                        Expanded(
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.only(bottom: HSpace.x3),
                            child: SizedBox(width: double.infinity, child: text),
                          ),
                        )
                      else
                        Padding(
                          padding: const EdgeInsets.only(bottom: HSpace.x3),
                          child: text,
                        ),
                    ],
                  ),
                ),
              ],
            ),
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
    decoration: BoxDecoration(color: HColors.accentSoft, shape: BoxShape.circle),
    child: Icon(icon, size: 18, color: HColors.accent),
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
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Engine lines', style: HType.title2),
          const SizedBox(height: HSpace.x3),
          if (l == null || l.lines.isEmpty) Text('Thinking…', style: HType.body.copyWith(color: HColors.textSecondary)),
          if (l != null)
            for (final e in l.lines)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: HSpace.x2),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(width: 64, child: Text(evalText(e.eval), style: HType.headline)),
                    Expanded(
                      child: Text(numberedLine(livePosition, sanLine(livePosition, e.pv, max: 10)), style: HType.body),
                    ),
                  ],
                ),
              ),
        ],
      );
    }
    if (m == null) return const SizedBox.shrink();
    final playedBest = m.bestUci == null || m.bestUci == m.uci;
    final rest = m.comment.startsWith(m.headline)
        ? m.comment.substring(m.headline.length).replaceFirst(RegExp(r'^[.!]\s*'), '')
        : m.comment;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            ClassBadge(m.moveClass, size: 36),
            const SizedBox(width: HSpace.x3),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(m.headline, style: HType.title2),
                  Text(
                    '${numberedMove(m)} · ${evalText(m.evalBefore)} → ${evalText(m.evalAfter)}',
                    style: HType.caption,
                  ),
                ],
              ),
            ),
          ],
        ),
        if (rest.isNotEmpty) ...[const SizedBox(height: HSpace.x4), Text(rest, style: HType.body)],
        if (!playedBest && m.bestLine.isNotEmpty && m.moveClass != MoveClass.book) ...[
          const SizedBox(height: HSpace.x5),
          const HOverline('Best line'),
          const SizedBox(height: HSpace.x2),
          Text(m.bestLine, style: HType.body.copyWith(color: HColors.textSecondary)),
        ],
        ?habits,
        ?level,
        const SizedBox(height: HSpace.x6),
        Row(
          children: [
            if (canBest && !playedBest)
              Expanded(
                child: HButton('Show best', icon: HIcons.play, kind: HButtonKind.ghost, onPressed: onBest),
              ),
            if (canBest && !playedBest && canRetry) const SizedBox(width: HSpace.x3),
            if (canRetry)
              Expanded(
                child: HButton('Retry', icon: HIcons.retry, onPressed: onRetry),
              ),
          ],
        ),
      ],
    );
  }
}

/// The habits a move belongs to, and how many mistakes like it came before.
@visibleForTesting
List<({String key, String label, int before})> habitsAt(Habits habits, String game, int ply) => [
  for (final h in habits.habits)
    // Their mistakes are listed the latest first; one the blunder check
    // stopped is not the move that was played.
    if (h.moments.indexWhere((m) => m.game == game && m.ply == ply && !m.caught) case final i when i >= 0)
      (
        key: h.key,
        label: h.kind == HabitKind.missed ? h.label : '${h.label} (what this move allowed)',
        before: h.misses - 1 - i,
      ),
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
        subtitle: t.streak == 1
            ? '$noun: the first since you last missed one.'
            : '$noun: ${t.streak} chances in a row.',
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
    final alike = {
      for (final l in ref.watch(lookalikesProvider((game: game, ply: ply))).value ?? const <Lookalike>[]) l.key: l,
    };
    return Padding(
      padding: const EdgeInsets.only(top: HSpace.x5),
      child: HGroup(
        label: 'One of your habits',
        children: [
          if (held != null)
            HRow(
              leading: Icon(HIcons.check, size: 20, color: HColors.textSecondary),
              title: held.title,
              subtitle: held.subtitle,
              onTap: () => onHabit(held.key),
            ),
          for (final n in notes) ...[
            HRow(
              leading: Icon(HIcons.repeat, size: 20, color: HColors.textSecondary),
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
        ],
      ),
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
  static double heightFor(BuildContext context) => MediaQuery.textScalerOf(context).scale(42).clamp(42.0, 62.0);

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: heightFor(context),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: HSpace.x3),
        child: Row(
          children: [
            SideSwatch(side, size: 14),
            const SizedBox(width: HSpace.x2),
            Expanded(
              child: Row(
                children: [
                  Flexible(
                    child: Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(
                            text: playerName(player),
                            style: HType.callout.copyWith(fontWeight: FontWeight.w600),
                          ),
                          // The app's own bots carry their rating in the name.
                          if (player.rating != null && !player.name.endsWith('${player.rating}'))
                            TextSpan(
                              text: '  ${player.rating}',
                              style: HType.caption.copyWith(color: HColors.textTertiary),
                            ),
                        ],
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: HSpace.x2),
                  CapturedPieces(board: board, side: side, pieceSet: pieceSet),
                ],
              ),
            ),
            if (clock != null)
              Semantics(
                label: '${sideName(side)} clock ${formatClock(clock!)}',
                excludeSemantics: true,
                child: AnimatedContainer(
                  duration: HMotion.of(context, const Duration(milliseconds: 160)),
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: toMove ? HColors.primary : HColors.raised,
                    borderRadius: BorderRadius.circular(HRadius.chip),
                    border: Border.all(color: toMove ? HColors.primary : HColors.hairline),
                  ),
                  child: Text(
                    formatClock(clock!),
                    style: HType.callout.copyWith(
                      fontWeight: FontWeight.w600,
                      color: toMove ? HColors.onPrimary : HColors.textSecondary,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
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
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _stepButton(HIcons.back, 'Previous key move', onPrev),
        Icon(HIcons.starFill, size: 14, color: HColors.textSecondary),
        _stepButton(HIcons.forward, 'Next key move', onNext),
      ],
    ),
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
          child: Icon(
            icon,
            size: 16,
            color: onTap == null ? HColors.textTertiary.withValues(alpha: 0.5) : HColors.text,
          ),
        ),
      ),
    ),
  );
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
            color: active ? HColors.accentSoft : Colors.transparent,
            borderRadius: BorderRadius.circular(HRadius.chip),
            child: InkWell(
              borderRadius: BorderRadius.circular(HRadius.chip),
              onTap: () => onTap(ply),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (_marked.contains(m.moveClass)) ...[ClassDot(m.moveClass, size: 7), const SizedBox(width: 5)],
                  Flexible(
                    child: Text.rich(
                      TextSpan(
                        children: [
                          if (gp.side == Side.white)
                            TextSpan(
                              text: '${gp.moveNumber}.',
                              style: HType.caption.copyWith(color: HColors.textTertiary),
                            ),
                          TextSpan(
                            text: gp.san,
                            style: HType.callout.copyWith(
                              color: active ? HColors.accent : HColors.textSecondary,
                              fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                      overflow: TextOverflow.fade,
                      softWrap: false,
                    ),
                  ),
                  if (key) ...[const SizedBox(width: 3), Icon(HIcons.starFill, size: 9, color: HColors.textTertiary)],
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}
