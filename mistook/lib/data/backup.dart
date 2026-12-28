import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:coach_bridge/coach_bridge.dart' as cb;
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';

import 'review_store.dart';

/// Injected at startup (see main.dart).
final backupProvider = Provider<BackupService>((ref) => throw UnimplementedError('overridden in main'));

/// Closes everything the app has open, puts a restored backup in place, and
/// starts the app again without leaving it. Injected at startup.
final restartProvider = Provider<Future<void> Function()>((ref) => throw UnimplementedError('overridden in main'));

/// What to tell the player once the app has started, if anything.
final startNoticeProvider = Provider<String?>((ref) => null);

/// A backup that cannot be read or used, in words for the player.
class BackupException implements Exception {
  const BackupException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// What a backup holds, to describe it before it replaces anything.
@immutable
class BackupInfo {
  const BackupInfo({
    required this.madeAt,
    required this.games,
    required this.puzzles,
    required this.days,
    required this.reviews,
  });

  final DateTime madeAt;

  /// Games the coach learned from, puzzles tried, days with any training,
  /// and saved reviews.
  final int games, puzzles, days, reviews;
}

const _coachFile = 'coach.sqlite';
const _reviewsFile = 'reviews.sqlite';
const _settingsFile = 'settings.json';
const _manifestFile = 'manifest.json';
const _contents = [_coachFile, _reviewsFile, _settingsFile];

/// The version of the file's layout, not of the databases in it.
const _format = 1;

/// What a manifest calls the app: its name now, and the one it had before.
/// Backups made under the old name (`.hindsight`) restore like any other.
const _app = 'mistook';
const _formerApp = 'hindsight';
const _notOurs = BackupException('This is not a Mistook backup, or it is damaged.');
const _damaged = BackupException('This backup is damaged and cannot be restored.');

/// Settings that belong to this phone and stay with it.
bool staysOnPhone(String key) =>
    const ['memory.', 'backup.', 'download.', 'batch.', 'notices.asked'].any(key.startsWith);

Map<String, Object?> _settings(SharedPreferences prefs) => {
  for (final key in prefs.getKeys())
    if (!staysOnPhone(key)) key: prefs.get(key),
};

/// Makes a backup file when the player asks for one, and puts one back. The
/// app never makes one on its own.
///
/// A backup is a zip with a consistent copy of the coach's memory and of the
/// saved reviews, the settings, and a manifest with the size and SHA-256 of
/// each. The engine, the puzzles and the coach brain are left out: the app
/// has them or can get them again.
class BackupService {
  BackupService({
    required this.support,
    required this._prefs,
    required this._reviews,
    required this._factory,
    this.snapshotCoach = _snapshot,
    this.checkCoach = _check,
  });

  final Directory support;
  final SharedPreferences _prefs;
  final ReviewStore _reviews;
  final DatabaseFactory _factory;

  /// Copies the open coach's memory to a path; checks a copy and brings it up
  /// to this version.
  final Future<cb.SnapshotInfo> Function(String path) snapshotCoach, checkCoach;

  static Future<cb.SnapshotInfo> _snapshot(String path) => cb.snapshotCoach(to: path);
  static Future<cb.SnapshotInfo> _check(String path) => cb.checkSnapshot(path: path);

  static const _lastKey = 'backup.last';

  /// When the player last saved a backup from this phone.
  DateTime? get lastSaved {
    final ms = _prefs.getInt(_lastKey);
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
  }

  Future<void> markSaved(DateTime at) => _prefs.setInt(_lastKey, at.millisecondsSinceEpoch);

  Directory get _work => Directory(p.join(support.path, 'backup'));

  static String fileName(DateTime at) {
    String two(int n) => '$n'.padLeft(2, '0');
    return 'Mistook ${at.year}-${two(at.month)}-${two(at.day)}.mistook';
  }

  /// Writes a backup into the app's own folder, for the player to save where
  /// they like. Call [clean] once that is done.
  Future<File> create({DateTime? now}) async {
    final at = now ?? DateTime.now();
    await clean();
    final dir = await _work.create(recursive: true);
    final coach = await snapshotCoach(p.join(dir.path, _coachFile));
    final reviews = await _reviews.copyTo(p.join(dir.path, _reviewsFile));
    await File(p.join(dir.path, _settingsFile)).writeAsString(jsonEncode(_settings(_prefs)), flush: true);
    final about = {
      'app': _app,
      'format': _format,
      'made_ms': at.millisecondsSinceEpoch,
      'coach_schema': coach.schema,
      'reviews_schema': ReviewStore.version,
      'games': coach.games,
      'puzzles': coach.puzzles,
      'days': coach.days,
      'reviews': reviews,
    };
    final path = dir.path;
    final name = fileName(at);
    return File(await Isolate.run(() => _pack(path, name, about)));
  }

