import 'package:dartchess/dartchess.dart' hide File;

import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../coach/coach_providers.dart';
import '../../coach/coach_service.dart' show CoachService, PlanStatus, coachErrorText;
import '../../design/design.dart';
import '../../ml/mind_service.dart';
import '../../providers.dart';
import '../../reminders/reminders.dart';
import '../../session/review_session.dart';
import '../../settings/settings.dart';
import '../../settings/settings_controller.dart';
import '../widgets/board/mini_board.dart';
import '../widgets/board/pieces.dart';
import 'backup_screen.dart';
import 'coach_brain_screen.dart';
import 'memory_screen.dart';
import 'notifications_screen.dart';
import 'puzzle_library_screen.dart';

/// Settings: grouped rows; each choice opens a sheet.
class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  late final String _engineKeyAtOpen, _classKeyAtOpen;

  void _set(AppSettings Function(AppSettings s) change) => ref.read(settingsProvider.notifier).update(change);

  @override
  void initState() {
    super.initState();
    final s = ref.read(settingsProvider);
    _engineKeyAtOpen = s.engineKey;
    _classKeyAtOpen = s.classificationKey;
  }

  /// On the way out, while the screen can still reach the providers.
  /// Classification changes recompute the open review from its cached
  /// analysis; engine changes mark cached reviews stale and offer a re-run.
  void _applyChanges() {
    final s = ref.read(settingsProvider);
    final session = ref.read(reviewSessionProvider.notifier);
    if (s.classificationKey != _classKeyAtOpen || s.engineKey != _engineKeyAtOpen) {
      session.reclassify();
    }
    ref.invalidate(recentReviewsProvider);
  }

  void _engine(AppSettings Function(AppSettings s) change) {
    final before = ref.read(settingsProvider).engineKey;
    _set(change);
    if (ref.read(settingsProvider).engineKey != before) _engineChanged();
  }

  /// [done] says first what else has just happened.
  void _engineChanged({String? done}) {
    final messenger = ScaffoldMessenger.of(context);
    final hasSession = ref.read(reviewSessionProvider) != null;
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text([?done, 'Saved reviews will offer to re-run with the new strength.'].join(' ')),
        action: hasSession
            ? SnackBarAction(label: 'Re-run now', onPressed: () => ref.read(reviewSessionProvider.notifier).rerun())
            : null,
      ),
    );
  }

  Future<void> _pickPolyglot() async {
    final file = await FilePicker.pickFile(type: FileType.custom, allowedExtensions: const ['bin']);
    if (file == null) return;
    final bytes = await file.readAsBytes();
    if (bytes.length % 16 != 0 || bytes.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('That is not a Polyglot book (.bin).')));
      }
      return;
    }
    final dir = await getApplicationSupportDirectory();
    final target = File(p.join(dir.path, 'polyglot', file.name));
    await target.parent.create(recursive: true);
    await target.writeAsBytes(bytes, flush: true);
    _set((s) => s.copyWith(bookSource: BookSource.polyglot, polyglotPath: () => target.path));
  }

  Future<void> _clearCache() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Clear saved reviews?'),
        content: const Text('Every saved review is deleted. Games are analysed again when you open them.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text('Clear', style: TextStyle(color: HColors.danger)),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await ref.read(reviewStoreProvider).clear();
    ref.invalidate(recentReviewsProvider);
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Saved reviews cleared.')));
  }

  Future<void> _resetHabits() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Reset the mistake memory?'),
        content: const Text(
          'Your habits and the moments behind them are deleted. Your ratings, reviews and other training stay. '
          'New games start it again.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text('Reset', style: TextStyle(color: HColors.danger)),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await ref.read(coachProvider).resetHabits();
      refreshCoach(ref);
      ref.invalidate(gameHabitsProvider);
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Mistake memory reset.')));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(coachErrorText(e))));
    }
  }

  Future<void> _resetSettings() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Reset settings?'),
        content: const Text(
          'Look, playing, analysis and review go back to how they were at first, with the built-in opening book. '
          'Your coach settings, training, games and saved reviews stay.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Reset')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    const done = 'Settings reset.';
    final before = ref.read(settingsProvider).engineKey;
    ref.read(settingsProvider.notifier).reset();
    if (ref.read(settingsProvider).engineKey != before) {
      _engineChanged(done: done);
    } else {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text(done)));
    }
  }

  // ---- sheets -------------------------------------------------------------

  /// A sheet that rebuilds as settings change.
  void _sheet(String title, Widget Function(AppSettings s) body, {String? subtitle}) {
    showHSheet<void>(
      context,
      title: title,
      subtitle: subtitle,
      builder: (_) => Consumer(builder: (context, ref, _) => body(ref.watch(settingsProvider))),
    );
  }

  void _choose<T>(
    String title,
    List<(T, String, String?)> options,
    T Function(AppSettings) current,
    void Function(T) onPick, {
    String? subtitle,
  }) {
    _sheet(
      title,
      subtitle: subtitle,
      (s) => HGroup(
        children: [
          for (final (value, label, hint) in options)
            HChoiceRow(
              title: label,
              subtitle: hint,
              selected: current(s) == value,
              onTap: () {
                Haptics.step();
                onPick(value);
              },
            ),
        ],
      ),
    );
  }

  void _slider({
    required String title,
    String? subtitle,
    required double Function(AppSettings) value,
    required double min,
    required double max,
    int? divisions,
    required String Function(AppSettings) display,
    required void Function(double) onChanged,
  }) {
    _sheet(
      title,
      subtitle: subtitle,
      (s) => Column(
        children: [
          Text(display(s), style: HType.title1),
          const SizedBox(height: HSpace.x3),
          Slider(
            value: value(s).clamp(min, max),
            min: min,
            max: max,
            divisions: divisions,
            onChanged: onChanged,
            semanticFormatterCallback: (_) => '$title ${display(s)}',
          ),
        ],
      ),
    );
  }

  void _strengthSheet() => _sheet(
    'Analysis strength',
    subtitle: 'Deeper is more accurate and slower.',
    (s) => Column(
      children: [
        HGroup(
          children: [
            for (final e in EngineStrength.values)
              HChoiceRow(
                title: e.label,
                subtitle: switch (e) {
                  EngineStrength.fast => 'Depth 12 · a few seconds',
                  EngineStrength.standard => 'Depth 18 · recommended',
                  EngineStrength.deep => 'Depth 22 · slower',
                  EngineStrength.custom => 'Choose depth or time',
                },
                selected: s.strength == e,
                onTap: () => _engine((x) => x.copyWith(strength: e)),
              ),
          ],
        ),
        if (s.strength == EngineStrength.custom) ...[
          const SizedBox(height: HSpace.x4),
          HGroup(
            children: [
              HSwitchRow(
                title: 'Limit by time per move',
                value: s.customUseTime,
                onChanged: (v) => _engine((x) => x.copyWith(customUseTime: v)),
              ),
            ],
          ),
          const SizedBox(height: HSpace.x4),
          Text(
            s.customUseTime ? '${s.customSeconds.toStringAsFixed(1)} s per move' : 'Depth ${s.customDepth}',
            style: HType.headline,
          ),
          if (s.customUseTime)
            Slider(
              value: s.customSeconds,
              min: 0.1,
              max: 10,
              divisions: 99,
              onChanged: (v) => _engine((x) => x.copyWith(customSeconds: (v * 10).round() / 10)),
            )
          else
            Slider(
              value: s.customDepth.toDouble(),
              min: 8,
              max: 30,
              divisions: 22,
              onChanged: (v) => _engine((x) => x.copyWith(customDepth: v.round())),
            ),
        ],
      ],
    ),
  );

  void _ratingSheet() {
    final controller = TextEditingController(text: ref.read(settingsProvider).manualRating?.toString() ?? '');
    showHSheet<void>(
      context,
      title: 'Rate my moves as',
      subtitle: 'Classify your moves for this rating instead of the one in the PGN.',
      builder: (sheet) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: controller,
            autofocus: true,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            style: HType.title2,
            decoration: const InputDecoration(hintText: '100–3200'),
          ),
          const SizedBox(height: HSpace.x4),
          Row(
            children: [
              Expanded(
                child: HButton(
                  'Use PGN rating',
                  kind: HButtonKind.ghost,
                  onPressed: () {
                    _set((s) => s.copyWith(manualRating: () => null));
                    Navigator.pop(sheet);
                  },
                ),
              ),
              const SizedBox(width: HSpace.x3),
              Expanded(
                child: HButton(
                  'Save',
                  onPressed: () {
                    final v = int.tryParse(controller.text.trim());
                    if (v != null) _set((s) => s.copyWith(manualRating: () => v.clamp(100, 3200)));
                    Navigator.pop(sheet);
                  },
                ),
              ),
            ],
          ),
        ],
      ),
    ).whenComplete(controller.dispose);
  }

  void _boardSheet() => _sheet(
    'Board',
    (s) => Wrap(
      spacing: HSpace.x3,
      runSpacing: HSpace.x3,
      children: [
        for (final t in BoardTheme.values)
          Semantics(
            button: true,
            selected: s.boardTheme == t,
            label: '${t.label} board',
            excludeSemantics: true,
            child: GestureDetector(
              onTap: () {
                Haptics.step();
                _set((x) => x.copyWith(boardTheme: t));
              },
              child: Column(
                children: [
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 150),
                    padding: const EdgeInsets.all(3),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: s.boardTheme == t ? HColors.accent : Colors.transparent, width: 2),
                    ),
                    child: MiniBoard(board: _preview, theme: t, pieceSet: s.pieceSet, size: 128),
                  ),
                  const SizedBox(height: HSpace.x1),
                  Text(
                    t.label,
                    style: HType.caption.copyWith(color: s.boardTheme == t ? HColors.text : HColors.textSecondary),
                  ),
                ],
              ),
            ),
          ),
      ],
    ),
  );

  void _piecesSheet() => _sheet(
    'Pieces',
    (s) => HGroup(
      children: [
        for (var i = 0; i < pieceSetNames.length; i++)
          HChoiceRow(
            leading: Container(
              padding: const EdgeInsets.all(2),
              decoration: BoxDecoration(color: s.boardTheme.dark, borderRadius: BorderRadius.circular(6)),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  PieceView(
                    const Piece(color: Side.white, role: Role.knight),
                    set: i,
                    size: 30,
                  ),
                  PieceView(
                    const Piece(color: Side.black, role: Role.queen),
                    set: i,
                    size: 30,
                  ),
                ],
              ),
            ),
            title: pieceSetNames[i],
            selected: s.pieceSet == i,
            onTap: () => _set((x) => x.copyWith(pieceSet: i)),
          ),
      ],
    ),
  );

  static final Board _preview = Board.parseFen('r1bqkb1r/pppp1ppp/2n2n2/4p3/2B1P3/5N2/PPPP1PPP/RNBQK2R');

  void _bookSheet() => _sheet(
    'Opening book',
    (s) => HGroup(
      children: [
        HChoiceRow(
          title: 'Built-in openings',
          subtitle: 'Names and theory from an open database',
          selected: s.bookSource == BookSource.builtIn,
          onTap: () => _set((x) => x.copyWith(bookSource: BookSource.builtIn)),
        ),
        HChoiceRow(
          title: 'Polyglot book',
          subtitle: s.polyglotPath == null ? 'Choose a .bin file' : p.basename(s.polyglotPath!),
          selected: s.bookSource == BookSource.polyglot,
          onTap: () =>
              s.polyglotPath == null ? _pickPolyglot() : _set((x) => x.copyWith(bookSource: BookSource.polyglot)),
        ),
        if (s.polyglotPath != null)
          HRow(title: 'Choose another file', leading: const Icon(HIcons.file, size: 20), onTap: _pickPolyglot),
      ],
    ),
  );

  // ---- coach --------------------------------------------------------------

  void _coachChoice(
    String title,
    String subtitle,
    List<(int, String, String?)> options,
    int Function(({int goalXp, int budgetMin})) current,
    Future<void> Function(int) onPick,
  ) {
    showHSheet<void>(
      context,
      title: title,
      subtitle: subtitle,
      builder: (_) => Consumer(
        builder: (context, ref, _) {
          final prefs = ref.watch(coachPrefsProvider).value;
          return HGroup(
            children: [
              for (final (value, label, hint) in options)
                HChoiceRow(
                  title: label,
                  subtitle: hint,
                  selected: prefs != null && current(prefs) == value,
                  onTap: () async {
                    Haptics.step();
                    await onPick(value);
                    ref.invalidate(coachPrefsProvider);
                    refreshCoach(ref);
                  },
                ),
            ],
          );
        },
      ),
    );
  }

  List<Widget> _coachRows() {
    final prefs = ref.watch(coachPrefsProvider);
    final value = prefs.value;
    if (prefs.hasError) {
      return [HRow(title: 'Coach', subtitle: 'The coach could not start on this device.', chevron: false)];
    }
    // Read when needed: this may be built before it is known that the coach
    // did not open, and Settings › Backup must still be reachable then.
    CoachService coach() => ref.read(coachProvider);
    return [
      HRow(
        title: 'Daily goal',
        value: value == null ? '' : '${value.goalXp} XP',
        onTap: value == null
            ? null
            : () => _coachChoice(
                'Daily goal',
                'XP to aim for each day. Reaching it, or finishing the day\'s session, keeps your streak.',
                const [
                  (20, 'Casual', '20 XP · about 5 minutes'),
                  (50, 'Regular', '50 XP · about 10 minutes'),
                  (100, 'Serious', '100 XP · about 20 minutes'),
                ],
                (x) => x.goalXp,
                (v) => coach().setGoalXp(v),
              ),
      ),
      HRow(
        title: 'Session length',
        value: value == null ? '' : '${value.budgetMin} min',
        onTap: value == null
            ? null
            : () => _coachChoice(
                'Session length',
                'How long the daily session usually runs.',
                const [
                  (5, '5 minutes', null),
                  (10, '10 minutes', null),
                  (20, '20 minutes', null),
                  (30, '30 minutes', null),
                ],
                (x) => x.budgetMin,
                // With a plan, its weeks are sized again.
                (v) => switch (ref.read(planProvider).value?.status) {
                  PlanStatus.active || PlanStatus.paused => coach().setPlanMinutes(v),
                  _ => coach().setBudgetMin(v),
                },
              ),
      ),
      if (ref.watch(reminderPhoneProvider).supported)
        HRow(
          title: 'Notifications',
          subtitle: 'Reminders, and work in the background',
          onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const NotificationsScreen())),
        ),
      HSwitchRow(
        title: 'Train my habits',
        subtitle: 'Practise mistakes you repeat in the daily session',
        value: ref.watch(habitsEnabledProvider).value ?? true,
        onChanged: (on) async {
          await coach().setHabitsEnabled(on);
          ref.invalidate(habitsEnabledProvider);
          refreshCoach(ref);
        },
      ),
      HSwitchRow(
        title: 'Quests, badges and streaks',
        subtitle: 'They go on counting while hidden',
        value: ref.watch(badgesShownProvider).value ?? true,
        onChanged: (on) async {
          await coach().showBadges(on);
          ref.invalidate(badgesShownProvider);
          refreshCoach(ref);
        },
      ),
      HRow(
        title: 'Puzzle library',
        onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const PuzzleLibraryScreen())),
      ),
      HRow(
        title: 'Coach brain',
        subtitle: 'Maia-3: plays and measures like people',
        value: switch (ref.watch(mindInstalledProvider)) {
          AsyncData(:final value) => value?.name ?? 'Not added',
          _ => '',
        },
        onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const CoachBrainScreen())),
      ),
    ];
  }

  // ---- build --------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(settingsProvider);
    final margin = HSpace.margin(context);
    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _applyChanges();
      },
      child: _screen(context, s, margin),
    );
  }

  Widget _screen(BuildContext context, AppSettings s, double margin) {
    String cap(String x) => x[0].toUpperCase() + x.substring(1);
    return Scaffold(
      appBar: AppBar(
        leading: HIconButton(HIcons.back, tooltip: 'Back', onPressed: () => Navigator.maybePop(context)),
        title: const Text('Settings'),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: ListView(
            padding: EdgeInsets.fromLTRB(margin, HSpace.x2, margin, HSpace.x12),
            children: [
              HGroup(
                label: 'Look',
                children: [
                  HRow(
                    title: 'Appearance',
                    value: s.appearance.label,
                    onTap: () => _choose<Appearance>(
                      'Appearance',
                      [for (final a in Appearance.values) (a, a.label, null)],
                      (x) => x.appearance,
                      (v) => _set((x) => x.copyWith(appearance: v)),
                    ),
                  ),
                  HRow(
                    title: 'Board',
                    value: s.boardTheme.label,
                    trailing: SizedBox(
                      width: 24,
                      height: 24,
                      child: MiniBoard(board: Board.empty, theme: s.boardTheme, radius: 4),
                    ),
                    onTap: _boardSheet,
                  ),
                  HRow(title: 'Pieces', value: pieceSetNames[s.pieceSet], onTap: _piecesSheet),
                  HSwitchRow(
                    title: 'Coordinates',
                    value: s.coordinates,
                    onChanged: (v) => _set((x) => x.copyWith(coordinates: v)),
                  ),
                ],
              ),
              const SizedBox(height: HSpace.x8),
              HGroup(
                label: 'Playing',
                children: [
                  HSwitchRow(
                    title: 'Start in focus mode',
                    subtitle: 'The board and the clocks, nothing else',
                    value: s.focusPlay,
                    onChanged: (v) => _set((x) => x.copyWith(focusPlay: v)),
                  ),
                  HSwitchRow(
                    title: 'Move sounds',
                    value: s.sound,
                    onChanged: (v) => _set((x) => x.copyWith(sound: v)),
                  ),
                  HSwitchRow(
                    title: 'Vibration',
                    value: s.vibration,
                    onChanged: (v) => _set((x) => x.copyWith(vibration: v)),
                  ),
                ],
              ),
              const SizedBox(height: HSpace.x8),
              HGroup(label: 'Coach', children: _coachRows()),
              const SizedBox(height: HSpace.x8),
              HGroup(
                label: 'Analysis',
                children: [
                  HRow(
                    title: 'Strength',
                    value: s.strength == EngineStrength.custom ? s.strengthLabel : s.strength.label,
                    onTap: _strengthSheet,
                  ),
                  HRow(
                    title: 'Threads',
                    value: '${s.threads}',
                    onTap: AppSettings.maxThreads <= 1
                        ? null
                        : () => _slider(
                            title: 'Threads',
                            subtitle: 'More threads finish sooner and use more battery.',
                            value: (x) => x.threads.toDouble(),
                            min: 1,
                            max: AppSettings.maxThreads.toDouble(),
                            divisions: AppSettings.maxThreads - 1,
                            display: (x) => '${x.threads}',
                            onChanged: (v) => _set((x) => x.copyWith(threads: v.round())),
                          ),
                  ),
                  HRow(
                    title: 'Engine memory',
                    value: '${s.hashMb} MB',
                    onTap: () => _slider(
                      title: 'Engine memory',
                      subtitle: 'For positions it has seen. It takes less when the phone is short of memory.',
                      value: (x) => x.hashMb.toDouble(),
                      min: 16,
                      max: AppSettings.maxHashMb.toDouble(),
                      divisions: (AppSettings.maxHashMb - 16) ~/ 16,
                      display: (x) => '${x.hashMb} MB',
                      onChanged: (v) => _set((x) => x.copyWith(hashMb: (v / 16).round() * 16)),
                    ),
                  ),
                  HRow(
                    title: 'Lines while exploring',
                    value: '${s.exploreLines}',
                    onTap: () => _choose<int>(
                      'Lines while exploring',
                      [for (var i = 1; i <= 5; i++) (i, '$i', null)],
                      (x) => x.exploreLines,
                      (v) => _set((x) => x.copyWith(exploreLines: v)),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: HSpace.x8),
              HGroup(
                label: 'Review',
                children: [
                  HSwitchRow(
                    title: 'Rating-aware',
                    subtitle: 'Judge moves against the player\'s rating',
                    value: s.ratingAware,
                    onChanged: (v) => _set((x) => x.copyWith(ratingAware: v)),
                  ),
                  HRow(
                    title: 'Rate my moves as',
                    value: s.manualRating == null ? 'PGN rating' : '${s.manualRating}',
                    onTap: _ratingSheet,
                  ),
                  HRow(
                    title: 'Strictness',
                    value: cap(s.strictness),
                    onTap: () => _choose<String>(
                      'Strictness',
                      const [
                        ('lenient', 'Lenient', 'Fewer mistakes flagged'),
                        ('standard', 'Standard', null),
                        ('strict', 'Strict', 'Small slips count'),
                      ],
                      (x) => x.strictness,
                      (v) => _set((x) => x.copyWith(strictness: v)),
                    ),
                  ),
                  HSwitchRow(
                    title: 'Brilliant and Great',
                    value: s.showBrilliantAndGreat,
                    onChanged: (v) => _set((x) => x.copyWith(showBrilliantAndGreat: v)),
                  ),
                  HRow(
                    title: 'Opening book',
                    value: s.bookSource == BookSource.builtIn
                        ? 'Built-in'
                        : (s.polyglotPath == null ? 'Polyglot' : p.basename(s.polyglotPath!)),
                    onTap: _bookSheet,
                  ),
                ],
              ),
              const SizedBox(height: HSpace.x8),
              HGroup(
                label: 'Review board',
                children: [
                  HSwitchRow(
                    title: 'Badges on board',
                    value: s.badgesOnBoard,
                    onChanged: (v) => _set((x) => x.copyWith(badgesOnBoard: v)),
                  ),
                  HSwitchRow(
                    title: 'Best-move arrow',
                    value: s.autoBestArrow,
                    onChanged: (v) => _set((x) => x.copyWith(autoBestArrow: v)),
                  ),
                  HRow(
                    title: 'Evaluation',
                    value: s.evalFormat == EvalFormat.pawns ? 'Pawns' : 'Win %',
                    onTap: () => _choose<EvalFormat>(
                      'Evaluation',
                      const [(EvalFormat.pawns, 'Pawns', '+1.35'), (EvalFormat.winPercent, 'Win chance', '62%')],
                      (x) => x.evalFormat,
                      (v) => _set((x) => x.copyWith(evalFormat: v)),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: HSpace.x8),
              HGroup(
                label: 'Data',
                children: [
                  HRow(
                    title: 'Backup',
                    onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const BackupScreen())),
                  ),
                  HRow(
                    title: 'Memory use',
                    onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const MemoryScreen())),
                  ),
                  HRow(title: 'Clear saved reviews', destructive: true, chevron: false, onTap: _clearCache),
                  HRow(title: 'Reset the mistake memory', destructive: true, chevron: false, onTap: _resetHabits),
                  // Not red like the rows above: nothing the player made is deleted.
                  HRow(title: 'Reset settings', chevron: false, onTap: _resetSettings),
                ],
              ),
              const SizedBox(height: HSpace.x8),
              Text(
                'Mistook analyses games and coaches you on this device with Stockfish (GPLv3). '
                'Puzzles: Lichess puzzle database (CC0). Opening names: lichess-org/chess-openings (CC0). '
                'Opening results: Lichess open database (CC0). '
                'Type: Geist (OFL). Icons: Phosphor (MIT).',
                textAlign: TextAlign.center,
                style: HType.caption.copyWith(color: HColors.textTertiary),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
