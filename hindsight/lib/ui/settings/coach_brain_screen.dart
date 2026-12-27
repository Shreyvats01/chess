import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../coach/coach_service.dart' show coachErrorText;
import '../../design/design.dart';
import '../../memory/device_memory.dart';
import '../../ml/mind_service.dart';
import 'memory_screen.dart' show memoryStepNotice;

enum _Stage { idle, checking, downloading, measuring, done, failed }

/// Settings › Coach brain: the Maia-3 model the coach uses to measure the
/// rating you play like and to play like a person.
class CoachBrainScreen extends ConsumerStatefulWidget {
  const CoachBrainScreen({super.key});

  @override
  ConsumerState<CoachBrainScreen> createState() => _CoachBrainScreenState();
}

class _CoachBrainScreenState extends ConsumerState<CoachBrainScreen> {
  _Stage _stage = _Stage.idle;
  double? _fraction;
  String _detail = '';
  String? _error;
  MindBench? _bench;
  String? _choice;
  StreamSubscription<Object?>? _sub;

  MindService get _mind => ref.read(mindProvider);

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  void _fail(Object e) {
    if (!mounted) return;
    setState(() {
      _stage = _Stage.failed;
      _error = coachErrorText(e);
    });
  }

  void _installed(String message) {
    if (!mounted) return;
    ref.invalidate(mindInstalledProvider);
    setState(() {
      _stage = _Stage.done;
      _detail = message;
      _bench = null;
    });
  }

  Future<void> _pickFile() async {
    final file = await FilePicker.pickFile(type: FileType.any);
    final path = file?.path;
    if (path == null || !mounted) return;
    setState(() {
      _stage = _Stage.checking;
      _fraction = null;
      _detail = 'Checking the file…';
      _error = null;
    });
    try {
      final tier = await _mind.install(path);
      _installed('${tier.name} is ready.');
    } catch (e) {
      _fail(e);
    }
  }

  void _download(MindTier tier) {
    setState(() {
      _stage = _Stage.downloading;
      _fraction = null;
      _detail = 'Connecting…';
      _error = null;
    });
    _sub = _mind
        .download(tier)
        .listen(
          (r) {
            final (got, total) = r;
            setState(() {
              _fraction = total > 0 ? got / total : null;
              _detail = total > 0 ? '${_mb(got)} of ${_mb(total)}' : _mb(got);
            });
          },
          onError: _fail,
          onDone: () {
            if (_stage == _Stage.downloading) _installed('${tier.name} is ready.');
          },
        );
  }

  /// Back to the one that came with the app; without it, downloads it.
  Future<void> _unpack(MindTier tier) async {
    setState(() {
      _stage = _Stage.checking;
      _fraction = null;
      _detail = 'Checking the file…';
      _error = null;
    });
    final got = await _mind.unpack(tier);
    if (!mounted) return;
    got == null ? _download(tier) : _installed('${tier.name} is ready.');
  }

  Future<void> _measure() async {
    setState(() {
      _stage = _Stage.measuring;
      _fraction = null;
      _detail = 'Loading the model and timing a few positions…';
      _error = null;
    });
    try {
      final bench = await _mind.bench();
      if (!mounted) return;
      setState(() {
        _bench = bench;
        _stage = _Stage.idle;
      });
    } catch (e) {
      _fail(e);
    }
  }

  Future<void> _remove() async {
    await _mind.remove();
    ref.invalidate(mindInstalledProvider);
    if (mounted) setState(() => _stage = _Stage.idle);
  }

