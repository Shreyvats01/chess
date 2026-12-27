import 'package:dartchess/dartchess.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../coach/coach_service.dart';
import '../../coach/opening_advice.dart';
import '../../coach/opening_lesson.dart';
import '../../coach/repertoire.dart';
import '../../design/design.dart';
import '../../providers.dart';
import '../review/open_saved.dart';
import 'opening_mistake_screen.dart';
import 'opening_suggestion_screen.dart';
import 'openings_screen.dart';

/// "3 won, 1 drawn, 4 lost".
String openingScore(OpeningRecord r) =>
    ['${r.wins} won', if (r.draws > 0) '${r.draws} drawn', '${r.losses} lost'].join(', ');

/// The share of the points made in all games of an opening.
double openingPoints(OpeningRecord r) => (r.wins + r.draws / 2) / r.games;

/// One row of the openings a player plays.
class OpeningRecordRow extends StatelessWidget {
  const OpeningRecordRow({super.key, required this.side, required this.record});
  final Side side;
  final OpeningRecord record;

  @override
  Widget build(BuildContext context) {
    final r = record;
    final (icon, color) = switch (r.verdict) {
      OpeningVerdict.good => (HIcons.trendUp, HColors.win),
      final v when v.losing => (HIcons.trendDown, HColors.danger),
      _ => (HIcons.book, HColors.textTertiary),
    };
    return HRow(
      leading: Icon(icon, size: 20, color: color),
      title: r.name,
      subtitle: '${r.verdict.losing ? 'You keep losing  ·  ' : ''}${openingScore(r)}',
      value: '${(openingPoints(r) * 100).round()}%',
      semanticLabel: '${r.name}, ${r.verdict.losing ? 'you keep losing, ' : ''}${openingScore(r)}',
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) => OpeningDetailScreen(side: side, name: r.name),
        ),
      ),
    );
  }
}

/// A costly move of the player's openings: tap to see what to play instead.
class OpeningLessonRow extends StatelessWidget {
  const OpeningLessonRow({super.key, required this.leak, required this.lesson});
  final RepertoireLeak leak;

  /// Null while the book is being read.
  final OpeningLesson? lesson;

  @override
  Widget build(BuildContext context) => HRow(
    title: leak.text,
    subtitle: [
      leak.kind.label,
      '${leak.move.games} ${leak.move.games == 1 ? 'game' : 'games'}',
      if (leak.bestSan != null) 'better ${leak.bestSan}',
    ].join('  ·  '),
    value: '−${(leak.move.avgLoss * 100).round()}%',
    onTap: lesson == null
        ? null
        : () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => OpeningMistakeScreen(lesson: lesson!))),
  );
}

