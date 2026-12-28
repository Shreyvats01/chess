import 'package:dartchess/dartchess.dart';
import 'package:review_core/review_core.dart';

/// A move of a line in words: "Black's queen takes the knight on e5, with
/// check." [move] is in dartchess form (castling as king takes rook).
String moveInWords(Position before, NormalMove move) {
  final side = sideName(before.turn);
  final piece = before.board.pieceAt(move.from);
  final after = before.play(move);
  final end = after.isCheckmate
      ? ': checkmate.'
      : after.isStalemate
      ? ': stalemate.'
      : after.isCheck
      ? ', with check.'
      : '.';
  if (piece == null) return '';
  final target = before.board.pieceAt(move.to);
  if (piece.role == Role.king && target?.color == piece.color) {
    return '$side castles ${move.to.file.value > move.from.file.value ? 'kingside' : 'queenside'}$end';
  }
  final enPassant = piece.role == Role.pawn && target == null && move.from.file != move.to.file;
  final promotes = move.promotion == null ? '' : ' and becomes a ${roleName(move.promotion!)}';
  final what = enPassant
      ? 'takes the pawn in passing'
      : target != null
      ? 'takes the ${roleName(target.role)} on ${move.to.name}'
      : 'goes to ${move.to.name}';
  return '$side\'s ${roleName(piece.role)} $what$promotes$end';
}

/// What a line leaves, from the engine's evaluation of it.
String standingInWords(Eval eval) {
  if (eval.matingSide case final side?) return '${sideName(side)} mates by force.';
  final pawns = eval.pawnsFor(Side.white, mateCap: 20);
  final side = pawns > 0 ? 'White' : 'Black';
  return switch (pawns.abs()) {
    < 0.5 => 'The game stays level.',
    < 1.5 => '$side stands a little better.',
    < 3 => '$side is clearly better.',
    _ => '$side is winning.',
  };
}
