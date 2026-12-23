import 'dart:async';
import 'dart:isolate';

import 'uci_channel.dart';
import 'uci_parser.dart';

/// Engine settings applied with `setoption`.
class EngineOptions {
  const EngineOptions({
    required this.evalFile,
    this.threads = 1,
    this.hashMb = 64,
  });

  /// Absolute path of the NNUE network file.
  final String evalFile;
  final int threads;
  final int hashMb;

  Map<String, Object?> toJson() => {
    'evalFile': evalFile,
    'threads': threads,
    'hash': hashMb,
  };
}

/// Plays weaker than full strength, for games against the engine.
///
/// Stockfish's `UCI_Elo` starts at 1320; below that, [StrengthLimit.skill]
/// sets `Skill Level` (0 to 20), usually with a small depth limit too.
class StrengthLimit {
  const StrengthLimit.elo(int elo) : elo = elo < minElo ? minElo : (elo > maxElo ? maxElo : elo), skill = null;
  const StrengthLimit.skill(int level) : skill = level < 0 ? 0 : (level > 20 ? 20 : level), elo = null;

  static const minElo = 1320;
  static const maxElo = 3190;

  final int? elo;
  final int? skill;

  Map<String, Object?> toJson() => {'elo': elo, 'skill': skill};

  @override
  bool operator ==(Object other) => other is StrengthLimit && other.elo == elo && other.skill == skill;

  @override
  int get hashCode => Object.hash(elo, skill);

  @override
  String toString() => elo != null ? 'Elo $elo' : 'Skill $skill';
}

/// One search: a position (start FEN plus moves, so the engine sees the
/// game's repetition history) and a limit.
class SearchRequest {
  const SearchRequest({
    required this.fen,
    this.moves = const [],
    this.depth,
    this.movetimeMs,
    this.nodes,
    this.infinite = false,
    this.multiPv = 1,
    this.streamUpdates = false,
    this.strength,
  }) : assert(depth != null || movetimeMs != null || nodes != null || infinite);

  /// FEN of the start position, or `startpos`.
  final String fen;

  /// Moves in UCI notation played from [fen].
  final List<String> moves;
  final int? depth;
  final int? movetimeMs;
  final int? nodes;
  final bool infinite;
  final int multiPv;

  /// Plays at this strength. Null is full strength: the engine is reset to
  /// it for every search that does not ask otherwise, so analysis queued
  /// after a game is never weakened.
  final StrengthLimit? strength;

  /// Whether to emit intermediate lines on [EngineSearch.updates].
  final bool streamUpdates;

  Map<String, Object?> toJson() => {
    'fen': fen,
    'moves': moves,
    'depth': depth,
    'movetime': movetimeMs,
    'nodes': nodes,
    'infinite': infinite,
    'multipv': multiPv,
    'stream': streamUpdates,
    'strength': strength?.toJson(),
  };
}

/// The outcome of a search.
class SearchResult {
  const SearchResult({
    required this.bestMove,
    required this.lines,
    required this.stopped,
  });

  /// The engine's move in UCI notation, or null if the side to move has no
  /// legal move.
  final String? bestMove;

  /// Final lines ordered by MultiPV rank (best first).
  final List<UciLine> lines;

  /// True if the search was stopped before reaching its limit.
  final bool stopped;

  int get depth => lines.isEmpty ? 0 : lines.first.depth;

  static SearchResult fromJson(Map<String, Object?> json) => SearchResult(
    bestMove: json['bestmove'] as String?,
    lines: (json['lines']! as List)
        .map((l) => UciLine.fromJson((l as Map).cast<String, Object?>()))
        .toList(),
    stopped: json['stopped']! as bool,
  );
}

/// A running or queued search.
class EngineSearch {
  EngineSearch._(this._engine, this._id);

  final StockfishEngine _engine;
  final int _id;
  final StreamController<List<UciLine>> _updates =
      StreamController<List<UciLine>>.broadcast();
  final Completer<SearchResult> _result = Completer<SearchResult>();

