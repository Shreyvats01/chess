import 'dart:async';
import 'dart:io';

import 'package:hindsight/coach/coach_service.dart';
import 'package:hindsight/ml/mind_service.dart';
import 'package:hindsight/notifications/notices.dart';
import 'package:http/http.dart' show Client;

/// A notification panel that writes down what it is told.
class FakePanel implements NoticePanel {
  final log = <String>[];
  final press = StreamController<String>.broadcast(), tap = StreamController<NoticeTarget>.broadcast();
  bool refuses = false, lets = true;
  int asked = 0, opened = 0;

  @override
  bool canWork = true;
  @override
  Future<bool> allowed() async => lets && asked > 0;
  @override
  Future<bool> ask() async {
    asked++;
    return lets;
  }

  @override
  Future<void> openSettings() async => opened++;
  @override
  Future<void> startWork(Notice n) async {
    if (refuses) throw StateError('not from the background');
    log.add('start ${n.title}');
  }

  @override
  Future<void> updateWork(Notice n) async => log.add('update ${n.title}');
  @override
  Future<void> endWork() async => log.add('end');
  @override
  Future<void> post(ResultKind kind, Notice n, {bool silent = false}) async =>
      log.add('post ${kind.name} ${n.title}${silent ? ' (silent)' : ''}');
  @override
  Future<void> clear(ResultKind kind) async => log.add('clear ${kind.name}');
  @override
  Stream<NoticeTarget> get taps => tap.stream;
  @override
  Stream<String> get presses => press.stream;
}

/// Models to download, one of them at a time.
class FakeMindFiles extends MindService {
  FakeMindFiles(super.dir, {this.has});

  static final light = MindTier(
    id: 'light',
    name: 'Light',
    file: 'light.onnx',
    bytes: BigInt.from(10755531),
    params: 1,
    sha256: 'a',
  );
  static final full = MindTier(
    id: 'full',
    name: 'Full',
    file: 'full.onnx',
    bytes: BigInt.from(45790054),
    params: 2,
    sha256: 'b',
  );

  MindTier? has;
  StreamController<(int, int)>? _now;
  MindTier? _tier;

  void finish() {
    has = _tier;
    unawaited(_now!.close());
  }

  void fail(Object e) {
    _now!.addError(e);
    unawaited(_now!.close());
  }

  @override
  Future<List<MindTier>> tiers() async => [light, full];
  @override
  Future<MindTier?> installed() async => has;
  @override
  Stream<(int, int)> download(MindTier tier, {Client? client}) {
    _tier = tier;
    return (_now = StreamController<(int, int)>()).stream;
  }
}

/// A coach that only fetches and builds the puzzle library.
class FakeLibrary implements CoachService {
  FakeLibrary(this.dir);
  final Directory dir;
  int downloads = 0;
  final built = <LibrarySize>[];
  final kept = <String, String>{};
  final build = StreamController<ImportUpdate>();
  StreamController<(int, int)>? _now;

  void finish() {
    puzzleDownload.writeAsStringSync('all of it');
    unawaited(_now!.close());
  }

  @override
  File get puzzleDownload => File('${dir.path}/puzzles.zst');
  @override
  Stream<(int, int)> download({Client? client, Uri? from}) {
    downloads++;
    return (_now = StreamController<(int, int)>()).stream;
  }

  @override
  Stream<ImportUpdate> importLibrary(LibrarySize size, {String? input}) {
    built.add(size);
    return build.stream;
  }

  @override
  void cancelImport() {}
  @override
  Future<List<PackInfo>> packs() async => const [];
  @override
  Future<String?> profile(String key) async => kept[key];
  @override
  Future<void> setProfile(String key, String value) async => kept[key] = value;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
