import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../coach/coach_providers.dart';
import '../../design/design.dart';
import '../../ml/mind_service.dart';
import '../../play/human_bot.dart';
import '../../play/last_setup.dart';
import '../../play/play_controller.dart';
import '../../play/play_setup.dart';
import '../../play/position_judge.dart';
import '../../play/shadow.dart' show nextLevelBoost;
import '../../play/time_control.dart';
import '../../settings/settings_controller.dart';
import '../plan/plan_card.dart';
import 'game_screen.dart';
import 'rival_study.dart';

/// Play: a game against the coach bot at a rating you choose, with as much
/// help as you want. Finished games go to your reviews and your training.
class PlayScreen extends ConsumerStatefulWidget {
  const PlayScreen({super.key});

  @override
  ConsumerState<PlayScreen> createState() => _PlayScreenState();
}

class _PlayScreenState extends ConsumerState<PlayScreen> {
  int? _rating;
  late SideChoice _side;
  late TimeControl _control;
  late Guidance _guidance;
  late bool _fade;
  late Opponent _opponent;
  bool _starting = false;

  @override
  void initState() {
    super.initState();
    final last = LastSetup.load(ref.read(sharedPreferencesProvider));
    _rating = last.rating;
    _side = last.side;
    _control = last.control;
    _guidance = last.guidance;
    _fade = last.fade;
    _opponent = last.opponent;
  }

  int _suggested() => suggestedBotRating(ref.watch(progressProvider).value?.suggestedBot);

  int? _rivalRating() => ref.read(mindRivalProvider).value?.groups.where((g) => g.group == 'all').firstOrNull?.rating;

  int? _shadowRating() =>
      ref.read(mindFingerprintProvider).value?.groups.where((g) => g.group == 'all').firstOrNull?.rating;

  static String _rivalNote(MindRival r) {
    final all = r.groups.firstWhere((g) => g.group == 'all').rating;
    final style = r.style?.active == true ? ', with their style' : '';
    return 'plays like $all over ${r.moves} moves from ${r.games} games$style.';
  }

  static String _shadowNote(MindFingerprint f, {int boost = 0}) {
    const names = {
      'opening': 'openings',
      'middlegame': 'middlegames',
      'endgame': 'endgames',
      'low_clock': 'short of time',
    };
    final parts = [
      for (final g in f.groups)
        if (g.rating != null && names.containsKey(g.group)) '${names[g.group]} ${g.rating! + boost}',
    ];
    final all = f.groups.firstWhere((g) => g.group == 'all').rating! + boost;
    return parts.isEmpty ? 'Overall $all.' : 'Overall $all: ${parts.join(', ')}.';
  }

