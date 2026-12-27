// What a screen does on its way out. `ref` stops working once a screen is
// taken down, so this is done just before, or with what was kept.
import 'package:dartchess/dartchess.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/coach/coach_providers.dart';
import 'package:hindsight/providers.dart';
import 'package:hindsight/session/review_session.dart';
import 'package:hindsight/settings/settings_controller.dart';
import 'package:hindsight/ui/review/explore_engine.dart';
import 'package:hindsight/ui/settings/settings_screen.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Session extends ReviewSessionController {
  int reclassified = 0;
  final paused = <String>{};

  @override
  ReviewSession? build() => null;
  @override
  Future<void> reclassify() async => reclassified++;
  @override
  void pause(String reason) => paused.add(reason);
  @override
  void resume(String reason) => paused.remove(reason);
}

class _Exploring extends ConsumerStatefulWidget {
  const _Exploring();
  @override
  ConsumerState<_Exploring> createState() => _ExploringState();
}

class _ExploringState extends ConsumerState<_Exploring> {
  late final _engine = ExploreEngine(ref);

  @override
  void initState() {
    super.initState();
    _engine.analyse(Chess.initial, startFen: kInitialFEN, moves: const []);
  }

  @override
  void dispose() {
    _engine.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const SizedBox();
}

void main() {
  late _Session session;

  Future<void> open(WidgetTester tester, Widget screen) async {
    session = _Session();
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      ProviderScope(
        retry: (_, _) => null,
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          reviewSessionProvider.overrideWith(() => session),
          recentReviewsProvider.overrideWith((ref) async => const []),
          coachProvider.overrideWith((ref) => throw StateError('no coach here')),
          engineHostProvider.overrideWith((ref) => throw StateError('no engine here')),
        ],
        child: MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => screen)),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
  }

  testWidgets('leaving Settings applies a changed strictness to the open review, once', (tester) async {
    await open(tester, const SettingsScreen());
    await tester.scrollUntilVisible(find.text('Strictness'), 300);
    await tester.ensureVisible(find.text('Strictness'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Strictness'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Strict'));
    await tester.pumpAndSettle();
    Navigator.of(tester.element(find.text('Lenient'))).pop();
    await tester.pumpAndSettle();
    expect(session.reclassified, 0);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsScreen), findsNothing);
    expect(session.reclassified, 1);
  });

  testWidgets('without a coach, Settings opens and Backup can be reached', (tester) async {
    await open(tester, const SettingsScreen());
    await tester.scrollUntilVisible(find.text('The coach could not start on this device.'), 300);
    expect(find.text('The coach could not start on this device.'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Backup'), 300);
  });

  testWidgets('leaving Settings unchanged leaves the review alone', (tester) async {
    await open(tester, const SettingsScreen());
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(session.reclassified, 0);
  });

  testWidgets('leaving while exploring lets the paused analysis go on', (tester) async {
    await open(tester, const _Exploring());
    expect(session.paused, {'explore'});
    Navigator.of(tester.element(find.byType(_Exploring))).pop();
    await tester.pumpAndSettle();
    expect(session.paused, isEmpty);
  });
}
