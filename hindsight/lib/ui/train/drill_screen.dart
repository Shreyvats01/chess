import 'dart:async';

import 'package:dartchess/dartchess.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../audio/sounds.dart';
import '../../coach/coach_providers.dart';
import '../../coach/coach_service.dart';
import '../../coach/puzzle_controller.dart';
import '../../design/design.dart';
import '../../settings/settings_controller.dart';
import '../widgets/board/chess_board.dart';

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

const _rushTime = Duration(minutes: 3);
const _rushLives = 3;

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

  // Totals for the run.
  int _xp = 0, _done = 0, _solved = 0;

  // Rush.
  int _lives = _rushLives;
  Timer? _ticker;
  Duration _left = _rushTime;
  bool get _rush => widget.source is RushDrills;

  CoachService get _coach => ref.read(coachProvider);
  bool get _sound => ref.read(settingsProvider).sound;

  @override
  void initState() {
    super.initState();
    if (_rush) {
      _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted || _finished) return;
        setState(() => _left -= const Duration(seconds: 1));
        if (_left <= Duration.zero) _finishRun();
      });
    }
    unawaited(_next());
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  Future<Drill?> _fetch() async {
    final c = _coach;
    return switch (widget.source) {
      SessionDrills(:final id) => c.sessionNext(id),
      TrainDrills(:final kind, :final key) => c.next(kind, key: key),
      ListDrills(:final drills) => _listIndex < drills.length ? drills[_listIndex++] : null,
      RushDrills() => c.next(TrainKind.rush, rushIndex: _solved),
    };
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
      final pz = d.puzzle;
      setState(() {
        _drill = d;
        _loading = false;
        _puzzle = pz == null ? null : PuzzleController(fen: pz.fen, moves: pz.moves, accepted: d.accepted);
      });
      _watch
        ..reset()
        ..start();
      if (_puzzle != null) {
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

  void _finishRun() {
    _ticker?.cancel();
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
    if (_solved > best) await _coach.setProfile('rush_best', '$_solved');
    ref.invalidate(rushBestProvider);
  }

  Future<void> _record({required bool success, int? hints}) async {
    final d = _drill;
    if (d == null || _recording || _feedback != null) return;
    _recording = true;
    _watch.stop();
    try {
      final fb = await _coach.record(d, success: success, ms: _watch.elapsedMilliseconds, hints: hints ?? _puzzle?.hints ?? 0);
      if (!mounted) return;
      setState(() {
        _feedback = fb;
        _xp += fb.xp.toInt();
        _done++;
        if (success) _solved++;
      });
      if (fb.goalMetNow) _celebrate(fb);
    } catch (e) {
      if (mounted) setState(() => _error = e);
    } finally {
      _recording = false;
    }
  }

  void _celebrate(DrillFeedback fb) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text('Daily goal reached. Streak: ${fb.streak.current} ${fb.streak.current == 1 ? 'day' : 'days'}.'),
    ));
  }

  // ------------------------------------------------------------- puzzles

  Future<void> _onMove(NormalMove move) async {
    final p = _puzzle;
    if (p == null || !p.awaitingPlayer) return;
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
        }
      case MoveOutcome.correct:
        if (_sound) Sounds.instance.correct();
        setState(() {});
        await Future<void>.delayed(const Duration(milliseconds: 380));
        if (!mounted) return;
        setState(p.reply);
        if (_sound) Sounds.instance.move();
      case MoveOutcome.solved:
        Haptics.step();
        if (_sound) Sounds.instance.correct();
        setState(() {});
        await _record(success: p.clean);
        if (_rush && mounted) await _next();
    }
  }

  void _hint() {
    final p = _puzzle;
    if (p == null || !p.awaitingPlayer) return;
    setState(() => p.hints = (p.hints + 1).clamp(0, 3));
  }

  Future<void> _showSolution() async {
    final p = _puzzle;
    if (p == null) return;
    p.hints = 3;
    while (mounted && p.status == PuzzleStatus.playing) {
      setState(p.step);
      if (_sound) Sounds.instance.move();
      await Future<void>.delayed(const Duration(milliseconds: 650));
    }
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
          if (_rush) _RushStatus(left: _left, lives: _lives, score: _solved),
          if (!_rush && _xp > 0)
            Padding(
              padding: const EdgeInsets.only(right: HSpace.x4),
              child: Center(child: Text('+$_xp XP', style: HType.callout.copyWith(color: HColors.win))),
            ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(3),
          child: progress == null || _finished
              ? const SizedBox(height: 3)
              : LinearProgressIndicator(value: progress, minHeight: 3, color: HColors.win, backgroundColor: HColors.raised),
        ),
      ),
      body: SafeArea(child: _body()),
    );
  }

  Widget _body() {
    if (_finished) {
      return _RunSummary(
        rush: _rush,
        solved: _solved,
        done: _done,
        xp: _xp,
        best: _rush ? ref.watch(rushBestProvider).value : null,
        onDone: () => Navigator.maybePop(context),
      );
    }
    if (_error != null) {
      return _Problem(message: coachErrorText(_error!), onRetry: _next);
    }
    final d = _drill;
    if (_loading || d == null) return const Center(child: CircularProgressIndicator());
    return switch (d.kind) {
      DrillKind.concept => _ConceptView(
        drill: d,
        feedback: _feedback,
        onDone: () => _feedback == null ? _record(success: true, hints: 0) : _next(),
      ),
      _ => _puzzleView(d),
    };
  }

  Widget _puzzleView(Drill d) {
    final p = _puzzle!;
    final settings = ref.watch(settingsProvider);
    final example = d.kind == DrillKind.example;
    final expected = p.expected;
    final marks = <Square>[if (p.hints >= 2 && expected != null) expected.from];
    final arrows = <BoardArrow>[if (p.hints >= 3 && expected != null) BoardArrow(expected.from, expected.to)];
    final done = p.status == PuzzleStatus.solved;
    final board = ChessBoard(
      position: p.position,
      orientation: p.solver,
      theme: settings.boardTheme,
      pieceSet: settings.pieceSet,
      coordinates: settings.coordinates,
      lastMove: p.lastMove,
      marks: marks,
      arrows: arrows,
      onMove: !example && p.awaitingPlayer && _feedback == null ? _onMove : null,
      semanticLabel: 'Puzzle board, ${p.solver == Side.white ? 'White' : 'Black'} to move',
    );
    final info = _PuzzleInfo(
      drill: d,
      puzzle: p,
      feedback: _feedback,
      example: example,
      themes: done && d.puzzle != null ? _coach.themeTexts(d.puzzle!.themes) : const [],
      // Naming the skill before the solve gives the answer away, unless
      // the player chose it or the block is about it.
      showSkill: done ||
          example ||
          d.block == BlockKind.focus ||
          d.block == BlockKind.lesson ||
          switch (widget.source) {
            TrainDrills(kind: TrainKind.theme || TrainKind.skill) => true,
            _ => false,
          },
    );
    final actions = _Actions(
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
    return LayoutBuilder(builder: (context, c) {
      final wide = c.maxWidth > c.maxHeight * 1.1 && c.maxWidth >= 720;
      final margin = HSpace.margin(context);
      if (wide) {
        return Padding(
          padding: EdgeInsets.all(margin),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            ConstrainedBox(constraints: BoxConstraints(maxWidth: c.maxHeight - 2 * margin), child: board),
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

class _PuzzleInfo extends StatelessWidget {
  const _PuzzleInfo({
    required this.drill,
    required this.puzzle,
    required this.feedback,
    required this.example,
    required this.themes,
    required this.showSkill,
  });

  final Drill drill;
  final bool showSkill;
  final PuzzleController puzzle;
  final DrillFeedback? feedback;
  final bool example;
  final List<ThemeChoice> themes;

  @override
  Widget build(BuildContext context) {
    final p = puzzle;
    final side = p.solver == Side.white ? 'White' : 'Black';
    final (title, color) = switch (p.status) {
      PuzzleStatus.ready => ('Watch your opponent\'s move', HColors.textSecondary),
      PuzzleStatus.playing when example => ('Worked example', HColors.text),
      PuzzleStatus.playing when p.missed => ('Not quite. Try another move.', HColors.danger),
      PuzzleStatus.playing when p.index > 1 => ('Good. Keep going.', HColors.win),
      PuzzleStatus.playing => ('$side to move: find the best move', HColors.text),
      PuzzleStatus.solved when p.revealed => ('Here is the solution', HColors.textSecondary),
      PuzzleStatus.solved when p.clean => ('Solved', HColors.win),
      PuzzleStatus.solved => ('Solved, with help', HColors.textSecondary),
    };
    final fb = feedback;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Expanded(child: Text(title, style: HType.title2.copyWith(color: color))),
        if (drill.why.isNotEmpty)
          HIconButton(HIcons.info, tooltip: 'Why this?', size: 20, color: HColors.textSecondary, onPressed: () => _why(context)),
      ]),
      if (showSkill && drill.skillName != null) ...[
        const SizedBox(height: 2),
        Text(drill.skillName!, style: HType.caption),
      ],
      if (drill.kind == DrillKind.card && drill.note != null) ...[
        const SizedBox(height: HSpace.x3),
        _Callout(icon: HIcons.flag, title: 'From your game', text: drill.note!),
      ],
      if ((p.hints >= 1 || example) && drill.idea.isNotEmpty) ...[
        const SizedBox(height: HSpace.x3),
        _Callout(icon: HIcons.lightbulb, title: example ? 'The idea' : 'Hint', text: drill.idea),
      ],
      if (fb != null) ...[
        const SizedBox(height: HSpace.x4),
        _FeedbackRow(feedback: fb),
      ],
      if (themes.isNotEmpty) ...[
        const SizedBox(height: HSpace.x4),
        Wrap(spacing: HSpace.x2, runSpacing: HSpace.x2, children: [
          for (final t in themes)
            Tooltip(
              message: t.about,
              child: Chip(label: Text(t.name, style: HType.caption.copyWith(color: HColors.text))),
            ),
        ]),
      ],
    ]);
  }

  void _why(BuildContext context) {
    final pz = drill.puzzle;
    showHSheet<void>(context, title: 'Why this?', builder: (_) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(drill.why, style: HType.body),
      if (pz != null) ...[
        const SizedBox(height: HSpace.x4),
        Text(
          [
            'Puzzle rating ${pz.rating}',
            if (pz.opening != null) pz.opening!.replaceAll('_', ' '),
            if (drill.rated) 'Counts toward your rating' else 'Practice only',
          ].join('  ·  '),
          style: HType.caption,
        ),
      ],
    ]));
  }
}

