import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../design/design.dart';
import '../../session/review_session.dart';
import '../../settings/settings_controller.dart';
import '../debug/debug_screen.dart';
import '../summary/summary_screen.dart';
import '../widgets/board/mini_board.dart';

/// A calm wait: the game replays on a small board while the quick pass
/// runs, then the report opens by itself.
class AnalyzingScreen extends ConsumerStatefulWidget {
  const AnalyzingScreen({super.key});

  @override
  ConsumerState<AnalyzingScreen> createState() => _AnalyzingScreenState();
}

class _AnalyzingScreenState extends ConsumerState<AnalyzingScreen> {
  bool _left = false;

  void _maybeLeave(ReviewSession? s) {
    if (_left || s == null) return;
    if (s.review != null && (s.stage == SessionStage.fullPass || s.stage == SessionStage.done)) {
      _left = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          Navigator.of(context).pushReplacement(
            PageRouteBuilder<void>(
              transitionDuration: HMotion.of(context, HMotion.page),
              pageBuilder: (_, _, _) => const SummaryScreen(),
              transitionsBuilder: (_, a, _, child) => FadeTransition(
                opacity: CurvedAnimation(parent: a, curve: Curves.easeOut),
                child: child,
              ),
            ),
          );
        }
      });
    } else if (s.stage == SessionStage.cancelled) {
      _left = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) Navigator.of(context).pop();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(reviewSessionProvider);
    final settings = ref.watch(settingsProvider);
    _maybeLeave(s);
    final game = s?.game;
    final progress = s?.progress;
    final index = (progress?.index ?? 0).clamp(0, game == null ? 0 : game.plies.length);
    final position = game?.positions[index];
    final last = game != null && index > 0 ? game.plies[index - 1].move : null;
    final margin = HSpace.margin(context);
    final failed = s?.stage == SessionStage.error;
    final moves = game == null ? 0 : game.plies.length;
    final status = s == null || s.stage == SessionStage.loading
        ? 'Getting ready'
        : moves == 0
        ? 'Reviewing'
        : 'Move ${index.clamp(1, moves)} of $moves';

    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop && !_left) ref.read(reviewSessionProvider.notifier).cancel();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: HIconButton(HIcons.close, tooltip: 'Cancel', onPressed: () => Navigator.maybePop(context)),
          actions: [
            HIconButton(
              HIcons.cpu,
              tooltip: 'Engine details',
              color: HColors.textSecondary,
              onPressed: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const DebugScreen())),
            ),
            SizedBox(width: margin - 12),
          ],
        ),
        body: SafeArea(
          top: false,
          child: LayoutBuilder(
            builder: (context, c) {
              final boardSize = (c.maxWidth - 2 * margin).clamp(160.0, (c.maxHeight * 0.48).clamp(160.0, 340.0));
              return Center(
                child: SingleChildScrollView(
                  padding: EdgeInsets.symmetric(horizontal: margin, vertical: HSpace.x4),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 420),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (game != null) ...[
                          Text(
                            '${game.white.name}  vs  ${game.black.name}',
                            textAlign: TextAlign.center,
                            maxLines: 2,
                            style: HType.callout.copyWith(color: HColors.textSecondary),
                          ),
                          const SizedBox(height: HSpace.x5),
                        ],
                        SizedBox(
                          width: boardSize,
                          height: boardSize,
                          child: position == null
                              ? DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: HColors.surface,
                                    borderRadius: BorderRadius.circular(HRadius.board),
                                  ),
                                )
                              : MiniBoard(
                                  board: position.board,
                                  orientation: s!.reviewSide,
                                  theme: settings.boardTheme,
                                  pieceSet: settings.pieceSet,
                                  lastMove: last,
                                ),
                        ),
                        const SizedBox(height: HSpace.x8),
                        if (failed) ...[
                          Icon(HIcons.warning, color: HColors.danger),
                          const SizedBox(height: HSpace.x3),
                          Text(s!.error ?? 'Analysis failed.', textAlign: TextAlign.center, style: HType.body),
                          const SizedBox(height: HSpace.x6),
                          HButton('Back', kind: HButtonKind.ghost, onPressed: () => Navigator.pop(context)),
                        ] else ...[
                          Text('Reviewing your game', textAlign: TextAlign.center, style: HType.title2),
                          const SizedBox(height: HSpace.x1),
                          Semantics(
                            liveRegion: true,
                            child: Text(
                              status,
                              textAlign: TextAlign.center,
                              style: HType.callout.copyWith(color: HColors.textSecondary),
                            ),
                          ),
                          const SizedBox(height: HSpace.x5),
                          SizedBox(
                            width: boardSize * 0.7,
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(2),
                              child: TweenAnimationBuilder<double>(
                                tween: Tween(end: progress?.fraction ?? 0),
                                duration: HMotion.of(context, const Duration(milliseconds: 300)),
                                curve: Curves.easeOutCubic,
                                builder: (context, v, _) =>
                                    LinearProgressIndicator(value: progress == null ? null : v, minHeight: 3),
                              ),
                            ),
                          ),
                          const SizedBox(height: HSpace.x3),
                          Text(
                            'Quick pass first, then ${settings.strengthLabel.toLowerCase()} in the background.',
                            textAlign: TextAlign.center,
                            style: HType.caption.copyWith(color: HColors.textTertiary),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
