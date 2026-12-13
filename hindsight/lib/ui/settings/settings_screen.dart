import 'package:dartchess/dartchess.dart' hide File;
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../providers.dart';
import '../../session/review_session.dart';
import '../../settings/settings.dart';
import '../../settings/settings_controller.dart';
import '../../theme/palette.dart';
import '../widgets/board/pieces.dart';

/// Advanced Settings: Engine, Classification, Display and Data.
class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  late final String _engineKeyAtOpen = ref.read(settingsProvider).engineKey;
  late final String _classKeyAtOpen = ref.read(settingsProvider).classificationKey;

  void _set(AppSettings Function(AppSettings s) change) => ref.read(settingsProvider.notifier).update(change);

  @override
  void dispose() {
    _applyChanges();
    super.dispose();
  }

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

  void _engineChanged() {
    final messenger = ScaffoldMessenger.of(context);
    final hasSession = ref.read(reviewSessionProvider) != null;
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(SnackBar(
      content: const Text('Cached reviews are now stale. They will offer to re-run with the new settings.'),
      action: hasSession
          ? SnackBarAction(label: 'Re-run now', onPressed: () => ref.read(reviewSessionProvider.notifier).rerun())
          : null,
    ));
  }

  Future<void> _pickPolyglot() async {
    final file = await FilePicker.pickFile(type: FileType.custom, allowedExtensions: const ['bin']);
    if (file == null) return;
    final bytes = await file.readAsBytes();
    if (bytes.length % 16 != 0 || bytes.isEmpty) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('That is not a Polyglot book (.bin).')));
      return;
    }
    final dir = await getApplicationSupportDirectory();
    final target = File(p.join(dir.path, 'polyglot', file.name));
    await target.parent.create(recursive: true);
    await target.writeAsBytes(bytes, flush: true);
    _set((s) => s.copyWith(bookSource: BookSource.polyglot, polyglotPath: () => target.path));
  }

  Future<void> _manualRating() async {
    final controller = TextEditingController(text: ref.read(settingsProvider).manualRating?.toString() ?? '');
    final value = await showDialog<int?>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Rate my moves as'),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(labelText: 'Rating (100–3200)'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, -1), child: const Text('Use PGN rating')),
          FilledButton(
            onPressed: () => Navigator.pop(context, int.tryParse(controller.text.trim())),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (value == null) return;
    _set((s) => s.copyWith(manualRating: () => value < 0 ? null : value.clamp(100, 3200)));
  }

  Future<void> _clearCache() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Clear analysis cache?'),
        content: const Text('Every saved review is deleted. Games will be analysed again when opened.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Clear')),
        ],
      ),
    );
    if (ok != true) return;
    await ref.read(reviewStoreProvider).clear();
    ref.invalidate(recentReviewsProvider);
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Analysis cache cleared.')));
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(settingsProvider);
    Widget header(String t) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 22, 16, 6),
      child: Text(t.toUpperCase(),
          style: const TextStyle(color: Palette.accent, fontWeight: FontWeight.w800, letterSpacing: 1.1, fontSize: 13)),
    );
    void engine(AppSettings Function(AppSettings s) change) {
      final before = ref.read(settingsProvider).engineKey;
      _set(change);
      if (ref.read(settingsProvider).engineKey != before) _engineChanged();
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Advanced settings')),
      body: ListView(
        children: [
          header('Engine'),
          ListTile(
            title: const Text('Analysis strength'),
            subtitle: Text(s.strengthLabel, style: const TextStyle(color: Palette.textMuted)),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: SegmentedButton<EngineStrength>(
              showSelectedIcon: false,
              segments: [for (final e in EngineStrength.values) ButtonSegment(value: e, label: Text(e.label))],
              selected: {s.strength},
              onSelectionChanged: (v) => engine((x) => x.copyWith(strength: v.first)),
            ),
          ),
          if (s.strength == EngineStrength.custom) ...[
            SwitchListTile(
              title: const Text('Limit by time per move'),
              value: s.customUseTime,
              onChanged: (v) => engine((x) => x.copyWith(customUseTime: v)),
            ),
            if (s.customUseTime)
              _SliderTile(
                label: 'Time per move',
                value: s.customSeconds,
                min: 0.1,
                max: 10,
                divisions: 99,
                display: '${s.customSeconds.toStringAsFixed(1)} s',
                onChanged: (v) => engine((x) => x.copyWith(customSeconds: (v * 10).round() / 10)),
              )
            else
              _SliderTile(
                label: 'Depth',
                value: s.customDepth.toDouble(),
                min: 8,
                max: 30,
                divisions: 22,
                display: '${s.customDepth}',
                onChanged: (v) => engine((x) => x.copyWith(customDepth: v.round())),
              ),
          ],
          _SliderTile(
            label: 'Threads',
            value: s.threads.toDouble(),
            min: 1,
            max: AppSettings.maxThreads.toDouble(),
            divisions: AppSettings.maxThreads > 1 ? AppSettings.maxThreads - 1 : null,
            display: '${s.threads}',
            onChanged: AppSettings.maxThreads > 1 ? (v) => _set((x) => x.copyWith(threads: v.round())) : null,
          ),
          _SliderTile(
            label: 'Hash memory',
            value: s.hashMb.toDouble(),
            min: 16,
            max: AppSettings.maxHashMb.toDouble(),
            divisions: (AppSettings.maxHashMb - 16) ~/ 16,
            display: '${s.hashMb} MB',
            onChanged: (v) => _set((x) => x.copyWith(hashMb: (v / 16).round() * 16)),
          ),
          _SliderTile(
            label: 'Lines in Explore mode',
            value: s.exploreLines.toDouble(),
            min: 1,
            max: 5,
            divisions: 4,
            display: '${s.exploreLines}',
            onChanged: (v) => _set((x) => x.copyWith(exploreLines: v.round())),
          ),
          header('Classification'),
          SwitchListTile(
            title: const Text('Rating-aware classification'),
            subtitle: const Text('Judge moves against the player\'s rating', style: TextStyle(color: Palette.textMuted)),
            value: s.ratingAware,
            onChanged: (v) => _set((x) => x.copyWith(ratingAware: v)),
          ),
          ListTile(
            title: const Text('Rate my moves as'),
            subtitle: Text(s.manualRating == null ? 'Rating from PGN' : '${s.manualRating}',
                style: const TextStyle(color: Palette.textMuted)),
            trailing: const Icon(Icons.edit_rounded),
            onTap: _manualRating,
          ),
          ListTile(title: const Text('Strictness')),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: SegmentedButton<String>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: 'lenient', label: Text('Lenient')),
                ButtonSegment(value: 'standard', label: Text('Standard')),
                ButtonSegment(value: 'strict', label: Text('Strict')),
              ],
              selected: {s.strictness},
              onSelectionChanged: (v) => _set((x) => x.copyWith(strictness: v.first)),
            ),
          ),
          SwitchListTile(
            title: const Text('Show Brilliant and Great'),
            value: s.showBrilliantAndGreat,
            onChanged: (v) => _set((x) => x.copyWith(showBrilliantAndGreat: v)),
          ),
          RadioGroup<BookSource>(
            groupValue: s.bookSource,
            onChanged: (v) {
              if (v == BookSource.polyglot && s.polyglotPath == null) {
                _pickPolyglot();
              } else if (v != null) {
                _set((x) => x.copyWith(bookSource: v));
              }
            },
            child: Column(children: [
              const ListTile(title: Text('Book source')),
              const RadioListTile(value: BookSource.builtIn, title: Text('Built-in openings')),
              RadioListTile(
                value: BookSource.polyglot,
                title: const Text('Imported Polyglot book'),
                subtitle: Text(s.polyglotPath == null ? 'Choose a .bin file' : p.basename(s.polyglotPath!),
                    style: const TextStyle(color: Palette.textMuted)),
                secondary: IconButton(tooltip: 'Choose file', icon: const Icon(Icons.file_open_rounded), onPressed: _pickPolyglot),
              ),
            ]),
          ),
          header('Display'),
          ListTile(title: const Text('Eval format')),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: SegmentedButton<EvalFormat>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: EvalFormat.pawns, label: Text('Pawns (+1.35)')),
                ButtonSegment(value: EvalFormat.winPercent, label: Text('Win % (62%)')),
              ],
              selected: {s.evalFormat},
              onSelectionChanged: (v) => _set((x) => x.copyWith(evalFormat: v.first)),
            ),
          ),
          SwitchListTile(
            title: const Text('Auto-show best-move arrow'),
            value: s.autoBestArrow,
            onChanged: (v) => _set((x) => x.copyWith(autoBestArrow: v)),
          ),
          SwitchListTile(
            title: const Text('Badges on board'),
            value: s.badgesOnBoard,
            onChanged: (v) => _set((x) => x.copyWith(badgesOnBoard: v)),
          ),
          ListTile(
            title: const Text('Board theme'),
            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
              for (final t in BoardTheme.values)
                Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: Semantics(
                    button: true,
                    selected: s.boardTheme == t,
                    label: '${t.label} board',
                    child: InkWell(
                      onTap: () => _set((x) => x.copyWith(boardTheme: t)),
                      child: Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          border: Border.all(color: s.boardTheme == t ? Palette.accent : Palette.outline, width: s.boardTheme == t ? 3 : 1),
                          borderRadius: BorderRadius.circular(8),
                          gradient: LinearGradient(colors: [t.light, t.light, t.dark, t.dark], stops: const [0, .5, .5, 1]),
                        ),
                      ),
                    ),
                  ),
                ),
            ]),
          ),
          ListTile(
            title: const Text('Piece set'),
            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
              for (var i = 0; i < pieceSetNames.length; i++)
                Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: Semantics(
                    button: true,
                    selected: s.pieceSet == i,
                    label: '${pieceSetNames[i]} pieces',
                    child: InkWell(
                      onTap: () => _set((x) => x.copyWith(pieceSet: i)),
                      child: Container(
                        padding: const EdgeInsets.all(2),
                        decoration: BoxDecoration(
                          color: s.boardTheme.dark,
                          border: Border.all(color: s.pieceSet == i ? Palette.accent : Palette.outline, width: s.pieceSet == i ? 3 : 1),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Row(children: [
                          PieceView(const Piece(color: Side.white, role: Role.knight), set: i, size: 30),
                          PieceView(const Piece(color: Side.black, role: Role.queen), set: i, size: 30),
                        ]),
                      ),
                    ),
                  ),
                ),
            ]),
          ),
          SwitchListTile(
            title: const Text('Coordinates'),
            value: s.coordinates,
            onChanged: (v) => _set((x) => x.copyWith(coordinates: v)),
          ),
          SwitchListTile(
            title: const Text('Sound'),
            value: s.sound,
            onChanged: (v) => _set((x) => x.copyWith(sound: v)),
          ),
          header('Data'),
          ListTile(
            leading: const Icon(Icons.delete_sweep_rounded),
            title: const Text('Clear analysis cache'),
            onTap: _clearCache,
          ),
          const SizedBox(height: 16),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: OutlinedButton(
              onPressed: () {
                final before = ref.read(settingsProvider).engineKey;
                ref.read(settingsProvider.notifier).reset();
                if (ref.read(settingsProvider).engineKey != before) _engineChanged();
              },
              child: const Text('Reset to defaults'),
            ),
          ),
          const SizedBox(height: 12),
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text(
              'Hindsight analyses games on this device with Stockfish 19 (GPLv3). Opening names: lichess-org/chess-openings (CC0).',
              style: TextStyle(color: Palette.textMuted, fontSize: 12.5),
            ),
          ),
        ],
      ),
    );
  }
}

class _SliderTile extends StatelessWidget {
  const _SliderTile({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.display,
    required this.onChanged,
    this.divisions,
  });

  final String label;
  final double value, min, max;
  final int? divisions;
  final String display;
  final ValueChanged<double>? onChanged;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 8, 8, 0),
    child: Row(children: [
      SizedBox(width: 132, child: Text(label)),
      Expanded(
        child: Slider(
          value: value.clamp(min, max),
          min: min,
          max: max,
          divisions: divisions,
          label: display,
          onChanged: onChanged,
          semanticFormatterCallback: (_) => '$label $display',
        ),
      ),
      SizedBox(width: 64, child: Text(display, textAlign: TextAlign.end)),
    ]),
  );
}