  /// Removes the working files of a backup.
  Future<void> clean() async {
    if (_work.existsSync()) await _work.delete(recursive: true);
  }

  /// Unpacks and checks the backup at [path], ready to be put in place by
  /// [accept]. Nothing the app uses has changed when this returns or throws.
  Future<BackupInfo> open(String path) async {
    final restore = PendingRestore(support, _prefs);
    await restore.discard();
    final dir = await restore._unpacked.create(recursive: true);
    try {
      final to = dir.path;
      final about = await Isolate.run(() => _unpack(path, to));
      if (about['reviews_schema'] case final int v when v > ReviewStore.version) {
        throw const BackupException(
          'This backup was made by a newer version of Mistook. Update the app, then restore it.',
        );
      }
      final cb.SnapshotInfo coach;
      try {
        coach = await checkCoach(p.join(to, _coachFile));
      } catch (e) {
        throw BackupException(_plain(e));
      }
      final reviews = await ReviewStore.check(_factory, p.join(to, _reviewsFile));
      if (reviews == null) throw _damaged;
      return BackupInfo(
        madeAt: DateTime.fromMillisecondsSinceEpoch(about['made_ms']! as int),
        games: coach.games,
        puzzles: coach.puzzles,
        days: coach.days,
        reviews: reviews,
      );
    } catch (_) {
      await restore.discard();
      rethrow;
    }
  }

  /// Keeps what [open] unpacked for the next start of the app.
  Future<void> accept() => PendingRestore(support, _prefs)._stage();

  Future<void> cancel() => PendingRestore(support, _prefs).discard();

  static String _plain(Object e) {
    final match = RegExp(r'^AnyhowException\((.*)\)$', dotAll: true).firstMatch('$e');
    return (match?.group(1) ?? '$e').split('\n').first;
  }
}

String _pack(String dir, String name, Map<String, Object?> about) {
  final manifest = {
    ...about,
    'files': {for (final f in _contents) f: _fingerprint(File(p.join(dir, f)))},
  };
  final out = p.join(dir, name);
  final zip = ZipFileEncoder()..create(out);
  zip.addArchiveFile(ArchiveFile.string(_manifestFile, jsonEncode(manifest)));
  for (final f in _contents) {
    zip.addFileSync(File(p.join(dir, f)), f);
  }
  zip.closeSync();
  for (final f in _contents) {
    File(p.join(dir, f)).deleteSync();
  }
  return out;
}

Map<String, Object> _fingerprint(File f) {
  final sink = _DigestSink();
  final hash = sha256.startChunkedConversion(sink);
  final file = f.openSync();
  try {
    for (var chunk = file.readSync(1 << 20); chunk.isNotEmpty; chunk = file.readSync(1 << 20)) {
      hash.add(chunk);
    }
  } finally {
    file.closeSync();
  }
  hash.close();
  return {'bytes': f.lengthSync(), 'sha256': '${sink.value}'};
}

class _DigestSink implements Sink<Digest> {
  late Digest value;
  @override
  void add(Digest data) => value = data;
  @override
  void close() {}
}

/// Takes the known files, and only those, out of the zip at [path] into
/// [dir], and checks each against the manifest. Returns the manifest.
Map<String, Object?> _unpack(String path, String dir) {
  final InputFileStream input;
  try {
    input = InputFileStream(path);
  } catch (_) {
    throw _notOurs;
  }
  try {
    final Archive zip;
    final Map<String, Object?> about;
    final Map<String, Object?> files;
    try {
      zip = ZipDecoder().decodeStream(input);
      final manifest = zip.findFile(_manifestFile);
      // The manifest is a few hundred bytes: anything large is not one.
      if (manifest == null || manifest.size > 1 << 16) throw _notOurs;
      final text = manifest.readBytes()!;
      // It vouches for the other files; the zip's checksum vouches for it.
      if (getCrc32(text) != manifest.crc32) throw _notOurs;
      about = (jsonDecode(utf8.decode(text)) as Map).cast<String, Object?>();
      if (!const [_app, _formerApp].contains(about['app']) || about['made_ms'] is! int) throw _notOurs;
      if ((about['format']! as int) > _format) {
        throw const BackupException(
          'This backup was made by a newer version of Mistook. Update the app, then restore it.',
        );
      }
      files = (about['files']! as Map).cast<String, Object?>();
    } on BackupException {
      rethrow;
    } catch (_) {
      throw _notOurs;
    }
    for (final name in _contents) {
      final target = File(p.join(dir, name));
      try {
        final entry = zip.findFile(name)!;
        final expected = (files[name]! as Map).cast<String, Object?>();
        if (entry.size != expected['bytes']) throw _damaged;
        final out = OutputFileStream(target.path);
        try {
          entry.writeContent(out);
        } finally {
          out.closeSync();
        }
        if (_fingerprint(target)['sha256'] != expected['sha256']) throw _damaged;
      } catch (_) {
        throw _damaged;
      }
    }
    try {
      (jsonDecode(File(p.join(dir, _settingsFile)).readAsStringSync()) as Map).cast<String, Object?>();
    } catch (_) {
      throw _damaged;
    }
    return about;
  } finally {
    input.closeSync();
  }
}

/// A checked backup on its way into place.
///
/// The swap happens at a start of the app, before anything is opened. The
/// data it replaces is set aside and deleted only once the restored data has
/// opened. Each step is a rename and can be repeated, so the app can be ended
/// at any point: the next start carries on, or goes back.
class PendingRestore {
  PendingRestore(this.support, this._prefs);

