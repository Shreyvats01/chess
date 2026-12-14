import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../coach/coach_providers.dart';
import '../../coach/coach_service.dart';
import '../../coach/game_learner.dart';
import '../../design/design.dart';
import '../../session/review_session.dart';
import '../train/drill_screen.dart';

/// The end of a review: the game's mistakes become drills for the coach.
///
/// The player's own games are learned automatically; any other game (or
/// the other side of one) is learned when asked.
class LearnCard extends ConsumerStatefulWidget {
  const LearnCard({super.key, required this.session});

  final ReviewSession session;

  @override
  ConsumerState<LearnCard> createState() => _LearnCardState();
}

class _LearnCardState extends ConsumerState<LearnCard> {
  bool _busy = false;
  String? _error;

  Future<void> _learn() async {
    final s = widget.session;
    final review = s.review;
    if (review == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(gameLearnerProvider).learn(
            id: s.id,
            game: s.game,
            review: review,
            analysis: s.analysis,
            side: s.reviewSide,
          );
    } catch (e) {
      debugPrint('Learning from ${s.id} failed: $e');
      if (mounted) setState(() => _error = coachErrorText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final id = widget.session.id;
    final learned = ref.watch(learnedGameProvider(id));
    if (learned.hasError) return const SizedBox.shrink();
    final done = learned.value;
    if (done == null) return const SizedBox(height: 88);
    if (!done) {
      return _Shell(
        title: 'Learn from this game',
        body: _error ?? 'Turn your mistakes into drills and update your skill map.',
        action: HButton('Learn', kind: HButtonKind.ghost, compact: true, loading: _busy, onPressed: _learn),
      );
    }
    final drills = ref.watch(gameDrillsProvider(id)).value;
    if (drills == null) return const SizedBox(height: 88);
    if (drills.isEmpty) {
      return const _Shell(
        title: 'Nothing to drill',
        body: 'No mistakes clear enough to practise. The coach still counted this game.',
      );
    }
    final n = drills.length;
    return _Shell(
      title: n == 1 ? '1 moment to train' : '$n moments to train',
      body: 'They come back in your daily sessions until they stick.',
      action: HButton('Drill now', kind: HButtonKind.ghost, compact: true, onPressed: () => openDrills(context, ref, ListDrills(drills, 'This game'))),
    );
  }
}

class _Shell extends StatelessWidget {
  const _Shell({required this.title, required this.body, this.action});

  final String title;
  final String body;
  final Widget? action;

  @override
  Widget build(BuildContext context) => HSurface(
        padding: const EdgeInsets.all(HSpace.x4),
        child: Row(children: [
          const Icon(HIcons.cap, size: 24, color: HColors.win),
          const SizedBox(width: HSpace.x3),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: HType.headline),
              const SizedBox(height: 2),
              Text(body, style: HType.caption.copyWith(color: HColors.textSecondary)),
            ]),
          ),
          if (action != null) ...[const SizedBox(width: HSpace.x3), action!],
        ]),
      );
}
