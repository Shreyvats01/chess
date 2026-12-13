import 'dart:io';

import 'package:sqflite/sqflite.dart' as mobile;
import 'package:sqflite_common_ffi/sqflite_ffi.dart' as ffi;

/// The sqflite factory for this platform: the plugin on Android and iOS,
/// the FFI implementation on desktop (used for development builds).
ffi.DatabaseFactory databaseFactoryForPlatform() {
  if (Platform.isAndroid || Platform.isIOS || Platform.isMacOS) return mobile.databaseFactory;
  ffi.sqfliteFfiInit();
  return ffi.databaseFactoryFfi;
}
