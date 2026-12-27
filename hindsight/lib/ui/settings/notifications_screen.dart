import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../coach/coach_providers.dart';
import '../../coach/coach_service.dart';
import '../../design/design.dart';
import '../../notifications/background_work.dart';
import '../../notifications/notices.dart';
import '../../reminders/daily.dart';
import '../../settings/settings_controller.dart';
import '../plan/plan_pickers.dart';
import '../plan/plan_screen.dart';
import '../plan/plan_text.dart';

/// Settings › Notifications: what Hindsight may say, and when.
class NotificationsScreen extends ConsumerStatefulWidget {
  const NotificationsScreen({super.key});

  @override
  ConsumerState<NotificationsScreen> createState() => _NotificationsScreenState();
}

class _NotificationsScreenState extends ConsumerState<NotificationsScreen> {
  /// Null until the phone has answered.
  bool? _allowed;
  late final AppLifecycleListener _back;

  NoticePanel get _panel => ref.read(noticePanelProvider);
  DailyReminders get _daily => ref.read(dailyRemindersProvider);

  @override
  void initState() {
    super.initState();
    // Back from the phone's settings.
    _back = AppLifecycleListener(onResume: _look);
    _look();
  }

  @override
  void dispose() {
    _back.dispose();
    super.dispose();
  }

  Future<void> _look() async {
    final allowed = await _panel.allowed();
    if (mounted) setState(() => _allowed = allowed);
  }

  /// Asks, and where the phone no longer lets the app ask, opens its
  /// settings.
  Future<bool> _allow() async {
    if (_allowed ?? false) return true;
    final yes = await _panel.ask();
    if (!yes) await _panel.openSettings();
    if (mounted) setState(() => _allowed = yes);
    return yes;
  }

  /// Turns something on, once notices are allowed at all.
  Future<void> _turn(bool on, Future<void> Function() change) async {
    if (on && !await _allow()) return;
    await change();
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final margin = HSpace.margin(context);
    final plan = ref.watch(planProvider).value;
    final planRuns = plan != null && plan.status != PlanStatus.finished;
    final prefs = ref.read(sharedPreferencesProvider);
    final minute = _daily.minute;
    return Scaffold(
      appBar: AppBar(
        leading: HIconButton(HIcons.back, tooltip: 'Back', onPressed: () => Navigator.maybePop(context)),
        title: Text('Notifications', style: HType.headline),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: ListView(
            padding: EdgeInsets.fromLTRB(margin, HSpace.x2, margin, HSpace.x12),
            children: [
              if (_allowed == false) ...[
                HSurface(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Notifications are off', style: HType.headline),
                      const SizedBox(height: HSpace.x1),
                      Text(
                        'This phone does not show anything from Hindsight. Downloads and the analysis of your games '
                        'still go on in the background.',
                        style: HType.callout,
                      ),
                      const SizedBox(height: HSpace.x4),
                      HButton('Allow notifications', expand: true, onPressed: _allow),
                    ],
                  ),
                ),
                const SizedBox(height: HSpace.x6),
              ],
              HGroup(
                label: 'Reminders',
                footer:
                    'At most one a day, and none once you have trained. They are set on this phone; nothing is sent.',
                children: [
                  if (planRuns)
                    HRow(
                      title: 'Your plan',
                      subtitle: 'On its training days',
                      value: reminderText(context, plan),
                      onTap: () => showReminders(context),
                    )
                  else ...[
                    HSwitchRow(
                      title: 'Daily training',
                      subtitle: 'With what waits for you that day',
                      value: minute != null,
                      onChanged: (on) => _turn(on, () => _daily.setMinute(on ? 19 * 60 : null)),
                    ),
                    if (minute != null)
                      HRow(
                        title: 'Around',
                        value: timeText(context, minute),
                        onTap: () async {
                          final at = await pickMinute(context, minute);
                          if (at != null) await _turn(true, () => _daily.setMinute(at));
                        },
                      ),
                  ],
                  HSwitchRow(
                    title: 'My streak',
                    subtitle: 'In the evening, when a streak of three days or more would end',
                    value: _daily.streak,
                    onChanged: (on) => _turn(on, () => _daily.setStreak(on)),
                  ),
                ],
              ),
              const SizedBox(height: HSpace.x6),
              HGroup(
                label: 'Background work',
                footer: _panel.canWork
                    ? 'While Hindsight works in the background, a silent notice shows how many games are analysed and '
                          'how far downloads are.'
                    : 'This phone pauses downloads and the analysis while Hindsight is closed.',
                children: [
                  HSwitchRow(
                    title: 'When something is ready',
                    subtitle: 'Your games are analysed, or a download is done. Without a sound at night',
                    value: prefs.getBool(resultNoticesKey) ?? true,
                    onChanged: (on) => _turn(on, () => prefs.setBool(resultNoticesKey, on)),
                  ),
                ],
              ),
              const SizedBox(height: HSpace.x6),
              HGroup(
                children: [
                  HRow(
                    title: 'Sounds and more',
                    subtitle: 'Each kind has its own switch in the phone\'s settings',
                    onTap: _panel.openSettings,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
