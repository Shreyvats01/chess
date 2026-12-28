import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../design/bits.dart';
import 'settings.dart';

final sharedPreferencesProvider = Provider<SharedPreferences>((ref) => throw UnimplementedError('overridden in main'));

final settingsProvider = NotifierProvider<SettingsController, AppSettings>(SettingsController.new);

class SettingsController extends Notifier<AppSettings> {
  static const _key = 'settings.v1';

  @override
  AppSettings build() {
    final raw = ref.read(sharedPreferencesProvider).getString(_key);
    var settings = const AppSettings();
    if (raw != null) {
      try {
        settings = AppSettings.fromJson((jsonDecode(raw) as Map).cast<String, Object?>());
      } catch (_) {}
    }
    Haptics.enabled = settings.vibration;
    return settings;
  }

  void update(AppSettings Function(AppSettings s) change) {
    state = change(state);
    Haptics.enabled = state.vibration;
    ref.read(sharedPreferencesProvider).setString(_key, jsonEncode(state.toJson()));
  }

  void reset() => update((_) => const AppSettings());
}
