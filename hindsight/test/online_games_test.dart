import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/data/online_games.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _pgn = '[Event "Live Chess"]\n[White "alice"]\n[Black "bob"]\n[Result "0-1"]\n\n1. f3 e5 2. g4 Qh4# 0-1\n';

void main() {
  group('Chess.com', () {
    test('reads archives newest first, one request at a time, and skips variants', () async {
      final requested = <String>[];
      var inFlight = 0;
      final client = MockClient((request) async {
        inFlight++;
        expect(inFlight, 1, reason: 'requests must be serial');
        requested.add(request.url.toString());
        expect(request.headers['User-Agent'], startsWith('Hindsight/'));
        await Future<void>.delayed(Duration.zero);
        inFlight--;
        final path = request.url.path;
        if (path.endsWith('/games/archives')) {
          return http.Response(
            jsonEncode({
              'archives': [
                'https://api.chess.com/pub/player/alice/games/2026/11',
                'https://api.chess.com/pub/player/alice/games/2026/12',
              ],
            }),
            200,
          );
        }
        if (path.endsWith('/2026/12')) {
          return http.Response(
            jsonEncode({
              'games': [
                _chessComGame(endTime: 1765000000, timeClass: 'blitz'),
                {..._chessComGame(endTime: 1765000100, timeClass: 'blitz'), 'rules': 'chess960'},
                _chessComGame(endTime: 1765000200, timeClass: 'rapid'),
              ],
            }),
            200,
          );
        }
        return http.Response(
          jsonEncode({
            'games': [_chessComGame(endTime: 1762000000, timeClass: 'daily')],
          }),
          200,
        );
      });

      final games = await OnlineGamesClient(client: client).recentGames(GameSite.chessCom, ' Alice ', count: 3);

      expect(requested.first, 'https://api.chess.com/pub/player/alice/games/archives');
      expect(requested[1], endsWith('/2026/12'));
      expect(requested[2], endsWith('/2026/11'));
      expect(games.map((g) => g.timeControl), ['Rapid', 'Blitz', 'Daily']);
      expect(games.first.white, 'alice');
      expect(games.first.blackRating, 1510);
      expect(games.first.result, '0-1');
      expect(games.first.endedAt, DateTime.fromMillisecondsSinceEpoch(1765000200 * 1000));
    });

    test('stops fetching archives once it has enough games', () async {
      final requested = <String>[];
      final client = MockClient((request) async {
        requested.add(request.url.path);
        if (request.url.path.endsWith('/archives')) {
          return http.Response(
            jsonEncode({
              'archives': ['https://x/2026/10', 'https://x/2026/11', 'https://x/2026/12'],
            }),
            200,
          );
        }
        return http.Response(
          jsonEncode({'games': List.generate(25, (i) => _chessComGame(endTime: i, timeClass: 'bullet'))}),
          200,
        );
      });
      final games = await OnlineGamesClient(client: client).recentGames(GameSite.chessCom, 'alice');
      expect(games, hasLength(20));
      expect(requested, hasLength(2));
    });

    test('backs off and retries on HTTP 429', () async {
      var calls = 0;
      final sleeps = <Duration>[];
      final client = MockClient((request) async {
        calls++;
        if (calls == 1) return http.Response('slow down', 429);
        if (request.url.path.endsWith('/archives')) return http.Response(jsonEncode({'archives': <String>[]}), 200);
        return http.Response('{}', 200);
      });
      final games = await OnlineGamesClient(
        client: client,
        sleep: (d) async => sleeps.add(d),
      ).recentGames(GameSite.chessCom, 'alice');
      expect(games, isEmpty);
      expect(calls, 2);
      expect(sleeps, hasLength(1));
    });

    test('a missing player is reported by name', () async {
      final client = MockClient((_) async => http.Response('{}', 404));
      expect(
        () => OnlineGamesClient(client: client).recentGames(GameSite.chessCom, 'nobody'),
        throwsA(isA<OnlineGamesException>().having((e) => e.message, 'message', contains('"nobody"'))),
      );
    });
  });

  group('Lichess', () {
    test('streams NDJSON with the documented query and Accept header', () async {
      late http.BaseRequest seen;
      final client = MockClient.streaming((request, _) async {
        seen = request;
        final lines = [
          _lichessGame(winner: 'black', speed: 'blitz', lastMoveAt: 1765000000000),
          '',
          _lichessGame(winner: null, status: 'draw', speed: 'classical', variant: 'fromPosition'),
          _lichessGame(winner: 'white', speed: 'blitz', variant: 'atomic'),
          _lichessGame(winner: 'white', speed: 'rapid', blackAi: 3),
        ];
        // Split mid-line to check the parser buffers across chunks.
        final bytes = utf8.encode(lines.join('\n'));
        final chunks = [bytes.sublist(0, 37), bytes.sublist(37)];
        return http.StreamedResponse(Stream.fromIterable(chunks), 200);
      });

      final games = await OnlineGamesClient(client: client).recentGames(GameSite.lichess, 'alice');

      expect(seen.url.toString(), 'https://lichess.org/api/games/user/alice?max=20&pgnInJson=true&clocks=true');
      expect(seen.headers['Accept'], 'application/x-ndjson');
      expect(games.map((g) => g.result), ['0-1', '1/2-1/2', '1-0']);
      expect(games.map((g) => g.timeControl), ['Blitz', 'Classical', 'Rapid']);
      expect(games[2].black, 'Stockfish level 3');
      expect(games.first.pgn, _pgn);
      expect(games.first.endedAt, DateTime.fromMillisecondsSinceEpoch(1765000000000));
    });

    test('waits a minute after HTTP 429 before retrying', () async {
      var calls = 0;
      final sleeps = <Duration>[];
      final client = MockClient.streaming((request, _) async {
        calls++;
        if (calls == 1) return http.StreamedResponse(Stream.value(utf8.encode('busy')), 429);
        return http.StreamedResponse(Stream.value(utf8.encode(_lichessGame(winner: 'white', speed: 'blitz'))), 200);
      });
      final games = await OnlineGamesClient(
        client: client,
        sleep: (d) async => sleeps.add(d),
      ).recentGames(GameSite.lichess, 'alice');
      expect(games, hasLength(1));
      expect(sleeps, [const Duration(minutes: 1)]);
    });
  });

  test('an empty username is rejected before any request', () {
    final client = MockClient((_) async => fail('no request expected'));
    expect(
      () => OnlineGamesClient(client: client).recentGames(GameSite.lichess, '  '),
      throwsA(isA<OnlineGamesException>()),
    );
  });

  test('the User-Agent names the app and no personal address unless one is configured', () {
    expect(userAgent, startsWith('Hindsight/1.0'));
    if (contactEmail.isEmpty) expect(userAgent, isNot(contains('@')));
  });
}

Map<String, Object?> _chessComGame({required int endTime, required String timeClass}) => {
  'url': 'https://www.chess.com/game/live/1',
  'pgn': _pgn,
  'end_time': endTime,
  'time_class': timeClass,
  'rules': 'chess',
  'white': {'username': 'alice', 'rating': 1500, 'result': 'checkmated'},
  'black': {'username': 'bob', 'rating': 1510, 'result': 'win'},
};

String _lichessGame({
  required String? winner,
  required String speed,
  String status = 'mate',
  String variant = 'standard',
  int lastMoveAt = 1764000000000,
  int? blackAi,
}) => jsonEncode({
  'id': 'abcdefgh',
  'variant': variant,
  'speed': speed,
  'status': status,
  'winner': ?winner,
  'lastMoveAt': lastMoveAt,
  'players': {
    'white': {
      'user': {'name': 'alice'},
      'rating': 1500,
    },
    'black': blackAi != null
        ? {'aiLevel': blackAi}
        : {
            'user': {'name': 'bob'},
            'rating': 1510,
          },
  },
  'pgn': _pgn,
});
