import 'package:dartchess/dartchess.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/play/time_control.dart';

class _Watch implements Stopwatch {
  Duration now = Duration.zero;
  bool _running = false;
  @override
  Duration get elapsed => now;
  @override
  bool get isRunning => _running;
  @override
  void start() => _running = true;
  @override
  void stop() => _running = false;
  @override
  void reset() => now = Duration.zero;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  const control = TimeControl(Duration(minutes: 3), Duration(seconds: 2));

  test('only the side to move runs; a press adds the increment', () {
    final w = _Watch();
    final clock = GameClock(control, watch: w)..start(Side.white);
    w.now = const Duration(seconds: 10);
    expect(clock.remaining(Side.white), const Duration(minutes: 2, seconds: 50));
    expect(clock.remaining(Side.black), const Duration(minutes: 3));
    expect(clock.press(Side.white), const Duration(minutes: 2, seconds: 52));
    expect(clock.running, isNull);
    // A side whose clock is not running gets no increment.
    expect(clock.press(Side.black), const Duration(minutes: 3));
  });

  test('flags at zero, pauses and restores', () {
    final w = _Watch();
    final clock = GameClock(control, watch: w)..start(Side.black);
    w.now = const Duration(minutes: 4);
    expect(clock.flagged(Side.black), isTrue);
    expect(clock.remaining(Side.black), Duration.zero);
    expect(clock.press(Side.black), Duration.zero, reason: 'no increment after flagging');

    clock.start(Side.white);
    w.now = const Duration(seconds: 30);
    clock.pause();
    expect(clock.running, isNull);
    expect(clock.remaining(Side.white), const Duration(minutes: 2, seconds: 30));
    clock.restore(white: const Duration(seconds: 5), black: const Duration(seconds: 6));
    expect(clock.remaining(Side.white), const Duration(seconds: 5));
  });

  test('labels and kinds', () {
    expect(control.label, '3 + 2');
    expect(control.kind, 'Blitz');
    expect(const TimeControl(Duration(minutes: 10), Duration(seconds: 5)).kind, 'Rapid');
    expect(const TimeControl(Duration(minutes: 1), Duration.zero).kind, 'Bullet');
    expect(const TimeControl.untimed().label, 'No clock');
    expect(TimeControl.fromJson(control.toJson()), control);
    expect(TimeControl.fromJson(const TimeControl.untimed().toJson()), const TimeControl.untimed());
  });
}
