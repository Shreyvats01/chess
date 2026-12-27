import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../coach/coach_providers.dart';
import '../../coach/coach_service.dart';
import '../../data/online_games.dart';
import '../../design/design.dart';
import '../import/enter_game_screen.dart';
import '../import/fetch_games_screen.dart';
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

/// First run: what the coach does, your level and your daily goal.
class OnboardingScreen extends ConsumerStatefulWidget {
  const OnboardingScreen({super.key});

  @override
  ConsumerState<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends ConsumerState<OnboardingScreen> {
  int _step = 0;
  Level _level = Level.casual;
  int _goal = 50;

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
    refreshCoach(ref);
    ref.invalidate(onboardedProvider);
    ref.read(shellTabProvider.notifier).show(tab);
    if (screen == null || !mounted) return;
    await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => screen));
  }

  @override
  Widget build(BuildContext context) {
    final margin = HSpace.margin(context);
    final pages = [_welcome(), _levelPage(), _goalPage(), _gamesPage()];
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
          Text(title, style: HType.title1),
          const SizedBox(height: HSpace.x2),
          Text(body, style: HType.body.copyWith(color: HColors.textSecondary)),
          const SizedBox(height: HSpace.x6),
          Expanded(child: ListView(children: children)),
          const SizedBox(height: HSpace.x4),
          action,
        ],
      );

  Widget _welcome() => Column(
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
      const SizedBox(height: HSpace.x6),
      HButton('Get started', expand: true, onPressed: () => setState(() => _step = 1)),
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
    ],
    action: HButton('Continue', expand: true, onPressed: () => setState(() => _step = 3)),
  );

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
