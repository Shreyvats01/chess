import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../coach/coach_providers.dart';
import '../../coach/coach_service.dart';
import '../../data/online_games.dart';
import '../../design/design.dart';
import '../../downloads/downloads.dart';
import '../../memory/device_memory.dart';
import '../../ml/mind_service.dart';
import '../../notifications/background_work.dart';
import '../../notifications/notices.dart';
import '../../reminders/daily.dart';
import '../../reminders/reminders.dart';
import '../import/enter_game_screen.dart';
import '../import/fetch_games_screen.dart';
import '../plan/plan_text.dart';
import '../shell/shell.dart';
import '../widgets/eval_widgets.dart' show HindsightMark;

/// Whether first-run setup is done.
final onboardedProvider = FutureProvider<bool>(
  (ref) async => await ref.watch(coachProvider).profile('onboarded') != null,
);

/// Shows onboarding on first run, then the app.
class AppHome extends ConsumerWidget {
  const AppHome({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final done = ref.watch(onboardedProvider);
    return done.when(
      loading: () => const Scaffold(body: SizedBox.shrink()),
      // Without the coach the review features still work.
      error: (_, _) => const Shell(),
      data: (d) => d ? const Shell() : const OnboardingScreen(),
    );
  }
}

/// Whether the connection costs money, such as mobile data.
final meteredProvider = FutureProvider.autoDispose<bool>((ref) async {
  try {
    return await DeviceMemory.channel.invokeMethod<bool>('metered') ?? false;
  } catch (_) {
    return false; // Not every system says.
  }
});

/// First run: what the coach does, your level, your daily goal, and what to
/// download while you go on.
class OnboardingScreen extends ConsumerStatefulWidget {
  const OnboardingScreen({super.key});

  @override
  ConsumerState<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends ConsumerState<OnboardingScreen> {
  int _step = 0;
  Level _level = Level.casual;
  int _goal = 50;
  bool _remind = false;

  /// What to download; both, unless the player says otherwise.
  final Set<Extra> _get = {...Extra.values};

  static const _levels = [
    (Level.new_, 'New to chess', 'I know how the pieces move'),
    (Level.casual, 'Casual', 'I play now and then, rated under 1200 or so'),
    (Level.club, 'Club player', 'Around 1200 to 1800 online'),
    (Level.strong, 'Strong', 'Above 1800 online'),
  ];

  static const _goals = [
    (20, 'Casual', 'About 5 minutes a day'),
    (50, 'Regular', 'About 10 minutes a day'),
    (100, 'Serious', 'About 20 minutes a day'),
  ];

  /// Ends it, on the tab [tab] and with [screen] open, if one is given.
  Future<void> _finish({int tab = Tabs.today, Widget? screen}) async {
    final coach = ref.read(coachProvider);
    await coach.setLevel(_level);
    await coach.setGoalXp(_goal);
    await coach.setBudgetMin(switch (_goal) {
      <= 20 => 5,
      <= 50 => 10,
      _ => 20,
    });
    await coach.setProfile('onboarded', '1');
    if (_remind) await ref.read(dailyRemindersProvider).setMinute(_remindAt);
    refreshCoach(ref);
    ref.invalidate(onboardedProvider);
    ref.read(shellTabProvider.notifier).show(tab);
    if (screen == null || !mounted) return;
    await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => screen));
  }

