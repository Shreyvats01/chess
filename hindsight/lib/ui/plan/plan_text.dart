import 'package:material_ui/material_ui.dart';

import '../../coach/coach_service.dart';
import '../../design/design.dart';
import '../badges/emblem.dart' show monthNames;

const _names = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];

/// The date of a local day, as the coach counts them.
DateTime dateOf(int day) => DateTime.utc(1970, 1, 1 + day);
int dayOf(DateTime date) => DateTime.utc(date.year, date.month, date.day).difference(DateTime.utc(1970)).inDays;

/// "8 Dec".
String shortDate(int day) => switch (dateOf(day)) {
  final d => '${d.day} ${monthNames[d.month - 1].substring(0, 3)}',
};

/// "8 to 14 Dec", "29 Dec to 4 Jan".
String dateSpan(int first, int last) {
  if (first == last) return shortDate(first);
  final a = dateOf(first), b = dateOf(last);
  return a.month == b.month && a.year == b.year
      ? '${a.day} to ${shortDate(last)}'
      : '${shortDate(first)} to ${shortDate(last)}';
}

String weekdayOf(int day) => _names[dateOf(day).weekday - 1];

/// The training days in words: Monday is the lowest bit.
String daysText(int days) {
  final on = [
    for (var i = 0; i < 7; i++)
      if (days & (1 << i) != 0) i,
  ];
  return switch (days) {
    0x7F => 'Every day',
    0x1F => 'Monday to Friday',
    0x60 => 'Saturday and Sunday',
    _ when on.length == 1 => _names[on.first],
    _ => on.map((i) => _names[i].substring(0, 3)).join(', '),
  };
}

String timeText(BuildContext context, int minute) => MaterialLocalizations.of(context).formatTimeOfDay(
  TimeOfDay(hour: minute ~/ 60, minute: minute % 60),
  alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
);

/// The plan as an if-then: what is said that way is done more often.
String cueSentence(String cue) => '$cue, I open Hindsight and do today\'s session.';

extension VerdictText on Verdict {
  String get label => switch (this) {
    Verdict.clear => 'Clear',
    Verdict.likely => 'Likely',
    Verdict.open => 'Can\'t tell yet',
  };
}

extension PurposeIcon on Purpose {
  IconData get icon => switch (this) {
    Purpose.learn => HIcons.cap,
    Purpose.drill => HIcons.target,
    Purpose.apply => HIcons.sword,
    Purpose.prove => HIcons.trophy,
  };
}

extension TaskIcon on TaskKind {
  IconData get icon => switch (this) {
    TaskKind.lesson => HIcons.cap,
    TaskKind.goal => HIcons.target,
    TaskKind.mixed => HIcons.sparkle,
    TaskKind.endgames => HIcons.crown,
    TaskKind.playouts => HIcons.play,
    TaskKind.games => HIcons.sword,
    TaskKind.alone => HIcons.sword,
    TaskKind.reviews => HIcons.review,
    TaskKind.check => HIcons.gauge,
  };
}

/// The training days of a week as dots, those trained on filled.
class DayDots extends StatelessWidget {
  const DayDots({super.key, required this.trained, required this.planned});
  final int trained, planned;

  @override
  Widget build(BuildContext context) => Semantics(
    label: '$trained of $planned days trained',
    excludeSemantics: true,
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < planned; i++)
          Container(
            margin: const EdgeInsets.only(left: 5),
            width: 9,
            height: 9,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: i < trained ? HColors.text : null,
              border: Border.all(color: i < trained ? HColors.text : HColors.textTertiary, width: 1.5),
            ),
          ),
      ],
    ),
  );
}
