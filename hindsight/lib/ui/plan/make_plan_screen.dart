import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart' show FilteringTextInputFormatter;
import 'package:material_ui/material_ui.dart';

import '../../coach/coach_providers.dart';
import '../../coach/coach_service.dart';
import '../../design/design.dart';
import '../../reminders/reminders.dart';
import 'plan_pickers.dart';
import 'plan_text.dart';
import 'week_parts.dart';

/// Opens the four questions. True when a plan was started.
Future<bool> openMakePlan(BuildContext context, {Want? want}) async =>
    await Navigator.push(context, MaterialPageRoute<bool>(builder: (_) => MakePlanScreen(want: want))) ?? false;

/// What was answered when reminders were offered: nothing yet, "no" or "yes".
/// "Not now" is final until Settings says otherwise.
const remindersKey = 'reminders';

/// Making a plan: four questions, then the whole plan on one page.
class MakePlanScreen extends ConsumerStatefulWidget {
  const MakePlanScreen({super.key, this.want});

  /// Chosen already, as the next step of a report.
  final Want? want;

  @override
  ConsumerState<MakePlanScreen> createState() => _MakePlanScreenState();
}

class _MakePlanScreenState extends ConsumerState<MakePlanScreen> {
  static const _whole = 4;

  /// Eight weeks at most.
  static const _furthest = 56;

  int _step = 0;
  PlanOptions? _options;
  Object? _error;

  Want? _want;
  int? _eventDay;
  int _days = 0x1F;
  int _minutes = 10;
  String _cue = '';
  int _usual = planCues[2].$2;
  int? _remindAt;
  bool _offerReminder = false;
  int _weeks = 4;
  final _wish = TextEditingController();

