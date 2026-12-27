import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../coach/coach_providers.dart';
import '../../coach/coach_service.dart';
import '../../design/design.dart';

enum _Stage { idle, downloading, importing, done, failed }

/// Settings › Puzzle library: what is installed, and building the full
/// Lichess library on this device.
class PuzzleLibraryScreen extends ConsumerStatefulWidget {
  const PuzzleLibraryScreen({super.key});

  @override
  ConsumerState<PuzzleLibraryScreen> createState() => _PuzzleLibraryScreenState();
}

class _PuzzleLibraryScreenState extends ConsumerState<PuzzleLibraryScreen> {
  _Stage _stage = _Stage.idle;
  LibrarySize _size = LibrarySize.best;
  double? _fraction;
  String _detail = '';
  String? _error;
  StreamSubscription<Object?>? _sub;

  CoachService get _coach => ref.read(coachProvider);

  @override
  void dispose() {
    _cancel();
    super.dispose();
  }

  void _cancel() {
    _sub?.cancel();
    _sub = null;
    if (_stage == _Stage.importing) _coach.cancelImport();
  }

  void _download() {
    setState(() {
      _stage = _Stage.downloading;
      _fraction = null;
      _detail = 'Connecting…';
      _error = null;
    });
    _sub = _coach.download().listen(
      (r) {
        final (got, total) = r;
        setState(() {
          _fraction = total > 0 ? got / total : null;
          _detail = total > 0 ? '${_mb(got)} of ${_mb(total)}' : _mb(got);
        });
      },
      onError: (Object e) => _fail(e),
      onDone: () {
        if (_stage == _Stage.downloading) _import();
      },
    );
  }

  Future<void> _pickFile() async {
    final file = await FilePicker.pickFile(type: FileType.any);
    final path = file?.path;
    if (path == null || !mounted) return;
    _import(input: path);
  }

  void _import({String? input}) {
    setState(() {
      _stage = _Stage.importing;
      _fraction = 0;
      _detail = 'Checking every puzzle…';
    });
    _sub = _coach
        .importLibrary(_size, input: input)
        .listen(
          (u) => setState(() {
            _fraction = u.fraction;
            _detail = '${_count(u.kept)} puzzles kept of ${_count(u.rows)}';
          }),
          onError: (Object e) => _fail(e),
          onDone: () {
            if (_stage != _Stage.importing) return;
            setState(() => _stage = _Stage.done);
            ref.invalidate(packsProvider);
            ref.invalidate(themesProvider);
            refreshCoach(ref);
          },
        );
  }

  void _fail(Object e) {
    if (!mounted) return;
    setState(() {
      _stage = _Stage.failed;
      _error = coachErrorText(e);
    });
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
    final busy = _stage == _Stage.downloading || _stage == _Stage.importing;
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
                      value: '${_count(p.count)} puzzles',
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
              if (busy || _stage == _Stage.done || _stage == _Stage.failed) ...[
                _Status(stage: _stage, fraction: _fraction, detail: _detail, error: _error),
                const SizedBox(height: HSpace.x4),
              ],
              if (busy)
                HButton(
                  'Cancel',
                  kind: HButtonKind.ghost,
                  expand: true,
                  onPressed: () => setState(() {
                    _cancel();
                    _stage = _Stage.idle;
                  }),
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

  static String _mb(int bytes) => '${(bytes / 1e6).toStringAsFixed(bytes < 1e8 ? 1 : 0)} MB';
  static String _count(int n) => n >= 1000000
      ? '${(n / 1e6).toStringAsFixed(1)}M'
      : (n >= 1000 ? '${(n / 1000).toStringAsFixed(n >= 10000 ? 0 : 1)}k' : '$n');
}

class _Status extends StatelessWidget {
  const _Status({required this.stage, required this.fraction, required this.detail, required this.error});
  final _Stage stage;
  final double? fraction;
  final String detail;
  final String? error;

  @override
  Widget build(BuildContext context) {
    final (title, color) = switch (stage) {
      _Stage.downloading => ('Downloading', HColors.text),
      _Stage.importing => ('Building the library', HColors.text),
      _Stage.done => ('Ready. Enjoy the puzzles.', HColors.win),
      _Stage.failed => ('That did not work', HColors.danger),
      _Stage.idle => ('', HColors.text),
    };
    return HSurface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: HType.headline.copyWith(color: color)),
          if (stage == _Stage.downloading || stage == _Stage.importing) ...[
            const SizedBox(height: HSpace.x3),
            LinearProgressIndicator(value: fraction, minHeight: 4, color: HColors.win, backgroundColor: HColors.raised),
            const SizedBox(height: HSpace.x2),
            Text(detail, style: HType.caption),
          ],
          if (error != null) ...[const SizedBox(height: HSpace.x2), Text(error!, style: HType.callout)],
        ],
      ),
    );
  }
}
