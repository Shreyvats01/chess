import 'package:dartchess/dartchess.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../coach/chosen_lines.dart';
import '../../design/design.dart';
import 'openings_screen.dart';

/// The openings chosen to learn as [side], and their practice.
class ChosenOpeningsCard extends ConsumerWidget {
  const ChosenOpeningsCard({super.key, required this.side});
  final Side side;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final chosen = ref.watch(chosenOpeningsProvider).value;
    if (chosen == null) return const SizedBox.shrink();
    final book = lineBook(side, chosen);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        HGroup(
          label: 'Lines to learn',
          footer: book.isEmpty
              ? 'Choose an opening, or bring your own lines as a PGN.'
              : '${book.yours} moves to know. One you miss comes back in Review.',
          children: [
            for (final slot in LineSlot.values.where((s) => s.side == side))
              HRow(
                title: slot.label,
                subtitle: chosen[slot]?.name ?? 'Not chosen yet',
                onTap: () => showHSheet<void>(
                  context,
                  title: slot.label,
                  builder: (_) => _ChooseSheet(slot: slot),
                ),
              ),
          ],
        ),
        if (!book.isEmpty) ...[
          const SizedBox(height: HSpace.x3),
          HButton(
            'Practise these lines',
            icon: HIcons.play,
            expand: true,
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute<void>(builder: (_) => OpeningLineScreen(side: side, chosen: true)),
            ),
          ),
        ],
      ],
    );
  }
}

class _ChooseSheet extends ConsumerStatefulWidget {
  const _ChooseSheet({required this.slot});
  final LineSlot slot;

  @override
  ConsumerState<_ChooseSheet> createState() => _ChooseSheetState();
}

class _ChooseSheetState extends ConsumerState<_ChooseSheet> {
  String? _problem;

  Future<void> _choose(String? id) async {
    await ref.read(chosenOpeningsProvider.notifier).choose(widget.slot, id);
    if (mounted) Navigator.pop(context);
  }

  Future<void> _paste() async {
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text ?? '';
    try {
      await ref.read(chosenOpeningsProvider.notifier).chooseOwn(widget.slot, text);
      if (mounted) Navigator.pop(context);
    } on FormatException catch (e) {
      if (mounted) setState(() => _problem = e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final all = ref.watch(openingSystemsProvider).value ?? const [];
    final now = ref.watch(chosenOpeningsProvider).value?[widget.slot];
    final check = Icon(HIcons.checkCircle, color: HColors.win);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        HGroup(
          children: [
            for (final s in all.where((s) => s.slot == widget.slot))
              HRow(
                title: s.name,
                subtitle: s.idea,
                trailing: s.id == now?.id ? check : null,
                onTap: () => _choose(s.id),
              ),
            HRow(
              title: 'Paste your own lines',
              subtitle: now?.id == ChosenOpenings.ownId ? now!.idea : 'A PGN from your clipboard, variations included',
              trailing: now?.id == ChosenOpenings.ownId ? check : null,
              onTap: _paste,
            ),
            if (now != null) HRow(title: 'None', chevron: false, onTap: () => _choose(null)),
          ],
        ),
        if (_problem case final p?) ...[
          const SizedBox(height: HSpace.x3),
          Semantics(
            liveRegion: true,
            child: Text(p, style: HType.callout.copyWith(color: HColors.danger)),
          ),
        ],
      ],
    );
  }
}
