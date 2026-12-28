import 'package:dartchess/dartchess.dart';
import 'package:material_ui/material_ui.dart';

import '../../coach/coach_service.dart';
import '../../coach/puzzle_controller.dart';
import '../../design/design.dart';

/// What a puzzle drill shows beside the board: where it stands, the hint,
/// the note from your game, then the feedback and themes once it is done.
class PuzzleInfo extends StatelessWidget {
  const PuzzleInfo({
    super.key,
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
      PuzzleStatus.playing when p.answering => ('Not quite.', HColors.danger),
      PuzzleStatus.playing when p.missed => ('Not quite. Try another move.', HColors.danger),
      PuzzleStatus.playing when p.index > 1 => ('Good. Keep going.', HColors.win),
      PuzzleStatus.playing => ('$side to move: find the best move', HColors.text),
      PuzzleStatus.solved when p.revealed => ('Here is the solution', HColors.textSecondary),
      PuzzleStatus.solved when p.clean => ('Solved', HColors.win),
      PuzzleStatus.solved => ('Solved, with help', HColors.textSecondary),
    };
    final fb = feedback;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(title, style: HType.title2.copyWith(color: color)),
            ),
            if (drill.why.isNotEmpty)
              HIconButton(
                HIcons.info,
                tooltip: 'Why this?',
                size: 20,
                color: HColors.textSecondary,
                onPressed: () => _why(context),
              ),
          ],
        ),
        if (p.punishment case final punishment?) ...[
          const SizedBox(height: HSpace.x1),
          Semantics(liveRegion: true, child: Text(punishment.text, style: HType.body)),
        ],
        if (showSkill && drill.skillName != null) ...[
          const SizedBox(height: 2),
          Text(drill.skillName!, style: HType.caption),
        ],
        if (drill.note case final note? when drill.kind == DrillKind.card || drill.kind == DrillKind.moment) ...[
          const SizedBox(height: HSpace.x3),
          // A habit comes back with a library puzzle, which is rated.
          if (drill.puzzle?.plays case final n? when n > 0)
            Callout(icon: HIcons.repeat, title: 'Your habit', text: note)
          else
            Callout(icon: HIcons.flag, title: 'From your game', text: note),
        ],
        if ((p.hints >= 1 || example) && drill.idea.isNotEmpty) ...[
          const SizedBox(height: HSpace.x3),
          Callout(icon: HIcons.lightbulb, title: example ? 'The idea' : 'Hint', text: drill.idea),
        ],
        if (fb != null) ...[
          const SizedBox(height: HSpace.x4),
          FeedbackRow(feedback: fb),
          if (fb.retired) ...[
            const SizedBox(height: HSpace.x3),
            const Callout(
              icon: HIcons.info,
              title: 'This position leaves your reviews',
              text: 'It has slipped away too often for repeating it to help. The coach goes on with new positions instead.',
            ),
          ],
        ],
        if (themes.isNotEmpty) ...[
          const SizedBox(height: HSpace.x4),
          Wrap(
            spacing: HSpace.x2,
            runSpacing: HSpace.x2,
            children: [
              for (final t in themes)
                Tooltip(
                  message: t.about,
                  child: Chip(
                    label: Text(t.name, style: HType.caption.copyWith(color: HColors.text)),
                  ),
                ),
            ],
          ),
        ],
      ],
    );
  }

  void _why(BuildContext context) {
    final pz = drill.puzzle;
    showHSheet<void>(
      context,
      title: 'Why this?',
      builder: (_) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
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
        ],
      ),
    );
  }
}

class FeedbackRow extends StatelessWidget {
  const FeedbackRow({super.key, required this.feedback});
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

class Callout extends StatelessWidget {
  const Callout({super.key, required this.icon, required this.title, required this.text});
  final IconData icon;
  final String title, text;

  @override
  Widget build(BuildContext context) => HSurface(
    padding: const EdgeInsets.all(HSpace.x3),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 18, color: HColors.textSecondary),
        const SizedBox(width: HSpace.x3),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: HType.caption),
              const SizedBox(height: 2),
              Text(text, style: HType.body),
            ],
          ),
        ),
      ],
    ),
  );
}

class DrillActions extends StatelessWidget {
  const DrillActions({
    super.key,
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
          : HButton(
              'Next move',
              icon: HIcons.forward,
              expand: true,
              onPressed: p.status == PuzzleStatus.playing ? onStep : null,
            );
    }
    if (done || feedback != null) {
      return Row(
        children: [
          Expanded(
            child: HButton('Try again', kind: HButtonKind.ghost, icon: HIcons.retry, onPressed: onRetry),
          ),
          const SizedBox(width: HSpace.x3),
          Expanded(child: HButton('Next', onPressed: onNext)),
        ],
      );
    }
    final hintLabel = switch (p.hints) {
      0 => 'Hint',
      1 => 'Show the piece',
      2 => 'Show the move',
      _ => 'Hint',
    };
    return Row(
      children: [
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
          child: HButton(
            'Solution',
            kind: HButtonKind.ghost,
            icon: HIcons.eye,
            onPressed: p.awaitingPlayer ? onSolution : null,
          ),
        ),
      ],
    );
  }
}

/// Up to three stars, as earned on a lesson or an endgame.
class Stars extends StatelessWidget {
  const Stars(this.n, {super.key, this.size = 14});
  final int n;
  final double size;

  @override
  Widget build(BuildContext context) => Semantics(
    label: '$n of 3 stars',
    excludeSemantics: true,
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < 3; i++)
          Icon(i < n ? HIcons.starFill : HIcons.star, size: size, color: i < n ? HColors.brass : HColors.textTertiary),
      ],
    ),
  );
}

/// A drill that could not load, with a way to try again.
class DrillProblem extends StatelessWidget {
  const DrillProblem({super.key, required this.message, required this.onRetry});
  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(HSpace.x8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(HIcons.warning, size: 32, color: HColors.danger),
          const SizedBox(height: HSpace.x3),
          Text(message, style: HType.body, textAlign: TextAlign.center),
          const SizedBox(height: HSpace.x4),
          HButton('Try again', kind: HButtonKind.ghost, onPressed: onRetry),
        ],
      ),
    ),
  );
}