class _FeedbackRow extends StatelessWidget {
  const _FeedbackRow({required this.feedback});
  final DrillFeedback feedback;

  @override
  Widget build(BuildContext context) {
    final fb = feedback;
    final before = fb.ratingBefore, after = fb.ratingAfter;
    final delta = before != null && after != null ? (after - before).round() : null;
    final parts = <Widget>[
      _Pill(text: '+${fb.xp} XP', color: HColors.win),
      if (delta != null)
        _Pill(
          text: 'Rating ${after!.round()} (${delta >= 0 ? '+' : ''}$delta)',
          color: delta >= 0 ? HColors.win : HColors.danger,
        ),
      if (fb.nextReviewDays != null) _Pill(text: 'Back in ${_days(fb.nextReviewDays!)}', color: HColors.textSecondary),
    ];
    return Wrap(spacing: HSpace.x2, runSpacing: HSpace.x2, children: parts);
  }

  static String _days(double d) {
    if (d < 1 / 24) return 'a few minutes';
    if (d < 1) return '${(d * 24).round()} h';
    final n = d.round();
    return n == 1 ? '1 day' : '$n days';
  }
}

class _Pill extends StatelessWidget {
  const _Pill({required this.text, required this.color});
  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
    decoration: BoxDecoration(
      color: HColors.raised,
      borderRadius: BorderRadius.circular(HRadius.chip),
      border: Border.all(color: HColors.hairline),
    ),
    child: Text(text, style: HType.callout.copyWith(color: color)),
  );
}

