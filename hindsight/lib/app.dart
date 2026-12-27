import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'coach/coach_providers.dart';
import 'data/backup.dart';
import 'downloads/downloads.dart';
import 'engine/engine_leases.dart';
import 'memory/memory_governor.dart';
import 'ml/mind_service.dart';
import 'ml/moment_reader.dart';
import 'notifications/background_work.dart';
import 'notifications/notices.dart';
import 'platform/incoming_files.dart';
import 'reminders/daily.dart';
import 'reminders/reminders.dart';
import 'session/batch_analyzer.dart';
import 'session/review_session.dart';
import 'design/theme.dart';
import 'design/tokens.dart';
import 'settings/settings.dart';
import 'settings/settings_controller.dart';
import 'ui/import/import_flow.dart';
import 'ui/onboarding/onboarding_screen.dart';
import 'ui/settings/coach_brain_screen.dart';
import 'ui/settings/puzzle_library_screen.dart';
import 'ui/shell/shell.dart';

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
  late final _work = BackgroundWork(ref);
  StreamSubscription<NoticeTarget>? _taps;
  DateTime _day = DateUtils.dateOnly(DateTime.now());

  @override
  void initState() {
    super.initState();
    // Out of sight, phones suspend an app's work and end the largest apps
    // first: pause the review, then let go of the engine and the brain.
    // Only downloads and the analysis of many games go on, with a notice.
    _lifecycle = AppLifecycleListener(
      onHide: () {
        ref.read(reviewSessionProvider.notifier).pause('background');
        ref.read(memoryProvider).hide();
        _work.hidden();
        if (ref.read(memoryProvider).resting) ref.read(batchAnalyzerProvider.notifier).stepAside();
      },
      onShow: () {
        ref.read(memoryProvider).show();
        _work.shown();
        if (_reminders case final reminders?) unawaited(reminders.sync());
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
      _reminders ??= ReminderKeeper(
        ref.read(reminderPhoneProvider),
        ref.read(coachProvider),
        more: (plan) => ref.read(dailyRemindersProvider).beside(plan),
      );
      // Set anew they leave the panel, so not while it may show one.
      if (!ref.read(memoryProvider).hidden) unawaited(_reminders!.sync());
    });
    _work.start();
    _taps = ref.read(noticePanelProvider).taps.listen(_openNotice);
    unawaited(_goOn());
    final notice = ref.read(startNoticeProvider);
    if (notice != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final context = navigatorKey.currentContext;
        if (context != null) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(notice)));
      });
    }
    _incoming = IncomingFiles.instance.pgnTexts.listen(_openIncoming);
    unawaited(
      IncomingFiles.instance.initialPgn().then((pgn) {
        if (pgn != null) _openIncoming(pgn);
      }),
    );
  }

  /// What was under way when the app was closed.
  Future<void> _goOn() async {
    try {
      if (await ref.read(onboardedProvider.future) == false || !mounted) return;
      unawaited(ref.read(downloadsProvider.notifier).resume());
      await ref.read(batchAnalyzerProvider.notifier).resume();
    } catch (e) {
      debugPrint('What was under way could not go on: $e');
    }
  }

  void _openNotice(NoticeTarget target) {
    final navigator = navigatorKey.currentState;
    if (navigator == null) {
      // The tap that opened the app: once there is something to show.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && navigatorKey.currentState != null) _openNotice(target);
      });
      return;
    }
    // A game in front stays where it is.
    if (ref.read(engineLeasesProvider).isNotEmpty) return;
    final screen = switch (target) {
      NoticeTarget.brain => const CoachBrainScreen(),
      NoticeTarget.puzzles => const PuzzleLibraryScreen(),
      _ => null,
    };
    navigator.popUntil((r) => r.isFirst);
    if (screen != null) {
      unawaited(navigator.push(MaterialPageRoute<void>(builder: (_) => screen)));
    } else {
      ref.read(shellTabProvider.notifier).show(switch (target) {
        NoticeTarget.train => Tabs.train,
        NoticeTarget.play => Tabs.play,
        NoticeTarget.progress => Tabs.progress,
        _ => Tabs.today,
      });
    }
  }

  void _openIncoming(String pgn) {
    final context = navigatorKey.currentContext;
    if (context == null || !context.mounted) return;
    unawaited(openPgnText(context, ref, pgn));
  }

  /// The phone changed between light and dark.
  @override
  void didChangePlatformBrightness() => setState(() {});

  /// Puts the colours of [appearance] in place. The palette is read while
  /// widgets build, so everything on screen builds again when it changes.
  void _applyAppearance(Appearance appearance) {
    final dark = switch (appearance) {
      Appearance.light => false,
      Appearance.dark => true,
      Appearance.system => WidgetsBinding.instance.platformDispatcher.platformBrightness == Brightness.dark,
    };
    final palette = dark ? HPalette.dark : HPalette.light;
    if (identical(palette, HColors.palette)) return;
    HColors.palette = palette;
    void rebuild(Element e) {
      e.markNeedsBuild();
      e.visitChildren(rebuild);
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) (context as Element).visitChildren(rebuild);
    });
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
    _taps?.cancel();
    _work.dispose();
    _reading?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _applyAppearance(ref.watch(settingsProvider.select((s) => s.appearance)));
    return MaterialApp(
      title: 'Hindsight',
      debugShowCheckedModeBanner: false,
      navigatorKey: navigatorKey,
      theme: buildTheme(),
      builder: (context, child) => AnnotatedRegion(
        value: systemBars(),
        child: _devTextScale == null
            ? child!
            : MediaQuery(
                data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(_devTextScale!)),
                child: child!,
              ),
      ),
      home: const AppHome(),
    );
  }
}

/// Desktop development builds: HINDSIGHT_TEXT_SCALE=1.6 stands in for a
/// large system text size, to check layouts. Phones use the system setting.
final double? _devTextScale = (Platform.isLinux || Platform.isMacOS || Platform.isWindows)
    ? double.tryParse(Platform.environment['HINDSIGHT_TEXT_SCALE'] ?? '')
    : null;
