import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:review_core/review_core.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app.dart';
import 'coach/coach_providers.dart';
import 'coach/coach_service.dart';
import 'data/backup.dart';
import 'data/book_repository.dart';
import 'data/db.dart';
import 'data/review_store.dart';
import 'design/design.dart';
import 'downloads/downloads.dart';
import 'engine/engine_host.dart';
import 'memory/device_memory.dart';
import 'memory/memory_governor.dart';
import 'ml/mind_service.dart';
import 'providers.dart';
import 'session/batch_analyzer.dart';
import 'session/review_session.dart';
import 'settings/settings_controller.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await _start();
}

Future<void> _start() async {
  final prefs = await SharedPreferences.getInstance();
  final support = await getApplicationSupportDirectory();
  final factory = databaseFactoryForPlatform();
  final config = ReviewConfig.parse(await rootBundle.loadString('assets/config/review_config.json'));
  final book = await BookRepository.open(factory, support);
  // A backup the player restored goes in before anything is opened.
  final restore = PendingRestore(support, prefs);
  var restored = false;
  String? notice;
  try {
    restored = await restore.apply();
  } catch (e) {
    debugPrint('The backup could not be put in place: $e');
    await restore.undo();
    notice = _notRestored;
  }
  late ReviewStore store;
  CoachService? coach;
  Object? coachError;
  Future<void> open() async {
    store = await ReviewStore.open(factory, support);
    // The coach is separate from reviewing: if it cannot open, reviews still work.
    try {
      coach = await CoachService.open(support);
      coachError = null;
    } catch (e) {
      coachError = e;
      debugPrint('The coach could not open: $e');
    }
  }

  await open();
  if (restored) {
    if (coachError == null) {
      await restore.confirm();
      notice = 'Your backup is restored.';
    } else {
      await store.close();
      await restore.undo();
      await open();
      notice = _notRestored;
    }
  }
  final device = await DeviceMemory.read(prefs);
  final memory = MemoryGovernor(budgetMb: device.budgetMb, available: DeviceMemory.availableMb);
  late final ProviderContainer container;

  /// Lets go of everything that is open and starts again.
  Future<void> restart() async {
    await container.read(downloadsProvider.notifier).pause();
    container.read(batchAnalyzerProvider.notifier).cancel();
    container.read(reviewSessionProvider.notifier).close();
    await memory.freeAll();
    runApp(ColoredBox(color: HColors.bg));
    // Never wait long for a frame: there is none while the app is hidden.
    await WidgetsBinding.instance.endOfFrame.timeout(const Duration(seconds: 1), onTimeout: () {});
    container.dispose();
    await CoachService.close();
    await store.close();
    await _start();
  }

  container = ProviderContainer(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      reviewConfigProvider.overrideWithValue(config),
      bookRepositoryProvider.overrideWithValue(book),
      reviewStoreProvider.overrideWithValue(store),
      engineHostProvider.overrideWithValue(EngineHost(support, memory: memory)),
      mindProvider.overrideWithValue(
        MindService(
          Directory(p.join(support.path, 'mind')),
          bundled: (file) => rootBundle.load('assets/mind/$file'),
          memory: memory,
        ),
      ),
      memoryProvider.overrideWithValue(memory),
      deviceMemoryProvider.overrideWith(() => DeviceMemoryNotifier(device)),
      backupProvider.overrideWithValue(BackupService(support: support, prefs: prefs, reviews: store, factory: factory)),
      restartProvider.overrideWithValue(restart),
      startNoticeProvider.overrideWithValue(notice),
      if (coach case final coach?)
        coachProvider.overrideWithValue(coach)
      else
        coachProvider.overrideWith((ref) => throw StateError('The coach could not start: $coachError')),
    ],
  );
  runApp(UncontrolledProviderScope(key: UniqueKey(), container: container, child: const HindsightApp()));
}

const _notRestored = 'The backup could not be restored. Your data is as it was.';
