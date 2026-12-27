import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../data/backup.dart';
import '../../design/design.dart';

enum _Busy { saving, checking, restoring }

/// Asks the player where to put [file], and puts it there. False if they
/// chose not to.
Future<bool> _saveWithPicker(File file) async {
  final name = p.basename(file.path);
  final saved = FilePicker.supportsSaveFileFromStream
      ? await FilePicker.saveFileFromStream(
          fileName: name,
          data: file.openRead().map((c) => c is Uint8List ? c : Uint8List.fromList(c)),
        )
      : await FilePicker.saveFile(fileName: name, bytes: await file.readAsBytes());
  return saved != null;
}

/// The file the player picked, or null if they picked none. Phones may hand
/// over a document rather than a file: then it is copied out first.
Future<File?> _openWithPicker() async {
  final picked = await FilePicker.pickFile(type: FileType.any);
  if (picked == null) return null;
  if (picked.path case final path?) return File(path);
  final copy = File(p.join((await getTemporaryDirectory()).path, 'picked.hindsight'));
  final sink = copy.openWrite();
  try {
    await sink.addStream(picked.readAsByteStream());
  } finally {
    await sink.close();
  }
  return copy;
}

/// Settings › Backup: save everything to one file, and restore from one.
class BackupScreen extends ConsumerStatefulWidget {
  const BackupScreen({super.key, this.saveFile = _saveWithPicker, this.pickFile = _openWithPicker});

  final Future<bool> Function(File file) saveFile;
  final Future<File?> Function() pickFile;

  @override
  ConsumerState<BackupScreen> createState() => _BackupScreenState();
}

class _BackupScreenState extends ConsumerState<BackupScreen> {
  _Busy? _busy;
  String? _error;

  BackupService get _backup => ref.read(backupProvider);

  Future<void> _run(_Busy what, Future<void> Function() work) async {
    setState(() {
      _busy = what;
      _error = null;
    });
    try {
      await work();
    } catch (e) {
      if (mounted) setState(() => _error = _say(e));
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  static String _say(Object e) => switch (e) {
    BackupException(:final message) => message,
    FileSystemException(osError: OSError(errorCode: 28)) => 'There is not enough space on this phone.',
    _ => 'That did not work: $e',
  };

  Future<void> _save() => _run(_Busy.saving, () async {
    final now = DateTime.now();
    try {
      final file = await _backup.create(now: now);
      if (!await widget.saveFile(file)) return;
      await _backup.markSaved(now);
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Backup saved.')));
    } finally {
      await _backup.clean();
    }
  });

  Future<void> _restore() async {
    await _run(_Busy.checking, () async {
      final file = await widget.pickFile();
      if (file == null) return;
      final info = await _backup.open(file.path);
      if (!mounted || !await _confirm(info)) return _backup.cancel();
      if (mounted) setState(() => _busy = _Busy.restoring);
      await _backup.accept();
      await ref.read(restartProvider)();
    });
  }

  Future<bool> _confirm(BackupInfo info) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Restore this backup?'),
          content: Text(
            'Made ${_date(info.madeAt)}: ${_count(info.games, 'game')} the coach learned from, '
            '${_count(info.puzzles, 'puzzle')}, ${_count(info.days, 'day')} of training and '
            '${_count(info.reviews, 'saved review')}.\n\n'
            'It replaces the training, reviews and settings on this phone now.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text('Restore', style: TextStyle(color: HColors.danger)),
            ),
          ],
        ),
      ) ??
      false;

  static const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  static String _date(DateTime d) => '${d.day} ${_months[d.month - 1]} ${d.year}';
  static String _count(int n, String what) => '$n $what${n == 1 ? '' : 's'}';

  @override
  Widget build(BuildContext context) {
    final margin = HSpace.margin(context);
    final last = ref.watch(backupProvider).lastSaved;
    return PopScope(
      canPop: _busy == null,
      child: Scaffold(
        appBar: AppBar(
          leading: HIconButton(HIcons.back, tooltip: 'Back', onPressed: () => Navigator.maybePop(context)),
          title: Text('Backup', style: HType.headline),
        ),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListView(
              padding: EdgeInsets.fromLTRB(margin, HSpace.x2, margin, HSpace.x12),
              children: [
                Text(
                  'Your training, habits, saved reviews and settings, in one file. Keep it somewhere safe: '
                  'Hindsight has no account, and makes no copy on its own.',
                  style: HType.body.copyWith(color: HColors.textSecondary),
                ),
                const SizedBox(height: HSpace.x6),
                HButton('Save a backup', loading: _busy == _Busy.saving, onPressed: _busy == null ? _save : null),
                const SizedBox(height: HSpace.x3),
                HButton(
                  'Restore from a file',
                  kind: HButtonKind.ghost,
                  loading: _busy == _Busy.checking || _busy == _Busy.restoring,
                  onPressed: _busy == null ? _restore : null,
                ),
                if (_error case final error?) ...[
                  const SizedBox(height: HSpace.x4),
                  Semantics(
                    liveRegion: true,
                    child: Text(error, style: HType.body.copyWith(color: HColors.danger)),
                  ),
                ],
                const SizedBox(height: HSpace.x6),
                Text(
                  '${last == null ? 'No backup saved from this phone yet.' : 'Last saved ${_date(last)}.'} '
                  'The engine, puzzles and coach brain are not in the file: the app has them, or can get them again.',
                  style: HType.caption.copyWith(color: HColors.textTertiary),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
