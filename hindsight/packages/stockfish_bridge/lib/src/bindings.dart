import 'dart:ffi';
import 'dart:io';

/// Raw FFI bindings for `src/stockfish_bridge.h`.
class StockfishBindings {
  StockfishBindings(DynamicLibrary lib)
    : start = lib.lookupFunction<Int32 Function(), int Function()>('sf_start'),
      send = lib.lookupFunction<
        Void Function(Pointer<Char>),
        void Function(Pointer<Char>)
      >('sf_send'),
      readLine = lib.lookupFunction<
        Int32 Function(Pointer<Char>, Int32, Int32),
        int Function(Pointer<Char>, int, int)
      >('sf_read_line'),
      isRunning = lib.lookupFunction<Int32 Function(), int Function()>(
        'sf_is_running',
      );

  /// Opens the bundled library, or [libraryPath] when given (used by tests
  /// that load a library built on the host).
  factory StockfishBindings.open([String? libraryPath]) =>
      StockfishBindings(openStockfishLibrary(libraryPath));

  final int Function() start;
  final void Function(Pointer<Char>) send;
  final int Function(Pointer<Char>, int, int) readLine;
  final int Function() isRunning;
}

const String _libName = 'stockfish_bridge';

/// Opens the native library for the current platform.
DynamicLibrary openStockfishLibrary([String? libraryPath]) {
  final override =
      libraryPath ?? Platform.environment['STOCKFISH_BRIDGE_LIBRARY'];
  if (override != null && override.isNotEmpty) {
    return DynamicLibrary.open(override);
  }
  if (Platform.isIOS || Platform.isMacOS) {
    return DynamicLibrary.open('$_libName.framework/$_libName');
  }
  if (Platform.isAndroid || Platform.isLinux) {
    return DynamicLibrary.open('lib$_libName.so');
  }
  if (Platform.isWindows) {
    return DynamicLibrary.open('$_libName.dll');
  }
  throw UnsupportedError('Unsupported platform: ${Platform.operatingSystem}');
}
