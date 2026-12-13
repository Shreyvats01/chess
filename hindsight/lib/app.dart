import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'platform/incoming_files.dart';
import 'session/review_session.dart';
import 'theme/app_theme.dart';
import 'ui/home/home_screen.dart';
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
    home: const HomeScreen(),
  );
}