class _Callout extends StatelessWidget {
  const _Callout({required this.icon, required this.title, required this.text});
  final IconData icon;
  final String title, text;

  @override
  Widget build(BuildContext context) => HSurface(
    padding: const EdgeInsets.all(HSpace.x3),
    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Icon(icon, size: 18, color: HColors.textSecondary),
      const SizedBox(width: HSpace.x3),
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: HType.caption),
          const SizedBox(height: 2),
          Text(text, style: HType.body),
        ]),
      ),
    ]),
  );
}

class _Actions extends StatelessWidget {
  const _Actions({
    required this.example,
    required this.puzzle,
    required this.feedback,
    required this.rush,
    required this.onHint,
    required this.onSolution,
    required this.onRetry,
    required this.onStep,
    required this.onNext,
  });

  final bool example, rush;
  final PuzzleController puzzle;
  final DrillFeedback? feedback;
  final VoidCallback onHint, onSolution, onRetry, onStep, onNext;

  @override
  Widget build(BuildContext context) {
    final p = puzzle;
    final done = p.status == PuzzleStatus.solved;
    if (rush) return const SizedBox.shrink();
    if (example) {
      return done
          ? HButton('Continue', expand: true, onPressed: onNext)
          : HButton('Next move', icon: HIcons.forward, expand: true, onPressed: p.status == PuzzleStatus.playing ? onStep : null);
    }
    if (done || feedback != null) {
      return Row(children: [
        Expanded(child: HButton('Try again', kind: HButtonKind.ghost, icon: HIcons.retry, onPressed: onRetry)),
        const SizedBox(width: HSpace.x3),
        Expanded(child: HButton('Next', onPressed: onNext)),
      ]);
    }
    final hintLabel = switch (p.hints) {
      0 => 'Hint',
      1 => 'Show the piece',
      2 => 'Show the move',
      _ => 'Hint',
    };
    return Row(children: [
      Expanded(
        child: HButton(
          hintLabel,
          kind: HButtonKind.ghost,
          icon: HIcons.lightbulb,
          onPressed: p.awaitingPlayer && p.hints < 3 ? onHint : null,
        ),
      ),
      const SizedBox(width: HSpace.x3),
      Expanded(
        child: HButton('Solution', kind: HButtonKind.ghost, icon: HIcons.eye, onPressed: p.awaitingPlayer ? onSolution : null),
      ),
    ]);
  }
}