  @override
  Widget build(BuildContext context) {
    final margin = HSpace.margin(context);
    final installed = ref.watch(mindInstalledProvider).value;
    final tiers = ref.watch(_tiersProvider).value ?? const <MindTier>[];
    final device = ref.watch(deviceMemoryProvider);
    final recommended = device.prefersLight ? 'maia3-5m' : 'maia3-23m';
    final slow = installed?.id == 'maia3-23m' && (_bench?.singleMs ?? 0) > MindService.slowFullMs;
    final choice = _choice ?? (slow ? 'maia3-5m' : recommended);
    final busy = _stage == _Stage.checking || _stage == _Stage.downloading || _stage == _Stage.measuring;
    final chosen = tiers.where((t) => t.id == choice).firstOrNull;
    return Scaffold(
      appBar: AppBar(
        leading: HIconButton(HIcons.back, tooltip: 'Back', onPressed: () => Navigator.maybePop(context)),
        title: Text('Coach brain', style: HType.headline),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: ListView(
            padding: EdgeInsets.fromLTRB(margin, HSpace.x2, margin, HSpace.x12),
            children: [
              Text(
                'The coach brain is Maia-3, a network trained on millions of human games to predict the move '
                'a player of any rating makes. With it the coach measures the rating you play like in each '
                'phase of the game. It runs on this phone, and what it learns about you stays here.',
                style: HType.body.copyWith(color: HColors.textSecondary),
              ),
              const SizedBox(height: HSpace.x6),
              HGroup(
                label: 'On this phone',
                children: [
                  if (installed == null)
                    const HRow(title: 'No coach brain yet', subtitle: 'Add one below', chevron: false)
                  else
                    HRow(
                      title: '${installed.name} model',
                      subtitle: '${_params(installed.params)} parameters · ${_mb(installed.bytes.toInt())} · checked',
                      value: _bench == null ? '' : '${_bench!.singleMs.round()} ms a move',
                      chevron: false,
                    ),
                ],
              ),
              if (_bench != null) ...[
                const SizedBox(height: HSpace.x2),
                Text(
                  slow
                      ? 'This phone takes ${_bench!.singleMs.round()} ms a move with the Full model. The Light one will feel quicker.'
                      : 'One move in ${_bench!.singleMs.round()} ms; ${_bench!.batchMs.round()} ms a move when measuring your games.',
                  style: HType.callout,
                ),
              ],
              const SizedBox(height: HSpace.x8),
              RadioGroup<String>(
                groupValue: choice,
                onChanged: (v) {
                  if (!busy && v != null) setState(() => _choice = v);
                },
                child: HGroup(
                  label: installed == null ? 'Which one' : 'Switch model',
                  footer: device.steps > 0
                      ? '$memoryStepNotice Light is recommended.'
                      : device.totalMb == null
                      ? null
                      : 'This phone has ${(device.totalMb! / 1024).toStringAsFixed(1)} GB of memory: '
                            '${recommended == 'maia3-23m' ? 'Full' : 'Light'} is recommended.',
                  children: [
                    for (final t in tiers)
                      // Transparent Material: the group's surface is the tile's background.
                      Material(
                        type: MaterialType.transparency,
                        child: RadioListTile<String>(
                          value: t.id,
                          enabled: !busy,
                          title: Text(t.id == recommended ? '${t.name} · recommended' : t.name, style: HType.body),
                          subtitle: Text(
                            t.id == 'maia3-23m'
                                ? 'Most like people. ${_mb(t.bytes.toInt())}; about ${MindService.cost(t.id).loaded} MB of memory while in use.'
                                : 'For phones under 4 GB of memory, or slow ones. ${_mb(t.bytes.toInt())}; about ${MindService.cost(t.id).loaded} MB in use.',
                            style: HType.caption,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: HSpace.x4),
              if (_stage != _Stage.idle) ...[
                _Status(stage: _stage, fraction: _fraction, detail: _detail, error: _error),
                const SizedBox(height: HSpace.x4),
              ],
              if (busy)
                HButton(
                  'Cancel',
                  kind: HButtonKind.ghost,
                  expand: true,
                  onPressed: _stage == _Stage.downloading
                      ? () => setState(() {
                          _sub?.cancel();
                          _sub = null;
                          _stage = _Stage.idle;
                        })
                      : null,
                )
              else ...[
                if (chosen != null &&
                    chosen.id == 'maia3-5m' &&
                    chosen.id != installed?.id &&
                    _mind.bundled != null) ...[
                  HButton('Use ${chosen.name}', expand: true, onPressed: () => _unpack(chosen)),
                  const SizedBox(height: HSpace.x2),
                ] else if (MindService.downloadBase.isNotEmpty && chosen != null && chosen.id != installed?.id) ...[
                  HButton(
                    'Download ${chosen.name}',
                    icon: HIcons.database,
                    expand: true,
                    onPressed: () => _download(chosen),
                  ),
                  const SizedBox(height: HSpace.x1),
                  Text(
                    '${_mb(chosen.bytes.toInt())} from ${MindService.downloadHost}, checked against the published file.',
                    style: HType.caption.copyWith(color: HColors.textSecondary),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: HSpace.x2),
                ],
                HButton(
                  'Use a model file I have',
                  kind: MindService.downloadBase.isEmpty ? HButtonKind.primary : HButtonKind.text,
                  expand: true,
                  onPressed: _pickFile,
                ),
                if (installed != null) ...[
                  const SizedBox(height: HSpace.x2),
                  HButton('Measure its speed', kind: HButtonKind.text, expand: true, onPressed: _measure),
                  const SizedBox(height: HSpace.x2),
                  HButton('Remove the coach brain', kind: HButtonKind.text, expand: true, onPressed: _remove),
                ],
              ],
              const SizedBox(height: HSpace.x8),
              Text(
                'Maia-3 comes from the Computational Social Science Lab at the University of Toronto '
                '(Monroe et al., 2026). The Light model comes with the app and is used with permission. The Full '
                'one you download, or add as a file yourself (maia3-23m.fp16.onnx). Hindsight checks that it is '
                'exactly the published file before using it.',
                style: HType.caption.copyWith(color: HColors.textSecondary),
              ),
            ],
          ),
        ),
      ),
    );
  }

  static String _mb(int bytes) => '${(bytes / 1e6).toStringAsFixed(1)} MB';
  static String _params(int n) => '${(n / 1e6).toStringAsFixed(1)}M';
}

final _tiersProvider = FutureProvider<List<MindTier>>((ref) async {
  try {
    return await ref.watch(mindProvider).tiers();
  } catch (_) {
    return const [];
  }
});

class _Status extends StatelessWidget {
  const _Status({required this.stage, required this.fraction, required this.detail, required this.error});
  final _Stage stage;
  final double? fraction;
  final String detail;
  final String? error;

  @override
  Widget build(BuildContext context) {
    final (title, color) = switch (stage) {
      _Stage.checking => ('Checking the file', HColors.text),
      _Stage.downloading => ('Downloading', HColors.text),
      _Stage.measuring => ('Measuring', HColors.text),
      _Stage.done => (detail, HColors.win),
      _Stage.failed => ('That did not work', HColors.danger),
      _Stage.idle => ('', HColors.text),
    };
    final working = stage == _Stage.checking || stage == _Stage.downloading || stage == _Stage.measuring;
    return HSurface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: HType.headline.copyWith(color: color)),
          if (working) ...[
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
