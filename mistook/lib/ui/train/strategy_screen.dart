import 'package:dartchess/dartchess.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:review_core/review_core.dart' show parseUciMove, sanOfUci;

import '../../coach/coach_providers.dart';
import '../../coach/coach_service.dart';
import '../../coach/strategy.dart';
import '../../design/design.dart';
import '../../settings/settings_controller.dart';
import '../widgets/board/chess_board.dart';
import 'drill_widgets.dart';

/// The strategy lessons.
class StrategyScreen extends ConsumerWidget {
  const StrategyScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final done = ref.watch(strategyDoneProvider).value ?? const {};
    return Scaffold(
      appBar: AppBar(title: Text('Strategy', style: HType.headline)),
      body: ref
          .watch(strategyProvider)
          .when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (e, _) => DrillProblem(message: coachErrorText(e), onRetry: () => ref.invalidate(strategyProvider)),
            data: (all) => ListView(
              padding: EdgeInsets.all(HSpace.margin(context)),
              children: [
                HGroup(
                  footer: 'What to play for when there is no tactic. Every move asked for was checked with Stockfish.',
                  children: [
                    for (final l in all)
                      HRow(
                        title: l.title,
                        subtitle: l.summary,
                        semanticLabel: '${l.title}. ${l.summary}${done.contains(l.id) ? ' Done.' : ''}',
                        trailing: done.contains(l.id) ? Icon(HIcons.checkCircle, color: HColors.win) : null,
                        onTap: () => Navigator.push(
                          context,
                          MaterialPageRoute<void>(builder: (_) => StrategyLessonScreen(lesson: l)),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
    );
  }
}

/// One lesson, step by step.
class StrategyLessonScreen extends ConsumerStatefulWidget {
  const StrategyLessonScreen({super.key, required this.lesson});
  final StrategyLesson lesson;

  @override
  ConsumerState<StrategyLessonScreen> createState() => _StrategyLessonScreenState();
}

class _StrategyLessonScreenState extends ConsumerState<StrategyLessonScreen> {
  final _watch = Stopwatch()..start();
  int _at = 0, _right = 0, _tries = 0;

  /// Whether the step's question was answered right at the first try, once
  /// it is answered.
  bool? _correct;
  bool _found = false;
  String? _hint;
  bool _over = false;
  DrillFeedback? _feedback;
  Object? _error;

  List<StrategyStep> get _steps => widget.lesson.steps;
  StrategyStep get _step => _steps[_at];

  void _answered(bool right, {bool found = false}) {
    if (right) _right++;
    right ? Haptics.step() : Haptics.error();
    setState(() {
      _correct = right;
      _found = found;
      _hint = null;
    });
  }

  void _play(NormalMove move) {
    final p = Chess.fromSetup(Setup.parseFen(_step.fen));
    if (_step.accepted.any((u) => parseUciMove(p, u) == move)) return _answered(_tries == 0, found: true);
    if (++_tries >= 2) return _answered(false);
    Haptics.error();
    setState(() => _hint = '${p.makeSan(move).$2} is not what this lesson is about. Look once more.');
  }

  Future<void> _next() async {
    if (_at + 1 < _steps.length) {
      return setState(() {
        _at++;
        _tries = 0;
        _correct = null;
        _hint = null;
      });
    }
    _watch.stop();
    setState(() => _over = true);
    try {
      final fb = await ref
          .read(coachProvider)
          .strategyDone(widget.lesson.id, _right, _steps.where((s) => s.asks).length, _watch.elapsedMilliseconds);
      if (!mounted) return;
      setState(() => _feedback = fb);
      ref.invalidate(strategyDoneProvider);
      refreshCoach(ref);
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      leading: HIconButton(HIcons.close, tooltip: 'Close', onPressed: () => Navigator.maybePop(context)),
      title: Text(widget.lesson.title, style: HType.headline),
    ),
    body: SafeArea(
      child: _error != null
          ? DrillProblem(message: coachErrorText(_error!), onRetry: () => Navigator.maybePop(context))
          : _over
          ? _summary()
          : _question(),
    ),
  );

  Widget _summary() => Padding(
    padding: EdgeInsets.all(HSpace.margin(context)),
    child: Column(
      children: [
        const Spacer(),
        Icon(HIcons.checkCircle, size: 56, color: HColors.win),
        const SizedBox(height: HSpace.x4),
        Text('Lesson done', style: HType.title1, textAlign: TextAlign.center),
        const SizedBox(height: HSpace.x2),
        Text(
          widget.lesson.summary,
          style: HType.body.copyWith(color: HColors.textSecondary),
          textAlign: TextAlign.center,
        ),
        if (_feedback case final fb? when fb.xp > 0)
          Padding(
            padding: const EdgeInsets.only(top: HSpace.x4),
            child: FeedbackRow(feedback: fb),
          ),
        const Spacer(),
        HButton('Done', expand: true, onPressed: () => Navigator.maybePop(context)),
      ],
    ),
  );

  Widget _question() {
    final settings = ref.watch(settingsProvider);
    final margin = HSpace.margin(context);
    final s = _step, answered = _correct != null || !s.asks;
    final p = Chess.fromSetup(Setup.parseFen(s.fen));
    final solution = s.accepted.isEmpty ? null : parseUciMove(p, s.accepted.first);
    final shown = answered && solution != null ? p.play(solution) : p;
    // The right choice is written first, and shown somewhere else each time.
    final n = s.choices.length, turn = n == 0 ? 0 : (_at + widget.lesson.id.length) % n;
    final order = [for (var i = 0; i < n; i++) (i + turn) % n];
    final board = ChessBoard(
      key: ValueKey(_at),
      position: shown,
      orientation: p.turn,
      theme: settings.boardTheme,
      pieceSet: settings.pieceSet,
      coordinates: settings.coordinates,
      lastMove: identical(shown, p) ? null : solution,
      arrows: [
        for (final a in s.arrows) BoardArrow(Square.fromName(a.substring(0, 2)), Square.fromName(a.substring(2, 4))),
      ],
      // The marks of a question are its answer.
      marks: answered ? [for (final m in s.marks) Square.fromName(m)] : const [],
      onMove: !answered && solution != null ? _play : null,
      semanticLabel: 'Board, ${p.turn == Side.white ? 'White' : 'Black'} to move',
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: ListView(
            padding: EdgeInsets.fromLTRB(margin, HSpace.x2, margin, HSpace.x4),
            children: [
              Center(
                child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 480), child: board),
              ),
              const SizedBox(height: HSpace.x4),
              Text('${_at + 1} of ${_steps.length}', style: HType.caption),
              const SizedBox(height: HSpace.x2),
              Text(s.text, style: s.asks ? HType.headline : HType.body),
              if (_hint case final h?) ...[
                const SizedBox(height: HSpace.x2),
                Semantics(
                  liveRegion: true,
                  child: Text(h, style: HType.body.copyWith(color: HColors.textSecondary)),
                ),
              ],
              if (s.asks && answered) ...[
                const SizedBox(height: HSpace.x3),
                Semantics(
                  liveRegion: true,
                  child: Text(
                    '${_correct!
                        ? 'Right.'
                        : _found
                        ? 'There it is.'
                        : 'Not this time.'} ${solution != null ? sanOfUci(p, s.accepted.first) : s.choices[s.answer]}.',
                    style: HType.headline.copyWith(color: _correct! || _found ? HColors.win : HColors.danger),
                  ),
                ),
                const SizedBox(height: HSpace.x2),
                Text(s.why, style: HType.body),
              ],
              if (!answered)
                for (final i in order)
                  Padding(
                    padding: const EdgeInsets.only(top: HSpace.x2),
                    child: HButton(
                      s.choices[i],
                      kind: HButtonKind.ghost,
                      expand: true,
                      onPressed: () => _answered(i == s.answer),
                    ),
                  ),
            ],
          ),
        ),
        if (answered)
          Padding(
            padding: EdgeInsets.fromLTRB(margin, 0, margin, HSpace.x3),
            child: HButton(_at + 1 < _steps.length ? 'Next' : 'Finish', expand: true, onPressed: _next),
          ),
      ],
    );
  }
}