class _ConceptView extends StatelessWidget {
  const _ConceptView({required this.drill, required this.feedback, required this.onDone});
  final Drill drill;
  final DrillFeedback? feedback;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    final u = drill.unit;
    final margin = HSpace.margin(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Expanded(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListView(padding: EdgeInsets.fromLTRB(margin, HSpace.x4, margin, HSpace.x4), children: [
              const Icon(HIcons.cap, size: 32, color: HColors.textSecondary),
              const SizedBox(height: HSpace.x3),
              Text(u?.title ?? drill.skillName ?? 'Lesson', style: HType.title1),
              if (u != null) ...[
                const SizedBox(height: HSpace.x2),
                Text(u.summary, style: HType.body.copyWith(color: HColors.textSecondary)),
                const SizedBox(height: HSpace.x6),
                for (final para in u.concept) ...[
                  Text(para, style: HType.body),
                  const SizedBox(height: HSpace.x3),
                ],
                if (u.checklist.isNotEmpty) ...[
                  const SizedBox(height: HSpace.x3),
                  const HOverline('Before every move'),
                  const SizedBox(height: HSpace.x2),
                  for (final item in u.checklist)
                    Padding(
                      padding: const EdgeInsets.only(bottom: HSpace.x2),
                      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        const Padding(
                          padding: EdgeInsets.only(top: 2),
                          child: Icon(HIcons.check, size: 16, color: HColors.win),
                        ),
                        const SizedBox(width: HSpace.x2),
                        Expanded(child: Text(item, style: HType.body)),
                      ]),
                    ),
                ],
              ],
              if (feedback != null) ...[
                const SizedBox(height: HSpace.x4),
                _FeedbackRow(feedback: feedback!),
              ],
            ]),
          ),
        ),
      ),
      Padding(
        padding: EdgeInsets.fromLTRB(margin, 0, margin, HSpace.x3),
        child: HButton(feedback == null ? 'Got it' : 'Continue', expand: true, onPressed: onDone),
      ),
    ]);
  }
}

