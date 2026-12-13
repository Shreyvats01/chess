import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

/// PGN text handed to the app by the system: "Open with" on a .pgn file or
/// the share sheet. The native side (MainActivity.kt / AppDelegate.swift)
/// reads the file and forwards its text over this channel.
class IncomingFiles {
  IncomingFiles._() {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'pgn' && call.arguments is String) _controller.add(call.arguments as String);
    });
  }

  static final instance = IncomingFiles._();
  static const _channel = MethodChannel('dev.hindsight/incoming');
  final _controller = StreamController<String>.broadcast();

  Stream<String> get pgnTexts => _controller.stream;

  /// The PGN the app was launched with, if any.
  Future<String?> initialPgn() async {
    // Desktop development builds: HINDSIGHT_OPEN_PGN=/path/game.pgn opens a
    // file at launch, standing in for the mobile "Open with" flow.
    final devPath = Platform.environment['HINDSIGHT_OPEN_PGN'];
    if (devPath != null && (Platform.isLinux || Platform.isMacOS || Platform.isWindows)) {
      final f = File(devPath);
      return f.existsSync() ? f.readAsString() : null;
    }
    try {
      return await _channel.invokeMethod<String>('initialPgn');
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }
}