  /// Intermediate lines (best first), throttled to about 10 per second.
  Stream<List<UciLine>> get updates => _updates.stream;
  Future<SearchResult> get result => _result.future;

  /// Stops the search (or drops it if it has not started). [result] then
  /// completes with whatever the engine found so far.
  void stop() => _engine._send(['stop', _id]);
}

/// Stockfish running in-process, driven over UCI from a background isolate.
///
/// Searches run one at a time in the order they were requested.
class StockfishEngine {
  StockfishEngine._(this._fromWorker) {
    _fromWorker.listen(_onMessage);
  }

  final ReceivePort _fromWorker;
  late final Isolate _isolate;
  late final SendPort _toWorker;
  final Completer<void> _connected = Completer<void>();
  int _nextId = 1;
  final Map<int, EngineSearch> _searches = {};
  final Map<int, Completer<Object?>> _calls = {};

  /// Starts the worker isolate and the engine. [libraryPath] overrides the
  /// native library location (used by host-side tests).
  static Future<StockfishEngine> spawn({String? libraryPath}) async {
    final engine = StockfishEngine._(ReceivePort());
    engine._isolate = await Isolate.spawn(
      _workerMain,
      [engine._fromWorker.sendPort, libraryPath],
      debugName: 'stockfish',
    );
    await engine._connected.future;
    await engine._call(['hello']);
    return engine;
  }

  /// Applies [options] and waits until the engine is ready.
  Future<void> configure(EngineOptions options) async {
    final error = await _call(['configure', options.toJson()]);
    if (error != null) throw StateError(error.toString());
  }

  /// Clears the engine's hash before analysing a different game.
  Future<void> newGame() => _call(['newgame']);

  /// Whether a search is running or queued.
  bool get searching => _searches.isNotEmpty;

  /// Called when searching starts (true), and when the last search is over
  /// (false).
  void Function(bool searching)? onSearching;

  /// Queues a search. On an engine that was disposed of, the search is over
  /// at once, stopped and without lines, like one stopped before it began.
  EngineSearch search(SearchRequest request) {
    final id = _nextId++;
    final search = EngineSearch._(this, id);
    if (_closing != null) {
      search._result.complete(const SearchResult(bestMove: null, lines: [], stopped: true));
      unawaited(search._updates.close());
      return search;
    }
    _searches[id] = search;
    if (_searches.length == 1) onSearching?.call(true);
    _send(['search', id, request.toJson()]);
    return search;
  }

  EngineSearch? _over(int id) {
    final search = _searches.remove(id);
    if (search != null && _searches.isEmpty) onSearching?.call(false);
    return search;
  }

  /// Stops every running and queued search.
  void stopAll() {
    for (final id in _searches.keys.toList()) {
      _send(['stop', id]);
    }
  }

  Future<void>? _closing;

  /// Stops every search, ends the engine and frees all it held. A new one
  /// may be spawned once this completes.
  Future<void> dispose() => _closing ??= _quit();

  Future<void> _quit() async {
    stopAll();
    // Queued behind the stopped searches, so their results still arrive.
    await _request(['quit']);
    _fromWorker.close();
    _isolate.kill(priority: Isolate.beforeNextEvent);
  }

  void _send(List<Object?> message) {
    _toWorker.send(message);
  }

  Future<Object?> _call(List<Object?> message) =>
      _closing == null ? _request(message) : Future.error(StateError('The engine was closed'));

  Future<Object?> _request(List<Object?> message) {
    final id = _nextId++;
    final completer = Completer<Object?>();
    _calls[id] = completer;
    _send([message.first, id, ...message.skip(1)]);
    return completer.future;
  }