class _RushStatus extends StatelessWidget {
  const _RushStatus({required this.left, required this.lives, required this.score});
  final Duration left;
  final int lives, score;

  @override
  Widget build(BuildContext context) {
    final s = left.inSeconds.clamp(0, 9999);
    return Padding(
      padding: const EdgeInsets.only(right: HSpace.x4),
      child: Row(children: [
        for (var i = 0; i < _rushLives; i++)
          Icon(i < lives ? HIcons.checkCircleFill : HIcons.close, size: 16, color: i < lives ? HColors.win : HColors.danger),
        const SizedBox(width: HSpace.x3),
        Text('$score', style: HType.headline),
        const SizedBox(width: HSpace.x3),
        Text('${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}', style: HType.callout.copyWith(color: HColors.textSecondary)),
      ]),
    );
  }
}

class _RunSummary extends StatelessWidget {
  const _RunSummary({required this.rush, required this.solved, required this.done, required this.xp, required this.best, required this.onDone});
  final bool rush;
  final int solved, done, xp;
  final int? best;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    final margin = HSpace.margin(context);
    final title = rush
        ? '$solved solved'
        : switch (done) {
            0 => 'Nothing to train right now',
            _ when solved >= done * 0.7 => 'Great work',
            _ when solved == 0 => 'Done. These will come back.',
            _ => 'Session done',
          };
    final subtitle = rush
        ? (best != null && solved >= best! && solved > 0 ? 'A new best.' : 'Best: ${best ?? 0}')
        : (done == 0
            ? 'Come back later, or try another mode.'
            : '$solved of $done solved  ·  +$xp XP');
    return Padding(
      padding: EdgeInsets.all(margin),
      child: Column(children: [
        const Spacer(),
        Icon(rush ? HIcons.trophy : HIcons.checkCircle, size: 56, color: done == 0 ? HColors.textTertiary : HColors.win),
        const SizedBox(height: HSpace.x4),
        Text(title, style: HType.title1, textAlign: TextAlign.center),
        const SizedBox(height: HSpace.x2),
        Text(subtitle, style: HType.body.copyWith(color: HColors.textSecondary), textAlign: TextAlign.center),
        const Spacer(),
        HButton('Done', expand: true, onPressed: onDone),
      ]),
    );
  }
}

class _Problem extends StatelessWidget {
  const _Problem({required this.message, required this.onRetry});
  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(HSpace.x8),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        const Icon(HIcons.warning, size: 32, color: HColors.danger),
        const SizedBox(height: HSpace.x3),
        Text(message, style: HType.body, textAlign: TextAlign.center),
        const SizedBox(height: HSpace.x4),
        HButton('Try again', kind: HButtonKind.ghost, onPressed: onRetry),
      ]),
    ),
  );
}

/// Opens a run of drills, then refreshes what the coach shows.
Future<void> openDrills(BuildContext context, WidgetRef ref, DrillSource source) async {
  await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => DrillScreen(source: source)));
  refreshCoach(ref);
}
