// Downloads and the analysis go on with the app out of sight, and the
// notification panel says how far they are.
import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/coach/coach_providers.dart';
import 'package:hindsight/coach/coach_service.dart';
import 'package:hindsight/data/backup.dart';
import 'package:hindsight/downloads/downloads.dart';
import 'package:hindsight/memory/memory_governor.dart';
import 'package:hindsight/ml/mind_service.dart';
import 'package:hindsight/notifications/background_work.dart';
import 'package:hindsight/notifications/notices.dart';
import 'package:hindsight/session/batch_analyzer.dart';
import 'package:hindsight/settings/settings_controller.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes.dart';

/// An analysis the test moves on.
class _Batch extends BatchAnalyzer {
  int cancelled = 0, aside = 0;
  void to(BatchProgress? p) => state = p;
  @override
  void cancel() {
    cancelled++;
    state = state?.copyWith(running: false);
  }

  @override
  void stepAside() => aside++;
}

BatchProgress _games(int done, {int total = 20, bool running = true, int learned = 0}) =>
    BatchProgress(total: total, done: done, learned: learned, running: running);

const _loading = ExtraState(ExtraStage.downloading, received: 118000000, total: 270000000);

void main() {
  group('the notice', () {
    test('counts the games', () {
      final n = describeWork(_games(7), const {})!;
      expect((n.title, n.text, n.progress), ('7 of 20 games analysed', 'Your coach learns from your games', 35));
      expect([for (final a in n.actions) a.label], ['Stop']);
    });

    test('has the downloads beside the games', () {
      final n = describeWork(_games(7), const {Extra.puzzles: _loading})!;
      expect(n.text, 'Your coach learns from your games · Puzzle library 43%');
      expect([for (final a in n.actions) a.label], ['Stop analysis', 'Stop download']);
    });

    test('says how far a download is, and what comes next', () {
      final n = describeWork(null, const {
        Extra.brain: ExtraState(ExtraStage.downloading, received: 4000000, total: 45800000),
        Extra.puzzles: ExtraState(ExtraStage.waiting),
      })!;
      expect((n.title, n.text), ('Downloading the coach brain · 8%', '4.0 of 46 MB · Puzzle library is next'));
      expect(n.target, NoticeTarget.brain);
      final b = describeWork(null, const {Extra.puzzles: ExtraState(ExtraStage.building, kept: 412000, built: 0.5)})!;
      expect((b.title, b.text, b.progress), ('Building the puzzle library · 50%', '412k puzzles so far', 50));
    });

    test('is gone when nothing is at work', () {
      expect(describeWork(null, const {}), isNull);
      expect(describeWork(_games(20, running: false), const {Extra.brain: ExtraState(ExtraStage.done)}), isNull);
    });

    test('a finished analysis says what came of it', () {
      expect(describeGames(_games(20, running: false, learned: 20))!.title, '20 games are analysed');
      expect(describeGames(_games(20, running: false, learned: 18))!.text, contains('18 of them'));
      expect(describeGames(_games(0, running: false)), isNull, reason: 'stopped before the first');
    });
  });

  group('with the app', () {
    late SharedPreferences prefs;
    late MemoryGovernor memory;
    late FakePanel panel;
    late _Batch batch;
    late BackgroundWork work;
    late WidgetRef ref;

    Future<void> start(WidgetTester tester, {DateTime? now}) async {
      SharedPreferences.setMockInitialValues({});
      prefs = await SharedPreferences.getInstance();
      memory = MemoryGovernor();
      panel = FakePanel();
      batch = _Batch();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            memoryProvider.overrideWithValue(memory),
            noticePanelProvider.overrideWithValue(panel),
            batchAnalyzerProvider.overrideWith(() => batch),
          ],
          child: Consumer(
            builder: (_, r, _) {
              ref = r;
              return const SizedBox();
            },
          ),
        ),
      );
      ref.read(batchAnalyzerProvider);
      work = BackgroundWork(ref, now: () => now ?? DateTime(2026, 5, 1, 15))..start();
      addTearDown(() => work.dispose());
    }

    void hide() {
      memory.hide();
      work.hidden();
    }

    void show() {
      memory.show();
      work.shown();
    }

    testWidgets('the panel follows the analysis, at most once a second', (tester) async {
      await start(tester);
      batch.to(_games(0));
      await tester.pump();
      expect(panel.log, ['start 0 of 20 games analysed']);
      batch.to(_games(1));
      batch.to(_games(2));
      await tester.pump(const Duration(milliseconds: 500));
      expect(panel.log, hasLength(1));
      await tester.pump(const Duration(milliseconds: 600));
      expect(panel.log.last, 'update 2 of 20 games analysed');
      hide();
      expect(memory.resting, isFalse, reason: 'it goes on out of sight');
      batch.to(_games(20, learned: 20, running: false));
      await tester.pump(const Duration(seconds: 4));
      expect(panel.log.sublist(2), ['post games 20 games are analysed', 'end']);
      expect(memory.resting, isTrue);
      show();
      await tester.pump();
      expect(panel.log, contains('clear games'));
    });

    testWidgets('in sight, a result is not said again; at night it makes no sound', (tester) async {
      await start(tester, now: DateTime(2026, 5, 1, 23));
      batch.to(_games(19));
      batch.to(_games(20, running: false));
      await tester.pump(const Duration(seconds: 1));
      expect(panel.log.where((l) => l.startsWith('post')), isEmpty);
      batch.to(_games(19));
      await tester.pump();
      hide();
      batch.to(_games(20, running: false));
      await tester.pump(const Duration(seconds: 4));
      expect(panel.log, contains('post games 20 games are analysed (silent)'));
    });

    testWidgets('its button stops the analysis', (tester) async {
      await start(tester);
      batch.to(_games(3));
      await tester.pump();
      panel.press.add(WorkAction.stopGames);
      await tester.pump();
      expect(batch.cancelled, 1);
      await tester.pump();
      expect(panel.log.last, 'end');
    });

    testWidgets('where the phone refuses, work waits for the app', (tester) async {
      await start(tester);
      panel.refuses = true;
      batch.to(_games(3));
      await tester.pump();
      hide();
      expect(memory.resting, isTrue);
      batch.to(_games(4));
      await tester.pump(const Duration(seconds: 4));
      expect(panel.log, isEmpty);
      panel.refuses = false;
      show();
      await tester.pump();
      expect(panel.log, contains('start 4 of 20 games analysed'));
    });

    testWidgets('it stops by itself before Android stops the app', (tester) async {
      await start(tester);
      batch.to(_games(3));
      await tester.pump();
      hide();
      await tester.pump(const Duration(hours: 5, minutes: 31));
      expect(panel.log.sublist(1), ['end', 'post games Paused (silent)']);
      expect(memory.resting, isTrue);
      expect(batch.aside, 1);
      show();
      await tester.pump();
      expect(panel.log.last, 'start 3 of 20 games analysed');
    });
  });

  group('downloads', () {
    late Directory dir;
    late FakeMindFiles mind;
    late FakeLibrary library;
    late ProviderContainer container;

    Future<void> start([Map<String, Object> saved = const {}]) async {
      dir = Directory.systemTemp.createTempSync('extras');
      SharedPreferences.setMockInitialValues(saved);
      final prefs = await SharedPreferences.getInstance();
      mind = FakeMindFiles(dir);
      library = FakeLibrary(dir);
      container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          mindProvider.overrideWithValue(mind),
          coachProvider.overrideWithValue(library),
        ],
      );
      addTearDown(() {
        container.dispose();
        dir.deleteSync(recursive: true);
      });
      container.listen(downloadsProvider, (_, _) {});
    }

    Downloads downloads() => container.read(downloadsProvider.notifier);
    ExtraStage? stage(Extra e) => container.read(downloadsProvider)[e]?.stage;
    String? wanted(Extra e) => container.read(sharedPreferencesProvider).getString('download.${e.name}');

    test('one after the other, and remembered until they are there', () async {
      await start();
      unawaited(downloads().getBrain(FakeMindFiles.light));
      unawaited(downloads().getPuzzles());
      await pumpEventQueue();
      expect((stage(Extra.brain), stage(Extra.puzzles)), (ExtraStage.downloading, ExtraStage.waiting));
      expect((wanted(Extra.brain), wanted(Extra.puzzles)), ('light', 'best'));
      mind.finish();
      await pumpEventQueue();
      expect((stage(Extra.brain), stage(Extra.puzzles)), (ExtraStage.done, ExtraStage.downloading));
      expect(wanted(Extra.brain), isNull);
      library.finish();
      await pumpEventQueue();
      expect(stage(Extra.puzzles), ExtraStage.building);
      library.build.add(const ImportUpdate(fraction: 0.5, rows: 10, kept: 5, done: false));
      await pumpEventQueue();
      expect(container.read(downloadsProvider)[Extra.puzzles]!.fraction, 0.5);
      await library.build.close();
      await pumpEventQueue();
      expect(stage(Extra.puzzles), ExtraStage.done);
      expect(wanted(Extra.puzzles), isNull);
    });

    test('the next start goes on with what is missing', () async {
      await start({'download.puzzles': 'everything'});
      library.puzzleDownload.writeAsStringSync('all of it');
      unawaited(downloads().resume());
      await pumpEventQueue();
      expect(library.downloads, 0, reason: 'the file is there');
      expect(library.built, [LibrarySize.everything]);
      await library.build.close();
    });

    test('a lost connection is tried again when the app is opened', () async {
      await start();
      unawaited(downloads().getBrain(FakeMindFiles.light));
      await pumpEventQueue();
      mind.fail(const SocketException('gone'));
      await pumpEventQueue();
      expect(stage(Extra.brain), ExtraStage.failed);
      expect(wanted(Extra.brain), 'light');
      unawaited(downloads().resume());
      await pumpEventQueue();
      expect(stage(Extra.brain), ExtraStage.downloading);
      mind.finish();
    });

    test('a damaged file is not fetched again on its own, only when asked', () async {
      await start();
      unawaited(downloads().getBrain(FakeMindFiles.light));
      await pumpEventQueue();
      mind.fail(StateError('not the published file'));
      await pumpEventQueue();
      expect((stage(Extra.brain), wanted(Extra.brain)), (ExtraStage.failed, null));
      unawaited(downloads().retry(Extra.brain));
      await pumpEventQueue();
      expect(stage(Extra.brain), ExtraStage.downloading);
      mind.finish();
    });

    test('stopping one forgets it, and the next goes on', () async {
      await start();
      unawaited(downloads().getBrain(FakeMindFiles.light));
      unawaited(downloads().getPuzzles());
      await pumpEventQueue();
      await downloads().cancel(Extra.brain);
      await pumpEventQueue();
      expect((stage(Extra.brain), wanted(Extra.brain)), (null, null));
      expect(stage(Extra.puzzles), ExtraStage.downloading);
      await downloads().cancel(Extra.puzzles);
      await pumpEventQueue();
      expect(container.read(downloadsProvider), isEmpty);
    });
  });

  test('what is under way on one phone does not travel in a backup', () {
    for (final key in ['download.brain', 'batch.left', 'notices.asked', 'memory.steps']) {
      expect(staysOnPhone(key), isTrue, reason: key);
    }
    expect(staysOnPhone('notices.results'), isFalse);
  });
}
