// Port of Divider.scala from lichess-org/scalachess (MIT License,
// Copyright (c) 2012-2014 Thibault Duplessis):
// https://github.com/lichess-org/scalachess/blob/master/core/src/main/scala/Divider.scala

import 'package:dartchess/dartchess.dart';

import 'config.dart';

/// Phase split in plies, as Lichess's `division`: the middlegame starts at
/// position index [middle] and the endgame at [end] (null when the game
/// never reaches the phase). Index i is the position after i plies.
class Division {
  const Division({this.middle, this.end, required this.plies});

  final int? middle;
  final int? end;
  final int plies;

  Map<String, Object?> toJson() => {'middle': middle, 'end': end, 'plies': plies};

  static Division fromJson(Map<String, Object?> j) => Division(
    middle: j['middle'] as int?,
    end: j['end'] as int?,
    plies: j['plies']! as int,
  );

  @override
  String toString() => 'Division(middle: $middle, end: $end, plies: $plies)';
}

/// Lichess's Divider over the boards of P0 … Pn.
Division divide(List<Board> boards, PhaseConfig c) {
  int? midGame;
  for (var i = 0; i < boards.length; i++) {
    final b = boards[i];
    if (majorsAndMinors(b) <= c.middlegameMajorsMinorsMax ||
        backrankSparse(b, c.backrankSparseBelow) ||
        mixedness(b) > c.mixednessAbove) {
      midGame = i;
      break;
    }
  }
  int? endGame;
  if (midGame != null) {
    for (var i = 0; i < boards.length; i++) {
      if (majorsAndMinors(boards[i]) <= c.endgameMajorsMinorsMax) {
        endGame = i;
        break;
      }
    }
  }
  final middle = (midGame != null && (endGame == null || midGame < endGame)) ? midGame : null;
  return Division(middle: middle, end: endGame, plies: boards.length);
}

/// Queens, rooks, bishops and knights of both sides.
int majorsAndMinors(Board board) =>
    board.occupied.diff(board.kings | board.pawns).size;

/// Fewer than [below] white pieces on rank 1, or black pieces on rank 8:
/// pieces have been developed.
bool backrankSparse(Board board, [int below = 4]) =>
    (SquareSet.firstRank & board.white).size < below ||
    (SquareSet.eighthRank & board.black).size < below;

/// Score of one 2×2 region at height [y] (1 = ranks 1–2 … 7 = ranks 7–8)
/// holding [white] white and [black] black pieces.
int mixednessScore(int y, int white, int black) {
  switch (white) {
    case 0:
      switch (black) {
        case 1:
          return 1 + y;
        case 2:
          return y < 6 ? 2 + (6 - y) : 0;
        case 3:
          return y < 7 ? 3 + (7 - y) : 0;
        case 4:
          return y < 7 ? 3 + (7 - y) : 0;
        default:
          return 0;
      }
    case 1:
      switch (black) {
        case 0:
          return 1 + (8 - y);
        case 1:
          return 5 + (4 - y).abs();
        case 2:
          return 4 + (7 - y);
        case 3:
          return 5 + (7 - y);
        default:
          return 0;
      }
    case 2:
      switch (black) {
        case 0:
          return y > 2 ? 2 + (y - 2) : 0;
        case 1:
          return 4 + (y - 1);
        case 2:
          return 7;
        default:
          return 0;
      }
    case 3:
      switch (black) {
        case 0:
          return y > 1 ? 3 + (y - 1) : 0;
        case 1:
          return 5 + (y - 1);
        default:
          return 0;
      }
    case 4:
      switch (black) {
        case 0:
          return y > 1 ? 3 + (y - 1) : 0; // group of 4 on the home row = 0
        default:
          return 0;
      }
    default:
      return 0;
  }
}

final List<SquareSet> _regions = [
  for (var y = 0; y <= 6; y++)
    for (var x = 0; x <= 6; x++) SquareSet(0x0303 << (x + 8 * y)),
];

/// Sum of [mixednessScore] over the 49 overlapping 2×2 regions.
int mixedness(Board board) {
  var acc = 0;
  for (var i = 0; i < _regions.length; i++) {
    final region = _regions[i];
    final y = i ~/ 7 + 1;
    acc += mixednessScore(y, (board.white & region).size, (board.black & region).size);
  }
  return acc;
}

/// The phase a move belongs to.
enum GamePhase {
  opening('Opening'),
  middlegame('Middlegame'),
  endgame('Endgame');

  const GamePhase(this.label);
  final String label;
}

/// Phase boundaries used by the review: Lichess's Divider, with the opening
/// extended to the end of theory. A move at ply k (1-based) is in the
/// endgame when k ≥ [end], else in the middlegame when k ≥ [middle], else in
/// the opening. Missing phases are null.
class PhaseSplit {
  const PhaseSplit({this.middle, this.end, required this.division});

  final int? middle;
  final int? end;

  /// Lichess's unmodified split, kept for testing against its `division`.
  final Division division;

  GamePhase phaseOf(int ply) {
    if (end != null && ply >= end!) return GamePhase.endgame;
    if (middle != null && ply >= middle!) return GamePhase.middlegame;
    return GamePhase.opening;
  }

  bool has(GamePhase phase) => switch (phase) {
    GamePhase.opening => true,
    GamePhase.middlegame => middle != null && (end == null || middle! < end!),
    GamePhase.endgame => end != null,
  };

  /// Applies the two extensions: the middlegame starts no earlier than the
  /// first non-book ply (capped at the endgame start), and a game that never
  /// reaches a boundary has no such phase.
  factory PhaseSplit.extend(Division d, {required int? firstNonBookPly}) {
    final divMiddle = d.middle;
    if (divMiddle == null) return PhaseSplit(end: d.end, division: d);
    var middle = divMiddle;
    final theoryEnd = firstNonBookPly ?? d.plies;
    if (theoryEnd > middle) middle = theoryEnd;
    // Capped at the endgame start: middle == end leaves no middlegame.
    if (d.end != null && middle > d.end!) middle = d.end!;
    if (middle >= d.plies) return PhaseSplit(end: d.end, division: d);
    return PhaseSplit(middle: middle, end: d.end, division: d);
  }

  Map<String, Object?> toJson() => {'middle': middle, 'end': end, 'division': division.toJson()};

  static PhaseSplit fromJson(Map<String, Object?> j) => PhaseSplit(
    middle: j['middle'] as int?,
    end: j['end'] as int?,
    division: Division.fromJson((j['division']! as Map).cast()),
  );
}
