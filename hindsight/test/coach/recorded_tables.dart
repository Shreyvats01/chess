// Tablebase verdicts recorded from coach-tools, so tests replay real
// table values without the Rust library. To record new positions, build
// the tools (`cargo build --release -p coach_tools` in rust/) and run the
// tests with UPDATE_ENDGAME_PROBES=1.
import 'dart:convert';
import 'dart:io' as io;

import 'package:hindsight/coach/coach_service.dart';

const _fixture = 'test/fixtures/endgame_probes.json';

/// Tablebase verdicts by FEN (without the move counters), one line each:
/// "Kqk W13 h1c6:W13 h1d5:D …".
class RecordedTables {
  RecordedTables() {
    final f = io.File(_fixture);
    if (f.existsSync()) _data.addAll((jsonDecode(f.readAsStringSync()) as Map).cast<String, String?>());
  }

  final _data = <String, String?>{};
  final _record = io.Platform.environment['UPDATE_ENDGAME_PROBES'] == '1';
  bool _dirty = false;

  static String _key(String fen) => fen.split(' ').take(4).join(' ');

  Future<TbProbe?> probe(String fen) async {
    final key = _key(fen);
    if (!_data.containsKey(key)) {
      if (!_record) throw StateError('No recorded verdict for $key: run with UPDATE_ENDGAME_PROBES=1.');
      _data[key] = _run(fen);
      _dirty = true;
    }
    final line = _data[key];
    return line == null ? null : _parse(line);
  }

  static String? _run(String fen) {
    final r = io.Process.runSync('rust/target/release/coach-tools', ['probe', ...fen.split(' '), '--json']);
    if (r.exitCode != 0) return null;
    final j = jsonDecode(r.stdout as String) as Map<String, Object?>;
    String v(Object? outcome, Object? plies) => '${(outcome! as String)[0]}${plies ?? ''}';
    return [
      j['ending'],
      v(j['outcome'], j['plies']),
      for (final m in (j['moves']! as List).cast<Map<String, Object?>>()) '${m['uci']}:${v(m['outcome'], m['plies'])}',
    ].join(' ');
  }

  static TbProbe _parse(String line) {
    final parts = line.split(' ');
    (TbOutcome, int?) v(String s) => (
      switch (s[0]) {
        'W' => TbOutcome.win,
        'D' => TbOutcome.draw,
        _ => TbOutcome.loss,
      },
      s.length > 1 ? int.parse(s.substring(1)) : null,
    );
    final (outcome, plies) = v(parts[1]);
    return TbProbe(
      ending: Ending.values.byName(parts[0].toLowerCase()),
      outcome: outcome,
      plies: plies,
      moves: [
        for (final m in parts.skip(2))
          () {
            final (o, p) = v(m.split(':')[1]);
            return TbMove(uci: m.split(':')[0], outcome: o, plies: p);
          }(),
      ],
    );
  }

  void save() {
    if (!_dirty) return;
    final sorted = Map.fromEntries(_data.entries.toList()..sort((a, b) => a.key.compareTo(b.key)));
    io.File(_fixture).writeAsStringSync('${const JsonEncoder.withIndent(' ').convert(sorted)}\n');
  }
}
