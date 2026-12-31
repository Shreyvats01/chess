import 'dart:convert';

import 'package:dartchess/dartchess.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mistook/coach/coach_providers.dart';
import 'package:mistook/design/bits.dart';
import 'package:mistook/providers.dart';
import 'package:mistook/session/review_session.dart';
import 'package:mistook/settings/settings_controller.dart';
import 'package:mistook/ui/settings/settings_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:mistook/settings/settings.dart';
import 'package:mistook/design/board_theme.dart';

class _NoSession extends ReviewSessionController {
  @override
  ReviewSession? build() => null;
}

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

  group('Reset settings', () {
    late ProviderContainer container;
    AppSettings settings() => container.read(settingsProvider);

    Future<void> tapReset(WidgetTester tester, AppSettings Function(AppSettings s) change) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      await tester.pumpWidget(
        ProviderScope(
          retry: (_, _) => null,
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            reviewSessionProvider.overrideWith(_NoSession.new),
            recentReviewsProvider.overrideWith((ref) async => const []),
            coachProvider.overrideWith((ref) => throw StateError('no coach here')),
          ],
          child: const MaterialApp(home: SettingsScreen()),
        ),
      );
      container = ProviderScope.containerOf(tester.element(find.byType(SettingsScreen)));
      container.read(settingsProvider.notifier).update(change);
      await tester.scrollUntilVisible(find.text('Reset settings'), 300);
      await tester.ensureVisible(find.text('Reset settings'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Reset settings'));
      await tester.pumpAndSettle();
    }

    testWidgets('asks first, and Cancel changes nothing', (tester) async {
      await tapReset(tester, (s) => s.copyWith(sound: false));
      expect(settings().sound, isFalse);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(settings().sound, isFalse);
      expect(find.text('Settings reset.'), findsNothing);

      await tester.tap(find.text('Reset settings'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Reset'));
      await tester.pumpAndSettle();
      expect(settings().toJson(), const AppSettings().toJson());
      expect(find.text('Settings reset.'), findsOneWidget);
    });

    testWidgets('says so when the engine changed with it', (tester) async {
      await tapReset(tester, (s) => s.copyWith(strength: EngineStrength.deep));
      await tester.tap(find.text('Reset'));
      await tester.pumpAndSettle();
      expect(settings().strength, EngineStrength.standard);
      expect(find.text('Settings reset. Saved reviews will offer to re-run with the new strength.'), findsOneWidget);
    });
  });
}
