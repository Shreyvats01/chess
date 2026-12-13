/// A UCI score, from the side to move's point of view.
class UciScore {
  const UciScore.cp(int this.cp) : mate = null;
  const UciScore.mate(int this.mate) : cp = null;

  /// Centipawns, when the score is not a mate score.
  final int? cp;

  /// Moves to mate: positive when the side to move mates, negative when it is
  /// mated, 0 when it is already checkmated.
  final int? mate;

  bool get isMate => mate != null;

  Map<String, Object?> toJson() => {'cp': cp, 'mate': mate};

  static UciScore fromJson(Map<String, Object?> json) => json['mate'] != null
      ? UciScore.mate(json['mate']! as int)
      : UciScore.cp(json['cp']! as int);

  @override
  String toString() => isMate ? '#$mate' : '${cp}cp';
}

/// One parsed `info` line that carries a principal variation.
class UciLine {
  const UciLine({
    required this.multipv,
    required this.depth,
    required this.score,
    required this.pv,
    this.seldepth,
    this.nodes,
    this.timeMs,
    this.bound = false,
  });

  final int multipv;
  final int depth;
  final int? seldepth;
  final UciScore score;

  /// Moves in UCI notation, starting with the move this line recommends.
  final List<String> pv;
  final int? nodes;
  final int? timeMs;

  /// True for `lowerbound`/`upperbound` lines from aspiration-window fails.
  final bool bound;

  Map<String, Object?> toJson() => {
    'multipv': multipv,
    'depth': depth,
    'seldepth': seldepth,
    'score': score.toJson(),
    'pv': pv,
    'nodes': nodes,
    'time': timeMs,
    'bound': bound,
  };

  static UciLine fromJson(Map<String, Object?> json) => UciLine(
    multipv: json['multipv']! as int,
    depth: json['depth']! as int,
    seldepth: json['seldepth'] as int?,
    score: UciScore.fromJson((json['score']! as Map).cast<String, Object?>()),
    pv: (json['pv']! as List).cast<String>(),
    nodes: json['nodes'] as int?,
    timeMs: json['time'] as int?,
    bound: json['bound'] as bool? ?? false,
  );
}

/// Parses an `info` line. Returns null for lines without a score
/// (for example `info string ...` or `info currmove ...`).
UciLine? parseInfoLine(String line) {
  if (!line.startsWith('info ')) return null;
  final t = line.split(' ');
  int? depth, seldepth, nodes, time, cp, mate;
  var multipv = 1;
  var bound = false;
  List<String> pv = const [];
  for (var i = 1; i < t.length; i++) {
    switch (t[i]) {
      case 'string':
        return null;
      case 'depth':
        depth = int.tryParse(t[++i]);
      case 'seldepth':
        seldepth = int.tryParse(t[++i]);
      case 'multipv':
        multipv = int.tryParse(t[++i]) ?? 1;
      case 'nodes':
        nodes = int.tryParse(t[++i]);
      case 'time':
        time = int.tryParse(t[++i]);
      case 'score':
        final kind = t[++i];
        final value = int.tryParse(t[++i]);
        if (kind == 'cp') cp = value;
        if (kind == 'mate') mate = value;
      case 'lowerbound':
      case 'upperbound':
        bound = true;
      case 'pv':
        pv = t.sublist(i + 1).where((m) => m.isNotEmpty).toList();
        i = t.length;
      default:
        break;
    }
  }
  if (depth == null || (cp == null && mate == null)) return null;
  return UciLine(
    multipv: multipv,
    depth: depth,
    seldepth: seldepth,
    score: mate != null ? UciScore.mate(mate) : UciScore.cp(cp!),
    pv: pv,
    nodes: nodes,
    timeMs: time,
    bound: bound,
  );
}

/// Parses `bestmove e2e4 [ponder e7e5]`. Returns the move, or null for
/// `bestmove (none)`.
String? parseBestMove(String line) {
  final t = line.split(' ');
  if (t.length < 2 || t[1] == '(none)') return null;
  return t[1];
}