  Future<void> _open() => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const GameScreen()));

  Future<void> _start(int rating, Opponent opponent) async {
    await LastSetup(
      rating: rating,
      side: _side,
      control: _control,
      guidance: _guidance,
      fade: _fade,
      opponent: opponent,
    ).save(ref.read(sharedPreferencesProvider));
    setState(() => _starting = true);
    try {
      final play = ref.read(playControllerProvider.notifier);
      final started = play.start(
        PlaySetup(
          botRating: switch (opponent) {
            Opponent.coach => rating,
            Opponent.human => rating.clamp(HumanBot.minRating, HumanBot.maxRating),
            Opponent.shadow => _shadowRating() ?? rating,
            Opponent.nextLevel => ((_shadowRating() ?? rating) + nextLevelBoost).clamp(
              HumanBot.minRating,
              HumanBot.maxRating,
            ),
            Opponent.nemesis => rating.clamp(HumanBot.minRating, HumanBot.maxRating),
            Opponent.rival => _rivalRating() ?? rating,
          },
          side: _side.pick(),
          control: _control,
          guidance: _guidance,
          fade: _fade,
          opponent: opponent,
        ),
      );
      if (!mounted) return;
      final open = _open();
      await started;
      await open;
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  Future<void> _resume(PlaySnapshot saved) async {
    try {
      final resumed = ref.read(playControllerProvider.notifier).resume(saved);
      final open = _open();
      await resumed;
      await open;
    } catch (_) {
      if (!mounted) return;
      Navigator.of(context).popUntil((r) => r.isFirst);
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('That game could not be restored.')));
    }
  }

  Future<void> _discard() async {
    await ref.read(sharedPreferencesProvider).remove(PlayController.savedKey);
    ref.invalidate(savedGameProvider);
  }

  @override
  Widget build(BuildContext context) {
    final margin = HSpace.margin(context);
    final current = ref.watch(playControllerProvider);
    final saved = ref.watch(savedGameProvider);
    final rating = _rating ?? _suggested();
    final inProgress = current != null && !current.over;
    // The Human opponent needs the coach brain; the Shadow also needs your
    // fingerprint from the model installed.
    final tier = ref.watch(mindInstalledProvider).value;
    final brain = tier != null;
    final fingerprint = ref.watch(mindFingerprintProvider).value;
    final shadow =
        fingerprint != null &&
            fingerprint.model == tier?.id &&
            fingerprint.groups.any((g) => g.group == 'all' && g.rating != null)
        ? fingerprint
        : null;
    final traps = shadow != null && shadow.slips?.active == true;
    final studied = ref.watch(mindRivalProvider).value;
    final rival =
        studied != null && studied.model == tier?.id && studied.groups.any((g) => g.group == 'all' && g.rating != null)
        ? studied
        : null;
    bool offered(Opponent o) => switch (o) {
      Opponent.coach || Opponent.human || Opponent.rival => true,
      Opponent.shadow || Opponent.nextLevel => shadow != null,
      Opponent.nemesis => traps,
    };
    final opponent = !brain || !offered(_opponent) ? Opponent.coach : _opponent;
    final likeYou = opponent == Opponent.shadow || opponent == Opponent.nextLevel;
    return Scaffold(
      appBar: AppBar(
        centerTitle: false,
        titleSpacing: margin,
        title: Text('Play', style: HType.title2),
      ),
      // Always in reach, whatever is chosen above it.
      bottomNavigationBar: Padding(
        padding: EdgeInsets.fromLTRB(margin, HSpace.x2, margin, HSpace.x3),
        child: Center(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                HButton(
                  inProgress ? 'New game' : 'Play',
                  icon: HIcons.play,
                  expand: true,
                  loading: _starting,
                  onPressed: inProgress || (opponent == Opponent.rival && rival == null)
                      ? null
                      : () => unawaited(_start(rating, opponent)),
                ),
                if (inProgress) ...[
                  const SizedBox(height: HSpace.x2),
                  Text(
                    'Finish or resign the game in progress first.',
                    style: HType.caption,
                    textAlign: TextAlign.center,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: ListView(
            padding: EdgeInsets.fromLTRB(margin, HSpace.x2, margin, HSpace.x8),
            children: [
              if (inProgress)
                _GameCard(
                  title: 'Game in progress',
                  subtitle:
                      'Against ${current.botName} ${current.setup.botRating} · move ${(current.moves.length + 2) ~/ 2}',
                  action: 'Continue',
                  onAction: _open,
                )
              else if (saved != null)
                _GameCard(
                  title: 'Unfinished game',
                  subtitle:
                      'Against ${saved.setup.opponent == Opponent.coach ? 'the coach bot' : saved.setup.opponent.label} '
                      '${saved.setup.botRating} · move ${(saved.ucis.length + 2) ~/ 2}',
                  action: 'Resume',
                  onAction: () => _resume(saved),
                  secondary: 'Discard',
                  onSecondary: _discard,
                ),
              if (inProgress || saved != null) const SizedBox(height: HSpace.x6),
              const FocusCard(padding: EdgeInsets.only(bottom: HSpace.x5)),
              HFelt(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('A game with your coach', style: HType.callout.copyWith(color: HColors.onFeltSoft)),
                    Text(switch (opponent) {
                      Opponent.shadow => '${_shadowRating() ?? ''}',
                      Opponent.nextLevel => '${(_shadowRating() ?? rating) + nextLevelBoost}',
                      Opponent.rival => '${_rivalRating() ?? '—'}',
                      _ => '$rating',
                    }, style: HType.display.copyWith(color: HColors.onFelt)),
                    if (!likeYou && opponent != Opponent.rival) ...[
                      SliderTheme(
                        data: SliderTheme.of(context).copyWith(
                          activeTrackColor: HColors.onFelt,
                          inactiveTrackColor: HColors.onFeltFaint,
                          thumbColor: HColors.onFelt,
                          overlayColor: HColors.onFeltFaint,
                          padding: const EdgeInsets.symmetric(vertical: HSpace.x4, horizontal: 10),
                        ),
                        child: Slider(
                          value: rating.toDouble(),
                          min: PlaySetup.minRating.toDouble(),
                          max: PlaySetup.maxRating.toDouble(),
                          divisions: (PlaySetup.maxRating - PlaySetup.minRating) ~/ 50,
                          semanticFormatterCallback: (v) => 'Bot rating ${v.round()}',
                          onChanged: (v) => setState(() => _rating = v.round()),
                        ),
                      ),
                      Text(
                        _ratingNote(rating, opponent, _suggested()),
                        style: HType.caption.copyWith(color: HColors.onFeltSoft),
                      ),
                    ],
                  ],
                ),
              ),
              if (brain) ...[
                const SizedBox(height: HSpace.x6),
                const HOverline('Opponent'),
                const SizedBox(height: HSpace.x2),
                Wrap(
                  spacing: HSpace.x2,
                  runSpacing: HSpace.x2,
                  children: [
                    for (final o in Opponent.values)
                      if (offered(o))
                        ChoiceChip(
                          label: Text(o.label),
                          selected: opponent == o,
                          onSelected: (_) => setState(() => _opponent = o),
                        ),
                  ],
                ),
                const SizedBox(height: HSpace.x2),
                Text(switch (opponent) {
                  Opponent.shadow => '${opponent.about} ${_shadowNote(shadow!)}',
                  Opponent.nextLevel => '${opponent.about} ${_shadowNote(shadow!, boost: nextLevelBoost)}',
                  Opponent.rival when rival != null => '${opponent.about} ${rival.name}: ${_rivalNote(rival)}',
                  Opponent.human when rating < HumanBot.minRating || rating > HumanBot.maxRating =>
                    '${opponent.about} It plays from ${HumanBot.minRating} to ${HumanBot.maxRating}.',
                  _ => opponent.about,
                }, style: HType.caption),
              ],
              if (opponent == Opponent.rival) ...[const SizedBox(height: HSpace.x4), RivalStudyCard(rival: rival)],
              const SizedBox(height: HSpace.x6),
              const HOverline('You play'),
              const SizedBox(height: HSpace.x2),
              Row(
                children: [
                  for (final c in SideChoice.values) ...[
                    Expanded(
                      child: ChoiceChip(
                        label: Center(
                          child: Text(switch (c) {
                            SideChoice.white => 'White',
                            SideChoice.random => 'Random',
                            SideChoice.black => 'Black',
                          }),
                        ),
                        selected: _side == c,
                        onSelected: (_) => setState(() => _side = c),
                      ),
                    ),
                    if (c != SideChoice.black) const SizedBox(width: HSpace.x2),
                  ],
                ],
              ),
              const SizedBox(height: HSpace.x6),
              const HOverline('Time'),
              const SizedBox(height: HSpace.x2),
              Wrap(
                spacing: HSpace.x2,
                runSpacing: HSpace.x2,
                children: [
                  for (final t in TimeControl.presets)
                    ChoiceChip(
                      label: Text(t.timed ? '${t.label}  ${t.kind}' : t.label),
                      selected: _control == t,
                      onSelected: (_) => setState(() => _control = t),
                    ),
                ],
              ),
              const SizedBox(height: HSpace.x6),
              HGroup(
                label: 'Coach help',
                children: [
                  for (final g in Guidance.values)
                    HChoiceRow(
                      title: g.label,
                      subtitle: g.about,
                      selected: _guidance == g,
                      onTap: () => setState(() => _guidance = g),
                    ),
                ],
              ),
              if (_guidance.checksMoves) ...[
                const SizedBox(height: HSpace.x3),
                HGroup(
                  children: [
                    HSwitchRow(
                      title: 'Ease off as I improve',
                      subtitle:
                          ref.watch(trainingWheelsProvider).value?.describe(fade: _fade) ??
                          'The blunder check stops fewer moves as your blunder checking improves.',
                      value: _fade,
                      onChanged: (v) => setState(() => _fade = v),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// How a level compares with yours. The coach brain's levels are named
  /// after the people they imitate, and play at another strength.
  static String _ratingNote(int rating, Opponent opponent, int suggested) {
    final brain = opponent != Opponent.coach;
    final strength = brain ? (HumanBot.strengthOf(rating) / 50).round() * 50 : rating;
    final d = strength - suggested;
    return [
      if (brain) 'Plays about as strong as the Coach bot at $strength.',
      if (d.abs() <= 50)
        'About your level.'
      else if (d > 0)
        '$d above your level: a stretch.'
      else
        '${-d} below your level: good for trying new ideas.',
    ].join(' ');
  }
}

class _GameCard extends StatelessWidget {
  const _GameCard({
    required this.title,
    required this.subtitle,
    required this.action,
    required this.onAction,
    this.secondary,
    this.onSecondary,
  });

  final String title, subtitle, action;
  final VoidCallback onAction;
  final String? secondary;
  final VoidCallback? onSecondary;

  @override
  Widget build(BuildContext context) => HSurface(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Icon(HIcons.swordFill, size: 20, color: HColors.accent),
            const SizedBox(width: HSpace.x3),
            Expanded(child: Text(title, style: HType.headline)),
          ],
        ),
        const SizedBox(height: HSpace.x1),
        Text(subtitle, style: HType.caption),
        const SizedBox(height: HSpace.x4),
        Row(
          children: [
            if (secondary != null) ...[
              Expanded(
                child: HButton(secondary!, kind: HButtonKind.ghost, onPressed: onSecondary),
              ),
              const SizedBox(width: HSpace.x3),
            ],
            Expanded(
              child: HButton(action, icon: HIcons.play, onPressed: onAction),
            ),
          ],
        ),
      ],
    ),
  );
}
