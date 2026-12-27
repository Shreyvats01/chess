// A position from the player's own game, played on: judged by a scripted
// engine, against a scripted bot.
import 'dart:convert';

import 'package:dartchess/dartchess.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hindsight/coach/board_drill.dart';
import 'package:hindsight/coach/coach_service.dart';
import 'package:hindsight/coach/playout_controller.dart';
import 'package:hindsight/play/bot.dart';
import 'package:hindsight/play/position_judge.dart';
import 'package:review_core/review_core.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'scripted_play.dart';

NormalMove _m(String uci) => Move.parse(uci)! as NormalMove;

void main() {
  final curve = reviewConfig.winProbability;
  SavedPlayout? kept;

  PlayoutController make(PositionJudge judge, {PlayoutView? def, SavedPlayout? saved, Bot? bot}) => PlayoutController(
    def: def ?? playout(),
    judge: judge,
    bot: bot ?? PawnBot(),
    curve: curve,
    saved: saved,
    onSave: (s) => kept = s,
  );

  setUp(() => kept = null);

  test('a win kept to the last move is done, and nothing is left behind', () async {
    final c = make(ScriptedJudge(600));
    await c.begin();
    expect((c.status, c.message), (BoardDrillStatus.playing, 'Win it this time.'));
    for (final m in pushes) {
      expect(c.yourTurn, isTrue);
      await c.play(_m(m));
    }
    expect((c.status, c.success, c.moves, c.recordHints), (BoardDrillStatus.done, true, 12, 0));
    expect(c.summary, 'You kept the win for 12 moves. In the game you played g4.');
    expect(kept, isNull);
  });

  test('a slip stops play, says what answers it, and leaves a miss', () async {
    final c = make(ScriptedJudge(600, {'g2g4': 0, 'g2g4 a7a6': 600}));
    await c.begin();
    await c.play(_m('g2g4'));
    expect(c.status, BoardDrillStatus.slipped);
    expect(c.message, startsWith('That is the move from the game, and it lets the win go. The answer is '));
    expect(kept!.ucis, isEmpty);
    expect(kept!.missed, isTrue);
    c.takeBack();
    expect((c.status, c.moves, c.help, c.position.fen), (BoardDrillStatus.playing, 0, 1, startFen));
    for (final m in pushes) {
      await c.play(_m(m));
    }
    expect((c.status, c.success), (BoardDrillStatus.done, false));
    expect(c.summary, startsWith('Finished after a slip'));
  });

  test('an attempt ended after a slip names a better move', () async {
    final c = make(ScriptedJudge(600, {'a2a3 a7a6 h2h4': 100}));
    await c.begin();
    await c.play(_m('a2a3'));
    await c.play(_m('h2h4'));
    expect(c.message, startsWith('That lets the win go. The answer is '));
    await c.giveUp();
    expect((c.status, c.success, kept), (BoardDrillStatus.ended, false, null));
    expect(c.summary, contains('Better was '));
  });

  test('a win that fades is told, and gone at the end', () async {
    // Never fifteen points at once, but under eighty in the end.
    final c = make(ScriptedJudge(500, {'a2a3': 370, 'a2a3 a7a6 b2b3': 330}));
    await c.begin();
    await c.play(_m('a2a3'));
    expect(c.tone, DrillTone.neutral);
    await c.play(_m('b2b3'));
    expect((c.status, c.message), (BoardDrillStatus.playing, 'The win is getting thin.'));
    for (final m in pushes.skip(2)) {
      await c.play(_m(m));
    }
    expect((c.status, c.message, c.success), (BoardDrillStatus.ended, 'The win is gone.', false));
    // All of it, bit by bit, does not take twelve moves to see.
    final d = make(
      ScriptedJudge(500, {
        'a2a3': 380,
        'a2a3 a7a6 b2b3': 260,
        'a2a3 a7a6 b2b3 b7b6 c2c3': 150,
        'a2a3 a7a6 b2b3 b7b6 c2c3 c7c6 d2d3': 60,
        'a2a3 a7a6 b2b3 b7b6 c2c3 c7c6 d2d3 d7d6 e2e3': -40,
      }),
    );
    await d.begin();
    for (final m in pushes.take(5)) {
      await d.play(_m(m));
    }
    expect(d.status, BoardDrillStatus.slipped);
  });

  test('a game that was open is held, and a draw saves it', () async {
    final c = make(ScriptedJudge(0, {'a2a3': -100, 'a2a3 a7a6 b2b3': -600}), def: playout(goal: PlayoutGoal.hold));
    await c.begin();
    expect(c.message, 'Hold on this time.');
    await c.play(_m('a2a3'));
    expect((c.status, c.tone), (BoardDrillStatus.playing, DrillTone.neutral));
    await c.play(_m('b2b3'));
    expect(c.status, BoardDrillStatus.slipped);
    expect(c.message, startsWith('That loses. '));

    // The king takes the last piece: bare kings.
    final e = make(
      ScriptedJudge(0),
      def: playout(goal: PlayoutGoal.hold, fen: '8/8/8/4k3/8/8/4q3/4K3 w - - 0 1', played: 'e1f1'),
    );
    await e.begin();
    await e.play(_m('e1e2'));
    expect((e.status, e.success, e.message), (BoardDrillStatus.done, true, 'A draw. That saves it.'));
  });

  test('mate ends it at once, stalemate throws it away', () async {
    const fen = '7k/8/6K1/8/8/8/8/5Q2 w - - 0 1';
    final c = make(
      ScriptedJudge(1000),
      def: playout(fen: fen, played: 'f1f7'),
    );
    await c.begin();
    await c.play(_m('f1f8'));
    expect(
      (c.status, c.success, c.summary),
      (BoardDrillStatus.done, true, 'You won it in 1 move. In the game you played Qf7.'),
    );
    final d = make(
      ScriptedJudge(1000),
      def: playout(fen: fen, played: 'f1f7'),
    );
    await d.begin();
    await d.play(_m('f1f7'));
    expect((d.status, d.message), (BoardDrillStatus.slipped, 'Stalemate: the king has no move, so it is a draw.'));
  });

  test('left in the middle, it goes on from there', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final script = ScriptedJudge(600, {'a2a3 a7a6 b2b3 b7b6 h2h4': 0});
    final c = make(script);
    await c.begin();
    await c.play(_m('a2a3'));
    await c.showHint();
    await c.play(_m('b2b3'));
    await SavedPlayout.store(prefs, kept);
    c.dispose();

    final d = make(script, saved: SavedPlayout.load(prefs));
    await d.begin();
    expect((d.moves, d.help, d.missed, d.position.fen), (2, 1, false, c.position.fen));
    expect(d.message, 'Where you left it. Win it this time.');
    // Closing the app does not undo a slip.
    await d.play(_m('h2h4'));
    expect(d.status, BoardDrillStatus.slipped);
    await SavedPlayout.store(prefs, kept);
    final e = make(script, saved: SavedPlayout.load(prefs));
    await e.begin();
    expect((e.status, e.moves, e.missed), (BoardDrillStatus.playing, 2, true));
    expect((e.canTakeBack, e.position.fen), (true, c.position.fen));

    // What was saved is about another position, or cannot be read.
    for (final saved in [
      const SavedPlayout(id: 'playout:x:1', ucis: ['a2a3', 'a7a6']),
      const SavedPlayout(id: 'playout:g:41', ucis: ['a2a5']),
    ]) {
      final f = make(script, saved: saved);
      await f.begin();
      expect((f.status, f.moves), (BoardDrillStatus.playing, 0));
    }
    await prefs.setString(SavedPlayout.key, jsonEncode({'id': 3}));
    expect(SavedPlayout.load(prefs), isNull);
    await SavedPlayout.store(prefs, null);
    expect(prefs.containsKey(SavedPlayout.key), isFalse);
  });

  test('without an engine or a reply it says so', () async {
    final c = make(_NoJudge());
    await c.begin();
    expect(c.status, BoardDrillStatus.unavailable);
    final d = make(ScriptedJudge(600), bot: _NoBot());
    await d.begin();
    await d.play(_m('a2a3'));
    expect((d.status, d.busy), (BoardDrillStatus.unavailable, false));
  });
}

class _NoJudge extends ScriptedJudge {
  _NoJudge() : super(0);
  @override
  Future<PositionEval?> judge({
    required String startFen,
    required List<String> ucis,
    required Position position,
    required int depth,
    int multiPv = 1,
    int? movetimeMs,
  }) async => null;
}

class _NoBot extends PawnBot {
  @override
  Future<BotMove?> choose(BotTurn turn) async => null;
}
