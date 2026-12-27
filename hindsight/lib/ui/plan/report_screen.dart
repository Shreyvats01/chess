import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../coach/coach_providers.dart';
import '../../coach/coach_service.dart';
import '../../design/design.dart';
import '../widgets/eval_widgets.dart' show HindsightMark;
import 'make_plan_screen.dart';
import 'plan_text.dart';

/// Asks where the picture goes. False if the player chose not to.
Future<bool> _saveWithPicker(String name, Uint8List png) async =>
    await FilePicker.saveFile(fileName: name, bytes: png) != null;

final _reportProvider = FutureProvider.autoDispose.family<PlanReport, int>(
  (ref, id) => ref.watch(coachProvider).planReport(id),
);

/// What a plan came to: counts before and since, and how sure they are.
class ReportScreen extends ConsumerStatefulWidget {
  const ReportScreen({super.key, required this.id, this.savePicture = _saveWithPicker});
  final int id;
  final Future<bool> Function(String name, Uint8List png) savePicture;

  @override
  ConsumerState<ReportScreen> createState() => _ReportScreenState();
}

class _ReportScreenState extends ConsumerState<ReportScreen> {
  final _picture = GlobalKey();
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    unawaited(_seen());
  }

  /// Reading it is all it takes: Today stops pointing at it.
  Future<void> _seen() async {
    try {
      final plan = await ref.read(planProvider.future);
      if (plan == null || plan.status != PlanStatus.finished || plan.id.toInt() != widget.id || !mounted) return;
      // The report first: afterwards nothing in it is news.
      await ref.read(_reportProvider(widget.id).future);
      if (!mounted) return;
      await ref.read(coachProvider).movePlan(PlanStep.seen);
      if (!mounted) return;
      ref.invalidate(planProvider);
      ref.invalidate(pastPlansProvider);
    } catch (e) {
      debugPrint('The report was not marked as read: $e');
    }
  }

  Future<void> _save(PlanReport r) async {
    setState(() => _saving = true);
    void say(String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
    try {
      final box = _picture.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await box.toImage(pixelRatio: 3);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      final day = dateOf(r.lastDay.toInt());
      String two(int n) => '$n'.padLeft(2, '0');
      final saved = await widget.savePicture(
        'hindsight-plan-${day.year}-${two(day.month)}-${two(day.day)}.png',
        data!.buffer.asUint8List(),
      );
      if (mounted && saved) say('Picture saved.');
    } catch (e) {
      if (mounted) say('That did not work: $e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _nextPlan(Want want) async {
    if (await openMakePlan(context, want: want) && mounted) Navigator.of(context).popUntil((r) => r.isFirst);
  }

  @override
  Widget build(BuildContext context) {
    final report = ref.watch(_reportProvider(widget.id));
    // While another plan runs, there is no next one to make.
    final running = switch (ref.watch(planProvider).value?.status) {
      PlanStatus.active || PlanStatus.paused => true,
      _ => false,
    };
    final margin = HSpace.margin(context);
    return Scaffold(
      appBar: AppBar(
        leading: HIconButton(HIcons.back, tooltip: 'Back', onPressed: () => Navigator.maybePop(context)),
        title: const Text('Report'),
      ),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: report.when(
            skipLoadingOnReload: true,
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (e, _) => Center(child: Text(coachErrorText(e), style: HType.callout)),
            data: (r) => SingleChildScrollView(
              padding: const EdgeInsets.only(bottom: HSpace.x12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  RepaintBoundary(
                    key: _picture,
                    child: ColoredBox(
                      color: HColors.bg,
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(margin, HSpace.x4, margin, HSpace.x4),
                        child: ReportView(r),
                      ),
                    ),
                  ),
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: margin),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        HButton(
                          'Save as a picture',
                          kind: HButtonKind.ghost,
                          expand: true,
                          loading: _saving,
                          onPressed: () => _save(r),
                        ),
                        if (r.next case final next? when !running) ...[
                          const SizedBox(height: HSpace.x8),
                          HGroup(
                            label: 'Where to go from here',
                            children: [
                              HRow(
                                leading: Icon(HIcons.calendar, color: HColors.text),
                                title: next.title,
                                subtitle: next.why.isEmpty ? 'Make the next plan' : next.why,
                                onTap: () => _nextPlan(next.want),
                              ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The report itself, as it is saved.
class ReportView extends StatelessWidget {
  const ReportView(this.report, {super.key});
  final PlanReport report;

  static String _time(int minutes) =>
      minutes < 60 ? '$minutes min' : '${minutes ~/ 60} h${minutes % 60 == 0 ? '' : ' ${minutes % 60} min'}';

  @override
  Widget build(BuildContext context) {
    final r = report;
    Widget stat(int n, String one, String many) => Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('$n', style: HType.title2),
          Text(n == 1 ? one : many, style: HType.caption),
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const ExcludeSemantics(child: HindsightMark(size: 28)),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                dateSpan(r.firstDay.toInt(), r.lastDay.toInt()),
                style: HType.callout.copyWith(color: HColors.textSecondary),
              ),
            ),
          ],
        ),
        const SizedBox(height: HSpace.x4),
        Semantics(
          header: true,
          child: Text(
            'You trained on ${r.trained} of ${r.planned} ${r.planned == 1 ? 'day' : 'days'}',
            style: HType.title1,
          ),
        ),
        const SizedBox(height: HSpace.x4),
        HSurface(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  stat(r.puzzles, 'puzzle', 'puzzles'),
                  stat(r.games, 'game', 'games'),
                  stat(r.reviews, 'game reviewed', 'games reviewed'),
                ],
              ),
              const SizedBox(height: HSpace.x3),
              Text(
                [
                  _time(r.minutes),
                  if (r.lessons > 0) '${r.lessons} ${r.lessons == 1 ? 'lesson' : 'lessons'}',
                ].join('  ·  '),
                style: HType.caption,
              ),
            ],
          ),
        ),
        const SizedBox(height: HSpace.x6),
        const Padding(padding: EdgeInsets.symmetric(horizontal: 4), child: HOverline('What it came to')),
        const SizedBox(height: HSpace.x2),
        HSurface(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final (i, l) in [...r.goals, ?r.lost].indexed) ...[
                if (i > 0) const Divider(height: HSpace.x8),
                _Line(l),
              ],
              if (r.check case final check?) ...[
                const Divider(height: HSpace.x8),
                Text('Ten puzzles, then and now', style: HType.headline),
                const SizedBox(height: HSpace.x1),
                Text(
                  'You solved ${check.$1} at the start, and ${check.$2} of ten like them at the end.',
                  style: HType.body,
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: HSpace.x3),
        Text(
          'Clear means at least 90% likely to be better, likely means 75% or more. Games you play from now on still count.',
          style: HType.caption.copyWith(color: HColors.textTertiary),
        ),
      ],
    );
  }
}

class _Line extends StatelessWidget {
  const _Line(this.line);
  final ReportLine line;

  @override
  Widget build(BuildContext context) {
    final l = line;
    final (icon, color) = switch (l.verdict) {
      Verdict.clear => (HIcons.checkCircleFill, HColors.win),
      Verdict.likely => (HIcons.trendUp, HColors.text),
      Verdict.open => (HIcons.hourglass, HColors.textTertiary),
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // The verdict goes below when the text is too large for one line.
        SizedBox(
          width: double.infinity,
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: HSpace.x3,
            runSpacing: 2,
            children: [
              Text(l.title, style: HType.headline),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 16, color: color),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(l.verdict.label, style: HType.caption.copyWith(color: HColors.text)),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: HSpace.x1),
        Text(l.text, style: HType.body),
        if (l.rating case (final before, final now)?) ...[
          const SizedBox(height: HSpace.x1),
          Text('Its puzzle rating: ${before.round()}, now ${now.round()}', style: HType.caption),
        ],
        if (l.verdict != Verdict.clear)
          if (l.more case final more?) ...[
            const SizedBox(height: HSpace.x1),
            // Counted in what the line above counts.
            Text(
              'About $more more ${l.text.contains('chance') ? 'chances' : 'games'} would settle it',
              style: HType.caption,
            ),
          ],
      ],
    );
  }
}
