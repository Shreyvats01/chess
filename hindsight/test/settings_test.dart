import 'dart:convert';

import 'package:dartchess/dartchess.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/design/bits.dart';
import 'package:hindsight/settings/settings_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:hindsight/settings/settings.dart';
import 'package:hindsight/design/board_theme.dart';

void main() {
  test('settings survive a JSON round trip', () {
    const s = AppSettings(
      strength: EngineStrength.custom,
      customUseTime: true,
      customSeconds: 2.5,
      threadsOverride: 1,
      hashMb: 128,
      exploreLines: 5,
      ratingAware: false,
      manualRating: 1350,
      strictness: 'strict',
      showBrilliantAndGreat: false,
      bookSource: BookSource.polyglot,
      polyglotPath: '/books/main.bin',
      evalFormat: EvalFormat.winPercent,
      autoBestArrow: false,
      badgesOnBoard: false,
      boardTheme: BoardTheme.slate,
      pieceSet: 1,
      coordinates: false,
      sound: false,
      vibration: false,
    );
    final back = AppSettings.fromJson(jsonDecode(jsonEncode(s.toJson())) as Map<String, Object?>);
    expect(back.toJson(), s.toJson());
    expect(back.engineKey, s.engineKey);
    expect(back.classificationKey, s.classificationKey);
  });

  test('vibration is on unless stored off', () {
    expect(const AppSettings().vibration, isTrue);
    expect(AppSettings.fromJson({'sound': false}).vibration, isTrue);
    expect(AppSettings.fromJson({'vibration': false}).vibration, isFalse);
  });

  test('no haptic reaches the platform while vibration is off', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final calls = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'HapticFeedback.vibrate') calls.add(call.arguments as String);
        return null;
      },
    );
    addTearDown(() {
      Haptics.enabled = true;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      );
    });
    SharedPreferences.setMockInitialValues({'settings.v1': '{"vibration": false}'});
    final container = ProviderContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(await SharedPreferences.getInstance())],
    );
    addTearDown(container.dispose);

    container.read(settingsProvider);
    Haptics.step();
    Haptics.error();
    Haptics.brilliant();
    await Future<void>.delayed(Duration.zero);
    expect(calls, isEmpty);

    container.read(settingsProvider.notifier).update((s) => s.copyWith(vibration: true));
    Haptics.step();
    await Future<void>.delayed(Duration.zero);
    expect(calls, hasLength(1));
  });

  test('unknown or out-of-range stored values fall back safely', () {
    final s = AppSettings.fromJson({
      'strength': 'ludicrous',
      'hashMb': 1,
      'exploreLines': 40,
      'pieceSet': 9,
      'boardTheme': 7,
    });
    expect(s.strength, const AppSettings().strength);
    expect(s.hashMb, 16);
    expect(s.exploreLines, 5);
    expect(s.pieceSet, 1);
    expect(s.boardTheme, const AppSettings().boardTheme);
  });

  test('engine settings and classification settings have separate cache keys', () {
    const base = AppSettings();
    expect(base.copyWith(strength: EngineStrength.deep).engineKey, isNot(base.engineKey));
    expect(base.copyWith(strength: EngineStrength.deep).classificationKey, base.classificationKey);
    expect(base.copyWith(strictness: 'lenient').classificationKey, isNot(base.classificationKey));
    expect(base.copyWith(strictness: 'lenient').engineKey, base.engineKey);
    // Display-only settings change neither.
    final display = base.copyWith(boardTheme: BoardTheme.walnut, sound: false, evalFormat: EvalFormat.winPercent);
    expect(display.engineKey, base.engineKey);
    expect(display.classificationKey, base.classificationKey);
  });

  test('a manual rating applies only to the reviewed side', () {
    final s = const AppSettings().copyWith(manualRating: () => 900);
    expect(s.reviewSettings(Side.white).whiteRating, 900);
    expect(s.reviewSettings(Side.white).blackRating, isNull);
    expect(s.reviewSettings(Side.black).blackRating, 900);
    expect(s.copyWith(manualRating: () => null).manualRating, isNull);
  });

  test('custom time per move replaces depth', () {
    final s = const AppSettings().copyWith(strength: EngineStrength.custom, customUseTime: true, customSeconds: 1.5);
    expect(s.depth, isNull);
    expect(s.movetimeMs, 1500);
  });
}
