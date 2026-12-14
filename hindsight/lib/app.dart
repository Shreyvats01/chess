import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'platform/incoming_files.dart';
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

class _HindsightAppState extends ConsumerState<HindsightApp> {
  late final AppLifecycleListener _lifecycle;
  StreamSubscription<String>? _incoming;

  @override
  void initState() {
    super.initState();
    // iOS suspends background CPU work: pause the engine while hidden.
    _lifecycle = AppLifecycleListener(
      onHide: () => ref.read(reviewSessionProvider.notifier).pause('background'),
      onShow: () => ref.read(reviewSessionProvider.notifier).resume('background'),
    );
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

  @override
  void dispose() {
    _lifecycle.dispose();
    _incoming?.cancel();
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
