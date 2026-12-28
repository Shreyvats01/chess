import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:coach_bridge/coach_bridge.dart' show SnapshotInfo;
import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mistook/data/backup.dart';
import 'package:mistook/data/review_store.dart';
import 'package:mistook/ui/settings/backup_screen.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _info = SnapshotInfo(schema: 7, games: 12, puzzles: 340, days: 9);

/// One phone: its folder, its settings, its databases. The coach's memory is
/// a plain file here; packages/coach_bridge tests the real one.
class _Phone {
  _Phone._(this.dir, this.prefs, this.reviews);

  final Directory dir;
  final SharedPreferences prefs;
  ReviewStore reviews;

  static Future<_Phone> create(
    Map<String, Object> settings, {
    required String coach,
    List<String> reviews = const [],
  }) async {
    final dir = Directory.systemTemp.createTempSync('backup');
    addTearDown(() => dir.deleteSync(recursive: true));
    SharedPreferences.setMockInitialValues(settings);
    final prefs = await SharedPreferences.getInstance();
    final phone = _Phone._(dir, prefs, await ReviewStore.open(databaseFactoryFfi, dir));
    addTearDown(() => phone.reviews.close());
    phone.coachFile
      ..createSync(recursive: true)
      ..writeAsStringSync(coach);
    for (final id in reviews) {
      await phone.addReview(id);
    }
    return phone;
  }

  File get coachFile => File(p.join(dir.path, 'coach', 'coach.sqlite'));
  File get reviewsFile => File(p.join(dir.path, 'reviews.sqlite'));
  PendingRestore get restore => PendingRestore(dir, prefs);

  Future<void> addReview(String id) async {
    final db = await databaseFactoryFfi.openDatabase(
      reviewsFile.path,
      options: OpenDatabaseOptions(singleInstance: false),
    );
    await db.insert('reviews', {
      'id': id, 'pgn': '1. e4 *', 'white': 'A', 'black': 'B', 'result': '*', //
      'engine_key': 'k', 'complete': 1, 'review_side': 'white', 'updated_at': 5, 'analysis': '{"x": "${'y' * 5000}"}',
    });
    await db.close();
  }

  BackupService service({Future<SnapshotInfo> Function(String)? check}) => BackupService(
    support: dir,
    prefs: prefs,
    reviews: reviews,
    factory: databaseFactoryFfi,
    snapshotCoach: (to) async {
      await coachFile.copy(to);
      return _info;
    },
    checkCoach: check ?? (_) async => _info,
  );

  Future<File> backup() => service().create(now: DateTime(2026, 12, 3, 9));

  /// Closes the databases, as a start of the app finds them, and applies.
  Future<bool> start() async {
    await reviews.close();
    final applied = await restore.apply();
    reviews = await ReviewStore.open(databaseFactoryFfi, dir);
    return applied;
  }

  Future<String> ids() async => ([for (final r in await reviews.recent()) r.id]..sort()).join(' ');

  Map<String, Object?> settings() => {for (final k in prefs.getKeys()) k: prefs.get(k)};

  /// Every file in the phone's folder but the review database's own.
  List<String> files() =>
      [for (final f in dir.listSync(recursive: true).whereType<File>()) p.relative(f.path, from: dir.path)]..sort();
}

const _oldSettings = <String, Object>{
  'settings.v1': '{"sound":false}',
  'fetch.user.lichess': 'someone',
  'assists.g1': 'x',
  'opened': 3,
  'scale': 1.0,
  'tips': true,
  'seen': ['a', 'b'],
  'memory.steps': 2,
};

