import 'package:material_ui/material_ui.dart';

import '../../coach/coach_service.dart';
import '../../design/design.dart';
import 'drill_widgets.dart';

/// One question about the position just played: pick an answer, then see
/// the right one and what to take from it.
class QuestionView extends StatefulWidget {
  const QuestionView({super.key, required this.question, required this.onAnswer});
  final Question question;

  /// Called once, with whether the answer was right.
  final void Function(bool right) onAnswer;

  @override
  State<QuestionView> createState() => _QuestionViewState();
}

class _QuestionViewState extends State<QuestionView> {
  int? _picked;

  void _pick(int i) {
    if (_picked != null) return;
    setState(() => _picked = i);
    widget.onAnswer(i == widget.question.answer);
  }

  @override
  Widget build(BuildContext context) {
    final q = widget.question, picked = _picked;
    final right = picked == q.answer;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          liveRegion: picked != null,
          child: Text(
            picked == null ? q.prompt : (right ? 'That\'s it' : 'Not that one'),
            style: HType.title2.copyWith(color: picked == null ? HColors.text : (right ? HColors.win : HColors.danger)),
          ),
        ),
        const SizedBox(height: HSpace.x3),
        HGroup(
          children: [
            for (final (i, option) in q.options.indexed)
              HRow(
                title: option,
                chevron: false,
                onTap: picked == null ? () => _pick(i) : null,
                semanticLabel: picked == null
                    ? option
                    : i == q.answer
                    ? '$option Right answer.'
                    : i == picked
                    ? '$option Your answer.'
                    : option,
                trailing: picked == null
                    ? null
                    : i == q.answer
                    ? Icon(HIcons.checkCircleFill, size: 20, color: HColors.win)
                    : i == picked
                    ? Icon(HIcons.close, size: 20, color: HColors.danger)
                    : null,
              ),
          ],
        ),
        if (picked != null && q.explain.isNotEmpty) ...[
          const SizedBox(height: HSpace.x3),
          Callout(icon: HIcons.lightbulb, title: 'Next time', text: q.explain),
        ],
      ],
    );
  }
}
