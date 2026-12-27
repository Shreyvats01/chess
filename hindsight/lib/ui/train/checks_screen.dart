import 'dart:async';

import 'package:dartchess/dartchess.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:review_core/review_core.dart' show Punishment, parseUciMove, sanOfUci;

import '../../coach/coach_providers.dart';
import '../../coach/coach_service.dart';
import '../../coach/refuter.dart';
import '../../design/design.dart';
import '../../settings/settings_controller.dart';
import '../widgets/board/chess_board.dart';
import 'drill_widgets.dart';

/// A round of blunder checks: is this move safe, or which of the two is?
/// Against the clock it is five decisions in ninety seconds, with the
/// answers at the end of each.
class ChecksScreen extends ConsumerStatefulWidget {
  const ChecksScreen({super.key, this.timed = false});
  final bool timed;

  static const roundTime = Duration(seconds: 90);

  @override
  ConsumerState<ChecksScreen> createState() => _ChecksScreenState();
}

class _ChecksScreenState extends ConsumerState<ChecksScreen> {
  List<CheckView>? _all;
  Object? _error;
  int _at = 0, _right = 0;

  /// The answer to the question on the board, once it is given.
  bool? _correct;
  Punishment? _why;
  DrillFeedback? _feedback;
  bool _over = false;
  final _watch = Stopwatch();
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final all = await ref.read(coachProvider).checks(widget.timed ? 5 : 8);
      if (!mounted) return;
      setState(() => _all = all);
      if (all.isEmpty) return;
      _watch.start();
      if (widget.timed) {
        _tick = Timer.periodic(const Duration(seconds: 1), (_) {
          if (_watch.elapsed >= ChecksScreen.roundTime) return unawaited(_finish());
          setState(() {});
        });
      } else {
        unawaited(ref.read(refuterProvider).warm());
      }
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  CheckView get _q => _all![_at];
  Position get _position => Chess.fromSetup(Setup.parseFen(_q.fen));

  /// [first]: it says that the first move is the sound one.
  Future<void> _answer(bool first) async {
    if (_correct != null || _over) return;
    final ok = first == _q.safe;
    if (ok) _right++;
    ok ? Haptics.step() : Haptics.error();
    if (widget.timed) return _next();
    setState(() => _correct = ok);
    final q = _q, wrong = q.safe ? q.second : q.first;
    final move = wrong == null ? null : parseUciMove(_position, wrong);
    if (move == null) return;
    final why = await ref.read(refuterProvider).answer(_position, move, solutions: const []);
    if (mounted && identical(q, _all![_at])) setState(() => _why = why);
  }

  Future<void> _next() async {
    if (_at + 1 >= _all!.length) return _finish();
    setState(() {
      _at++;
      _correct = null;
      _why = null;
    });
  }

