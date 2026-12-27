import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../design/design.dart';
import '../../reminders/reminders.dart';
import 'plan_text.dart';

/// Minutes a day a plan can ask for.
const planMinutes = [5, 10, 20, 30];

/// The training days, Monday the lowest bit. One always stays.
class DayPicker extends StatelessWidget {
  const DayPicker({super.key, required this.days, required this.onChanged});
  final int days;
  final ValueChanged<int> onChanged;

  static const _short = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  static const _full = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: HSpace.x2,
    runSpacing: HSpace.x2,
    children: [
      for (var i = 0; i < 7; i++)
        Semantics(
          label: _full[i],
          child: ChoiceChip(
            label: ExcludeSemantics(child: Text(_short[i])),
            // Several can be on, and a mark would move the others about.
            showCheckmark: false,
            selected: days & (1 << i) != 0,
            onSelected: (_) {
              final next = days ^ (1 << i);
              if (next == 0) return;
              Haptics.step();
              onChanged(next);
            },
          ),
        ),
    ],
  );
}

class MinutePicker extends StatelessWidget {
  const MinutePicker({super.key, required this.minutes, required this.onChanged});
  final int minutes;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: HSpace.x2,
    runSpacing: HSpace.x2,
    children: [
      for (final m in planMinutes)
        ChoiceChip(
          label: Text('$m min'),
          selected: minutes == m,
          onSelected: (_) {
            Haptics.step();
            onChanged(m);
          },
        ),
    ],
  );
}

/// What a session can follow, with a time of day that fits it.
const planCues = [
  ('After breakfast', 8 * 60),
  ('On the way to work', 8 * 60 + 30),
  ('After dinner', 19 * 60 + 30),
  ('Before bed', 21 * 60 + 30),
];

/// The time of day that goes with [cue]. Null when it is not one of ours.
int? timeOfCue(String cue) => planCues.where((c) => c.$1 == cue).firstOrNull?.$2;

Future<int?> pickMinute(BuildContext context, int from) async {
  final t = await showTimePicker(
    context: context,
    initialTime: TimeOfDay(hour: from ~/ 60, minute: from % 60),
  );
  return t == null ? null : t.hour * 60 + t.minute;
}

/// After what, or at what time, the session is done.
class CuePicker extends StatelessWidget {
  const CuePicker({super.key, required this.cue, required this.onChanged});
  final String cue;

  /// The cue, and the time of day that goes with it.
  final void Function(String cue, int minute) onChanged;

  @override
  Widget build(BuildContext context) {
    final own = cue.isNotEmpty && timeOfCue(cue) == null;
    return HGroup(
      children: [
        for (final (name, minute) in planCues)
          HChoiceRow(title: name, selected: cue == name, onTap: () => onChanged(name, minute)),
        HChoiceRow(
          title: own ? cue : 'At a set time',
          selected: own,
          onTap: () async {
            final at = await pickMinute(context, 18 * 60);
            if (at != null && context.mounted) onChanged('At ${timeText(context, at)}', at);
          },
        ),
      ],
    );
  }
}

/// A reminder on the training days, or none.
class ReminderPicker extends ConsumerStatefulWidget {
  const ReminderPicker({super.key, required this.minute, required this.usual, required this.onChanged});

  /// The minute of the day, or null for none.
  final int? minute;

  /// What to begin with when it is turned on.
  final int usual;
  final ValueChanged<int?> onChanged;

  @override
  ConsumerState<ReminderPicker> createState() => _ReminderPickerState();
}

class _ReminderPickerState extends ConsumerState<ReminderPicker> {
  bool _refused = false;
  bool _asking = false;

  @override
  void initState() {
    super.initState();
    if (widget.minute != null) _check();
  }

  Future<void> _check() async {
    final allowed = await ref.read(reminderPhoneProvider).allowed();
    if (mounted) setState(() => _refused = !allowed);
  }

  Future<void> _turn(bool on) async {
    if (_asking) return;
    if (!on) return widget.onChanged(null);
    _asking = true;
    try {
      final allowed = await ref.read(reminderPhoneProvider).ask();
      if (!mounted) return;
      setState(() => _refused = !allowed);
      if (allowed) widget.onChanged(widget.usual);
    } finally {
      _asking = false;
    }
  }

  @override
  Widget build(BuildContext context) => HGroup(
    footer: _refused
        ? 'The phone does not let Hindsight remind you. Its settings can change that.'
        : 'At most one a day, only on your training days, and none once you have trained.',
    children: [
      HSwitchRow(title: 'Remind me', value: widget.minute != null, onChanged: _turn),
      if (widget.minute case final minute?)
        HRow(
          title: 'Around',
          value: timeText(context, minute),
          onTap: () async {
            final at = await pickMinute(context, minute);
            if (at != null) widget.onChanged(at);
          },
        ),
    ],
  );
}
