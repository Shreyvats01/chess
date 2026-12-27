import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../design/design.dart';
import '../../memory/device_memory.dart';
import '../../memory/memory_governor.dart';
import '../../settings/settings_controller.dart';

/// Why the app keeps less in memory than this phone would allow.
const memoryStepNotice = 'The phone ran out of memory while Hindsight was open, so it now keeps less loaded at once.';

/// Settings › Memory use: what the app takes now, and what of it can go.
class MemoryScreen extends ConsumerStatefulWidget {
  const MemoryScreen({super.key, this.usage = DeviceMemory.usage});

  final ({int now, int peak}) Function() usage;

  @override
  ConsumerState<MemoryScreen> createState() => _MemoryScreenState();
}

class _MemoryScreenState extends ConsumerState<MemoryScreen> {
  late final Timer _tick;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _tick.cancel();
    super.dispose();
  }

  Future<void> _forgive() async {
    final device = await ref.read(deviceMemoryProvider).forgive(ref.read(sharedPreferencesProvider));
    if (!mounted) return;
    ref.read(deviceMemoryProvider.notifier).set(device);
    ref.read(memoryProvider).budgetMb = device.budgetMb;
  }

  @override
  Widget build(BuildContext context) {
    final margin = HSpace.margin(context);
    final memory = ref.watch(memoryProvider);
    final device = ref.watch(deviceMemoryProvider);
    final usage = widget.usage();
    return Scaffold(
      appBar: AppBar(
        leading: HIconButton(HIcons.back, tooltip: 'Back', onPressed: () => Navigator.maybePop(context)),
        title: Text('Memory use', style: HType.headline),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: ListenableBuilder(
            listenable: memory,
            builder: (context, _) {
              final held = memory.held;
              return ListView(
                padding: EdgeInsets.fromLTRB(margin, HSpace.x2, margin, HSpace.x12),
                children: [
                  HGroup(
                    label: 'Hindsight',
                    children: [
                      HRow(title: 'In use now', value: '${usage.now} MB', chevron: false),
                      HRow(title: 'Most since it started', value: '${usage.peak} MB', chevron: false),
                    ],
                  ),
                  const SizedBox(height: HSpace.x8),
                  HGroup(
                    label: 'Loaded when needed',
                    footer:
                        'Together they may take about ${memory.budgetMb} MB'
                        '${device.totalMb == null ? '' : ' on this phone, which has ${(device.totalMb! / 1024).toStringAsFixed(1)} GB'}. '
                        'What is not used for a few minutes is let go, and so is everything when you leave the app.',
                    children: [
                      for (final (name, title) in const [('engine', 'Chess engine'), ('coach brain', 'Coach brain')])
                        HRow(
                          title: title,
                          value: held[name] == null ? 'Not loaded' : 'About ${held[name]} MB',
                          chevron: false,
                        ),
                      if (held.isNotEmpty)
                        HRow(title: 'Let go of them now', chevron: false, onTap: () => unawaited(memory.freeAll())),
                    ],
                  ),
                  if (device.steps > 0) ...[
                    const SizedBox(height: HSpace.x8),
                    HGroup(
                      label: 'Careful with memory',
                      footer: memoryStepNotice,
                      children: [
                        HRow(title: 'Use the usual amount again', chevron: false, onTap: () => unawaited(_forgive())),
                      ],
                    ),
                  ],
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}
