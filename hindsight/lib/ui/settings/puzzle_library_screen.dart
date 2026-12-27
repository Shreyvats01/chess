import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../coach/coach_providers.dart';
import '../../coach/coach_service.dart';
import '../../design/design.dart';
import '../../downloads/downloads.dart';
import '../../notifications/background_work.dart';
import '../downloads/extra_status.dart';

/// Settings › Puzzle library: what is installed, and building the full
/// Lichess library on this device.
class PuzzleLibraryScreen extends ConsumerStatefulWidget {
  const PuzzleLibraryScreen({super.key});

  @override
  ConsumerState<PuzzleLibraryScreen> createState() => _PuzzleLibraryScreenState();
}

class _PuzzleLibraryScreenState extends ConsumerState<PuzzleLibraryScreen> {
  LibrarySize _size = LibrarySize.best;

  CoachService get _coach => ref.read(coachProvider);

  Future<void> _download() async {
    await askForNotices(ref);
    await ref.read(downloadsProvider.notifier).getPuzzles(_size);
  }

  Future<void> _pickFile() async {
    final file = await FilePicker.pickFile(type: FileType.any);
    final path = file?.path;
    if (path == null || !mounted) return;
    await ref.read(downloadsProvider.notifier).buildFrom(path, _size);
  }

  Future<void> _remove() async {
    await _coach.removeFullLibrary();
    ref.invalidate(packsProvider);
    ref.invalidate(themesProvider);
    refreshCoach(ref);
  }

  @override
  Widget build(BuildContext context) {
    final packs = ref.watch(packsProvider);
    final margin = HSpace.margin(context);
    final state = ref.watch(downloadsProvider.select((d) => d[Extra.puzzles]));
    final busy = state?.active ?? false;
    final installed = packs.value ?? const <PackInfo>[];
    final full = installed.where((p) => p.kind == 'full').firstOrNull;
    return Scaffold(
      appBar: AppBar(
        leading: HIconButton(HIcons.back, tooltip: 'Back', onPressed: () => Navigator.maybePop(context)),
        title: Text('Puzzle library', style: HType.headline),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: ListView(
            padding: EdgeInsets.fromLTRB(margin, HSpace.x2, margin, HSpace.x12),
            children: [
              Text(
                'Puzzles come from the Lichess puzzle database: millions of positions from real games, '
                'rated by how often players solve them, and free to use (CC0). Everything is stored and '
                'searched on this device.',
                style: HType.body.copyWith(color: HColors.textSecondary),
              ),
              const SizedBox(height: HSpace.x6),
              HGroup(
                label: 'Installed',
                children: [
                  if (installed.isEmpty) const HRow(title: 'No puzzles yet', subtitle: 'Download the library below'),
                  for (final p in installed)
                    HRow(
                      title: p.kind == 'full' ? 'Full library' : 'Starter pack',
                      subtitle: [
                        if (p.builtAt.isNotEmpty) 'Built ${p.builtAt}',
                        p.source,
                      ].where((s) => s.isNotEmpty).join('  ·  '),
                      value: '${countText(p.count)} puzzles',
                    ),
                ],
              ),
              const SizedBox(height: HSpace.x8),
              RadioGroup<LibrarySize>(
                groupValue: _size,
                onChanged: (v) {
                  if (!busy && v != null) setState(() => _size = v);
                },
                child: HGroup(
                  label: full == null ? 'Get the full library' : 'Rebuild the full library',
                  footer:
                      'The download is about 270 MB (Wi-Fi recommended). Building takes a few minutes; '
                      'the download is deleted afterwards.',
                  children: [
                    for (final (size, title, subtitle) in const [
                      (LibrarySize.best, 'Best puzzles', 'About a million of the best rated · ~80 MB'),
                      (LibrarySize.everything, 'Everything', 'All but disliked and rarely played · ~250 MB'),
                    ])
                      // Transparent Material: the group's surface is the tile's background.
                      Material(
                        type: MaterialType.transparency,
                        child: RadioListTile<LibrarySize>(
                          value: size,
                          enabled: !busy,
                          title: Text(title, style: HType.body),
                          subtitle: Text(subtitle, style: HType.caption),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: HSpace.x4),
              if (state != null) ...[const ExtraStatus(Extra.puzzles), const SizedBox(height: HSpace.x4)],
              if (busy)
                Text(
                  'You can leave this screen or the app. It goes on in the background.',
                  style: HType.caption,
                  textAlign: TextAlign.center,
                )
              else ...[
                HButton('Download and build', icon: HIcons.database, expand: true, onPressed: _download),
                const SizedBox(height: HSpace.x2),
                HButton('Use a file I downloaded', kind: HButtonKind.text, expand: true, onPressed: _pickFile),
                if (full != null) ...[
                  const SizedBox(height: HSpace.x2),
                  HButton('Remove the full library', kind: HButtonKind.text, expand: true, onPressed: _remove),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }
}
