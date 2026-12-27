import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

/// Contact address sent in the User-Agent, as Chess.com asks of API
/// clients. Set it at build time: --dart-define=CONTACT_EMAIL=you@example.com
const contactEmail = String.fromEnvironment('CONTACT_EMAIL');
const userAgent = contactEmail == ''
    ? 'Hindsight/1.0 (chess game review app)'
    : 'Hindsight/1.0 (chess game review app; contact: $contactEmail)';

enum GameSite { chessCom, lichess }

/// A game in the "20 most recent" list.
class OnlineGame {
  const OnlineGame({
    required this.pgn,
    required this.white,
    required this.black,
    required this.whiteRating,
    required this.blackRating,
    required this.result,
    required this.endedAt,
    required this.timeControl,
  });

  final String pgn;
  final String white, black;
  final int? whiteRating, blackRating;
  final String result;
  final DateTime? endedAt;
  final String timeControl;
}

class OnlineGamesException implements Exception {
  OnlineGamesException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Read-only access to the public game APIs. Requests are made one at a
/// time; HTTP 429 backs off (Lichess asks for a full minute) and retries.
class OnlineGamesClient {
  OnlineGamesClient({http.Client? client, this.sleep = _defaultSleep}) : _client = client ?? http.Client();

  final http.Client _client;
  final Future<void> Function(Duration) sleep;

  static Future<void> _defaultSleep(Duration d) => Future<void>.delayed(d);

  Future<List<OnlineGame>> recentGames(GameSite site, String username, {int count = 20}) {
    final user = username.trim();
    if (user.isEmpty) throw OnlineGamesException('Enter a username.');
    return switch (site) {
      GameSite.chessCom => _chessCom(user, count),
      GameSite.lichess => _lichess(user, count),
    };
  }

  Future<http.Response> _get(
    Uri uri, {
    Map<String, String> headers = const {},
    Duration backoff = const Duration(seconds: 5),
  }) async {
    for (var attempt = 0; attempt < 4; attempt++) {
      final response = await _client
          .get(uri, headers: {'User-Agent': userAgent, ...headers})
          .timeout(const Duration(seconds: 30));
      if (response.statusCode != 429) return response;
      await sleep(backoff * (attempt + 1));
    }
    throw OnlineGamesException('The server is busy (rate limited). Try again in a minute.');
  }

  Future<List<OnlineGame>> _chessCom(String user, int count) async {
    final name = Uri.encodeComponent(user.toLowerCase());
    final archives = await _get(Uri.parse('https://api.chess.com/pub/player/$name/games/archives'));
    if (archives.statusCode == 404) throw OnlineGamesException('No Chess.com player named "$user".');
    if (archives.statusCode != 200) throw OnlineGamesException('Chess.com returned ${archives.statusCode}.');
    final urls = ((jsonDecode(archives.body) as Map)['archives'] as List? ?? const []).cast<String>();
    final games = <OnlineGame>[];
    // Newest month first, one request at a time, until we have enough.
    for (final url in urls.reversed) {
      final month = await _get(Uri.parse(url));
      if (month.statusCode != 200) continue;
      final list = ((jsonDecode(month.body) as Map)['games'] as List? ?? const []).cast<Map>();
      for (final g in list.reversed) {
        if (g['rules'] != 'chess' || g['pgn'] == null) continue;
        final white = (g['white'] as Map?) ?? const {};
        final black = (g['black'] as Map?) ?? const {};
        final pgn = g['pgn'] as String;
        games.add(
          OnlineGame(
            pgn: pgn,
            white: white['username'] as String? ?? 'White',
            black: black['username'] as String? ?? 'Black',
            whiteRating: white['rating'] as int?,
            blackRating: black['rating'] as int?,
            result: RegExp(r'\[Result "([^"]+)"\]').firstMatch(pgn)?.group(1) ?? '*',
            endedAt: g['end_time'] is int ? DateTime.fromMillisecondsSinceEpoch((g['end_time'] as int) * 1000) : null,
            timeControl: _capitalise(g['time_class'] as String? ?? ''),
          ),
        );
        if (games.length >= count) return games;
      }
    }
    return games;
  }

  Future<List<OnlineGame>> _lichess(String user, int count) async {
    final uri = Uri.parse(
      'https://lichess.org/api/games/user/${Uri.encodeComponent(user)}?max=$count&pgnInJson=true&clocks=true',
    );
    for (var attempt = 0; attempt < 4; attempt++) {
      final request = http.Request('GET', uri)
        ..headers.addAll({'User-Agent': userAgent, 'Accept': 'application/x-ndjson'});
      final response = await _client.send(request).timeout(const Duration(seconds: 30));
      if (response.statusCode == 429) {
        await response.stream.drain<void>();
        await sleep(Duration(minutes: 1) * (attempt + 1));
        continue;
      }
      if (response.statusCode == 404) throw OnlineGamesException('No Lichess player named "$user".');
      if (response.statusCode != 200) throw OnlineGamesException('Lichess returned ${response.statusCode}.');
      final games = <OnlineGame>[];
      // The response is NDJSON: one game per line, parsed as it streams in.
      await for (final line in response.stream.transform(utf8.decoder).transform(const LineSplitter())) {
        if (line.trim().isEmpty) continue;
        final g = jsonDecode(line) as Map;
        if (g['variant'] != 'standard' && g['variant'] != 'fromPosition') continue;
        final players = (g['players'] as Map?) ?? const {};
        final white = (players['white'] as Map?) ?? const {};
        final black = (players['black'] as Map?) ?? const {};
        final winner = g['winner'] as String?;
        final status = g['status'] as String?;
        games.add(
          OnlineGame(
            pgn: g['pgn'] as String? ?? '',
            white:
                ((white['user'] as Map?)?['name'] as String?) ??
                (white['aiLevel'] != null ? 'Stockfish level ${white['aiLevel']}' : 'White'),
            black:
                ((black['user'] as Map?)?['name'] as String?) ??
                (black['aiLevel'] != null ? 'Stockfish level ${black['aiLevel']}' : 'Black'),
            whiteRating: white['rating'] as int?,
            blackRating: black['rating'] as int?,
            result: winner == 'white'
                ? '1-0'
                : winner == 'black'
                ? '0-1'
                : (status == 'started' || status == 'created' ? '*' : '1/2-1/2'),
            endedAt: g['lastMoveAt'] is int ? DateTime.fromMillisecondsSinceEpoch(g['lastMoveAt'] as int) : null,
            timeControl: _capitalise(g['speed'] as String? ?? ''),
          ),
        );
      }
      return games;
    }
    throw OnlineGamesException('Lichess is busy (rate limited). Try again in a minute.');
  }

  static String _capitalise(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

  void close() => _client.close();
}