  Future<void> _finish() async {
    if (_over) return;
    _tick?.cancel();
    _watch.stop();
    setState(() => _over = true);
    try {
      final fb = await ref
          .read(coachProvider)
          .checksDone(_right, _all!.length, _watch.elapsedMilliseconds, timed: widget.timed);
      if (!mounted) return;
      setState(() => _feedback = fb);
      ref.invalidate(checkRecordProvider);
      refreshCoach(ref);
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final all = _all;
    final left = ChecksScreen.roundTime - _watch.elapsed;
    return Scaffold(
      appBar: AppBar(
        leading: HIconButton(HIcons.close, tooltip: 'Close', onPressed: () => Navigator.maybePop(context)),
        title: Text(
          widget.timed && !_over && all != null && all.isNotEmpty
              ? '${left.inMinutes}:${(left.inSeconds % 60).clamp(0, 59).toString().padLeft(2, '0')}'
              : widget.timed
              ? 'Against the clock'
              : 'Blunder check',
          style: HType.headline,
        ),
      ),
      body: SafeArea(
        child: switch (all) {
          _ when _error != null => DrillProblem(
            message: coachErrorText(_error!),
            onRetry: _all == null ? _load : () => Navigator.maybePop(context),
          ),
          null => const Center(child: CircularProgressIndicator()),
          [] => Center(
            child: Padding(
              padding: const EdgeInsets.all(HSpace.x8),
              child: Text(
                'Nothing to ask about yet. Review a game of yours, or add puzzles in Settings.',
                style: HType.body,
                textAlign: TextAlign.center,
              ),
            ),
          ),
          _ when _over => _summary(all),
          _ => _question(all),
        },
      ),
    );
  }

  Widget _summary(List<CheckView> all) => Padding(
    padding: EdgeInsets.all(HSpace.margin(context)),
    child: Column(
      children: [
        const Spacer(),
        Icon(HIcons.checkCircle, size: 56, color: HColors.win),
        const SizedBox(height: HSpace.x4),
        Text('$_right of ${all.length} right', style: HType.title1, textAlign: TextAlign.center),
        const SizedBox(height: HSpace.x2),
        Text(
          'In your games the question is the same: what can they do after this move?',
          style: HType.body.copyWith(color: HColors.textSecondary),
          textAlign: TextAlign.center,
        ),
        if (_feedback case final fb?)
          Padding(
            padding: const EdgeInsets.only(top: HSpace.x4),
            child: FeedbackRow(feedback: fb),
          ),
        const Spacer(),
        HButton('Done', expand: true, onPressed: () => Navigator.maybePop(context)),
      ],
    ),
  );

  Widget _question(List<CheckView> all) {
    final settings = ref.watch(settingsProvider);
    final margin = HSpace.margin(context);
    final q = _q, p = _position, answered = _correct != null;
    final first = parseUciMove(p, q.first), other = q.second == null ? null : parseUciMove(p, q.second!);
    final reply = _why?.reply;
    final wrong = q.safe ? other : first;
    // The reply is shown on the board the wrong move leads to.
    final shown = answered && reply != null && wrong != null ? p.play(wrong) : p;
    final board = ChessBoard(
      position: shown,
      orientation: p.turn,
      theme: settings.boardTheme,
      pieceSet: settings.pieceSet,
      coordinates: settings.coordinates,
      lastMove: identical(shown, p) ? null : wrong,
      arrows: [
        if (identical(shown, p)) ...[
          if (first != null) BoardArrow(first.from, first.to),
          if (other != null) BoardArrow(other.from, other.to, color: HColors.textSecondary),
        ] else
          BoardArrow(reply!.from, reply.to, color: HColors.danger),
      ],
      semanticLabel: 'Board, ${p.turn == Side.white ? 'White' : 'Black'} to move',
    );
    final a = sanOfUci(p, q.first), b = q.second == null ? null : sanOfUci(p, q.second!);
    final info = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          [
            '${_at + 1} of ${all.length}',
            if (q.game != null) q.opponent == null ? 'From your game' : 'From your game against ${q.opponent}',
          ].join('  ·  '),
          style: HType.caption,
        ),
        const SizedBox(height: HSpace.x2),
        Semantics(
          liveRegion: true,
          child: Text(
            answered
                ? _verdict(q, a, b)
                : b == null
                ? 'Is $a safe?'
                : 'Which is safe: $a or $b?',
            style: HType.headline.copyWith(
              color: switch (_correct) {
                null => HColors.text,
                true => HColors.win,
                false => HColors.danger,
              },
            ),
          ),
        ),
        if (answered && _why != null) ...[const SizedBox(height: HSpace.x2), Text(_why!.text, style: HType.body)],
        if (answered && !q.safe && b == null && q.best != null) ...[
          const SizedBox(height: HSpace.x2),
          Text('Better was ${sanOfUci(p, q.best!)}.', style: HType.body),
        ],
      ],
    );
    final actions = answered
        ? HButton(_at + 1 < all.length ? 'Next' : 'See how it went', expand: true, onPressed: _next)
        : HPair(
            HButton(b == null ? 'Not safe' : a, kind: HButtonKind.ghost, onPressed: () => _answer(b != null)),
            HButton(b ?? 'Safe', kind: HButtonKind.ghost, onPressed: () => _answer(b == null)),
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
              info,
            ],
          ),
        ),
        Padding(padding: EdgeInsets.fromLTRB(margin, 0, margin, HSpace.x3), child: actions),
      ],
    );
  }

  String _verdict(CheckView q, String a, String? b) {
    final start = _correct! ? 'Right.' : 'Not this time.';
    if (b != null) return '$start ${q.safe ? a : b} is safe, ${q.safe ? b : a} is not.';
    return q.safe ? '$start $a is safe.' : '$start $a is not safe.';
  }
}
