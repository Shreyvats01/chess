import 'dart:async';
import 'dart:math' as math;

import 'package:dartchess/dartchess.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../audio/sounds.dart';
import '../../coach/coach_providers.dart';
import '../../coach/coach_service.dart';
import '../../coach/puzzle_controller.dart';
import '../../coach/refuter.dart';
import '../../design/design.dart';
import '../../ml/mind_service.dart';
import '../../settings/settings_controller.dart';
import '../badges/moments.dart';
import '../widgets/board/chess_board.dart';
import 'concept_view.dart';
import 'drill_widgets.dart';
import 'hand_over.dart';
import 'question_view.dart';
import 'recap.dart';
import 'rush.dart';

/// Where a run of drills comes from.
sealed class DrillSource {
  const DrillSource(this.title);
  final String title;
}

/// Today's session, or a lesson from the path.
class SessionDrills extends DrillSource {
  const SessionDrills(this.id, super.title);
  final int id;
}

/// Free training in one mode.
class TrainDrills extends DrillSource {
  const TrainDrills(this.kind, super.title, {this.key});
  final TrainKind kind;
  final String? key;
}

/// A fixed list (a game's mistakes).
class ListDrills extends DrillSource {
  const ListDrills(this.drills, super.title);
  final List<Drill> drills;
}

/// Puzzle Rush: three minutes, three strikes, puzzles getting harder.
class RushDrills extends DrillSource {
  const RushDrills() : super('Puzzle Rush');
}

/// Plays drills one after another: puzzles, positions from your games,
/// lesson cards and worked examples. Each result goes to the coach.
class DrillScreen extends ConsumerStatefulWidget {
  const DrillScreen({super.key, required this.source});
  final DrillSource source;

  @override
  ConsumerState<DrillScreen> createState() => _DrillScreenState();
}

class _DrillScreenState extends ConsumerState<DrillScreen> {
  Drill? _drill;
  PuzzleController? _puzzle;
  DrillFeedback? _feedback;
  Object? _error;
  bool _loading = true;
  bool _finished = false;
  bool _recording = false;
  int _listIndex = 0;
  final _watch = Stopwatch();

  final _run = RunTally();

  /// How things stood when the run began.
  Standing _before = (today: null, quests: null);

  /// What the session had earned by then: it may have been left half done.
  int? _xpBefore;

  // Rush.
  int _lives = rushLives;
  RushClock? _clock;
  AppLifecycleListener? _lifecycle;
  bool get _rush => widget.source is RushDrills;

  CoachService get _coach => ref.read(coachProvider);
  bool get _sound => ref.read(settingsProvider).sound;

  /// Kept alive while the drills run.
  ProviderSubscription<Refuter>? _refuter;

  /// Done when the player has seen enough of the reply to a wrong move.
  Completer<void>? _seen;

  /// The solution is being played.
  bool _solution = false;

  /// How long a reply stays on the board.
  static const _replyShown = Duration(milliseconds: 1600);

  @override
  void initState() {
    super.initState();
    _before = (today: ref.read(todayProvider).value, quests: ref.read(questsProvider).value);
    if (!_rush) _refuter = ref.listenManual(refuterProvider, (_, _) {});
    if (_rush) {
      _clock = RushClock(
        onExpired: () {
          if (mounted && !_finished) _finishRun();
        },
      )..start();
      _lifecycle = AppLifecycleListener(onHide: () => _clock?.pause(), onShow: () => _clock?.start());
    }
    unawaited(_next());
    if (widget.source case SessionDrills(:final id)) unawaited(_rankPractice(id));
  }

  /// While the first drills are solved, the coach brain picks what the
  /// session's habit is practised on. The session does not depend on it.
  Future<void> _rankPractice(int session) async {
    try {
      if (await ref.read(mindInstalledProvider.future) == null || !mounted) return;
      await ref.read(mindProvider).rankPractice(session);
    } catch (e) {
      debugPrint('The coach brain could not compare the puzzles: $e');
    }
  }

  @override
  void dispose() {
    _enough();
    _lifecycle?.dispose();
    _clock?.dispose();
    super.dispose();
  }

  Future<Drill?> _fetch() async {
    final c = _coach;
    return switch (widget.source) {
      SessionDrills(:final id) => _sessionNext(id),
      TrainDrills(:final kind, :final key) => c.next(kind, key: key),
      ListDrills(:final drills) => _listIndex < drills.length ? drills[_listIndex++] : null,
      RushDrills() => c.next(TrainKind.rush, rushIndex: _run.solved),
    };
  }

