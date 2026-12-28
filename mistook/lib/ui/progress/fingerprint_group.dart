import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../coach/coach_service.dart' show coachErrorText;
import '../../design/design.dart';
import '../../ml/mind_service.dart';
import '../settings/coach_brain_screen.dart';

/// Progress › The rating you play like: the rating at which the coach brain
/// best explains your recorded moves, overall and by phase.
String _pct(double x) => '${(x * 100).round()}%';

const _styleNames = {
  'capture': 'captures',
  'captured value': 'big captures',
  'check': 'checks',
  'castling': 'castling',
  'promotion': 'promotions',
  'pawn move': 'pawn moves',
  'knight move': 'knight moves',
  'bishop move': 'bishop moves',
  'rook move': 'rook moves',
  'queen move': 'queen moves',
  'king move': 'king moves',
  'forward': 'moves forward',
  'retreat': 'retreats',
  'escapes an attack': 'moving attacked pieces',
  'onto an attacked square': 'moves onto attacked squares',
  'flank pawn': 'flank pawn moves',
  'takes the piece that just moved': 'taking the piece that just moved',
  'moves the same piece again': 'moving the same piece twice running',
  "answers the last move's threat": "answering your opponent's last threat",
};

/// What your style model found and how it did on your newest games.
String styleText(MindStyle s) {
  if (!s.active) {
    return 'Your moves are not yet different enough from players of your rating to model '
        '(checked on your newest ${s.test} moves).';
  }
  final more = [
    for (final t in s.traits)
      if (t.size > 0) _styleNames[t.name] ?? t.name,
  ];
  final less = [
    for (final t in s.traits)
      if (t.size < 0) _styleNames[t.name] ?? t.name,
  ];
  final traits = [
    if (more.isNotEmpty) 'More ${more.join(', ')}',
    if (less.isNotEmpty) '${more.isEmpty ? 'Fewer' : 'fewer'} ${less.join(', ')}',
  ].join(', ');
  return '${traits.isEmpty ? '' : '$traits than players of your rating. '}'
      'On your newest ${s.test} moves it picks your move first ${_pct(s.top1)} of the time, '
      'against ${_pct(s.baseTop1)} without it. Your Shadow plays with it.';
}

/// What your slip model found and how well it predicts new games.
String slipsText(MindSlips s) {
  if (!s.active) {
    return 'No pattern clear enough to predict your slips yet (checked on your newest ${s.test} moves).';
  }
  String factor(MindFactor f) => '${f.name} (×${f.size.toStringAsFixed(1)})';
  final more = [
    for (final f in s.factors)
      if (f.size > 1) factor(f),
  ];
  final less = [
    for (final f in s.factors)
      if (f.size < 1) f.name,
  ];
  return [
    if (more.isNotEmpty) 'Likelier ${more.join(', ')}.',
    if (less.isNotEmpty) 'Less likely ${less.join(', ')}.',
    'On your newest games it ranks a slip above a good move ${_pct(s.auc)} of the time. The Nemesis uses it.',
  ].join(' ');
}

class FingerprintGroup extends ConsumerStatefulWidget {
  const FingerprintGroup({super.key, this.now});

  /// For tests.
  final DateTime Function()? now;

  /// How old a fingerprint gets before it is measured again on its own.
  static const stale = Duration(days: 7);

  @override
  ConsumerState<FingerprintGroup> createState() => _FingerprintGroupState();
}

class _FingerprintGroupState extends ConsumerState<FingerprintGroup> {
  bool _measuring = false;
  double _progress = 0;
  String? _error;
  Timer? _poll;
  bool _autoTried = false;

  MindService get _mind => ref.read(mindProvider);
  DateTime _now() => (widget.now ?? DateTime.now)();

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _measure() async {
    setState(() {
      _measuring = true;
      _progress = 0;
      _error = null;
    });
    _poll = Timer.periodic(const Duration(milliseconds: 500), (_) async {
      final f = await _mind.progress();
      if (mounted && _measuring) setState(() => _progress = f);
    });
    try {
      await _mind.fingerprint();
      ref.invalidate(mindFingerprintProvider);
    } catch (e) {
      final text = coachErrorText(e);
      if (mounted && text != 'cancelled') setState(() => _error = text);
    } finally {
      _poll?.cancel();
      if (mounted) setState(() => _measuring = false);
    }
  }

