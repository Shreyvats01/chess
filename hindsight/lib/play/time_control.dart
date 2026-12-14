import 'package:dartchess/dartchess.dart';

/// A time control: base time and an increment per move, or no clock.
class TimeControl {
  const TimeControl(Duration this.base, this.increment);
  const TimeControl.untimed() : base = null, increment = Duration.zero;

  final Duration? base;
  final Duration increment;

  bool get timed => base != null;

  /// "10 + 5", "No clock".
  String get label {
    final b = base;
    if (b == null) return 'No clock';
    final minutes = b.inSeconds % 60 == 0 ? '${b.inMinutes}' : (b.inSeconds / 60).toStringAsFixed(1);
    return '$minutes + ${increment.inSeconds}';
  }

  /// Blitz, rapid or classical, by the usual estimate of base + 40 × increment.
  String get kind {
    final b = base;
    if (b == null) return 'Casual';
    final estimate = b.inSeconds + 40 * increment.inSeconds;
    if (estimate < 180) return 'Bullet';
    if (estimate < 480) return 'Blitz';
    if (estimate < 1500) return 'Rapid';
    return 'Classical';
  }

  /// The PGN TimeControl tag: "600+5", or "-" without a clock.
  String get pgnTag => base == null ? '-' : '${base!.inSeconds}+${increment.inSeconds}';

  Map<String, Object?> toJson() => {'base': base?.inMilliseconds, 'inc': increment.inMilliseconds};

  static TimeControl fromJson(Map<String, Object?> json) {
    final base = json['base'] as int?;
    final inc = Duration(milliseconds: json['inc'] as int? ?? 0);
    return base == null ? const TimeControl.untimed() : TimeControl(Duration(milliseconds: base), inc);
  }

  @override
  bool operator ==(Object other) => other is TimeControl && other.base == base && other.increment == increment;

  @override
  int get hashCode => Object.hash(base, increment);

  @override
  String toString() => label;

  static const presets = [
    TimeControl(Duration(minutes: 3), Duration(seconds: 2)),
    TimeControl(Duration(minutes: 5), Duration(seconds: 3)),
    TimeControl(Duration(minutes: 10), Duration(seconds: 5)),
    TimeControl(Duration(minutes: 15), Duration(seconds: 10)),
    TimeControl(Duration(minutes: 30), Duration.zero),
    TimeControl.untimed(),
  ];
}

/// Both sides' clocks. Only the side to move runs; its time is read from a
/// monotonic stopwatch, so a late timer never costs or gains time.
class GameClock {
  GameClock(this.control, {Duration? white, Duration? black, Stopwatch? watch})
    : assert(control.timed),
      _white = white ?? control.base!,
      _black = black ?? control.base!,
      _watch = watch ?? Stopwatch();

  final TimeControl control;
  final Stopwatch _watch;
  Duration _white, _black;
  Side? _running;

  /// The side whose clock runs, if any.
  Side? get running => _running;

  Duration remaining(Side side) {
    final stored = side == Side.white ? _white : _black;
    if (side != _running) return stored;
    final left = stored - _watch.elapsed;
    return left.isNegative ? Duration.zero : left;
  }

  bool flagged(Side side) => remaining(side) <= Duration.zero;

  /// Starts [side]'s clock (the other one stops).
  void start(Side side) {
    _bank();
    _running = side;
    _watch
      ..reset()
      ..start();
  }

  /// Stops [side]'s clock after its move and adds the increment, unless it
  /// had run out. A move made while its clock was not running (each side's
  /// first move) gets no increment. Returns its time after the move.
  Duration press(Side side) {
    final left = remaining(side);
    if (_running != side) return left;
    final after = left > Duration.zero ? left + control.increment : Duration.zero;
    _set(side, after);
    _running = null;
    _watch
      ..stop()
      ..reset();
    return after;
  }

  /// Stops the running clock, keeping its time (the app went to the
  /// background, or the game ended).
  void pause() {
    _bank();
    _running = null;
  }

  /// Sets both clocks, after a takeback.
  void restore({required Duration white, required Duration black}) {
    _running = null;
    _watch
      ..stop()
      ..reset();
    _white = white;
    _black = black;
  }

  void _bank() {
    final r = _running;
    if (r == null) return;
    _set(r, remaining(r));
    _watch
      ..stop()
      ..reset();
  }

  void _set(Side side, Duration d) {
    if (side == Side.white) {
      _white = d;
    } else {
      _black = d;
    }
  }
}

/// "4:59", "0:09.4" in the last ten seconds, "1:02:03" over an hour.
String formatClock(Duration d) {
  if (d.isNegative) d = Duration.zero;
  final s = d.inSeconds;
  if (s < 10) return '0:0$s.${(d.inMilliseconds % 1000) ~/ 100}';
  final h = s ~/ 3600, m = s ~/ 60 % 60, sec = (s % 60).toString().padLeft(2, '0');
  return h > 0 ? '$h:${m.toString().padLeft(2, '0')}:$sec' : '$m:$sec';
}