  PlanPreview? _preview;
  bool _starting = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _wish.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final coach = ref.read(coachProvider);
    final phone = ref.read(reminderPhoneProvider);
    try {
      final options = await coach.planOptions();
      final asked = phone.supported ? await coach.profile(remindersKey) : 'no';
      final allowed = asked == 'yes' && await phone.allowed();
      if (!mounted) return;
      setState(() {
        _options = options;
        _want = widget.want ?? (options.informed ? options.wants.first.want : null);
        _minutes = planMinutes.lastWhere((m) => m <= options.minutes, orElse: () => planMinutes.first);
        _offerReminder = asked != 'no';
        if (allowed) _remindAt = _usual;
      });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  Intake get _intake => Intake(
    want: _want!,
    days: _days,
    minutes: _minutes,
    weeks: _weeks,
    eventDay: _want == Want.event ? _eventDay : null,
    cue: _cue,
    remindAt: _remindAt,
    wish: int.tryParse(_wish.text),
  );

  bool get _answered => switch (_step) {
    0 => _want != null && (_want != Want.event || _eventDay != null),
    2 => _cue.isNotEmpty,
    _ => true,
  };

  Future<void> _next() async {
    if (_step + 1 < _whole) return setState(() => _step++);
    FocusScope.of(context).unfocus();
    setState(() {
      _step = _whole;
      _preview = null;
      _error = null;
    });
    await _look();
  }

  Future<void> _look() async {
    try {
      final preview = await ref.read(coachProvider).previewPlan(_intake);
      if (mounted) setState(() => _preview = preview);
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  Future<void> _start() async {
    setState(() => _starting = true);
    final coach = ref.read(coachProvider);
    try {
      await coach.startPlan(_intake);
      if (_offerReminder && ref.read(reminderPhoneProvider).supported) {
        await coach.setProfile(remindersKey, _remindAt == null ? 'no' : 'yes');
      }
      if (!mounted) return;
      ref.invalidate(coachPrefsProvider);
      refreshCoach(ref);
      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _starting = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(coachErrorText(e))));
    }
  }

  void _back() {
    if (_step == 0) {
      Navigator.maybePop(context);
    } else {
      setState(() {
        _step--;
        if (_options != null) _error = null;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final margin = HSpace.margin(context);
    final options = _options;
    return PopScope(
      canPop: _step == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: HIconButton(
            _step == 0 ? HIcons.close : HIcons.back,
            tooltip: _step == 0 ? 'Close' : 'Back',
            onPressed: _back,
          ),
          title: _step < _whole ? HDots(index: _step, count: _whole) : const Text('Your plan'),
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: Padding(
                padding: EdgeInsets.fromLTRB(margin, HSpace.x4, margin, HSpace.x4),
                child: switch (options) {
                  _ when _error != null => Center(
                    child: Text(coachErrorText(_error!), style: HType.callout, textAlign: TextAlign.center),
                  ),
                  null => const Center(child: CircularProgressIndicator()),
                  final o => AnimatedSwitcher(
                    duration: HMotion.of(context, HMotion.page),
                    child: KeyedSubtree(
                      key: ValueKey(_step),
                      child: switch (_step) {
                        0 => _wantPage(o),
                        1 => _daysPage(),
                        2 => _whenPage(),
                        3 => _lengthPage(),
                        _ => _wholePage(),
                      },
                    ),
                  ),
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _page({required String title, required String body, required List<Widget> children, Widget? action}) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Expanded(
        child: ListView(
          children: [
            Semantics(header: true, child: Text(title, style: HType.title1)),
            const SizedBox(height: HSpace.x2),
            Text(body, style: HType.body.copyWith(color: HColors.textSecondary)),
            const SizedBox(height: HSpace.x6),
            ...children,
            const SizedBox(height: HSpace.x4),
          ],
        ),
      ),
      const SizedBox(height: HSpace.x3),
      action ??
          HButton(_step + 1 < _whole ? 'Continue' : 'See the plan', expand: true, onPressed: _answered ? _next : null),
    ],
  );

  // ------------------------------------------------------- the questions --

  static String _about(Want w) => switch (w) {
    Want.wonGames => 'Turn winning positions into points',
    Want.blunders => 'See their answer before you move',
    Want.tactics => 'Forks, pins, mates and the rest',
    Want.endgames => 'Win what is won, and hold what can be held',
    Want.openings => 'Your moves, and what they are for',
    Want.event => 'A tournament, a match or a league night',
  };

  Future<void> _pickEvent() async {
    final today = DateTime.now();
    final first = DateTime(today.year, today.month, today.day + 1);
    final chosen = _eventDay == null ? null : dateOf(_eventDay!);
    final date = await showDatePicker(
      context: context,
      helpText: 'When is it?',
      firstDate: first,
      lastDate: DateTime(today.year, today.month, today.day + _furthest),
      initialDate: chosen == null
          ? DateTime(today.year, today.month, today.day + 21)
          : DateTime(chosen.year, chosen.month, chosen.day),
    );
    if (date != null && mounted) setState(() => _eventDay = dayOf(date));
  }

  Widget _wantPage(PlanOptions o) {
    Widget row(WantView w) => HChoiceRow(
      title: w.title,
      subtitle: w.why.isEmpty ? _about(w.want) : w.why,
      selected: _want == w.want,
      onTap: () {
        setState(() => _want = w.want);
        if (w.want == Want.event && _eventDay == null) _pickEvent();
      },
    );
    return _page(
      title: 'What do you want?',
      body: o.informed ? 'Your games say where the points are. What you want comes first.' : 'Your coach does not know enough of your games yet. The first week looks at everything, and your games fill in the rest.',
      children: [
        if (o.informed) ...[
          HGroup(label: 'Your coach would start here', children: [row(o.wants.first)]),
          const SizedBox(height: HSpace.x6),
        ],
        HGroup(label: o.informed ? 'Or' : null, children: [for (final w in o.wants.skip(o.informed ? 1 : 0)) row(w)]),
        if (_want == Want.event) ...[
          const SizedBox(height: HSpace.x4),
          HGroup(
            children: [
              HRow(
                leading: Icon(HIcons.calendar, color: HColors.text),
                title: 'The day',
                value: _eventDay == null ? 'Choose' : shortDate(_eventDay!),
                onTap: _pickEvent,
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _daysPage() {
    final n = _days.toRadixString(2).replaceAll('0', '').length;
    final total = n * _minutes;
    final time = total < 60 ? '$total minutes' : '${total ~/ 60} h${total % 60 == 0 ? '' : ' ${total % 60} min'}';
    return _page(
      title: 'Which days, and how long?',
      body: 'Choose what fits a normal week, not your best one. A day off breaks nothing.',
      children: [
        const HOverline('Days'),
        const SizedBox(height: HSpace.x3),
        DayPicker(days: _days, onChanged: (d) => setState(() => _days = d)),
        const SizedBox(height: HSpace.x6),
        const HOverline('Minutes a day'),
        const SizedBox(height: HSpace.x3),
        MinutePicker(minutes: _minutes, onChanged: (m) => setState(() => _minutes = m)),
        const SizedBox(height: HSpace.x6),
        Text(
          '${daysText(_days)}: $time a week.${_minutes < 20 ? ' Games are played beside it: one a week is enough.' : ' There is room for a game in it.'}',
          style: HType.body.copyWith(color: HColors.textSecondary),
        ),
      ],
    );
  }

  Widget _whenPage() => _page(
    title: 'When?',
    body: 'Tie it to something you do anyway. That makes it easier to begin than a promise does.',
    children: [
      CuePicker(
        cue: _cue,
        onChanged: (cue, minute) => setState(() {
          _cue = cue;
          _usual = minute;
          if (_remindAt != null) _remindAt = minute;
        }),
      ),
      if (_cue.isNotEmpty) ...[
        const SizedBox(height: HSpace.x6),
        Text(cueSentence(_cue), style: HType.headline),
        if (_offerReminder) ...[
          const SizedBox(height: HSpace.x6),
          ReminderPicker(minute: _remindAt, usual: _usual, onChanged: (m) => setState(() => _remindAt = m)),
        ],
      ],
    ],
  );

  Widget _lengthPage() {
    final event = _want == Want.event ? _eventDay : null;
    return _page(
      title: event == null ? 'How long a plan?' : 'Until ${shortDate(event)}',
      body: event == null
          ? 'Every plan ends in games, because that is where it has to show.'
          : 'Your plan ends the day before, with games and what you already know. Nothing new at the last moment.',
      children: [
        if (event == null) ...[
          HGroup(
            children: [
              for (final (weeks, title, about) in const [
                (2, 'Two weeks', 'A short push on one thing'),
                (4, 'Four weeks', 'Learn it, drill it, use it, show it'),
                (8, 'Eight weeks', 'Two rounds, the second on what is left'),
              ])
                HChoiceRow(
                  title: title,
                  subtitle: about,
                  selected: _weeks == weeks,
                  onTap: () => setState(() => _weeks = weeks),
                ),
            ],
          ),
          const SizedBox(height: HSpace.x6),
        ],
        const HOverline('A rating you wish for'),
        const SizedBox(height: HSpace.x2),
        TextField(
          controller: _wish,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          maxLength: 4,
          decoration: const InputDecoration(hintText: 'Leave it empty if you like', counterText: ''),
        ),
        const SizedBox(height: HSpace.x2),
        Text('It changes nothing in the plan. You will see how big a step it is.', style: HType.caption),
      ],
    );
  }

  // ------------------------------------------------------- the whole plan --

  /// The coach's suggestion is taken, and the plan made again.
  Future<void> _take(Want want) async {
    setState(() {
      _want = want;
      _preview = null;
    });
    await _look();
  }

  Widget _wholePage() {
    final p = _preview;
    if (p == null) return const Center(child: CircularProgressIndicator());
    final first = p.weeks.first, last = p.weeks.last;
    return _page(
      title: p.goals.isEmpty ? 'Your plan' : p.goals.first.title,
      body: [
        dateSpan(first.firstDay.toInt(), last.lastDay.toInt()),
        '${daysText(p.intake.days)}, ${p.intake.minutes} minutes',
      ].join('  ·  '),
      children: [
        if (p.instead case final other?) ...[
          HSurface(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Something else costs you more', style: HType.headline),
                const SizedBox(height: HSpace.x1),
                Text(other.why, style: HType.body.copyWith(color: HColors.textSecondary)),
                const SizedBox(height: HSpace.x3),
                HButton(
                  '${other.title} instead',
                  kind: HButtonKind.ghost,
                  compact: true,
                  onPressed: () => _take(other.want),
                ),
              ],
            ),
          ),
          const SizedBox(height: HSpace.x6),
        ],
        HGroup(
          label: 'What it is about',
          children: [
            for (final g in p.goals)
              HRow(
                leading: Icon(g.main ? HIcons.target : HIcons.plus, size: 22, color: HColors.textSecondary),
                title: g.title,
                subtitle: g.why.isEmpty
                    ? (g.main ? 'The first weeks show how often it comes up' : 'On the side')
                    : g.why,
              ),
          ],
        ),
        const SizedBox(height: HSpace.x6),
        WeeksGroup(p.weeks),
        const SizedBox(height: HSpace.x6),
        HGroup(label: 'The first week', children: [for (final t in first.tasks) TaskRow(t, begun: false)]),
        for (final line in [
          if (p.check) 'Your coach knows only a few of your games. The first week also looks at everything, and the plan follows what it finds.',
          if (p.wish.isNotEmpty) p.wish,
          if (_cue.isNotEmpty) cueSentence(_cue),
        ]) ...[const SizedBox(height: HSpace.x4), Text(line, style: HType.body.copyWith(color: HColors.textSecondary))],
      ],
      action: Row(
        children: [
          Expanded(
            child: HButton(
              'Change',
              kind: HButtonKind.ghost,
              onPressed: _starting ? null : () => setState(() => _step = 0),
            ),
          ),
          const SizedBox(width: HSpace.x3),
          Expanded(
            child: HButton('Start', loading: _starting, onPressed: _start),
          ),
        ],
      ),
    );
  }
}
