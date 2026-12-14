import 'dart:async';

import 'package:dartchess/dartchess.dart';
import 'package:material_ui/material_ui.dart';

import '../../design/design.dart';
import '../../play/time_control.dart';

/// One side's clock. Only this widget rebuilds while it runs, ten times a
/// second, and only while it is this side's turn.
class ClockView extends StatefulWidget {
  const ClockView({super.key, required this.clock, required this.side});

  final GameClock clock;
  final Side side;

  @override
  State<ClockView> createState() => _ClockViewState();
}

class _ClockViewState extends State<ClockView> {
  Timer? _ticker;

  bool get _running => widget.clock.running == widget.side;

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(ClockView old) {
    super.didUpdateWidget(old);
    _sync();
  }

  void _sync() {
    if (_running) {
      _ticker ??= Timer.periodic(const Duration(milliseconds: 100), (_) {
        if (!mounted) return;
        setState(() {});
        if (!_running) {
          _ticker?.cancel();
          _ticker = null;
        }
      });
    } else {
      _ticker?.cancel();
      _ticker = null;
    }
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final left = widget.clock.remaining(widget.side);
    final running = _running;
    final low = left < const Duration(seconds: 20);
    final fg = running ? (low ? HColors.danger : HColors.onPrimary) : (low ? HColors.danger : HColors.textSecondary);
    return Semantics(
      label: '${widget.side == Side.white ? 'White' : 'Black'} clock, ${left.inSeconds} seconds',
      child: AnimatedContainer(
        duration: HMotion.of(context, const Duration(milliseconds: 150)),
        padding: const EdgeInsets.symmetric(horizontal: HSpace.x3, vertical: 6),
        decoration: BoxDecoration(
          color: running ? (low ? HColors.danger.withValues(alpha: 0.18) : HColors.primary) : HColors.raised,
          borderRadius: BorderRadius.circular(HRadius.chip),
          border: Border.all(color: HColors.hairline),
        ),
        child: Text(
          formatClock(left),
          style: HType.headline.copyWith(color: fg, fontFeatures: const [FontFeature.tabularFigures()]),
        ),
      ),
    );
  }
}
