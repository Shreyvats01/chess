import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'coach/coach_providers.dart';
import 'data/backup.dart';
import 'memory/memory_governor.dart';
import 'ml/mind_service.dart';
import 'ml/moment_reader.dart';
import 'platform/incoming_files.dart';
import 'reminders/reminders.dart';
import 'session/batch_analyzer.dart';
import 'session/review_session.dart';
import 'design/theme.dart';
import 'ui/onboarding/onboarding_screen.dart';
import 'ui/import/import_flow.dart';

final navigatorKey = GlobalKey<NavigatorState>();

class HindsightApp extends ConsumerStatefulWidget {
  const HindsightApp({super.key});

  @override
  ConsumerState<HindsightApp> createState() => _HindsightAppState();
}

class _HindsightAppState extends ConsumerState<HindsightApp> with WidgetsBindingObserver {
  late final AppLifecycleListener _lifecycle;
  StreamSubscription<String>? _incoming;
  Timer? _reading;
  ReminderKeeper? _reminders;
  DateTime _day = DateUtils.dateOnly(DateTime.now());

  @override
  void initState() {
    super.initState();
    // Out of sight, phones suspend an app's work and end the largest apps
    // first: pause the analysis, then let go of the engine and the brain.
    _lifecycle = AppLifecycleListener(
      onHide: () {
        ref.read(reviewSessionProvider.notifier).pause('background');
        ref.read(memoryProvider).hide();
        ref.read(batchAnalyzerProvider.notifier).stepAside();
      },
      onShow: () {
        ref.read(memoryProvider).show();
        ref.read(reviewSessionProvider.notifier).resume('background');
        // Left open overnight: another day has another session.
        final day = DateUtils.dateOnly(DateTime.now());
        if (day == _day) return;
        _day = day;
        refreshCoach(ref);
      },
    );
    WidgetsBinding.instance.addObserver(this);
    // What was not read last time, or by the model just installed, once the
    // app has settled.
    ref.listenManual(mindInstalledProvider, fireImmediately: true, (_, next) {
      if (next.value == null) return;
      _reading?.cancel();
      _reading = Timer(const Duration(seconds: 5), () => unawaited(ref.read(momentReaderProvider).run()));
    });
    // Whatever changes the plan or trains for it changes the reminders.
    ref.listenManual(planProvider, fireImmediately: true, (_, next) {
      if (next.isLoading || !next.hasValue) return;
      _reminders ??= ReminderKeeper(ref.read(reminderPhoneProvider), ref.read(coachProvider));
      unawaited(_reminders!.sync());
    });
    final notice = ref.read(startNoticeProvider);
    if (notice != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final context = navigatorKey.currentContext;
        if (context != null) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(notice)));
      });
    }
    _incoming = IncomingFiles.instance.pgnTexts.listen(_openIncoming);
    unawaited(IncomingFiles.instance.initialPgn().then((pgn) {
      if (pgn != null) _openIncoming(pgn);
    }));
  }

  void _openIncoming(String pgn) {
    final context = navigatorKey.currentContext;
    if (context == null || !context.mounted) return;
    unawaited(openPgnText(context, ref, pgn));
  }

  /// The system is short of memory. A backstop only: Android 14 and later
  /// no longer say so to an app in front.
  @override
  void didHaveMemoryPressure() => unawaited(ref.read(memoryProvider).freeAll());

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _lifecycle.dispose();
    _incoming?.cancel();
    _reading?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Hindsight',
    debugShowCheckedModeBanner: false,
    navigatorKey: navigatorKey,
    theme: buildTheme(),
    darkTheme: buildTheme(),
    themeMode: ThemeMode.dark,
    builder: _devTextScale == null
        ? null
        : (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(_devTextScale!)),
            child: child!,
          ),
    home: const AppHome(),
  );
}

/// Desktop development builds: HINDSIGHT_TEXT_SCALE=1.6 stands in for a
/// large system text size, to check layouts. Phones use the system setting.
final double? _devTextScale = (Platform.isLinux || Platform.isMacOS || Platform.isWindows)
    ? double.tryParse(Platform.environment['HINDSIGHT_TEXT_SCALE'] ?? '')
    : null;
