import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../coach/coach_providers.dart';
import '../../coach/repertoire.dart';
import '../../design/design.dart';
import '../home/home_screen.dart';
import '../play/play_screen.dart';
import '../progress/progress_screen.dart';
import '../today/today_screen.dart';
import '../train/train_screen.dart';

/// The selected tab; other screens switch tabs through it.
final shellTabProvider = NotifierProvider<ShellTab, int>(ShellTab.new);

class ShellTab extends Notifier<int> {
  @override
  int build() => 0;
  void show(int index) => state = index;
}

abstract final class Tabs {
  static const today = 0, train = 1, play = 2, review = 3, progress = 4;
}

/// The app's five tabs: Today, Train, Play, Review and Progress.
class Shell extends ConsumerStatefulWidget {
  const Shell({super.key});

  @override
  ConsumerState<Shell> createState() => _ShellState();
}

class _ShellState extends ConsumerState<Shell> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_fillHistoryOnce()));
  }

  /// Games learned before the repertoire and the move record existed are
  /// read in once, in the background (no engine: the stored analyses are
  /// reused).
  Future<void> _fillHistoryOnce() async {
    try {
      if (await ref.read(coachProvider).profile(historyBackfilled) != null || !mounted) return;
      await backfillHistory(ref);
    } catch (_) {
      // Without the coach the review features still work; a later start tries again.
    }
  }

  static const _destinations = [
    (HIcons.house, HIcons.houseFill, 'Today'),
    (HIcons.puzzle, HIcons.puzzleFill, 'Train'),
    (HIcons.sword, HIcons.swordFill, 'Play'),
    (HIcons.review, HIcons.reviewFill, 'Review'),
    (HIcons.chart, HIcons.chartFill, 'Progress'),
  ];

  @override
  Widget build(BuildContext context) {
    final index = ref.watch(shellTabProvider);
    final wide = MediaQuery.sizeOf(context).width >= 840;
    void select(int i) {
      Haptics.step();
      ref.read(shellTabProvider.notifier).show(i);
      // Coach views refresh when shown: training elsewhere may have changed them.
      if (i == Tabs.today || i == Tabs.train || i == Tabs.progress) refreshCoach(ref);
    }

    final pages = IndexedStack(index: index, children: const [
      TodayScreen(),
      TrainScreen(),
      PlayScreen(),
      HomeScreen(),
      ProgressScreen(),
    ]);
    if (wide) {
      return Scaffold(
        body: Row(children: [
          NavigationRail(
            selectedIndex: index,
            onDestinationSelected: select,
            labelType: NavigationRailLabelType.all,
            backgroundColor: HColors.bg,
            destinations: [
              for (final (icon, selected, label) in _destinations)
                NavigationRailDestination(icon: Icon(icon), selectedIcon: Icon(selected), label: Text(label)),
            ],
          ),
          const VerticalDivider(width: 1),
          Expanded(child: pages),
        ]),
      );
    }
    return Scaffold(
      body: pages,
      bottomNavigationBar: NavigationBar(
        selectedIndex: index,
        onDestinationSelected: select,
        backgroundColor: HColors.surface,
        indicatorColor: HColors.overlay,
        height: 64,
        destinations: [
          for (final (icon, selected, label) in _destinations)
            NavigationDestination(icon: Icon(icon, color: HColors.textSecondary), selectedIcon: Icon(selected), label: label),
        ],
      ),
    );
  }
}