/// One of the player's openings: how it goes, what goes wrong in it, what
/// else to try, and practice from its first position.
class OpeningDetailScreen extends ConsumerWidget {
  const OpeningDetailScreen({super.key, required this.side, required this.name});
  final Side side;
  final String name;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final records = ref.watch(openingRecordsProvider(side));
    final r = records.value?.where((r) => r.name == name).firstOrNull;
    final advice = ref.watch(openingAdviceProvider(side)).value?.where((a) => a.record.name == name).firstOrNull;
    final leaks = ref.watch(leakFamiliesProvider(side)).value?[name] ?? const <RepertoireLeak>[];
    final lessons = ref.watch(openingLessonsProvider(side)).value ?? const {};
    final margin = HSpace.margin(context);
    return Scaffold(
      appBar: AppBar(
        leading: HIconButton(HIcons.back, tooltip: 'Back', onPressed: () => Navigator.maybePop(context)),
        title: Text(name, style: HType.headline),
      ),
      body: r == null
          ? Center(
              child: records.hasError
                  ? Text(coachErrorText(records.error!), style: HType.callout)
                  : records.isLoading
                  ? const CircularProgressIndicator()
                  : Text('No games with it yet.', style: HType.callout),
            )
          : Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 640),
                child: ListView(
                  padding: EdgeInsets.fromLTRB(margin, HSpace.x2, margin, HSpace.x12),
                  children: [
                    _Figures(record: r),
                    const SizedBox(height: HSpace.x4),
                    if (advice != null)
                      OpeningAdviceCard(advice: advice, showTitle: false)
                    else
                      Text(_verdict(r), style: HType.callout.copyWith(color: HColors.textSecondary)),
                    const SizedBox(height: HSpace.x6),
                    HGroup(
                      label: 'Your mistakes in it',
                      footer: leaks.isEmpty
                          ? 'None that cost 5% of your expected score or more.'
                          : 'Tap one to see why it costs you, and what to play instead.',
                      children: [
                        if (leaks.isEmpty) const HRow(title: 'No costly moves'),
                        for (final l in leaks.take(12)) OpeningLessonRow(leak: l, lesson: lessons[l]),
                      ],
                    ),
                    const SizedBox(height: HSpace.x4),
                    HButton(
                      'Practise this opening',
                      icon: HIcons.play,
                      kind: advice == null ? HButtonKind.primary : HButtonKind.ghost,
                      expand: true,
                      onPressed: () => _practise(context, ref),
                    ),
                    if (r.variations.length > 1) ...[
                      const SizedBox(height: HSpace.x8),
                      HGroup(
                        label: 'Variations',
                        children: [
                          for (final v in r.variations.take(8))
                            HRow(
                              title: v.name == name ? 'Other lines' : _variation(v.name),
                              subtitle: '${v.games} ${v.games == 1 ? 'game' : 'games'}',
                              value: '${(v.points / v.games * 100).round()}%',
                            ),
                        ],
                      ),
                    ],
                    const SizedBox(height: HSpace.x8),
                    HGroup(
                      label: 'Latest games',
                      children: [
                        for (final g in r.latest)
                          HRow(
                            title: g.opponent == null ? 'A game' : 'Against ${g.opponent}',
                            subtitle: [
                              if (g.name != name) _variation(g.name),
                              if (g.after != null) '${(g.after! * 100).round()}% after the opening',
                            ].join('  ·  '),
                            trailing: ResultMark(switch (g.result) {
                              1 => GameOutcome.win,
                              0 => GameOutcome.loss,
                              _ => GameOutcome.draw,
                            }),
                            onTap: () => openSavedReview(context, ref, g.id),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
    );
  }

  Future<void> _practise(BuildContext context, WidgetRef ref) async {
    final start = await ref.read(bookRepositoryProvider).lineTo(name);
    if (!context.mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => OpeningLineScreen(side: side, start: start ?? const [], title: name),
      ),
    );
  }

  /// "Najdorf Variation" of "Sicilian Defense: Najdorf Variation".
  String _variation(String full) => full.substring(name.length).replaceFirst(RegExp(r'^:\s*'), '');

  static String _verdict(OpeningRecord r) => switch (r.verdict) {
    OpeningVerdict.new_ => 'Too few games to say how it suits you. Five are enough for a first look.',
    OpeningVerdict.good => 'It works for you: ${recordText(r)}',
    _ => 'About as good as your other openings: ${recordText(r)}',
  };
}

class _Figures extends StatelessWidget {
  const _Figures({required this.record});
  final OpeningRecord record;

  @override
  Widget build(BuildContext context) {
    final r = record;
    Widget figure(String value, String label) => Expanded(
      child: Semantics(
        label: '$label: $value',
        excludeSemantics: true,
        child: Column(
          children: [
            Text(value, style: HType.title2),
            const SizedBox(height: 2),
            Text(label, textAlign: TextAlign.center, style: HType.caption),
          ],
        ),
      ),
    );
    return HSurface(
      child: Column(
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              figure('${(openingPoints(r) * 100).round()}%', 'of the points'),
              figure('${r.games}', r.games == 1 ? 'game' : 'games'),
              figure(r.after == null ? '—' : '${(r.after! * 100).round()}%', 'after the opening'),
            ],
          ),
          const SizedBox(height: HSpace.x3),
          Text(openingScore(r), style: HType.callout.copyWith(color: HColors.textSecondary)),
        ],
      ),
    );
  }
}
