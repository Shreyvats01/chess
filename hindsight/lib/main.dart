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
import 'data/book_repository.dart';
import 'data/db.dart';
import 'data/review_store.dart';
import 'engine/engine_host.dart';
import 'memory/device_memory.dart';
import 'memory/memory_governor.dart';
import 'ml/mind_service.dart';
import 'providers.dart';
import 'settings/settings_controller.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = await SharedPreferences.getInstance();
  final support = await getApplicationSupportDirectory();
  final factory = databaseFactoryForPlatform();
  final config = ReviewConfig.parse(await rootBundle.loadString('assets/config/review_config.json'));
  final book = await BookRepository.open(factory, support);
  final store = await ReviewStore.open(factory, support);
  final device = await DeviceMemory.read(prefs);
  final memory = MemoryGovernor(budgetMb: device.budgetMb, available: DeviceMemory.availableMb);
  // The coach is separate from reviewing: if it cannot open, reviews still work.
  CoachService? coach;
  Object? coachError;
  try {
    coach = await CoachService.open(support);
  } catch (e) {
    coachError = e;
    debugPrint('The coach could not open: $e');
  }
  runApp(ProviderScope(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      reviewConfigProvider.overrideWithValue(config),
      bookRepositoryProvider.overrideWithValue(book),
      reviewStoreProvider.overrideWithValue(store),
      engineHostProvider.overrideWithValue(EngineHost(support, memory: memory)),
      mindProvider.overrideWithValue(MindService(Directory(p.join(support.path, 'mind')), memory: memory)),
      memoryProvider.overrideWithValue(memory),
      deviceMemoryProvider.overrideWith(() => DeviceMemoryNotifier(device)),
      if (coach != null)
        coachProvider.overrideWithValue(coach)
      else
        coachProvider.overrideWith((ref) => throw StateError('The coach could not start: $coachError')),
    ],
    child: const HindsightApp(),
  ));
}