  Future<Drill?> _sessionNext(int id) async {
    _xpBefore ??= await _sessionXp(id);
    final d = await _coach.sessionNext(id);
    if (d == null) await _countSession(id);
    return d;
  }

  Future<int?> _sessionXp(int id) async {
    try {
      return (await _coach.session(id)).xp.toInt();
    } catch (e) {
      debugPrint('No news of the session: $e');
      return null;
    }
  }

  /// Some of a session's XP are not earned by a drill here: a game's, and
  /// those for its end when what was left was put off.
  Future<void> _countSession(int id) async {
    if ((await _sessionXp(id), _xpBefore) case (final now?, final before?) when mounted) {
      setState(() => _run.xp = math.max(_run.xp, now - before));
    }
  }

  Future<void> _next() async {
    setState(() {
      _loading = true;
      _error = null;
      _feedback = null;
      _puzzle = null;
    });
    try {
      final d = await _fetch();
      if (!mounted) return;
      if (d == null) {
        _finishRun();
        return;
      }
      // These have a position but no moves: they are played on their own board.
      final own = d.kind == DrillKind.endgame || d.kind == DrillKind.playout;
      final pz = own ? null : d.puzzle;
      setState(() {
        _drill = d;
        _loading = false;
        _puzzle = pz == null ? null : PuzzleController(fen: pz.fen, moves: pz.moves, accepted: d.accepted);
      });
      if (_puzzle != null) unawaited(_refuter?.read().warm());
      _watch
        ..reset()
        ..start();
      if (d.kind == DrillKind.question) {
        // The position they just solved, as it stood.
        setState(() => _puzzle?.begin());
      } else if (_puzzle != null) {
        await Future<void>.delayed(const Duration(milliseconds: 450));
        if (!mounted) return;
        setState(() => _puzzle?.begin());
        if (_sound) Sounds.instance.move();
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e;
          _loading = false;
        });
      }
    }
  }

  /// Back from the drill's or the game's own screen, which told the coach
  /// if it was finished. If it was not, it is offered again.
  Future<void> _handedBack() async {
    if (_drill?.session?.toInt() case final id?) await _countSession(id);
    if (mounted) await _next();
  }

  Future<void> _putOff() async {
    final id = _drill?.session?.toInt();
    if (id == null) return;
    try {
      await _coach.putOff(id);
      if (mounted) await _next();
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  void _finishRun() {
    _clock?.stop();
    _watch.stop();
    if (_rush) unawaited(_saveRushBest());
    refreshCoach(ref);
    if (mounted) {
      setState(() {
        _finished = true;
        _loading = false;
      });
    }
  }

  Future<void> _saveRushBest() async {
    final best = await ref.read(rushBestProvider.future);
    if (_run.solved > best) await _coach.setProfile('rush_best', '${_run.solved}');
    ref.invalidate(rushBestProvider);
  }

  Future<void> _record({required bool success, int? hints}) async {
    final d = _drill;
    if (d == null || _recording || _feedback != null) return;
    _recording = true;
    _watch.stop();
    try {
      final fb = await _coach.record(
        d,
        success: success,
        ms: _watch.elapsedMilliseconds,
        hints: hints ?? _puzzle?.hints ?? 0,
      );
      if (!mounted) return;
      setState(() {
        _feedback = fb;
        _run.add(fb, success: success);
      });
      if (fb.goalMetNow) _celebrate(fb);
    } catch (e) {
      if (mounted) setState(() => _error = e);
    } finally {
      _recording = false;
    }
  }

  void _celebrate(DrillFeedback fb) {
    final n = fb.streak.current;
    final streak = (ref.read(badgesShownProvider).value ?? false) && n > 1 ? ' $n days in a row.' : '';
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Daily goal reached.$streak')));
  }

  /// Leaves the summary, by way of what was earned.
  Future<void> _leave() async {
    await finishMoments(context, ref);
    if (mounted) await Navigator.maybePop(context);
  }

  // ------------------------------------------------------------- puzzles

  Future<void> _onMove(NormalMove move) async {
    final p = _puzzle;
    if (p == null || !p.awaitingPlayer) return;
    final solutions = p.solutions;
    final outcome = p.play(move);
    switch (outcome) {
      case MoveOutcome.wrong:
        Haptics.error();
        if (_sound) Sounds.instance.wrong();
        setState(() {});
        if (_rush) {
          setState(() => _lives--);
          await _record(success: false);
          if (_lives <= 0) {
            _finishRun();
          } else {
            await _next();
          }
        } else {
          await _showReply(p, move, solutions);
        }
      case MoveOutcome.correct:
        if (_sound) Sounds.instance.correct(_run.row);
        setState(() {});
        await Future<void>.delayed(const Duration(milliseconds: 380));
        if (!mounted) return;
        setState(p.reply);
        if (_sound) Sounds.instance.move();
      case MoveOutcome.solved:
        Haptics.step();
        if (_sound) Sounds.instance.correct(p.clean ? _run.row : 0);
        setState(() {});
        await _record(success: p.clean);
        if (_rush && mounted) await _next();
    }
  }

  /// Lets a wrong move happen: the reply on the board and a sentence about
  /// it, then back to the puzzle.
  Future<void> _showReply(PuzzleController p, NormalMove move, List<NormalMove> solutions) async {
    setState(() => p.tryOut(move));
    final (punishment, _) = await (
      _refuter!.read().answer(p.position, move, solutions: solutions),
      // The wrong move lands before it is answered.
      Future<void>.delayed(const Duration(milliseconds: 320)),
    ).wait;
    if (!mounted || !identical(p, _puzzle) || !p.answering) return;
    setState(() => p.answer(punishment));
    if (punishment != null) {
      if (_sound && punishment.reply != null) Sounds.instance.move();
      final seen = _seen = Completer<void>();
      final timer = Timer(_replyShown, _enough);
      await seen.future;
      timer.cancel();
      if (!mounted || !identical(p, _puzzle)) return;
    }
    setState(p.takeBack);
  }

  void _enough() {
    _seen?.complete();
    _seen = null;
  }

  void _hint() {
    final p = _puzzle;
    if (p == null || !p.awaitingPlayer) return;
    setState(() => p.hints = (p.hints + 1).clamp(0, 3));
  }

  Future<void> _showSolution() async {
    final p = _puzzle;
    if (p == null || _solution) return;
    p.hints = 3;
    _solution = true;
    while (mounted && identical(p, _puzzle) && p.status == PuzzleStatus.playing) {
      setState(p.step);
      if (_sound) Sounds.instance.move();
      await Future<void>.delayed(const Duration(milliseconds: 650));
    }
    _solution = false;
    if (mounted && _drill?.kind != DrillKind.example) await _record(success: false, hints: 3);
  }

  void _retry() {
    final p = _puzzle;
    if (p == null) return;
    setState(() {
      p.restart();
      p.hints = 0;
    });
  }

  // ---------------------------------------------------------------- build

  @override
  Widget build(BuildContext context) {
    final d = _drill;
    final progress = d != null && d.steps > 0 ? d.step / d.steps : null;
    return Scaffold(
      appBar: AppBar(
        leading: HIconButton(HIcons.close, tooltip: 'Close', onPressed: () => Navigator.maybePop(context)),
        title: Text(widget.source.title, style: HType.headline),
        actions: [
          if (_clock case final clock?) RushStatus(left: clock.left, lives: _lives, score: _run.solved),
          if (!_rush && _run.xp > 0 && !_finished)
            Padding(
              padding: const EdgeInsets.only(right: HSpace.x4),
              child: Center(
                child: Text('+${_run.xp} XP', style: HType.callout.copyWith(color: HColors.win)),
              ),
            ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(3),
          child: progress == null || _finished
              ? const SizedBox(height: 3)
              : LinearProgressIndicator(
                  value: progress,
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
    if (_finished) {
      return RunSummary(
        rush: _rush,
        run: _run,
        best: _rush ? ref.watch(rushBestProvider).value : null,
        news: _run.done == 0 && _run.xp == 0 ? null : RunNews(_before),
        onDone: _leave,
      );
    }
    if (_error != null) {
      return DrillProblem(message: coachErrorText(_error!), onRetry: _next);
    }
    final d = _drill;
    if (_loading || d == null) return const Center(child: CircularProgressIndicator());
    return switch (d.kind) {
      DrillKind.concept => ConceptView(
        drill: d,
        feedback: _feedback,
        onDone: () => _feedback == null ? _record(success: true, hints: 0) : _next(),
      ),
      DrillKind.question when d.question != null => _questionView(d, d.question!),
      DrillKind.endgame ||
      DrillKind.playout ||
      DrillKind.game when d.session != null => HandOver(drill: d, onBack: _handedBack, onLater: _putOff),
      _ => _puzzleView(d),
    };
  }

  Widget _questionView(Drill d, Question q) {
    final p = _puzzle;
    final settings = ref.watch(settingsProvider);
    return _BoardLayout(
      board: p == null
          ? null
          : ChessBoard(
              position: p.position,
              orientation: p.solver,
              theme: settings.boardTheme,
              pieceSet: settings.pieceSet,
              coordinates: settings.coordinates,
              lastMove: p.lastMove,
              semanticLabel: 'The position you just played',
            ),
      info: QuestionView(
        key: ValueKey(d.id),
        question: q,
        onAnswer: (right) {
          right ? Haptics.step() : Haptics.error();
          if (_sound) right ? Sounds.instance.correct(_run.row) : Sounds.instance.wrong();
          unawaited(_record(success: right, hints: 0));
        },
      ),
      actions: HButton('Next', expand: true, onPressed: _feedback == null ? null : _next),
    );
  }

  Widget _puzzleView(Drill d) {
    final p = _puzzle!;
    final settings = ref.watch(settingsProvider);
    final example = d.kind == DrillKind.example;
    final expected = p.expected;
    final marks = <Square>[if (p.hints >= 2 && expected != null) expected.from];
    final arrows = <BoardArrow>[if (p.hints >= 3 && expected != null) BoardArrow(expected.from, expected.to)];
    final done = p.status == PuzzleStatus.solved;
    final Widget board = ChessBoard(
      position: p.boardPosition,
      orientation: p.solver,
      theme: settings.boardTheme,
      pieceSet: settings.pieceSet,
      coordinates: settings.coordinates,
      lastMove: p.boardMove,
      marks: marks,
      arrows: arrows,
      onMove: !example && p.awaitingPlayer && !_solution ? _onMove : null,
      semanticLabel: 'Puzzle board, ${p.solver == Side.white ? 'White' : 'Black'} to move',
    );
    final info = PuzzleInfo(
      drill: d,
      puzzle: p,
      feedback: _feedback,
      example: example,
      themes: done && d.puzzle != null ? _coach.themeTexts(d.puzzle!.themes) : const [],
      // Naming the skill before the solve gives the answer away, unless
      // the player chose it or the block is about it.
      showSkill:
          done ||
          example ||
          d.block == BlockKind.focus ||
          d.block == BlockKind.lesson ||
          switch (widget.source) {
            TrainDrills(kind: TrainKind.theme || TrainKind.skill) => true,
            _ => false,
          },
    );
    final actions = DrillActions(
      example: example,
      puzzle: p,
      feedback: _feedback,
      rush: _rush,
      onHint: _hint,
      onSolution: _showSolution,
      onRetry: _retry,
      onStep: () => setState(p.step),
      onNext: () async {
        if (example && _feedback == null) await _record(success: true, hints: 0);
        await _next();
      },
    );
    return _BoardLayout(
      // A touch on the board while a reply is shown: they have seen it.
      board: Listener(onPointerDown: (_) => _enough(), child: board),
      info: info,
      actions: actions,
    );
  }
}

/// A drill's board with its text and buttons: beside it on wide screens,
/// below it on tall ones.
class _BoardLayout extends StatelessWidget {
  const _BoardLayout({required this.board, required this.info, required this.actions});
  final Widget? board;
  final Widget info, actions;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, c) {
      final wide = c.maxWidth > c.maxHeight * 1.1 && c.maxWidth >= 720;
      final margin = HSpace.margin(context);
      final board = this.board;
      if (wide) {
        return Padding(
          padding: EdgeInsets.all(margin),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (board != null) ...[
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: c.maxHeight - 2 * margin),
                  child: board,
                ),
                const SizedBox(width: HSpace.x6),
              ],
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
                if (board != null) ...[
                  Center(
                    child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 560), child: board),
                  ),
                  const SizedBox(height: HSpace.x4),
                ],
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

/// Opens a run of drills, then refreshes what the coach shows.
Future<void> openDrills(BuildContext context, WidgetRef ref, DrillSource source) async {
  await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => DrillScreen(source: source)));
  refreshCoach(ref);
}