  static const _labels = {
    'all': 'Overall',
    'opening': 'Openings',
    'middlegame': 'Middlegames',
    'endgame': 'Endgames',
    'low_clock': 'Short of time',
  };

  static String _rating(MindFingerprint f, MindEstimate e) {
    final r = e.rating!;
    if (r >= f.highest) return '${f.highest}+';
    if (r <= f.lowest) return '${f.lowest} or less';
    return '$r';
  }

  static String _range(MindFingerprint f, MindEstimate e) {
    final lo = e.low! <= f.lowest ? 'below ${f.lowest}' : '${e.low}';
    final hi = e.high! >= f.highest ? '${f.highest}+' : '${e.high}';
    return 'Likely $lo to $hi';
  }

  static String _date(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return '${d.day} ${months[d.month - 1]}';
  }

  @override
  Widget build(BuildContext context) {
    const label = 'The rating you play like';
    final installed = ref.watch(mindInstalledProvider);
    final saved = ref.watch(mindFingerprintProvider);
    if (installed.isLoading || saved.isLoading) return const SizedBox.shrink();
    final tier = installed.value;
    final f = saved.value;
    if (tier == null) {
      return HGroup(
        label: label,
        children: [
          HRow(
            title: 'Add the coach brain',
            subtitle: 'It measures the rating your moves match, in each phase of the game.',
            onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const CoachBrainScreen())),
          ),
        ],
      );
    }
    final current = f != null && f.model == tier.id;
    if (current &&
        !_autoTried &&
        !_measuring &&
        _now().difference(DateTime.fromMillisecondsSinceEpoch(f.atMs)) > FingerprintGroup.stale) {
      _autoTried = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_measure());
      });
    }
    final measureRow = _measuring
        ? HRow(
            title: 'Measuring… ${(_progress * 100).round()}%',
            subtitle: 'The coach brain is reading your moves. Tap to stop.',
            onTap: () => unawaited(_mind.cancel()),
            chevron: false,
          )
        : HRow(
            title: current ? 'Measure again' : 'Measure the rating you play like',
            subtitle: current
                ? 'Last measured ${_date(f.atMs)}'
                : 'Takes a minute or two the first time; later only new games are read.',
            onTap: _measure,
          );
    if (!current) {
      return HGroup(label: label, footer: _error, children: [measureRow]);
    }
    final all = f.groups.where((g) => g.group == 'all').firstOrNull;
    final history = f.history;
    final trend = history.length >= 2 && history.first.rating != history.last.rating
        ? 'Since ${_date(history.first.atMs)}: ${history.first.rating} → ${history.last.rating}. '
        : '';
    return HGroup(
      label: label,
      footer:
          _error ??
          '${trend}From your last ${f.moves} recorded moves, with the ${tier.name} model. A group needs '
              '${f.minMoves} moves before it says anything.',
      children: [
        for (final e in f.groups)
          if (e.rating != null)
            HRow(
              title: _labels[e.group] ?? e.group,
              subtitle: e == all
                  ? '${_range(f, e)}. Its first choice for ${(e.top1 * 100).round()}% of your moves.'
                  : '${_range(f, e)} · ${e.moves} moves',
              value: _rating(f, e),
              chevron: false,
            )
          else if (e.group != 'low_clock' || e.moves > 0)
            HRow(
              title: _labels[e.group] ?? e.group,
              subtitle: 'Still learning: ${e.moves} of ${f.minMoves} moves',
              chevron: false,
            ),
        if (f.style case final s?)
          HRow(title: 'Your style', subtitle: styleText(s), value: s.active ? 'In use' : null, chevron: false),
        if (f.slips case final s?)
          HRow(title: 'Where you slip', subtitle: slipsText(s), value: s.active ? 'In use' : null, chevron: false),
        measureRow,
      ],
    );
  }
}
