// The setup page that offers the downloads, the first games that are
// analysed on their own, and Settings › Notifications.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/coach/coach_providers.dart';
import 'package:hindsight/data/online_games.dart';
import 'package:hindsight/design/theme.dart';
import 'package:hindsight/downloads/downloads.dart';
import 'package:hindsight/memory/device_memory.dart';
import 'package:hindsight/ml/mind_service.dart';
import 'package:hindsight/notifications/notices.dart';
import 'package:hindsight/providers.dart';
import 'package:hindsight/reminders/daily.dart';
import 'package:hindsight/reminders/reminders.dart';
import 'package:hindsight/session/batch_analyzer.dart';
import 'package:hindsight/settings/settings_controller.dart';
import 'package:hindsight/ui/import/fetch_games_screen.dart';
import 'package:hindsight/ui/onboarding/onboarding_screen.dart';
import 'package:hindsight/ui/settings/notifications_screen.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes.dart';

class _Batch extends BatchAnalyzer {
  final given = <int>[];
  @override
  Future<void> run(List<BatchGame> games, {int done = 0, int learned = 0}) async => given.add(games.length);
}

class _Phone implements ReminderPhone {
  @override
  bool get supported => true;
  @override
  Future<bool> allowed() async => true;
  @override
  Future<bool> ask() async => true;
  @override
  Future<void> hold(List<Object> reminders) async {}
}

void main() {
  late SharedPreferences prefs;
  late FakePanel panel;
  late FakeMindFiles mind;
  late FakeLibrary library;
  late _Batch batch;

  Future<ProviderContainer> show(
    WidgetTester tester,
    Widget screen, {
    MindTier? has,
    int memory = 8000,
    bool metered = false,
    http.Client? web,
    Size size = const Size(400, 860),
    double text = 1,
  }) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = text;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    final dir = Directory.systemTemp.createTempSync('setup');
    addTearDown(() => dir.deleteSync(recursive: true));
    panel = FakePanel();
    mind = FakeMindFiles(dir, has: has);
    library = FakeLibrary(dir);
    batch = _Batch();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          noticePanelProvider.overrideWithValue(panel),
          reminderPhoneProvider.overrideWithValue(_Phone()),
          mindProvider.overrideWithValue(mind),
          coachProvider.overrideWithValue(library),
          packsProvider.overrideWith((ref) => const []),
          planProvider.overrideWith((ref) => null),
          meteredProvider.overrideWith((ref) => metered),
          deviceMemoryProvider.overrideWith(() => DeviceMemoryNotifier(DeviceMemory(totalMb: memory))),
          batchAnalyzerProvider.overrideWith(() => batch),
          if (web != null) onlineGamesClientProvider.overrideWithValue(OnlineGamesClient(client: web)),
        ],
        child: MaterialApp(theme: buildTheme(), home: screen),
      ),
    );
    await tester.pumpAndSettle();
    return ProviderScope.containerOf(tester.element(find.byType(screen.runtimeType)));
  }

  Future<void> tap(WidgetTester tester, String text) async {
    await tester.ensureVisible(find.text(text).last);
    await tester.tap(find.text(text).last);
    await tester.pumpAndSettle();
  }

  Future<void> toExtras(WidgetTester tester) async {
    await tap(tester, 'Get started');
    await tap(tester, 'Continue');
    await tap(tester, 'Continue');
    expect(find.text('Complete your coach'), findsOneWidget);
  }

  group('setup', () {
    testWidgets('offers both, and they go on while the player does', (tester) async {
      final c = await show(tester, const OnboardingScreen());
      await toExtras(tester);
      expect(find.text('Coach brain  ·  46 MB'), findsOneWidget);
      expect(find.text('Puzzle library  ·  270 MB'), findsOneWidget);
      expect(find.textContaining('About 316 MB in all.'), findsOneWidget);
      await tap(tester, 'Download and continue');
      expect(panel.asked, 1);
      expect(c.read(downloadsProvider).keys, Extra.values);
      expect(prefs.getString('download.brain'), 'full');
      expect(find.text('Complete your coach'), findsNothing, reason: 'nobody waits for a download');
    });

    testWidgets('one of them, or none', (tester) async {
      final c = await show(tester, const OnboardingScreen(), metered: true);
      await toExtras(tester);
      expect(find.textContaining('You are on mobile data. This takes 316 MB'), findsOneWidget);
      await tap(tester, 'Puzzle library  ·  270 MB');
      expect(find.textContaining('This takes 46 MB'), findsOneWidget);
      await tap(tester, 'Later, in Settings');
      expect(c.read(downloadsProvider), isEmpty);
      expect(panel.asked, 0);
    });

    testWidgets('a phone with little memory has the brain that suits it', (tester) async {
      await show(tester, const OnboardingScreen(), has: FakeMindFiles.light, memory: 3000);
      await toExtras(tester);
      expect(find.text('Already on this phone'), findsOneWidget);
      expect(find.textContaining('About 270 MB'), findsOneWidget);
    });

    testWidgets('fits a small phone with large text', (tester) async {
      await show(tester, const OnboardingScreen(), size: const Size(320, 568), text: 2);
      await toExtras(tester);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('the first games are analysed on their own, later ones when asked', (tester) async {
    final line = jsonEncode({
      'id': 'abcdefgh',
      'pgn': '[White "me"]\n[Black "you"]\n[Result "1-0"]\n\n1. e4 e5 2. Nf3 Nc6 1-0',
      'variant': 'standard',
      'speed': 'rapid',
      'status': 'resign',
      'winner': 'white',
      'createdAt': 1700000000000,
      'lastMoveAt': 1700000100000,
      'players': {
        'white': {
          'user': {'name': 'me'},
          'rating': 1500,
        },
        'black': {
          'user': {'name': 'you'},
          'rating': 1500,
        },
      },
    });
    final web = MockClient((r) async => http.Response('$line\n', 200));
    await show(tester, const FetchGamesScreen(site: GameSite.lichess), web: web);
    await tester.enterText(find.byType(TextField), 'me');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(batch.given, [1]);
    expect(panel.asked, 1);
    expect(find.textContaining('Analysing your game in the background'), findsOneWidget);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(batch.given, [1]);
  });

  group('Settings › Notifications', () {
    testWidgets('reminders are off until asked for, and asking comes then', (tester) async {
      await show(tester, const NotificationsScreen());
      expect(find.text('Notifications are off'), findsOneWidget);
      expect(panel.asked, 0);
      await tap(tester, 'Daily training');
      expect(panel.asked, 1);
      expect(prefs.getInt(DailyReminders.minuteKey), 19 * 60);
      expect(find.text('Around'), findsOneWidget);
      expect(find.text('Notifications are off'), findsNothing);
      await tap(tester, 'My streak');
      expect(prefs.getBool(DailyReminders.streakKey), isTrue);
      await tap(tester, 'Daily training');
      expect(prefs.getInt(DailyReminders.minuteKey), isNull);
    });

    testWidgets('a phone that says no leads to its settings', (tester) async {
      await show(tester, const NotificationsScreen());
      panel.lets = false;
      await tap(tester, 'Allow notifications');
      expect(panel.opened, 1);
      await tap(tester, 'Daily training');
      expect(prefs.getInt(DailyReminders.minuteKey), isNull);
    });
  });
}