  void _onMessage(Object? message) {
    if (message is SendPort) {
      _toWorker = message;
      _connected.complete();
      return;
    }
    if (message is! List) return;
    final type = message[0] as String;
    final id = message[1] as int;
    switch (type) {
      case 'done':
        _calls.remove(id)?.complete(message.length > 2 ? message[2] : null);
      case 'update':
        final lines = (message[2] as List)
            .map((l) => UciLine.fromJson((l as Map).cast<String, Object?>()))
            .toList();
        _searches[id]?._updates.add(lines);
      case 'result':
        final search = _over(id);
        if (search != null) {
          search._result.complete(
            SearchResult.fromJson((message[2] as Map).cast<String, Object?>()),
          );
          search._updates.close();
        }
      case 'error':
        final search = _over(id);
        search?._result.completeError(StateError(message[2] as String));
        search?._updates.close();
        _calls.remove(id)?.completeError(StateError(message[2] as String));
    }
  }
}

// ---------------------------------------------------------------------------
// Worker isolate

void _workerMain(List<Object?> args) {
  final reply = args[0]! as SendPort;
  final inbox = ReceivePort();
  reply.send(inbox.sendPort);
  final worker = _Worker(args[1] as String?, reply);
  inbox.listen(worker.onMessage);
}

class _Worker {
  _Worker(String? libraryPath, this._reply)
    : _channel = UciChannel.open(libraryPath) {
    if (_channel.start()) {
      _channel.send('uci');
      _readUntil((l) => l == 'uciok');
    } else {
      // An engine survived a hot restart: make sure it is idle.
      _channel.send('stop');
      _channel.send('isready');
      _readUntil((l) => l == 'readyok');
    }
  }

  final UciChannel _channel;
  final SendPort _reply;
  final List<List<Object?>> _queue = [];
  final Set<int> _stopRequested = {};
  int? _current;
  bool _busy = false;

  /// The options last applied. Stockfish acts on every `setoption`, even one
  /// that changes nothing: a repeated EvalFile copies the whole network.
  final Map<String, Object?> _applied = {};

  /// The strength options last sent: (elo, skill), both null at full.
  (int?, int?) _strength = (null, null);

  void onMessage(Object? message) {
    final m = message! as List<Object?>;
    switch (m[0]) {
      case 'stop':
        final id = m[1]! as int;
        _stopRequested.add(id);
        if (_current == id) _channel.send('stop');
      default:
        _queue.add(m);
        _pump();
    }
  }

  Future<void> _pump() async {
    if (_busy) return;
    _busy = true;
    try {
      while (_queue.isNotEmpty) {
        final task = _queue.removeAt(0);
        final id = task[1]! as int;
        try {
          switch (task[0]) {
            case 'hello':
              _reply.send(['done', id]);
            case 'configure':
              _reply.send(['done', id, _configure(task[2]! as Map)]);
            case 'newgame':
              _channel.send('ucinewgame');
              _channel.send('isready');
              _readUntil((l) => l == 'readyok');
              _reply.send(['done', id]);
            case 'quit':
              _quit();
              _reply.send(['done', id]);
            case 'search':
              await _search(id, (task[2]! as Map).cast<String, Object?>());
          }
        } catch (e) {
          _reply.send(['error', id, e.toString()]);
        }
      }
    } finally {
      _busy = false;
    }
  }

  String? _configure(Map<Object?, Object?> o) {
    // The network first: while it loads there are two copies of it, so the
    // hash and the threads' tables (20 to 40 MB each) had better come after.
    // Then whatever shrinks before whatever grows.
    final changes = <(String, Object?)>[
      if (o['hash'] case final int mb when mb < (_applied['Hash'] as int? ?? mb)) ('Hash', mb),
      ('EvalFile', o['evalFile']),
      ('Threads', o['threads']),
      ('Hash', o['hash']),
    ];
    for (final (name, value) in changes) {
      if (_applied[name] == value) continue;
      _channel.send('setoption name $name value $value');
      _applied[name] = value;
    }
    _channel.send('isready');
    String? error;
    _readUntil((l) {
      if (l.startsWith('info string ERROR')) error ??= l.substring(12);
      return l == 'readyok';
    });
    if (error != null) _applied.clear();
    return error;
  }

