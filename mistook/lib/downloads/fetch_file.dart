import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:http/http.dart' as http;

/// The server refused, in a way that trying again does not change.
class DownloadRefused implements Exception {
  const DownloadRefused(this.status);
  final int status;
  @override
  String toString() => 'The server answered $status.';
}

/// Where a download that is not complete is kept, next to [to].
File partOf(File to) => File('${to.path}.part');

/// What the server called the file when the part was begun, so that two
/// versions of a file are never glued together.
File _tagOf(File to) => File('${to.path}.part.tag');

/// Removes what is left of an unfinished download.
Future<void> dropPart(File to) async {
  for (final f in [partOf(to), _tagOf(to)]) {
    if (f.existsSync()) await f.delete();
  }
}

/// Downloads [from] to [to], reporting (received, total) bytes; total is 0
/// when the server does not say. A lost connection is tried again, going on
/// from where it stopped, [tries] times in a row without a byte. What was
/// received stays for the next call when it fails or is cancelled.
Stream<(int, int)> fetchFile(
  Uri from,
  File to, {
  http.Client? client,
  int tries = 6,
  Duration stall = const Duration(seconds: 30),
  Duration Function(int failures)? wait,
}) {
  final controller = StreamController<(int, int)>();
  var cancelled = false;
  http.Client? current;
  controller.onCancel = () {
    cancelled = true;
    // Ends a request that waits for data.
    if (client == null) current?.close();
  };

  Future<void> run() async {
    final part = partOf(to), tag = _tagOf(to);
    await to.parent.create(recursive: true);
    var failures = 0;
    while (!cancelled) {
      final c = current = client ?? http.Client();
      RandomAccessFile? out;
      var progress = false;
      try {
        var have = part.existsSync() && tag.existsSync() ? await part.length() : 0;
        final request = http.Request('GET', from);
        if (have > 0) {
          request.headers['range'] = 'bytes=$have-';
          request.headers['if-range'] = await tag.readAsString();
        }
        final response = await c.send(request).timeout(stall);
        switch (response.statusCode) {
          case 206 when (response.headers['content-range'] ?? '').startsWith('bytes $have-'):
            break;
          case 200:
            have = 0;
          case 206 || 416:
            // Not the piece asked for: from the beginning.
            await dropPart(to);
            throw const HttpException('The rest of the file did not fit');
          case final s when s >= 500 || s == 429 || s == 408:
            throw HttpException('The server answered $s.');
          case final s:
            throw DownloadRefused(s);
        }
        if (have == 0) {
          await dropPart(to);
          final name = response.headers['etag'];
          // A weak name does not promise the same bytes.
          if (name != null && !name.startsWith('W/')) await tag.writeAsString(name, flush: true);
        }
        final length = response.contentLength;
        final total = length == null ? 0 : have + length;
        out = await part.open(mode: have > 0 ? FileMode.append : FileMode.write);
        var said = DateTime(0);
        controller.add((have, total));
        await for (final chunk in response.stream.timeout(stall)) {
          if (cancelled) break;
          await out.writeFrom(chunk);
          have += chunk.length;
          progress = true;
          final now = DateTime.now();
          if (now.difference(said).inMilliseconds < 100) continue;
          said = now;
          controller.add((have, total));
        }
        await out.close();
        out = null;
        if (cancelled) return;
        if (total > 0 && have < total) throw const HttpException('The connection was lost');
        await part.rename(to.path);
        if (tag.existsSync()) await tag.delete();
        controller.add((have, total));
        return;
      } on Exception catch (e) {
        await out?.close();
        if (cancelled) return;
        // A full disk or a refusal stays one.
        if (e is DownloadRefused || e is FileSystemException) rethrow;
        failures = progress ? 1 : failures + 1;
        if (failures >= tries) rethrow;
        await Future<void>.delayed(wait?.call(failures) ?? Duration(seconds: math.min(30, 1 << failures)));
      } finally {
        if (client == null) c.close();
      }
    }
  }

  unawaited(
    run()
        .catchError((Object e, StackTrace s) {
          if (!cancelled) controller.addError(e, s);
        })
        .whenComplete(controller.close),
  );
  return controller.stream;
}

/// Whether [e] is only about the connection: the same download can go on
/// later by itself.
bool isConnectionError(Object e) =>
    e is SocketException ||
    e is TimeoutException ||
    e is HttpException ||
    e is HandshakeException ||
    e is http.ClientException;

/// Why a download ended, for the player; null for what is not about the
/// download itself.
String? downloadErrorText(Object e) => switch (e) {
  DownloadRefused() => 'The server does not have the file right now. Try again later.',
  FileSystemException(osError: OSError(errorCode: 28)) => 'There is not enough free space on this phone.',
  _ when isConnectionError(e) => 'The connection was lost. It goes on from where it stopped.',
  _ => null,
};
