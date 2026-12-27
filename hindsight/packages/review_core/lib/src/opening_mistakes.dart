import 'package:dartchess/dartchess.dart';

import 'analysis.dart';
import 'classification.dart';
import 'config.dart';
import 'divider.dart';
import 'game.dart';
import 'openings.dart';
import 'reasons.dart';
import 'summary.dart';
import 'tactics.dart';

/// What kind of mistake an opening move was. The name is stored with the
/// player's repertoire: add kinds, but do not rename them.
enum OpeningMistakeKind {
  material('Lost material', 'Before you let go of a move, look at what your opponent can take after it.'),
  king('King left unsafe', 'Castle early, and leave the pawns in front of the king where they are.'),
  queen('Queen out too early', 'Bring out knights and bishops first. An early queen only gets chased around.'),
  repeat('Same piece twice', 'In the opening, move a new piece each time unless something can be won or lost.'),
  development('Slow development', 'Get the knights and bishops out and castle before anything else.'),
  centre('Centre given up', 'Put a pawn in the centre, and answer when your opponent takes space there.'),
  pawns('Weak pawns', 'A pawn that no other pawn can protect needs a piece to guard it for the whole game.'),
  passive('Passive piece', 'Put each piece where it reaches the most squares, and leave it there.'),
  other('Missed a better move', 'Learn the better move here: you will reach this position again.');

  const OpeningMistakeKind(this.label, this.advice);

  /// "Queen out too early".
  final String label;

  /// What to do the next time.
  final String advice;

  /// The kind stored as [name], or [other] for one this version lacks.
  static OpeningMistakeKind parse(String? name) => values.where((k) => k.name == name).firstOrNull ?? other;
}

/// A move that could have been played instead.
class OpeningOption {
  const OpeningOption({required this.uci, required this.san, this.loss, this.book = false});
  final String uci, san;

  /// Expected points it is behind the best move. Null when the engine did
  /// not look at it closely.
  final double? loss;

  /// Whether a named opening line goes this way.
  final bool book;
}

/// One of a player's costly moves in the opening of a game.
class OpeningMistake {
  const OpeningMistake({
    required this.ply,
    required this.uci,
    required this.san,
    required this.kind,
    required this.loss,
    required this.moveClass,
    required this.text,
    required this.options,
    required this.reply,
  });

  final int ply;
  final String uci;

  /// With its number: "3.Qh5".
  final String san;
  final OpeningMistakeKind kind;

  /// Expected points it cost.
  final double loss;
  final MoveClass moveClass;

  /// The review's words for it.
  final String text;

  /// What to play instead, the best first. Never empty.
  final List<OpeningOption> options;

  /// The engine's line after it (UCI), the opponent's reply first.
  final List<String> reply;
}

/// Plies looked at for opening mistakes: twelve moves each, as many as the
/// coach keeps of a game's opening.
const openingMistakePlies = 24;

/// A move that costs at least this much in the opening is worth knowing
/// about. Less than a mistake later in the game: the same position comes
/// back in game after game.
const openingMistakeLoss = 0.05;

/// The costly moves of [side] in the opening of a reviewed game, in order.
List<OpeningMistake> openingMistakes(
  ImportedGame game,
  GameReview review,
  GameAnalysis analysis,
  Side side, {
  required WinProbabilityConfig winProbability,
  OpeningBook? book,
}) {
  final out = <OpeningMistake>[];
  for (final m in review.moves) {
    if (m.side != side || m.ply > openingMistakePlies || m.phase != GamePhase.opening) continue;
    if (m.moveClass == MoveClass.book || m.moveClass == MoveClass.forced || m.epLoss < openingMistakeLoss) continue;
    final before = analysis.at(m.ply - 1);
    final best = before?.best;
    if (before == null || best == null || best.uci == m.uci) continue;
    final ply = game.plies[m.ply - 1];
    final reply = analysis.at(m.ply)?.best?.pv ?? const <String>[];
    out.add(
      OpeningMistake(
        ply: m.ply,
        uci: m.uci,
        san: ply.numberedSan,
        kind: openingMistakeKind(ply.before, ply.move, reply: reply, best: best.pv.isEmpty ? [best.uci] : best.pv),
        loss: m.epLoss,
        moveClass: m.moveClass,
        text: m.comment,
        options: openingOptions(
          ply.before,
          played: m.uci,
          analysis: [before, analysis.quick[m.ply - 1]].nonNulls,
          book: book?.movesFrom(epdOf(ply.before)) ?? const [],
          winProbability: winProbability,
        ),
        reply: reply,
      ),
    );
  }
  return out;
}

