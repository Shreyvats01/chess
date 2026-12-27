import 'dart:convert';
import 'dart:io' as io;

import 'package:review_core/review_core.dart';
import 'package:test/test.dart';

void main() {
  Map<String, Object?> baseJson() =>
      jsonDecode(io.File('../../assets/config/review_config.json').readAsStringSync()) as Map<String, Object?>;

  ReviewConfig withGameRating(void Function(Map<String, Object?> gr) edit) {
    final j = baseJson();
    edit(j['gameRating']! as Map<String, Object?>);
    return ReviewConfig.fromJson(j);
  }

  group('Game Rating parameters by scale and time control', () {
    final config = withGameRating((gr) {
      gr['byTimeControl'] = {
        'blitz': {
          'consistency': 0.6,
          'sensitivity': {'intercept': 0.25},
        },
      };
      gr['ratingScales'] = {
        'lichess': {
          'tempering': 0.4,
          'byTimeControl': {
            'blitz': {'consistency': 0.45},
          },
        },
      };
    }).gameRating;

    test('time-control overrides merge into the defaults', () {
      final blitz = config.forGame(scale: 'chesscom', category: 'blitz');
      expect(blitz.consistency, 0.6);
      expect(blitz.sIntercept, 0.25);
      expect(blitz.sSlope, config.sSlope, reason: 'nested maps merge key by key');
      expect(config.forGame(scale: 'chesscom', category: 'rapid').consistency, config.consistency);
    });

    test('a listed scale uses its own tables, not the defaults', () {
      final blitz = config.forGame(scale: 'lichess', category: 'blitz');
      expect(blitz.consistency, 0.45);
      expect(blitz.tempering, 0.4);
      expect(blitz.sIntercept, config.sIntercept, reason: "the default table's blitz row does not apply");
      final rapid = config.forGame(scale: 'lichess', category: 'rapid');
      expect(rapid.consistency, config.consistency);
      expect(rapid.tempering, 0.4);
    });

    test('unknown scales and categories fall back to the defaults', () {
      final g = config.forGame(scale: null, category: null);
      expect(g.consistency, config.consistency);
      expect(config.forGame(scale: 'fics', category: 'blitz').consistency, 0.6);
    });
  });

  group('time-control category', () {
    ImportedGame game(String site, String tc) => importPgn('[Site "$site"]\n[TimeControl "$tc"]\n\n1. e4 e5 *');

    test('Chess.com: rapid from 10 minutes, no classical', () {
      expect(game('Chess.com', '120+1').timeControlCategory, 'bullet');
      expect(game('Chess.com', '300+5').timeControlCategory, 'blitz');
      expect(game('Chess.com', '480').timeControlCategory, 'blitz');
      expect(game('Chess.com', '600').timeControlCategory, 'rapid');
      expect(game('Chess.com', '1800').timeControlCategory, 'rapid');
      expect(game('Chess.com', '1/86400').timeControlCategory, 'daily');
      expect(game('Chess.com', '600').ratingScale, 'chesscom');
    });

    test('Lichess and others: Lichess boundaries', () {
      expect(game('https://lichess.org/abcdefgh', '480').timeControlCategory, 'rapid');
      expect(game('https://lichess.org/abcdefgh', '1800').timeControlCategory, 'classical');
      expect(game('https://lichess.org/abcdefgh', '180+2').timeControlCategory, 'blitz');
      expect(game('https://lichess.org/abcdefgh', '60').ratingScale, 'lichess');
      expect(game('Club', '5400+30').ratingScale, isNull);
    });
  });
}