void main() {
  setUpAll(sqfliteFfiInit);

  /// A backup file from a phone with two reviews, and that phone's settings.
  Future<File> made() async {
    final old = await _Phone.create(_oldSettings, coach: 'old coach', reviews: ['a', 'b']);
    return old.backup();
  }

  test('a backup restores the coach, the reviews and the settings', () async {
    final file = await made();
    expect(p.basename(file.path), 'Mistook 2026-12-03.mistook');
    final phone = await _Phone.create(
      {'opened': 1, 'only.here': 'x', 'memory.steps': 1},
      coach: 'new coach',
      reviews: ['c'],
    );
    final info = await phone.service().open(file.path);
    expect((info.games, info.puzzles, info.days, info.reviews), (12, 340, 9, 2));
    expect(info.madeAt, DateTime(2026, 12, 3, 9));
    // Nothing changes until the next start, and nothing then unless accepted.
    expect((phone.coachFile.readAsStringSync(), await phone.ids()), ('new coach', 'c'));
    expect(await phone.restore.apply(), isFalse);
    await phone.service().accept();
    expect((phone.coachFile.readAsStringSync(), await phone.ids()), ('new coach', 'c'));

    expect(await phone.start(), isTrue);
    expect(phone.coachFile.readAsStringSync(), 'old coach');
    expect(await phone.ids(), 'a b');
    expect((await phone.reviews.load('a'))!.analysisJson, hasLength(greaterThan(5000)));
    // This phone's memory limit stays its own.
    expect(phone.settings(), {..._oldSettings, 'memory.steps': 1});
    expect(phone.settings()['scale'], isA<double>());

    await phone.restore.confirm();
    expect(phone.files(), ['coach/coach.sqlite', 'reviews.sqlite']);
    expect(await phone.start(), isFalse);
  });

  test('a backup made under the old name, Hindsight, restores', () async {
    final zip = ZipDecoder().decodeBytes((await made()).readAsBytesSync());
    final out = Archive();
    for (final f in zip.files) {
      final bytes = f.readBytes()!;
      if (f.name != 'manifest.json') {
        out.addFile(ArchiveFile.bytes(f.name, bytes));
        continue;
      }
      final manifest = (jsonDecode(utf8.decode(bytes)) as Map).cast<String, Object?>();
      expect(manifest['app'], 'mistook');
      out.addFile(ArchiveFile.string(f.name, jsonEncode({...manifest, 'app': 'hindsight'})));
    }
    final phone = await _Phone.create({'opened': 1}, coach: 'new coach', reviews: ['c']);
    final old = File(p.join(phone.dir.path, 'Hindsight 2026-12-03.hindsight'))
      ..writeAsBytesSync(ZipEncoder().encodeBytes(out));
    expect((await phone.service().open(old.path)).games, 12);
    await phone.service().accept();
    expect(await phone.start(), isTrue);
    expect((phone.coachFile.readAsStringSync(), await phone.ids()), ('old coach', 'a b'));
  });

  test('a restore that does not open is undone', () async {
    final file = await made();
    final phone = await _Phone.create({'opened': 1, 'only.here': 'x'}, coach: 'new coach', reviews: ['c']);
    final before = phone.settings();
    await phone.service().open(file.path);
    await phone.service().accept();
    // What an app that was ended leaves beside its database.
    File('${phone.coachFile.path}-wal').writeAsStringSync('new wal');
    expect(await phone.start(), isTrue);
    expect(File('${phone.coachFile.path}-wal').existsSync(), isFalse);
    File('${phone.coachFile.path}-wal').writeAsStringSync('restored wal');
    await phone.reviews.close();
    await phone.restore.undo();
    expect(await phone.start(), isFalse);
    expect(phone.coachFile.readAsStringSync(), 'new coach');
    expect(File('${phone.coachFile.path}-wal').readAsStringSync(), 'new wal');
    expect(await phone.ids(), 'c');
    expect(phone.settings(), before);
    expect(phone.files(), ['coach/coach.sqlite', 'coach/coach.sqlite-wal', 'reviews.sqlite']);
  });

  /// The app can be ended between any two steps on the disk. Every state in
  /// between is reached here by ending it before the n-th rename or delete.
  test('ended at any step, the next start finishes the restore or the undo', () async {
    final file = await made();
    for (final undo in [false, true]) {
      var steps = 0;
      for (var n = 1; ; n++) {
        final phone = await _Phone.create({'opened': 1}, coach: 'new coach', reviews: ['c']);
        await phone.service().open(file.path);
        await phone.service().accept();
        File('${phone.coachFile.path}-wal').writeAsStringSync('new wal');
        await phone.reviews.close();
        if (undo) await phone.restore.apply();
        steps = 0;
        void step() {
          if (++steps == n) throw const _Ended();
        }

        try {
          await IOOverrides.runZoned(
            () => undo ? phone.restore.undo() : phone.restore.apply(),
            createFile: (path) => _EndingFile(Zone.root.run(() => File(path)), step),
            createDirectory: (path) => _EndingDirectory(Zone.root.run(() => Directory(path)), step),
          );
        } on _Ended {
          // The app is gone.
        }
        final total = steps;
        phone.reviews = await ReviewStore.open(databaseFactoryFfi, Directory.systemTemp.createTempSync('unused'));
        final applied = await phone.start();
        final coach = phone.coachFile.readAsStringSync();
        final wal = File('${phone.coachFile.path}-wal');
        final reason = '${undo ? 'undo' : 'apply'}, ended at step $n of $total';
        if (undo) {
          // Before the undo is on record the restore simply stands.
          if (!applied) {
            expect(coach, 'new coach', reason: reason);
            expect(wal.existsSync() ? wal.readAsStringSync() : null, 'new wal', reason: reason);
            expect(await phone.ids(), 'c', reason: reason);
            expect(phone.settings(), {'opened': 1}, reason: reason);
          } else {
            expect((coach, await phone.ids()), ('old coach', ['a', 'b']), reason: reason);
          }
        } else {
          expect(applied, isTrue, reason: reason);
          expect((coach, wal.existsSync()), ('old coach', false), reason: reason);
          expect(await phone.ids(), 'a b', reason: reason);
          expect(phone.settings()['opened'], 3, reason: reason);
          await phone.reviews.close();
          await phone.restore.undo();
          phone.reviews = await ReviewStore.open(databaseFactoryFfi, phone.dir);
          expect(
            (phone.coachFile.readAsStringSync(), wal.readAsStringSync()),
            ('new coach', 'new wal'),
            reason: reason,
          );
          expect(await phone.ids(), 'c', reason: reason);
          expect(phone.settings(), {'opened': 1}, reason: reason);
        }
        if (n > total) {
          expect(n, greaterThan(5));
          break;
        }
      }
    }
  });

  group('refuses', () {
    late File good;
    late _Phone phone;
    setUp(() async {
      good = await made();
      phone = await _Phone.create({'opened': 1}, coach: 'new coach', reviews: ['c']);
    });

    Future<void> refused(List<int> bytes, String says, {Future<SnapshotInfo> Function(String)? check}) async {
      final f = File(p.join(phone.dir.path, 'picked'))..writeAsBytesSync(bytes);
      await expectLater(
        phone.service(check: check).open(f.path),
        throwsA(isA<BackupException>().having((e) => e.message, 'message', contains(says))),
      );
      f.deleteSync();
      expect(phone.files(), ['coach/coach.sqlite', 'reviews.sqlite']);
      expect(await phone.start(), isFalse);
      expect((phone.coachFile.readAsStringSync(), await phone.ids()), ('new coach', 'c'));
    }

    /// [good] with its files, and then its manifest, changed.
    List<int> changed({
      Map<String, List<int>> files = const {},
      Map<String, Object?> about = const {},
      bool resign = false,
    }) {
      final zip = ZipDecoder().decodeBytes(good.readAsBytesSync());
      final data = {for (final f in zip.files) f.name: files[f.name] ?? f.readBytes()!};
      final manifest = (jsonDecode(utf8.decode(data['manifest.json']!)) as Map).cast<String, Object?>()..addAll(about);
      if (resign) {
        manifest['files'] = {
          for (final MapEntry(:key, :value) in data.entries)
            if (key != 'manifest.json') key: {'bytes': value.length, 'sha256': '${sha256.convert(value)}'},
        };
      }
      data['manifest.json'] = utf8.encode(jsonEncode(manifest));
      final out = Archive();
      data.forEach((name, bytes) => out.addFile(ArchiveFile.bytes(name, bytes)));
      return ZipEncoder().encodeBytes(out);
    }

    test('a file that is something else', () async {
      await refused(utf8.encode('1. e4 e5 *'), 'not a Mistook backup');
      await refused([], 'not a Mistook backup');
      final zip = Archive()..addFile(ArchiveFile.string('notes.txt', 'hello'));
      await refused(ZipEncoder().encodeBytes(zip), 'not a Mistook backup');
      await refused(changed(about: {'app': 'other'}), 'not a Mistook backup');
    });

    test('a backup that was cut off or altered', () async {
      final bytes = good.readAsBytesSync();
      await refused(bytes.sublist(0, bytes.length - 40), 'damaged');
      await refused(bytes.sublist(0, bytes.length ~/ 2), 'damaged');
      // One byte altered, all over the file. A few bytes of a zip mean
      // nothing (a file's date): then what comes out is exactly what went in.
      final whole = (await phone.service().open(good.path)).madeAt;
      Map<String, String> unpacked() => {
        for (final f in Directory(p.join(phone.dir.path, 'restore', 'unpacked')).listSync().cast<File>())
          p.basename(f.path): '${sha256.convert(f.readAsBytesSync())}',
      };
      final contents = unpacked();
      var refusals = 0;
      const tries = 80;
      final f = File(p.join(phone.dir.path, 'picked'));
      for (var n = 0; n < tries; n++) {
        final i = bytes.length * n ~/ tries;
        f.writeAsBytesSync([...bytes]..[i] ^= 0xFF);
        try {
          final info = await phone.service().open(f.path);
          expect((info.madeAt, info.reviews), (whole, 2), reason: 'byte $i');
          expect(unpacked(), contents, reason: 'byte $i');
        } on BackupException {
          refusals++;
        }
      }
      expect(refusals, greaterThan(tries * 0.7));
      await phone.service().cancel();
      await refused(changed(files: {'coach.sqlite': utf8.encode('bad coach')}), 'damaged');
      await refused(changed(files: {'settings.json': utf8.encode('[1]')}, resign: true), 'damaged');
      await refused(changed(files: {'reviews.sqlite': utf8.encode('no database')}, resign: true), 'damaged');
    });

    test('a backup from a newer version', () async {
      await refused(changed(about: {'format': 2}), 'newer version');
      await refused(changed(about: {'reviews_schema': ReviewStore.version + 1}), 'newer version');
      await refused(
        good.readAsBytesSync(),
        'made by a newer version of Mistook. Update',
        check: (_) async =>
            throw const _Anyhow('This backup was made by a newer version of Mistook. Update the app, then restore it.'),
      );
    });
  });

  testWidgets('Settings › Backup saves, and asks before it restores', (tester) async {
    late _Phone phone;
    late File file;
    await tester.runAsync(() async {
      file = await made();
      phone = await _Phone.create({'opened': 1}, coach: 'new coach');
    });
    File? saved;
    var keep = false, restarts = 0;
    // The files are written for real, which takes as long as the machine
    // needs: until the screen is done, or asks something.
    Future<void> settle() async {
      bool working() =>
          find.byType(CircularProgressIndicator).evaluate().isNotEmpty && find.byType(AlertDialog).evaluate().isEmpty;
      for (var i = 0; i < 16 || (working() && i < 800); i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
        await tester.pump(const Duration(milliseconds: 25));
      }
      await tester.pump(const Duration(milliseconds: 300));
    }

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          backupProvider.overrideWithValue(phone.service()),
          restartProvider.overrideWithValue(() async => restarts++),
        ],
        child: MaterialApp(
          home: BackupScreen(
            saveFile: (f) async {
              saved = f;
              return keep;
            },
            pickFile: () async => file,
          ),
        ),
      ),
    );
    expect(find.textContaining('No backup saved'), findsOneWidget);
    // Choosing no place is not a backup.
    await tester.tap(find.text('Save a backup'));
    await settle();
    expect(saved, isNotNull);
    expect(find.textContaining('No backup saved'), findsOneWidget);
    keep = true;
    await tester.tap(find.text('Save a backup'));
    await settle();
    expect(find.text('Backup saved.'), findsOneWidget);
    expect(find.textContaining('Last saved'), findsOneWidget);
    expect(phone.files(), ['coach/coach.sqlite', 'reviews.sqlite']);

    await tester.tap(find.text('Restore from a file'));
    await settle();
    expect(find.textContaining('Made 3 Dec 2026: 12 games'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await settle();
    expect((restarts, phone.files().length), (0, 2));
    await tester.tap(find.text('Restore from a file'));
    await settle();
    await tester.tap(find.text('Restore'));
    await settle();
    expect(restarts, 1);
    expect(await tester.runAsync(phone.start), isTrue);
    expect(phone.coachFile.readAsStringSync(), 'old coach');
  });
}

