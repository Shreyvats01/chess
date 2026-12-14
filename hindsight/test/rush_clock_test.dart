import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/ui/train/rush.dart';

/// A stopwatch whose time the test moves.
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
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('counts down in whole seconds and expires once', (tester) async {
    final watch = _Watch();
    var expired = 0;
    final clock = RushClock(onExpired: () => expired++, watch: watch)..start();
    final seen = <Duration>[];
    clock.left.addListener(() => seen.add(clock.left.value));

    watch.now = const Duration(milliseconds: 400);
    await tester.pump(const Duration(milliseconds: 200));
    expect(clock.left.value, rushTime, reason: "2:59.6 left reads 3:00");

    watch.now = const Duration(seconds: 1, milliseconds: 10);
    await tester.pump(const Duration(milliseconds: 200));
    expect(clock.left.value, const Duration(minutes: 2, seconds: 59));
    // Several ticks within one second notify once.
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 200));
    expect(seen, [const Duration(minutes: 2, seconds: 59)]);

    watch.now = rushTime + const Duration(milliseconds: 1);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 200));
    expect(clock.left.value, Duration.zero);
    expect(expired, 1);
    expect(watch.isRunning, isFalse);
    clock.dispose();
  });

  testWidgets('pauses and resumes', (tester) async {
    final watch = _Watch();
    final clock = RushClock(onExpired: () {}, watch: watch)..start();
    clock.pause();
    expect(watch.isRunning, isFalse);
    clock.start();
    expect(watch.isRunning, isTrue);
    clock.stop();
    // A stopped clock does not start again.
    clock.start();
    expect(watch.isRunning, isFalse);
    clock.dispose();
  });
}