  /// Ends the UCI loop and waits for it: Stockfish frees the network, the
  /// hash and its threads on the way out.
  void _quit() {
    _channel.send('quit');
    try {
      while (true) {
        _channel.readLine();
      }
    } on EngineExitedException {
      _channel.dispose();
    }
  }

  Future<void> _search(int id, Map<String, Object?> r) async {
    if (_stopRequested.remove(id)) {
      _reply.send([
        'result',
        id,
        {'bestmove': null, 'lines': const <Object>[], 'stopped': true},
      ]);
      return;
    }
    final multiPv = r['multipv']! as int;
    final stream = r['stream']! as bool;
    final fen = r['fen']! as String;
    final moves = (r['moves']! as List).cast<String>();

    _applyStrength((r['strength'] as Map?)?.cast<String, Object?>());
    _channel.send('setoption name MultiPV value $multiPv');
    final position = StringBuffer(
      fen == 'startpos' ? 'position startpos' : 'position fen $fen',
    );
    if (moves.isNotEmpty) position.write(' moves ${moves.join(' ')}');
    _channel.send(position.toString());

    final go = StringBuffer('go');
    if (r['infinite'] == true) {
      go.write(' infinite');
    } else {
      if (r['depth'] != null) go.write(' depth ${r['depth']}');
      if (r['movetime'] != null) go.write(' movetime ${r['movetime']}');
      if (r['nodes'] != null) go.write(' nodes ${r['nodes']}');
    }
    _current = id;
    _channel.send(go.toString());

    final lines = <int, UciLine>{};
    var stopped = false;
    String? bestMove;
    var lastUpdate = DateTime.now();
    var dirty = false;
    var sinceYield = 0;

    while (true) {
      final line = _channel.readLine(timeoutMs: 4);
      if (line == null || ++sinceYield >= 48) {
        sinceYield = 0;
        // Let queued 'stop' messages arrive.
        await Future<void>.delayed(Duration.zero);
        if (_stopRequested.remove(id)) {
          _channel.send('stop');
          stopped = true;
        }
        if (line == null) continue;
      }
      if (line.startsWith('bestmove')) {
        bestMove = parseBestMove(line);
        break;
      }
      final info = parseInfoLine(line);
      if (info == null || info.multipv > multiPv) continue;
      final previous = lines[info.multipv];
      // Keep exact lines; accept a bound line only if nothing better exists.
      if (info.bound && previous != null && !previous.bound) continue;
      lines[info.multipv] = info;
      dirty = true;
      if (stream && DateTime.now().difference(lastUpdate).inMilliseconds >= 100) {
        lastUpdate = DateTime.now();
        dirty = false;
        _reply.send(['update', id, _ordered(lines)]);
      }
    }
    _current = null;
    _stopRequested.remove(id);
    if (stream && dirty) _reply.send(['update', id, _ordered(lines)]);
    _reply.send([
      'result',
      id,
      {'bestmove': bestMove, 'lines': _ordered(lines), 'stopped': stopped},
    ]);
  }

  void _applyStrength(Map<String, Object?>? s) {
    final wanted = (s?['elo'] as int?, s?['skill'] as int?);
    if (wanted == _strength) return;
    final (elo, skill) = wanted;
    for (final command in strengthCommands(elo: elo, skill: skill)) {
      _channel.send(command);
    }
    _strength = wanted;
  }

  List<Map<String, Object?>> _ordered(Map<int, UciLine> lines) {
    final keys = lines.keys.toList()..sort();
    return [for (final k in keys) lines[k]!.toJson()];
  }

  void _readUntil(bool Function(String line) done) {
    while (true) {
      final line = _channel.readLine(timeoutMs: 30000);
      if (line == null) throw StateError('Engine did not respond');
      if (done(line)) return;
    }
  }
}

/// The `setoption` commands for a strength: an Elo limit, a skill level,
/// or full strength when both are null.
List<String> strengthCommands({int? elo, int? skill}) => [
  'setoption name UCI_LimitStrength value ${elo != null}',
  if (elo != null) 'setoption name UCI_Elo value $elo',
  'setoption name Skill Level value ${skill ?? 20}',
];