class _Anyhow implements Exception {
  const _Anyhow(this.text);
  final String text;
  @override
  String toString() => 'AnyhowException($text)';
}

class _Ended implements Exception {
  const _Ended();
}

/// The app may be ended before a rename or a delete.
class _EndingFile implements File {
  _EndingFile(this._file, this._step);
  final File _file;
  final void Function() _step;

  @override
  String get path => _file.path;
  @override
  bool existsSync() => _file.existsSync();
  @override
  Future<File> rename(String to) async {
    _step();
    return _file.rename(to);
  }

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) async {
    _step();
    return _file.delete(recursive: recursive);
  }

  @override
  Future<File> create({bool recursive = false, bool exclusive = false}) =>
      _file.create(recursive: recursive, exclusive: exclusive);
  @override
  Future<String> readAsString({Encoding encoding = utf8}) => _file.readAsString(encoding: encoding);
  @override
  Future<File> writeAsString(
    String s, {
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
    bool flush = false,
  }) => _file.writeAsString(s, mode: mode, encoding: encoding, flush: flush);
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _EndingDirectory implements Directory {
  _EndingDirectory(this._dir, this._step);
  final Directory _dir;
  final void Function() _step;

  @override
  String get path => _dir.path;
  @override
  bool existsSync() => _dir.existsSync();
  @override
  Future<Directory> create({bool recursive = false}) => _dir.create(recursive: recursive);
  @override
  Future<FileSystemEntity> delete({bool recursive = false}) async {
    _step();
    return _dir.delete(recursive: recursive);
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}
