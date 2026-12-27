import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../design/design.dart';

const rushTime = Duration(minutes: 3);
const rushLives = 3;

/// Puzzle Rush's countdown. It reads a stopwatch, so a late timer tick
/// never costs time, and [left] changes once a second: only the widgets
/// listening to it rebuild, not the board.
class RushClock {
  RushClock({required this.onExpired, @visibleForTesting Stopwatch? watch}) : _watch = watch ?? Stopwatch();

  final VoidCallback onExpired;
  final ValueNotifier<Duration> left = ValueNotifier(rushTime);
  final Stopwatch _watch;
  Timer? _timer;
  bool _over = false;

  bool get running => _watch.isRunning;

  void start() {
    if (_over || _watch.isRunning) return;
    _watch.start();
    _timer ??= Timer.periodic(const Duration(milliseconds: 200), (_) => _tick());
  }

  /// Stops the countdown while the app is in the background.
  void pause() => _watch.stop();

  void stop() {
    _over = true;
    _watch.stop();
    _timer?.cancel();
    _timer = null;
  }

  void dispose() {
    stop();
    left.dispose();
  }

  void _tick() {
    if (_over) return;
    final remaining = rushTime - _watch.elapsed;
    if (remaining <= Duration.zero) {
      left.value = Duration.zero;
      stop();
      onExpired();
      return;
    }
    // Whole seconds, rounded up, so the display reads 3:00 at the start.
    left.value = Duration(seconds: (remaining.inMilliseconds / 1000).ceil());
  }
}

class RushStatus extends StatelessWidget {
  const RushStatus({super.key, required this.left, required this.lives, required this.score});
  final ValueListenable<Duration> left;
  final int lives, score;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(right: HSpace.x4),
      child: Row(
        children: [
          for (var i = 0; i < rushLives; i++)
            Icon(
              i < lives ? HIcons.checkCircleFill : HIcons.close,
              size: 16,
              color: i < lives ? HColors.win : HColors.danger,
            ),
          const SizedBox(width: HSpace.x3),
          Text('$score', style: HType.headline),
          const SizedBox(width: HSpace.x3),
          ValueListenableBuilder<Duration>(
            valueListenable: left,
            builder: (context, left, _) {
              final s = left.inSeconds.clamp(0, 9999);
              return Text(
                '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}',
                style: HType.callout.copyWith(color: s <= 10 ? HColors.danger : HColors.textSecondary),
                semanticsLabel: '$s seconds left',
              );
            },
          ),
        ],
      ),
    );
  }
}

class RunSummary extends StatelessWidget {
  const RunSummary({
    super.key,
    required this.rush,
    required this.solved,
    required this.done,
    required this.xp,
    required this.best,
    required this.onDone,
    this.news,
  });
  final bool rush;
  final int solved, done, xp;
  final int? best;
  final VoidCallback onDone;

  /// What the run earned besides.
  final Widget? news;

  @override
  Widget build(BuildContext context) {
    final margin = HSpace.margin(context);
    final title = rush
        ? '$solved solved'
        : switch (done) {
            0 when xp > 0 => 'Session done',
            0 => 'Nothing to train right now',
            _ when solved >= done * 0.7 => 'Great work',
            _ when solved == 0 => 'Done. These will come back.',
            _ => 'Session done',
          };
    final subtitle = rush
        ? (best != null && solved >= best! && solved > 0 ? 'A new best.' : 'Best: ${best ?? 0}')
        : switch (done) {
            0 when xp > 0 => '+$xp XP',
            0 => 'Come back later, or try another mode.',
            _ => '$solved of $done solved  ·  +$xp XP',
          };
    return Padding(
      padding: EdgeInsets.all(margin),
      child: Column(
        children: [
          const Spacer(),
          Icon(
            rush ? HIcons.trophy : HIcons.checkCircle,
            size: 56,
            color: done == 0 && xp == 0 ? HColors.textTertiary : HColors.win,
          ),
          const SizedBox(height: HSpace.x4),
          Text(title, style: HType.title1, textAlign: TextAlign.center),
          const SizedBox(height: HSpace.x2),
          Text(
            subtitle,
            style: HType.body.copyWith(color: HColors.textSecondary),
            textAlign: TextAlign.center,
          ),
          if (news case final news?)
            Padding(
              padding: const EdgeInsets.only(top: HSpace.x4),
              child: news,
            ),
          const Spacer(),
          HButton('Done', expand: true, onPressed: onDone),
        ],
      ),
    );
  }
}
