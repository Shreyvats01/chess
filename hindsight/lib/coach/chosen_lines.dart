import 'dart:convert';

import 'package:dartchess/dartchess.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:review_core/review_core.dart' show epdOf, parseUciMove, standardUci;

import 'coach_providers.dart';

/// What a repertoire needs an answer to: the start as White, and White's
/// two main first moves as Black.
enum LineSlot {
  white(Side.white, 'As White'),
  e4(Side.black, 'Against 1.e4'),
  d4(Side.black, 'Against 1.d4');

  const LineSlot(this.side, this.label);
  final Side side;
  final String label;
}

/// How an opening is played.
enum OpeningStyle {
  solid('Solid'),
  balanced('Balanced'),
  sharp('Sharp');

  const OpeningStyle(this.label);
  final String label;
}

/// An opening to choose: a name, its idea and its lines in SAN.
class OpeningSystem {
  const OpeningSystem({
    required this.id,
    required this.slot,
    required this.name,
    required this.idea,
    required this.lines,
    this.style = OpeningStyle.balanced,
    this.theory = 2,
    this.start = const [],
    this.plans = const [],
  });
  final String id, name, idea;
  final LineSlot slot;
  final List<List<String>> lines;
  final OpeningStyle style;

  /// How much there is to learn, 1 (little) to 3 (a lot).
  final int theory;

  /// The moves that make it this opening, against the main answers.
  final List<String> start;

  /// What to play for, once the lines end.
  final List<String> plans;

  String get study => switch (theory) {
    1 => 'Little to learn',
    2 => 'Some lines to learn',
    _ => 'A lot to learn',
  };
}

List<OpeningSystem> parseSystems(String source) => [
  for (final s in ((jsonDecode(source) as Map)['systems'] as List).cast<Map<String, Object?>>())
    OpeningSystem(
      id: s['id']! as String,
      slot: LineSlot.values.byName(s['slot']! as String),
      name: s['name']! as String,
      idea: s['idea']! as String,
      lines: [for (final l in (s['lines']! as List).cast<String>()) l.split(' ')],
      style: OpeningStyle.values.byName(s['style']! as String),
      theory: s['theory']! as int,
      start: (s['start']! as String).split(' '),
      plans: (s['plans']! as List).cast<String>(),
    ),
];

/// Every line of a PGN from the usual start position, its variations too.
/// Throws a [FormatException] when there is none.
List<List<String>> linesFromPgn(String pgn) {
  final out = <List<String>>[];
  void walk(PgnNode<PgnNodeData> node, Position at, List<String> line) {
    var on = false;
    for (final c in node.children) {
      final m = at.parseSan(c.data.san);
      if (m == null) continue;
      on = true;
      walk(c, at.play(m), [...line, at.makeSan(m).$2]);
    }
    if (!on && line.length >= 2) out.add(line);
  }

  for (final g in PgnGame.parseMultiGamePgn(pgn)) {
    if (g.headers.containsKey('FEN')) continue;
    walk(g.moves, Chess.initial, const []);
  }
  if (out.isEmpty) throw const FormatException('There are no lines from the start position in this PGN.');
  return out;
}

/// Lines to know by heart, by position: transpositions meet.
class LineBook {
  LineBook(this.side, Iterable<List<String>> lines) {
    for (final line in lines) {
      Position p = Chess.initial;
      for (final san in line) {
        final m = p.parseSan(san);
        if (m is! NormalMove) break;
        final uci = standardUci(p, m);
        final list = _moves.putIfAbsent(epdOf(p), () => []);
        if (!list.contains(uci)) list.add(uci);
        p = p.play(m);
      }
    }
  }

  final Side side;
  final _moves = <String, List<String>>{};

  bool get isEmpty => _moves.isEmpty;

  /// The lines' moves at [p] (UCI), the main one first.
  List<String> at(Position p) => _moves[epdOf(p)] ?? const [];

  /// Positions in which it is your move, each once.
  int get yours {
    var n = 0;
    final seen = <String>{};
    void walk(Position p) {
      if (!seen.add(epdOf(p))) return;
      final moves = at(p);
      if (moves.isNotEmpty && p.turn == side) n++;
      for (final u in moves) {
        if (parseUciMove(p, u) case final m?) walk(p.play(m));
      }
    }

    walk(Chess.initial);
    return n;
  }
}

final openingSystemsProvider = FutureProvider<List<OpeningSystem>>(
  (ref) async => parseSystems(await rootBundle.loadString('assets/openings/systems.json')),
);

/// What was chosen for each slot: a system's id, or the player's own PGN.
/// Kept with the coach, so a backup has it.
class ChosenOpenings extends AsyncNotifier<Map<LineSlot, OpeningSystem>> {
  static const _key = 'repertoire.chosen';
  static const ownId = 'own';

  Map<String, Object?> _raw = {};

  @override
  Future<Map<LineSlot, OpeningSystem>> build() async {
    final all = await ref.watch(openingSystemsProvider.future);
    final saved = await ref.watch(coachProvider).profile(_key);
    _raw = saved == null ? {} : (jsonDecode(saved) as Map).cast<String, Object?>();
    final out = <LineSlot, OpeningSystem>{};
    for (final slot in LineSlot.values) {
      switch (_raw[slot.name]) {
        case final String id:
          final s = all.where((s) => s.id == id).firstOrNull;
          if (s != null) out[slot] = s;
        case {'pgn': final String pgn}:
          out[slot] = _own(slot, pgn);
      }
    }
    return out;
  }

  OpeningSystem _own(LineSlot slot, String pgn) {
    final lines = linesFromPgn(pgn);
    return OpeningSystem(
      id: ownId,
      slot: slot,
      name: 'Your own lines',
      idea: '${lines.length} ${lines.length == 1 ? 'line' : 'lines'} from your PGN',
      lines: lines,
    );
  }

  Future<void> choose(LineSlot slot, String? id) => _save(slot, id);

  /// Throws a [FormatException] when [pgn] has no line that fits [slot].
  Future<void> chooseOwn(LineSlot slot, String pgn) {
    final first = slot == LineSlot.white ? null : slot.name;
    final fits = linesFromPgn(pgn).any((l) => first == null || l.first == first);
    if (!fits) throw FormatException('None of these lines starts with 1.$first.');
    return _save(slot, {'pgn': pgn});
  }

  Future<void> _save(LineSlot slot, Object? value) async {
    _raw = {..._raw, slot.name: value}..removeWhere((_, v) => v == null);
    await ref.read(coachProvider).setProfile(_key, jsonEncode(_raw));
    ref.invalidateSelf();
    await future;
  }
}

final chosenOpeningsProvider = AsyncNotifierProvider<ChosenOpenings, Map<LineSlot, OpeningSystem>>(ChosenOpenings.new);

/// The chosen lines as one side, for practice.
LineBook lineBook(Side side, Map<LineSlot, OpeningSystem> chosen) => LineBook(side, [
  for (final s in chosen.values)
    if (s.slot.side == side) ...s.lines,
]);
