import 'dart:convert';
import 'dart:ffi';

import 'package:ffi/ffi.dart';

import 'bindings.dart';

/// Thrown when the engine's UCI loop has exited.
class EngineExitedException implements Exception {
  const EngineExitedException();
  @override
  String toString() => 'EngineExitedException: the engine is not running';
}

/// A plain-text UCI channel to the in-process engine.
///
/// [readLine] blocks the calling isolate for up to its timeout, so use this
/// class from a background isolate (see `StockfishEngine`).
class UciChannel {
  UciChannel(this._bindings);

  factory UciChannel.open([String? libraryPath]) =>
      UciChannel(StockfishBindings.open(libraryPath));

  final StockfishBindings _bindings;
  static const int _capacity = 1 << 16;
  final Pointer<Char> _buffer = malloc<Char>(_capacity);

  /// Starts the engine thread if needed. Returns true if it was newly started.
  bool start() => _bindings.start() == 0;

  bool get isRunning => _bindings.isRunning() == 1;

  void send(String command) {
    final native = command.toNativeUtf8(allocator: malloc);
    try {
      _bindings.send(native.cast<Char>());
    } finally {
      malloc.free(native);
    }
  }

  /// Returns the next output line, or null after [timeoutMs] without output.
  /// A negative timeout waits indefinitely.
  String? readLine({int timeoutMs = -1}) {
    final n = _bindings.readLine(_buffer, _capacity, timeoutMs);
    if (n == -1) return null;
    if (n == -2) throw const EngineExitedException();
    final length = n < _capacity ? n : _capacity - 1;
    return utf8.decode(
      _buffer.cast<Uint8>().asTypedList(length),
      allowMalformed: true,
    );
  }

  void dispose() => malloc.free(_buffer);
}
