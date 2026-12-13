import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../session/review_session.dart';
import '../../settings/settings_controller.dart';
import '../../theme/palette.dart';
import '../debug/debug_screen.dart';
import '../summary/summary_screen.dart';
import '../widgets/board/chess_board.dart';

/// Board replaying the game, progress, depth and Cancel. Moves on to the
/// Review Summary as soon as the quick pass finishes.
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
          Navigator.of(context).pushReplacement(PageRouteBuilder<void>(
            pageBuilder: (_, _, _) => const SummaryScreen(),
            transitionsBuilder: (_, a, _, child) => FadeTransition(opacity: a, child: child),
          ));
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
    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop && !_left) ref.read(reviewSessionProvider.notifier).cancel();
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Analyzing'),
          actions: [
            IconButton(
              tooltip: 'Engine details',
              icon: const Icon(Icons.memory_rounded),
              onPressed: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const DebugScreen())),
            ),
          ],
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: ListView(
                padding: const EdgeInsets.all(20),
                children: [
                  if (game != null)
                    Text('${game.white.name} vs ${game.black.name}',
                        textAlign: TextAlign.center, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 16),
                  if (position != null)
                    ChessBoard(
                      position: position,
                      orientation: s!.reviewSide,
                      theme: settings.boardTheme,
                      pieceSet: settings.pieceSet,
                      coordinates: settings.coordinates,
                      lastMove: last,
                      animate: false,
                    )
                  else
                    const AspectRatio(aspectRatio: 1, child: ColoredBox(color: Palette.surface)),
                  const SizedBox(height: 24),
                  if (s?.stage == SessionStage.error) ...[
                    Text(s!.error ?? 'Analysis failed.', style: const TextStyle(color: Color(0xFFFF8A80))),
                    const SizedBox(height: 16),
                    OutlinedButton(onPressed: () => Navigator.pop(context), child: const Text('Back')),
                  ] else ...[
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        s == null || s.stage == SessionStage.loading
                            ? 'Preparing…'
                            : progress?.label.replaceFirst('Analyzing', 'Analyzing') ?? 'Analyzing…',
                        textAlign: TextAlign.center,
                        style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
                      ),
                    ),
                    const SizedBox(height: 10),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(6),
                      child: LinearProgressIndicator(
                        value: progress?.fraction,
                        minHeight: 8,
                        backgroundColor: Palette.surfaceHigh,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      progress?.depth == null ? '' : 'Depth ${progress!.depth}  ·  quick pass, then ${settings.strengthLabel}',
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Palette.textMuted),
                    ),
                    const SizedBox(height: 24),
                    OutlinedButton(
                      onPressed: () {
                        ref.read(reviewSessionProvider.notifier).cancel();
                      },
                      child: const Text('Cancel'),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