  final Directory support;
  final SharedPreferences _prefs;

  Directory get _root => Directory(p.join(support.path, 'restore'));

  /// Being checked, waiting for the next start, and what was replaced.
  Directory get _unpacked => Directory(p.join(_root.path, 'unpacked'));
  Directory get _ready => Directory(p.join(_root.path, 'ready'));
  Directory get _old => Directory(p.join(_root.path, 'old'));

  /// Present while the old data is being put back.
  File get _undoing => File(p.join(_root.path, 'undoing'));

  static const _sides = ['-wal', '-shm', '-journal'];

  /// The databases' places in the app's folder.
  late final Map<String, String> _live = {
    _coachFile: p.join(support.path, 'coach', _coachFile),
    _reviewsFile: p.join(support.path, _reviewsFile),
  };

  Future<void> discard() async {
    if (_unpacked.existsSync()) await _unpacked.delete(recursive: true);
  }

  Future<void> _stage() async {
    await confirm();
    await _unpacked.rename(_ready.path);
  }

  /// Puts a waiting backup in place. True if there was one: then open the
  /// app's data and call [confirm], or [undo] if it does not open.
  Future<bool> apply() async {
    if (_undoing.existsSync()) await undo();
    if (!_ready.existsSync()) {
      await confirm(); // Old data left when the app was ended while deleting it.
      return false;
    }
    await _old.create(recursive: true);
    for (final MapEntry(key: name, value: path) in _live.entries) {
      final fresh = File(p.join(_ready.path, name));
      if (!fresh.existsSync()) continue; // Already in place.
      // The side files first: with the database gone from its place, one left
      // behind would be read as part of the new database.
      for (final side in [..._sides, '']) {
        final f = File('$path$side');
        if (f.existsSync()) await f.rename(p.join(_old.path, '$name$side'));
      }
      await Directory(p.dirname(path)).create(recursive: true);
      await fresh.rename(path);
    }
    final fresh = File(p.join(_ready.path, _settingsFile));
    final before = File(p.join(_old.path, _settingsFile));
    if (!before.existsSync()) {
      final part = File('${before.path}.part');
      await part.writeAsString(jsonEncode(_settings(_prefs)), flush: true);
      await part.rename(before.path);
    }
    await _put(jsonDecode(await fresh.readAsString()) as Map<String, Object?>);
    return true;
  }

  /// The restored data opened: the old data can go.
  Future<void> confirm() async {
    // In this order: without a waiting backup, old data is only litter.
    for (final d in [_ready, _old]) {
      if (d.existsSync()) await d.delete(recursive: true);
    }
  }

  /// Puts everything back as it was before [apply]. The databases must be
  /// closed.
  Future<void> undo() async {
    await _undoing.create(recursive: true);
    for (final MapEntry(key: name, value: path) in _live.entries) {
      final before = File(p.join(_old.path, name));
      if (!before.existsSync()) continue; // Never moved, or already back.
      // The database goes last: once it is gone, side files in its place are
      // the old ones, already back from an undo that was cut short.
      if (File(path).existsSync()) {
        for (final side in [..._sides, '']) {
          final f = File('$path$side');
          if (f.existsSync()) await f.delete();
        }
      }
      for (final side in [..._sides, '']) {
        final f = File(p.join(_old.path, '$name$side'));
        if (f.existsSync()) await f.rename('$path$side');
      }
    }
    final settings = File(p.join(_old.path, _settingsFile));
    if (settings.existsSync()) await _put(jsonDecode(await settings.readAsString()) as Map<String, Object?>);
    await confirm();
    await _undoing.delete();
  }

  Future<void> _put(Map<String, Object?> settings) async {
    for (final key in _prefs.getKeys()) {
      if (!staysOnPhone(key) && !settings.containsKey(key)) await _prefs.remove(key);
    }
    for (final MapEntry(:key, :value) in settings.entries) {
      if (staysOnPhone(key)) continue;
      await switch (value) {
        final bool v => _prefs.setBool(key, v),
        final int v => _prefs.setInt(key, v),
        final double v => _prefs.setDouble(key, v),
        final String v => _prefs.setString(key, v),
        final List<Object?> v => _prefs.setStringList(key, v.whereType<String>().toList()),
        _ => Future.value(true),
      };
    }
  }
}
