import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/design/theme.dart';
import 'package:hindsight/engine/engine_host.dart';
import 'package:hindsight/memory/device_memory.dart';
import 'package:hindsight/memory/memory_governor.dart';
import 'package:hindsight/settings/settings_controller.dart';
import 'package:hindsight/ui/settings/memory_screen.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A part that remembers what it was told to do.
class _Part implements HeavyPart {
  _Part(this.label, this._memory, {this.smallest, this.keep = const Duration(minutes: 5)});
  @override
  final String label;
  @override
  final Duration keep;
  final MemoryGovernor _memory;

  /// The least it can shrink to; null when it is all or nothing.
  final int? smallest;
  int freed = 0;
  Completer<void>? slow;

  Future<int> want(int mb, {int? least, MemoryPriority priority = MemoryPriority.screen}) =>
      _memory.reserve(this, want: mb, least: least, priority: priority);

  @override
  Future<void> free() async {
    await slow?.future;
    freed++;
  }

  @override
  Future<void> shrinkTo(int mb) async {
    await slow?.future;
    if (smallest case final least?) _memory.settle(this, mb < least ? least : mb);
  }
}

void main() {
  var now = DateTime(2026, 3, 1, 12);
  late MemoryGovernor memory;
  late _Part engine, brain;

  void setUpWith({int budget = 400, int? Function()? available}) {
    now = DateTime(2026, 3, 1, 12);
    memory = MemoryGovernor(budgetMb: budget, available: available, now: () => now);
    engine = _Part('engine', memory, smallest: 160);
    brain = _Part('brain', memory, keep: const Duration(minutes: 3));
    addTearDown(memory.dispose);
  }

  group('Making room', () {
    test('what fits is given in full', () async {
      setUpWith();
      expect(await engine.want(230, least: 160), 230);
      expect(await brain.want(120), 120);
      expect(memory.held, {'engine': 230, 'brain': 120});
      expect((engine.freed, brain.freed), (0, 0));
    });

    test('a part takes less rather than throw another out', () async {
      setUpWith();
      await brain.want(120);
      expect(await engine.want(330, least: 160), 280);
      expect(brain.freed, 0);
    });

    test('an idle part goes, unless it was just used for something as pressing', () async {
      setUpWith(budget: 260);
      await engine.want(200, least: 160);
      // Taking turns: the engine shrinks, and over the budget nothing goes.
      expect(await brain.want(120), 120);
      expect((engine.freed, memory.held['engine']), (0, 160));
      now = now.add(const Duration(seconds: 30));
      expect(await engine.want(200, least: 160), 200);
      expect(brain.freed, 1, reason: 'not used for half a minute');
      // A game comes before a screen, however recent.
      expect(await brain.want(120, priority: MemoryPriority.game), 120);
      expect(engine.freed, 1);
    });

    test('a part in use is never freed', () async {
      setUpWith(budget: 260);
      await engine.want(200, least: 160);
      await memory.begin(engine);
      now = now.add(const Duration(minutes: 1));
      expect(await brain.want(165, priority: MemoryPriority.game), 165, reason: 'a game goes ahead, over the budget');
      expect((engine.freed, memory.held['engine']), (0, 160));
      await memory.freeAll();
      expect(engine.freed, 0);
      memory.end(engine);
      await memory.freeAll();
      expect(engine.freed, 1);
      expect(memory.held, isEmpty);
    });

    test('a part that takes its time to shrink is waited for, but not for long', () async {
      now = DateTime(2026, 3, 1, 12);
      memory = MemoryGovernor(budgetMb: 260, now: () => now, patience: const Duration(milliseconds: 50));
      addTearDown(memory.dispose);
      engine = _Part('engine', memory, smallest: 140);
      brain = _Part('brain', memory);
      await engine.want(200, least: 140);
      engine.slow = Completer<void>();
      int? given;
      final first = brain.want(120).then((mb) => given = mb);
      await pumpEventQueue();
      expect(given, isNull);
      engine.slow!.complete();
      await first;
      expect(memory.held, {'engine': 140, 'brain': 120});

      memory.settle(brain, 0);
      memory.settle(engine, 200);
      engine.slow = Completer<void>(); // Never.
      expect(await brain.want(120), 120);
      expect(memory.heldMb, 320);
    });

    test('work nobody waits for waits until there is room', () async {
      setUpWith(budget: 260);
      await engine.want(200, least: 160, priority: MemoryPriority.game);
      await memory.begin(engine);
      int? given;
      unawaited(brain.want(120, priority: MemoryPriority.task).then((mb) => given = mb));
      await pumpEventQueue();
      expect(given, isNull);
      // Meanwhile the brain can still load for a game.
      expect(await brain.want(120, priority: MemoryPriority.game), 120);
      memory.settle(brain, 0);
      await pumpEventQueue();
      expect(given, isNull);
      memory.end(engine);
      now = now.add(const Duration(minutes: 1));
      memory.settle(engine, 0); // Closed.
      await pumpEventQueue();
      expect(given, 120);
    });

    test('where the system says how much is left, that counts too', () async {
      var free = 300;
      setUpWith(budget: 600, available: () => free);
      expect(await engine.want(280, least: 160), 200, reason: 'two thirds of what is left');
      free = 100;
      await memory.begin(engine);
      await expectLater(brain.want(165), throwsA(isA<NotEnoughMemory>()));
      expect(memory.held['brain'], isNull);
      free = 400;
      expect(await brain.want(165), 165);
    });

    test('a lesser use in between does not make a part less pressing', () async {
      setUpWith(budget: 260);
      await brain.want(120, priority: MemoryPriority.game);
      await memory.begin(brain, priority: MemoryPriority.screen); // A reminder.
      memory.end(brain);
      await engine.want(200, least: 160, priority: MemoryPriority.game);
      expect(brain.freed, 0, reason: 'the bot needs it again in a moment');
      now = now.add(const Duration(minutes: 1));
      await memory.begin(brain, priority: MemoryPriority.background);
      memory.end(brain);
      await engine.want(200, least: 160, priority: MemoryPriority.game);
      expect(brain.freed, 1, reason: 'the game was a while ago');
    });

    test('what is only nice to have can ask first', () async {
      int? free;
      setUpWith(budget: 400, available: () => free);
      await engine.want(230, least: 160, priority: MemoryPriority.game);
      expect(memory.hasRoom(brain, 165), isTrue);
      expect(memory.hasRoom(brain, 171), isFalse);
      free = 200;
      expect(memory.hasRoom(brain, 165), isFalse, reason: 'the system has less to give');
      free = null;
      await brain.want(165);
      memory.budgetMb = 260;
      expect(memory.hasRoom(brain, 120), isTrue, reason: 'it is there already');
    });

    test('decisions are made one at a time', () async {
      setUpWith(budget: 260);
      await engine.want(200, least: 160, priority: MemoryPriority.background);
      engine.slow = Completer<void>();
      final first = brain.want(120);
      await pumpEventQueue();
      final back = memory.begin(engine);
      var ready = false;
      unawaited(back.then((_) => ready = true));
      await pumpEventQueue();
      expect(ready, isFalse, reason: 'it is just being freed');
      engine.slow!.complete();
      expect(await first, 120);
      await back;
      expect(engine.freed, 1);
      expect(memory.held, {'brain': 120});
    });
  });

  group('Letting go', () {
    testWidgets('a part nobody uses goes after a while, also one never used', (tester) async {
      setUpWith();
      await brain.want(120);
      await memory.begin(brain);
      await engine.want(200, least: 160);
      await tester.pump(const Duration(minutes: 4));
      expect((brain.freed, engine.freed), (0, 0));
      memory.end(brain);
      await tester.pump(const Duration(minutes: 1, seconds: 1));
      expect((brain.freed, engine.freed), (0, 1));
      await memory.begin(brain); // Used again: the wait starts over.
      memory.end(brain);
      await tester.pump(const Duration(minutes: 2, seconds: 50));
      expect(brain.freed, 0);
      await tester.pump(const Duration(seconds: 11));
      expect(brain.freed, 1);
      expect(memory.held, isEmpty);
    });

    testWidgets('leaving the app frees everything, but a glance away does not', (tester) async {
      setUpWith();
      await engine.want(200, least: 160, priority: MemoryPriority.game);
      await brain.want(120, priority: MemoryPriority.task);
      await memory.begin(brain);
      memory.hide();
      expect(memory.hidden, isTrue);
      await tester.pump(const Duration(seconds: 2));
      memory.show();
      await tester.pump(const Duration(seconds: 5));
      expect((engine.freed, brain.freed), (0, 0));

      memory.hide();
      await tester.pump(const Duration(seconds: 4));
      expect((engine.freed, brain.freed), (1, 0), reason: 'the brain is still measuring');
      memory.end(brain);
      await tester.pump(const Duration(milliseconds: 10));
      expect(brain.freed, 1, reason: 'and goes as soon as it is done');
      memory.show();
      expect(await engine.want(200, least: 160), 200);
    });

    testWidgets('work with a notice keeps what it uses, and only that', (tester) async {
      setUpWith();
      await engine.want(200, least: 160);
      await brain.want(120, priority: MemoryPriority.task);
      await memory.begin(engine);
      memory.working = true;
      memory.hide();
      expect((memory.hidden, memory.resting), (true, false));
      await tester.pump(const Duration(seconds: 4));
      expect(engine.freed, 0);
      memory.end(engine);
      await tester.pump(const Duration(seconds: 10));
      expect(engine.freed, 0, reason: 'the next position needs it');
      memory.working = false;
      await tester.pump(const Duration(milliseconds: 10));
      expect((memory.resting, engine.freed, brain.freed), (true, 1, 1));
    });
  });

  test('the engine gives up hash before threads', () {
    const want = (threads: 4, hashMb: 64);
    // As measured, in MB: 147, 171, 211 and 217 without the hash.
    expect([for (var t = 1; t <= 4; t++) EngineCost.mb((threads: t, hashMb: 0))], [147, 171, 213, 219]);
    expect(EngineCost.mb((threads: 1, hashMb: EngineCost.minHashMb)), EngineCost.least);
    expect(EngineCost.fit(600, want), want);
    expect(EngineCost.fit(260, want), (threads: 4, hashMb: 32));
    expect(EngineCost.fit(240, want), (threads: 4, hashMb: 16));
    expect(EngineCost.fit(200, want), (threads: 2, hashMb: 16));
    expect(EngineCost.fit(0, want), (threads: 1, hashMb: 16));
    expect(EngineCost.fit(200, (threads: 1, hashMb: 16)), (threads: 1, hashMb: 16));
  });

  group('This device', () {
    test('its size sets the budget', () {
      expect(const DeviceMemory(totalMb: 2800).budgetMb, 260);
      expect(const DeviceMemory(totalMb: 3700).budgetMb, 400);
      expect(const DeviceMemory(totalMb: 7600).budgetMb, 600);
      expect(const DeviceMemory(totalMb: 7600, lowRam: true).budgetMb, 260);
      expect(const DeviceMemory().budgetMb, 400, reason: 'unknown: the middle');
      expect(const DeviceMemory(totalMb: 7600, steps: 1).budgetMb, 400);
      expect(const DeviceMemory(totalMb: 2800, steps: 2).budgetMb, 260);
      expect(const DeviceMemory(totalMb: 3000).prefersLight, isTrue);
      expect(const DeviceMemory(totalMb: 7600).prefersLight, isFalse);
      expect(const DeviceMemory(totalMb: 7600, steps: 1).prefersLight, isTrue);
    });

    test('being ended for memory while in use lowers it, once each time', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      Future<int> after(LastExit? exit) async => (await DeviceMemory.learn(prefs, totalMb: 7600, exit: exit)).steps;
      expect(await after(null), 0);
      expect(await after((lowMemory: false, inFront: true, atMs: 1000)), 0);
      expect(await after((lowMemory: true, inFront: false, atMs: 2000)), 0, reason: 'ordinary in the background');
      expect(await after((lowMemory: true, inFront: true, atMs: 3000)), 1);
      expect(await after((lowMemory: true, inFront: true, atMs: 3000)), 1, reason: 'the same one, at the next start');
      expect(await after((lowMemory: true, inFront: true, atMs: 4000)), 2);
      expect(await after((lowMemory: true, inFront: true, atMs: 5000)), 2, reason: 'there is no smaller class');
      final device = await (await DeviceMemory.learn(prefs, totalMb: 7600)).forgive(prefs);
      expect(device.budgetMb, 600);
      expect(await after((lowMemory: true, inFront: true, atMs: 5000)), 0);
    });

    test('reads the memory of the machine it runs on', skip: !Platform.isLinux, () async {
      SharedPreferences.setMockInitialValues({});
      final device = await DeviceMemory.read(await SharedPreferences.getInstance());
      expect(device.totalMb, greaterThan(500));
      final usage = DeviceMemory.usage();
      expect(usage.now, greaterThan(20));
      expect(usage.peak, greaterThan(20));
    });
  });

  testWidgets('Settings › Memory use shows what is loaded and lets go of it', (tester) async {
    tester.view.physicalSize = const Size(1000, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    setUpWith(budget: 400);
    SharedPreferences.setMockInitialValues({'memory.steps': 1});
    final prefs = await SharedPreferences.getInstance();
    await engine.want(230, least: 160);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          memoryProvider.overrideWithValue(memory),
          sharedPreferencesProvider.overrideWithValue(prefs),
          deviceMemoryProvider.overrideWith(() => DeviceMemoryNotifier(const DeviceMemory(totalMb: 7600, steps: 1))),
        ],
        child: MaterialApp(
          theme: buildTheme(),
          home: MemoryScreen(usage: () => (now: 412, peak: 530)),
        ),
      ),
    );
    expect(find.text('412 MB'), findsOneWidget);
    expect(find.text('530 MB'), findsOneWidget);
    expect(find.text('About 230 MB'), findsOneWidget);
    expect(find.text('Not loaded'), findsOneWidget);
    expect(find.textContaining('about 400 MB on this phone, which has 7.4 GB'), findsOneWidget);
    expect(find.text(memoryStepNotice), findsOneWidget);

    await tester.tap(find.text('Let go of them now'));
    await tester.pumpAndSettle();
    expect(engine.freed, 1);
    expect(find.text('Not loaded'), findsNWidgets(2));
    expect(find.text('Let go of them now'), findsNothing);

    await tester.tap(find.text('Use the usual amount again'));
    await tester.pumpAndSettle();
    expect(memory.budgetMb, 600);
    expect(prefs.getInt('memory.steps'), isNull);
    expect(find.text(memoryStepNotice), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
