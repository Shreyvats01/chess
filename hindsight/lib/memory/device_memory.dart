import 'dart:ffi';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' hide Size;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// How the app's last run ended, where the system tells (Android 11 on).
typedef LastExit = ({bool lowMemory, bool inFront, int atMs});

/// How much memory this device has, and how much of it the heavy parts
/// (the engine, the coach brain) may take together.
class DeviceMemory {
  const DeviceMemory({this.totalMb, this.lowRam = false, this.steps = 0});

  /// Total memory as the kernel reports it, a little under the size on the
  /// box. Null where the system does not say.
  final int? totalMb;

  /// Android's own mark for phones with little memory.
  final bool lowRam;

  /// How often the system has ended the app for memory while it was in use.
  /// Each time lowers the budget by a class.
  final int steps;

  /// Budgets for phones sold with under 3 GB, 3 to 6 GB, and 6 GB or more.
  /// Measured on Linux: the engine takes 163 MB at its smallest and 283 MB
  /// with four threads and a 64 MB hash; the Full brain takes 120 MB, and
  /// 165 MB while it loads.
  static const budgets = [260, 400, 600];

  int get _class {
    final mb = totalMb;
    if (lowRam || (mb != null && mb < 3000)) return 0;
    if (mb == null || mb < 5500) return 1;
    return 2;
  }

  int get budgetMb => budgets[math.max(0, _class - steps)];

  /// Whether the Light brain suits this device better. Decided a little
  /// above 3 GB: Full fits a 4 GB phone, but only just.
  bool get prefersLight => (totalMb ?? 1 << 20) < 3500 || steps > 0;

  static const _steps = 'memory.steps';
  static const _seen = 'memory.lastExit';
  static const channel = MethodChannel('dev.hindsight/device');

  /// Asks the system, and learns from how the last run ended.
  static Future<DeviceMemory> read(SharedPreferences prefs) async {
    Map<Object?, Object?>? native;
    if (Platform.isAndroid) {
      try {
        native = await channel.invokeMapMethod<Object?, Object?>('memory');
      } catch (e) {
        debugPrint('The system did not report its memory: $e');
      }
    }
    final at = native?['exitAt'] as int?;
    return learn(
      prefs,
      totalMb: _totalMb(),
      lowRam: native?['lowRam'] as bool? ?? false,
      exit: at == null
          ? null
          : (lowMemory: native?['exitLowMemory'] == true, inFront: native?['exitInFront'] == true, atMs: at),
    );
  }

  /// Counts the last run's end once. Being ended while in the background is
  /// ordinary, and nothing is held there anyway.
  @visibleForTesting
  static Future<DeviceMemory> learn(
    SharedPreferences prefs, {
    int? totalMb,
    bool lowRam = false,
    LastExit? exit,
  }) async {
    var steps = prefs.getInt(_steps) ?? 0;
    if (exit != null && exit.atMs > (prefs.getInt(_seen) ?? 0)) {
      await prefs.setInt(_seen, exit.atMs);
      if (exit.lowMemory && exit.inFront && steps < budgets.length - 1) await prefs.setInt(_steps, ++steps);
    }
    return DeviceMemory(totalMb: totalMb, lowRam: lowRam, steps: steps);
  }

  /// Forgets that the app was ended for memory.
  Future<DeviceMemory> forgive(SharedPreferences prefs) async {
    await prefs.remove(_steps);
    return DeviceMemory(totalMb: totalMb, lowRam: lowRam);
  }

  static int? _totalMb() {
    try {
      if (Platform.isIOS || Platform.isMacOS) return _sysctl('hw.memsize');
      final line = File('/proc/meminfo').readAsLinesSync().firstWhere((l) => l.startsWith('MemTotal:'));
      return int.parse(line.split(RegExp(r'\s+'))[1]) ~/ 1024;
    } catch (_) {
      return null;
    }
  }

  static int? _sysctl(String name) {
    final libc = DynamicLibrary.process();
    final malloc = libc.lookupFunction<Pointer<Uint8> Function(Size), Pointer<Uint8> Function(int)>('malloc');
    final free = libc.lookupFunction<Void Function(Pointer<Uint8>), void Function(Pointer<Uint8>)>('free');
    final sysctl = libc
        .lookupFunction<
          Int Function(Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>, Pointer<Void>, Size),
          int Function(Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>, Pointer<Void>, int)
        >('sysctlbyname');
    final memory = malloc(16 + name.length + 1);
    if (memory == nullptr) return null;
    try {
      final value = memory.cast<Uint64>()..value = 0;
      final size = (memory + 8).cast<Uint64>()..value = 8;
      final key = memory + 16;
      key.asTypedList(name.length + 1).setAll(0, [...name.codeUnits, 0]);
      if (sysctl(key, value.cast(), size.cast(), nullptr, 0) != 0) return null;
      return value.value ~/ (1024 * 1024);
    } finally {
      free(memory);
    }
  }

  /// What iOS would still let the app take, in MB: it ends an app that goes
  /// over its limit. Android has no such limit for what the engine and the
  /// brain use, so there it is null.
  static int? availableMb() {
    if (!Platform.isIOS) return null;
    try {
      return (_available ??= DynamicLibrary.process().lookupFunction<Size Function(), int Function()>(
            'os_proc_available_memory',
          ))() ~/
          (1024 * 1024);
    } catch (_) {
      return null;
    }
  }

  static int Function()? _available;

  /// The memory the whole app takes now, and the most it has taken since it
  /// started, in MB.
  static ({int now, int peak}) usage() =>
      (now: ProcessInfo.currentRss ~/ (1024 * 1024), peak: ProcessInfo.maxRss ~/ (1024 * 1024));
}

/// This device, as read at startup (see main.dart).
final deviceMemoryProvider = NotifierProvider<DeviceMemoryNotifier, DeviceMemory>(DeviceMemoryNotifier.new);

class DeviceMemoryNotifier extends Notifier<DeviceMemory> {
  DeviceMemoryNotifier([this._initial = const DeviceMemory()]);
  final DeviceMemory _initial;

  @override
  DeviceMemory build() => _initial;

  void set(DeviceMemory device) => state = device;
}