  @override
  Widget build(BuildContext context) {
    final margin = HSpace.margin(context);
    final pages = [_welcome(), _levelPage(), _goalPage(), _extrasPage(), _gamesPage()];
    return Scaffold(
      appBar: AppBar(
        leading: _step == 0
            ? null
            : HIconButton(HIcons.back, tooltip: 'Back', onPressed: () => setState(() => _step--)),
        title: HDots(index: _step, count: pages.length),
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Padding(
              padding: EdgeInsets.fromLTRB(margin, HSpace.x4, margin, HSpace.x4),
              child: AnimatedSwitcher(
                duration: HMotion.of(context, HMotion.page),
                child: KeyedSubtree(key: ValueKey(_step), child: pages[_step]),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _page({required String title, required String body, required List<Widget> children, required Widget action}) =>
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: ListView(
              children: [
                Text(title, style: HType.title1),
                const SizedBox(height: HSpace.x2),
                Text(body, style: HType.body.copyWith(color: HColors.textSecondary)),
                const SizedBox(height: HSpace.x6),
                ...children,
              ],
            ),
          ),
          const SizedBox(height: HSpace.x4),
          action,
        ],
      );

  Widget _welcome() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      // Spread over the page; with large text it scrolls.
      Expanded(
        child: LayoutBuilder(
          builder: (context, room) => SingleChildScrollView(
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: room.maxHeight),
              child: IntrinsicHeight(child: _promise()),
            ),
          ),
        ),
      ),
      const SizedBox(height: HSpace.x3),
      HButton('Get started', expand: true, onPressed: () => setState(() => _step = 1)),
    ],
  );

  Widget _promise() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const Spacer(),
      const Center(child: HindsightMark(size: 64)),
      const SizedBox(height: HSpace.x6),
      Text('Your chess coach', style: HType.title1, textAlign: TextAlign.center),
      const SizedBox(height: HSpace.x3),
      Text(
        'Hindsight learns from your games and your training, finds what costs you the most, '
        'and builds a few minutes of practice for you every day. It all runs on this phone.',
        style: HType.body.copyWith(color: HColors.textSecondary),
        textAlign: TextAlign.center,
      ),
      const Spacer(),
      for (final (icon, text) in const [
        (HIcons.target, 'Puzzles at the right level, from millions of real games'),
        (HIcons.flag, 'Your own mistakes come back as drills'),
        (HIcons.retry, 'Spaced review so what you learn sticks'),
      ])
        Padding(
          padding: const EdgeInsets.only(bottom: HSpace.x3),
          child: Row(
            children: [
              Icon(icon, size: 20, color: HColors.win),
              const SizedBox(width: HSpace.x3),
              Expanded(child: Text(text, style: HType.body)),
            ],
          ),
        ),
    ],
  );

  Widget _levelPage() => _page(
    title: 'How well do you play?',
    body: 'A starting point. Ten placement puzzles and your games will refine it.',
    children: [
      HGroup(
        children: [
          for (final (level, title, subtitle) in _levels)
            HRow(
              title: title,
              subtitle: subtitle,
              trailing: Icon(
                _level == level ? HIcons.checkCircleFill : HIcons.checkCircle,
                color: _level == level ? HColors.win : HColors.textTertiary,
              ),
              chevron: false,
              onTap: () => setState(() => _level = level),
            ),
        ],
      ),
    ],
    action: HButton('Continue', expand: true, onPressed: () => setState(() => _step = 2)),
  );

  Widget _goalPage() => _page(
    title: 'Pick a daily goal',
    body: 'Hit it to keep your streak. You can change it in Settings.',
    children: [
      HGroup(
        children: [
          for (final (xp, title, subtitle) in _goals)
            HRow(
              title: '$title  ·  $xp XP',
              subtitle: subtitle,
              trailing: Icon(
                _goal == xp ? HIcons.checkCircleFill : HIcons.checkCircle,
                color: _goal == xp ? HColors.win : HColors.textTertiary,
              ),
              chevron: false,
              onTap: () => setState(() => _goal = xp),
            ),
        ],
      ),
      if (ref.watch(reminderPhoneProvider).supported) ...[
        const SizedBox(height: HSpace.x4),
        HGroup(
          footer: 'At most one a day, and none once you have trained.',
          children: [
            HSwitchRow(
              title: 'Remind me every day',
              subtitle: 'Around ${timeText(context, _remindAt)}. Settings can change the time',
              value: _remind,
              onChanged: _turnReminder,
            ),
          ],
        ),
      ],
    ],
    action: HButton('Continue', expand: true, onPressed: () => setState(() => _step = 3)),
  );

  static const _remindAt = 19 * 60;

  Future<void> _turnReminder(bool on) async {
    final yes = on && await ref.read(reminderPhoneProvider).ask();
    if (mounted) setState(() => _remind = yes);
  }

  /// The model that suits this phone, when it is not the one it has.
  MindTier? get _brain {
    final tiers = ref.watch(mindTiersProvider).value ?? const <MindTier>[];
    if (tiers.isEmpty || MindService.downloadBase.isEmpty) return null;
    final fit = ref.watch(deviceMemoryProvider).prefersLight ? tiers.first : tiers.last;
    return fit.id == ref.watch(mindInstalledProvider).value?.id ? null : fit;
  }

  Widget _extrasPage() {
    final brain = _brain;
    final hasPuzzles = ref.watch(packsProvider).value?.any((p) => p.kind == 'full') ?? false;
    final under = ref.watch(downloadsProvider);
    final works = ref.watch(noticePanelProvider).canWork;
    bool open(Extra e) => !(under[e]?.active ?? false) && (e == Extra.brain ? brain != null : !hasPuzzles);
    final chosen = [
      for (final e in Extra.values)
        if (open(e) && _get.contains(e)) e,
    ];
    final brainMb = brain == null ? 0 : (brain.bytes.toInt() / 1e6).round();
    final mb = (chosen.contains(Extra.brain) ? brainMb : 0) + (chosen.contains(Extra.puzzles) ? _puzzlesMb : 0);
    void next() => setState(() => _step = 4);

    Widget row(Extra e, String subtitle, int size) => open(e)
        ? HSwitchRow(
            title: '${e.title}  ·  $size MB',
            subtitle: subtitle,
            value: _get.contains(e),
            onChanged: (on) => setState(() => on ? _get.add(e) : _get.remove(e)),
          )
        : HRow(
            title: e.title,
            subtitle: under[e]?.active ?? false ? 'Downloading in the background' : 'Already on this phone',
            chevron: false,
            trailing: Icon(HIcons.checkCircleFill, color: HColors.win),
          );

    return _page(
      title: 'Complete your coach',
      body: works
          ? 'Get these once and everything works offline. They download in the background, so you can go on right away.'
          : 'Get these once and everything works offline. You can go on right away; keep Hindsight open until they are done.',
      children: [
        HGroup(
          footer: mb == 0
              ? null
              : ref.watch(meteredProvider).value ?? false
              ? 'You are on mobile data. This takes $mb MB of it; with Wi-Fi it is free.'
              : 'About $mb MB in all.${works ? ' Your notifications show how far it is.' : ''}',
          children: [
            row(Extra.brain, 'Opponents and advice that fit players of your rating', brainMb),
            row(Extra.puzzles, 'About a million puzzles from real games, for every level and theme', _puzzlesMb),
          ],
        ),
      ],
      action: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          HButton(
            chosen.isEmpty ? 'Continue' : 'Download and continue',
            expand: true,
            onPressed: () async {
              if (chosen.isNotEmpty) {
                await askForNotices(ref);
                final downloads = ref.read(downloadsProvider.notifier);
                if (chosen.contains(Extra.brain) && brain != null) unawaited(downloads.getBrain(brain));
                if (chosen.contains(Extra.puzzles)) unawaited(downloads.getPuzzles());
              }
              if (mounted) next();
            },
          ),
          if (chosen.isNotEmpty) ...[
            const SizedBox(height: HSpace.x1),
            HButton('Later, in Settings', kind: HButtonKind.text, expand: true, onPressed: next),
          ],
        ],
      ),
    );
  }

  /// The size of Lichess's export.
  static const _puzzlesMb = 270;

  Widget _gamesPage() => _page(
    title: 'Start with a game',
    body: 'Your coach learns from the games you play. Here, over the board or online: any of them will do.',
    children: [
      HGroup(
        children: [
          HRow(
            leading: Icon(HIcons.sword, color: HColors.text),
            title: 'Play a bot now',
            onTap: () => _finish(tab: Tabs.play),
          ),
          HRow(
            leading: Icon(HIcons.horse, color: HColors.text),
            title: 'Enter a game on the board',
            onTap: () => _finish(screen: const EnterGameScreen()),
          ),
        ],
      ),
      const SizedBox(height: HSpace.x4),
      HGroup(
        label: 'With a connection',
        footer: 'Your username is only used to fetch your public games.',
        children: [
          HRow(
            leading: Icon(HIcons.globe, color: HColors.text),
            title: 'From Chess.com',
            onTap: () => _finish(screen: const FetchGamesScreen(site: GameSite.chessCom)),
          ),
          HRow(
            leading: Icon(HIcons.globe, color: HColors.text),
            title: 'From Lichess',
            onTap: () => _finish(screen: const FetchGamesScreen(site: GameSite.lichess)),
          ),
        ],
      ),
    ],
    action: HButton('Start with puzzles', kind: HButtonKind.ghost, expand: true, onPressed: _finish),
  );
}
