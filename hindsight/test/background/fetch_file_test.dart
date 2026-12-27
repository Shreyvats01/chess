// Downloads survive a lost connection and a closed app: they go on from
// where they stopped, and never glue two versions of a file together.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/downloads/fetch_file.dart';

final _bytes = Uint8List.fromList([for (var i = 0; i < 200000; i++) i * 7 % 251]);

/// A server that knows ranges, and may hang up after some bytes.
class _Server {
  late HttpServer _http;
  Uint8List file = _bytes;
  String etag = '"one"';
  final ranges = <String?>[];

  /// How many bytes each of the next answers gives before it hangs up.
  final cuts = <int>[];
  int? status;

  Uri get uri => Uri.parse('http://127.0.0.1:${_http.port}/file');

  Future<void> start() async {
    _http = await HttpServer.bind('127.0.0.1', 0);
    _http.listen((r) async {
      final range = r.headers.value('range');
      ranges.add(range);
      final a = r.response;
      if (status != null) {
        a.statusCode = status!;
        return a.close();
      }
      final whole = range == null || r.headers.value('if-range') != etag;
      final from = whole ? 0 : int.parse(range.substring(6, range.length - 1));
      final rest = Uint8List.sublistView(file, from);
      a.statusCode = whole ? 200 : 206;
      a.headers.set('etag', etag);
      if (!whole) a.headers.set('content-range', 'bytes $from-${file.length - 1}/${file.length}');
      a.contentLength = rest.length;
      final cut = cuts.isEmpty ? null : cuts.removeAt(0);
      if (cut == null) {
        a.add(rest);
        return a.close();
      }
      final socket = await a.detachSocket();
      socket.add(Uint8List.sublistView(rest, 0, cut));
      await socket.flush();
      await socket.close();
      socket.destroy();
    });
  }

  Future<void> stop() => _http.close(force: true);
}

void main() {
  late Directory dir;
  late _Server server;
  late File to;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('fetch');
    to = File('${dir.path}/sub/file.bin');
    server = _Server();
    await server.start();
  });
  tearDown(() async {
    await server.stop();
    await dir.delete(recursive: true);
  });

  Stream<(int, int)> fetch({int tries = 3}) => fetchFile(server.uri, to, tries: tries, wait: (_) => Duration.zero);

  test('a lost connection goes on from where it stopped', () async {
    server.cuts.addAll([50000, 40000]);
    final seen = await fetch().toList();
    expect(await to.readAsBytes(), _bytes);
    expect(seen.last, (_bytes.length, _bytes.length));
    expect(server.ranges, [null, 'bytes=50000-', 'bytes=90000-']);
    expect(partOf(to).existsSync(), isFalse);
  });

  test('what was received waits for the next time', () async {
    server.cuts.addAll([50000, 0, 0, 0]);
    await expectLater(fetch().drain<void>(), throwsA(predicate(isConnectionError)));
    expect(to.existsSync(), isFalse);
    expect(await partOf(to).length(), 50000);
    server.cuts.clear();
    expect((await fetch().first).$1, 50000);
    await fetch().drain<void>();
    expect(await to.readAsBytes(), _bytes);
  });

  test('a file that changed meanwhile is fetched anew', () async {
    server.cuts.add(50000);
    await expectLater(fetch(tries: 1).drain<void>(), throwsException);
    server
      ..etag = '"two"'
      ..file = Uint8List.fromList(_bytes.reversed.toList());
    await fetch().drain<void>();
    expect(await to.readAsBytes(), server.file);
  });

  test('a refusal is not tried again', () async {
    server.status = 404;
    await expectLater(fetch().drain<void>(), throwsA(isA<DownloadRefused>()));
    expect(server.ranges, hasLength(1));
    expect(downloadErrorText(const DownloadRefused(404)), contains('Try again later'));
    expect(isConnectionError(const DownloadRefused(404)), isFalse);
  });
}
