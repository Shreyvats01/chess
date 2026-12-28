import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../coach/coach_providers.dart';
import '../../coach/coach_service.dart';
import '../../design/design.dart';
import '../../play/last_setup.dart';
import '../../play/play_controller.dart';
import '../../play/play_setup.dart';
import '../../play/time_control.dart';
import '../../settings/settings_controller.dart';
import '../plan/plan_card.dart';
import '../play/game_screen.dart';
import 'endgame_screen.dart';
import 'playouts_screen.dart';

/// A step of the session with a board of its own: an endgame or a position to
/// play out, or a game. Says what comes and why, opens it, and takes the player back. It
/// can also be left for another day.
class HandOver extends ConsumerStatefulWidget {
  const HandOver({super.key, required this.drill, required this.onBack, required this.onLater});

  final Drill drill;

  /// The player is back, whether it was finished or not.
  final VoidCallback onBack;
  final VoidCallback onLater;

  @override
  ConsumerState<HandOver> createState() => _HandOverState();
}

class _HandOverState extends ConsumerState<HandOver> {
  bool _busy = false;

  /// Opens the other screen with [open], and waits until the player is back.
  Future<void> _open(Future<void> Function() open) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await open();
      if (mounted) widget.onBack();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(coachErrorText(e))));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _game(Future<void> Function(PlayController play)? start) async {
    final navigator = Navigator.of(context);
    final started = start?.call(ref.read(playControllerProvider.notifier));
    final route = MaterialPageRoute<void>(builder: (_) => const GameScreen());
    final closed = navigator.push(route);
    try {
      await started;
    } catch (_) {
      if (route.isActive) navigator.removeRoute(route);
      rethrow;
    }
    await closed;
    if (mounted) ref.invalidate(savedGameProvider);
  }

  @override
  Widget build(BuildContext context) => switch (widget.drill.kind) {
    DrillKind.game => _gameView(),
    DrillKind.playout => _playoutView(),
    _ => _endgameView(),
  };

  Widget _endgameView() {
    final id = widget.drill.puzzle?.id.split(':').last;
    final def = ref.watch(endgamesProvider).value?.where((e) => e.id == id).firstOrNull;
    return _view(
      icon: HIcons.crown,
      title: def?.title ?? 'An endgame',
      detail: def?.about ?? '',
      action: 'Play it out',
      onOpen: def == null ? null : () => _open(() => openEndgame(context, ref, def)),
    );
  }

  Widget _playoutView() {
    final id = widget.drill.puzzle?.id;
    final def = ref.watch(playoutsProvider).value?.where((p) => p.id == id).firstOrNull;
    return _view(
      icon: HIcons.play,
      title: def?.title ?? 'From one of your games',
      detail: def == null ? '' : 'Up to ${def.moves} moves against a bot at your level.',
      action: 'Play it out',
      onOpen: def == null ? null : () => _open(() => openPlayout(context, ref, def)),
    );
  }

  Widget _gameView() {
    final prefs = ref.watch(sharedPreferencesProvider);
    final current = ref.watch(playControllerProvider);
    final saved = ref.watch(savedGameProvider);
    if (current != null && !current.over) {
      return _view(
        icon: HIcons.sword,
        title: 'Your game goes on',
        detail: 'Against ${current.botName} ${current.setup.botRating}, move ${(current.moves.length + 2) ~/ 2}.',
        action: 'Continue',
        onOpen: () => _open(() => _game(null)),
      );
    }
    if (saved != null) {
      return _view(
        icon: HIcons.sword,
        title: 'An unfinished game',
        detail:
            'Against a bot of ${saved.setup.botRating}, move ${(saved.ucis.length + 2) ~/ 2}. Finishing it counts for today.',
        action: 'Resume',
        onOpen: () => _open(() => _game((play) => play.resume(saved))),
      );
    }
    final last = LastSetup.load(prefs);
    final rating = last.rating ?? suggestedBotRating(ref.watch(progressProvider).value?.suggestedBot);
    final base = Duration(minutes: widget.drill.baseMin ?? 10);
    final control = TimeControl.presets.firstWhere((c) => c.base == base, orElse: () => TimeControl.presets[2]);
    final help = switch (last.guidance) {
      Guidance.off => 'no help',
      Guidance.blunderCheck => 'a blunder check',
      Guidance.hints => 'hints when you ask',
      Guidance.coach => 'the coach\'s comments',
    };
    return _view(
      icon: HIcons.sword,
      title: 'A game',
      detail:
          'Against the coach bot at $rating, ${control.label}, with $help. '
          'Any other game you play from the Play tab today counts too.',
      action: 'Play',
      onOpen: () => _open(
        () => _game(
          (play) => play.start(
            PlaySetup(
              botRating: rating,
              side: SideChoice.random.pick(),
              control: control,
              guidance: last.guidance,
              fade: last.fade,
            ),
          ),
        ),
      ),
    );
  }

  Widget _view({
    required IconData icon,
    required String title,
    required String detail,
    required String action,
    required VoidCallback? onOpen,
  }) {
    final margin = HSpace.margin(context);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Padding(
          padding: EdgeInsets.all(margin),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: Center(
                  child: SingleChildScrollView(
                    child: Column(
                      children: [
                        Icon(icon, size: 48, color: HColors.text),
                        const SizedBox(height: HSpace.x4),
                        Text(title, style: HType.title1, textAlign: TextAlign.center),
                        const SizedBox(height: HSpace.x3),
                        Text(widget.drill.why, style: HType.body, textAlign: TextAlign.center),
                        if (detail.isNotEmpty) ...[
                          const SizedBox(height: HSpace.x3),
                          Text(detail, style: HType.caption, textAlign: TextAlign.center),
                        ],
                        if (widget.drill.kind == DrillKind.game)
                          const FocusCard(padding: EdgeInsets.only(top: HSpace.x6)),
                      ],
                    ),
                  ),
                ),
              ),
              Row(
                children: [
                  Expanded(
                    child: HButton('Not today', kind: HButtonKind.ghost, onPressed: _busy ? null : widget.onLater),
                  ),
                  const SizedBox(width: HSpace.x3),
                  Expanded(
                    child: HButton(action, icon: HIcons.play, loading: _busy, onPressed: onOpen),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
