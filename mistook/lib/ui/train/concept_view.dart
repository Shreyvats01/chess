import 'package:material_ui/material_ui.dart';

import '../../coach/coach_service.dart';
import '../../design/design.dart';
import 'drill_widgets.dart';

/// A lesson's concept card: the idea, the checklist, then "Got it".
class ConceptView extends StatelessWidget {
  const ConceptView({super.key, required this.drill, required this.feedback, required this.onDone});
  final Drill drill;
  final DrillFeedback? feedback;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    final u = drill.unit;
    final margin = HSpace.margin(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: ListView(
                padding: EdgeInsets.fromLTRB(margin, HSpace.x4, margin, HSpace.x4),
                children: [
                  Icon(HIcons.cap, size: 32, color: HColors.textSecondary),
                  const SizedBox(height: HSpace.x3),
                  Text(u?.title ?? drill.skillName ?? 'Lesson', style: HType.title1),
                  if (u != null) ...[
                    const SizedBox(height: HSpace.x2),
                    Text(u.summary, style: HType.body.copyWith(color: HColors.textSecondary)),
                    const SizedBox(height: HSpace.x6),
                    for (final para in u.concept) ...[Text(para, style: HType.body), const SizedBox(height: HSpace.x3)],
                    if (u.checklist.isNotEmpty) ...[
                      const SizedBox(height: HSpace.x3),
                      const HOverline('Before every move'),
                      const SizedBox(height: HSpace.x2),
                      for (final item in u.checklist)
                        Padding(
                          padding: const EdgeInsets.only(bottom: HSpace.x2),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Padding(
                                padding: EdgeInsets.only(top: 2),
                                child: Icon(HIcons.check, size: 16, color: HColors.win),
                              ),
                              const SizedBox(width: HSpace.x2),
                              Expanded(child: Text(item, style: HType.body)),
                            ],
                          ),
                        ),
                    ],
                  ],
                  if (feedback != null) ...[const SizedBox(height: HSpace.x4), FeedbackRow(feedback: feedback!)],
                ],
              ),
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(margin, 0, margin, HSpace.x3),
          child: HButton(feedback == null ? 'Got it' : 'Continue', expand: true, onPressed: onDone),
        ),
      ],
    );
  }
}