/// What to play at [position] instead of [played]: the engine's best move,
/// the others about as good, and the main moves of theory that the engine
/// has not looked at. The best first, at most [max].
///
/// Each of [analysis] is one look at the position, the most trusted first.
/// A move is compared with the best of the look that found it.
List<OpeningOption> openingOptions(
  Position position, {
  required String played,
  required Iterable<PositionEval> analysis,
  required WinProbabilityConfig winProbability,
  Iterable<BookMove> book = const [],
  double margin = openingMistakeLoss,
  int max = 4,
}) {
  final known = {for (final b in book) b.uci};
  final loss = <String, double>{};
  for (final look in analysis) {
    final best = look.best;
    if (best == null) continue;
    double ep(EngineLine l) =>
        l.eval.expectedPoints(position.turn, k: winProbability.k, cpClamp: winProbability.cpClamp);
    for (final l in look.lines) {
      final behind = ep(best) - ep(l);
      loss.putIfAbsent(l.uci, () => behind < 0 ? 0 : behind);
    }
  }
  String san(String uci) => sanOfUci(position, uci);
  final good = [
    for (final e in loss.entries)
      if (e.key != played && e.value < margin)
        OpeningOption(uci: e.key, san: san(e.key), loss: e.value, book: known.contains(e.key)),
  ];
  // The first look's best stays first; the sort is by loss, and stable.
  final order = {for (final (i, o) in good.indexed) o.uci: i};
  good.sort((a, b) {
    final byLoss = a.loss!.compareTo(b.loss!);
    return byLoss != 0 ? byLoss : order[a.uci]!.compareTo(order[b.uci]!);
  });
  final theory = [
    for (final b in mainMoves(book))
      if (b.uci != played && !loss.containsKey(b.uci)) OpeningOption(uci: b.uci, san: b.san, book: true),
  ];
  return [...good, ...theory].take(max).toList();
}

/// What kind of mistake [played] was in [before]. [reply] is the engine's
/// line after it and [best] the better line, both UCI; without them the
/// position alone has to tell.
OpeningMistakeKind openingMistakeKind(
  Position before,
  NormalMove played, {
  List<String> reply = const [],
  required List<String> best,
}) {
  if (best.isEmpty) return OpeningMistakeKind.other;
  final x = _Move(before, played, best.first);
  if (x.matedBy(reply)) return OpeningMistakeKind.king;
  return switch (whyWorse(before, played, reply, best)?.kind) {
    'material' || 'sacrifice' => OpeningMistakeKind.material,
    'king' || 'castling' => OpeningMistakeKind.king,
    _ when x.losesMaterial => OpeningMistakeKind.material,
    'development' => x.development,
    'pawns' when !x.givesUpCentre => OpeningMistakeKind.pawns,
    'passive' => OpeningMistakeKind.passive,
    _ when x.queenEarly => OpeningMistakeKind.queen,
    _ when x.givesUpCentre => OpeningMistakeKind.centre,
    _ when x.repeats => OpeningMistakeKind.repeat,
    _ => OpeningMistakeKind.other,
  };
}

class _Move {
  _Move(this.before, this.played, String best) : after = before.play(played), better = parseUciMove(before, best);

  final Position before, after;
  final NormalMove played;
  final NormalMove? better;

  Side get side => before.turn;
  Role get role => before.board.roleAt(played.from)!;

  /// The knights and bishops that have not moved yet.
  late final SquareSet atHome =
      (before.board.byRole(Role.knight) | before.board.byRole(Role.bishop)) &
      before.board.bySide(side) &
      SquareSet.fromRank(side == Side.white ? Rank.first : Rank.eighth);

  static final _centre = SquareSet.fromSquares(const [
    Square.c4,
    Square.d4,
    Square.e4,
    Square.c5,
    Square.d5,
    Square.e5,
  ]);

  /// The line ends in mate against the player.
  bool matedBy(List<String> line) {
    Position p = after;
    for (final u in line) {
      final m = parseUciMove(p, u);
      if (m == null) return false;
      p = p.play(m);
      if (p.isCheckmate) return p.turn == side;
    }
    return false;
  }

  /// Something can be taken after the move that the better one looks after.
  bool get losesMaterial {
    int net(NormalMove m) =>
        (hangingPieces(before.play(m), side, minValue: 1).firstOrNull?.loss ?? 0) - capturedValue(before, m);
    final b = better;
    return net(played) >= 1 && b != null && net(played) > net(b);
  }

  bool get queenEarly => role == Role.queen && atHome.size >= 3;

  /// A knight or bishop that was already out moves again while others wait.
  bool get repeats => (role == Role.knight || role == Role.bishop) && !atHome.has(played.from) && atHome.size >= 2;

  OpeningMistakeKind get development => switch (role) {
    Role.queen => OpeningMistakeKind.queen,
    Role.knight || Role.bishop => OpeningMistakeKind.repeat,
    _ => OpeningMistakeKind.development,
  };

  /// A central pawn move was better, and this one leaves the centre alone.
  bool get givesUpCentre {
    final b = better;
    if (b == null || before.board.roleAt(b.from) != Role.pawn || !_centre.has(b.to)) return false;
    return !(role == Role.pawn && _centre.has(played.to));
  }
}
