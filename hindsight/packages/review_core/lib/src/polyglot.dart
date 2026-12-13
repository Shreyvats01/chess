import 'dart:typed_data';

import 'package:dartchess/dartchess.dart';

import 'game.dart';
import 'openings.dart';
import 'polyglot_keys.dart';

/// Polyglot Zobrist key of [position] (as a 64-bit two's-complement int).
int polyglotKey(Position position) {
  var hi = 0, lo = 0;
  void mix(int index) {
    hi ^= polyglotRandomHi[index];
    lo ^= polyglotRandomLo[index];
  }

  final board = position.board;
  for (final (square, piece) in board.pieces) {
    final kind = 2 * _roleIndex(piece.role) + (piece.color == Side.white ? 1 : 0);
    mix(64 * kind + 8 * square.rank.value + square.file.value);
  }
  final castles = position.castles;
  if (castles.rookOf(Side.white, CastlingSide.king) != null) mix(768);
  if (castles.rookOf(Side.white, CastlingSide.queen) != null) mix(769);
  if (castles.rookOf(Side.black, CastlingSide.king) != null) mix(770);
  if (castles.rookOf(Side.black, CastlingSide.queen) != null) mix(771);
  // The en passant file counts only when a pawn of the side to move stands
  // beside the pawn that just advanced two squares.
  final ep = position.epSquare;
  if (ep != null) {
    final pawnRank = position.turn == Side.white ? 4 : 3;
    for (final df in const [-1, 1]) {
      final f = ep.file.value + df;
      if (f < 0 || f > 7) continue;
      final p = board.pieceAt(Square.fromCoords(File(f), Rank(pawnRank)));
      if (p != null && p.role == Role.pawn && p.color == position.turn) {
        mix(772 + ep.file.value);
        break;
      }
    }
  }
  if (position.turn == Side.white) mix(780);
  return (hi << 32) | lo;
}

// Polyglot orders pieces pawn, knight, bishop, rook, queen, king.
int _roleIndex(Role role) => switch (role) {
  Role.pawn => 0,
  Role.knight => 1,
  Role.bishop => 2,
  Role.rook => 3,
  Role.queen => 4,
  Role.king => 5,
};

/// One move of a Polyglot book entry.
class PolyglotMove {
  const PolyglotMove(this.uci, this.weight);

  /// Standard UCI (castling as e1g1).
  final String uci;
  final int weight;
}

/// A Polyglot opening book (.bin): 16-byte big-endian entries sorted by key.
class PolyglotBook {
  PolyglotBook(this._data);

  final ByteData _data;

  int get length => _data.lengthInBytes ~/ 16;

  int _key(int i) => _data.getUint32(i * 16) << 32 | _data.getUint32(i * 16 + 4);

  /// Moves listed for [position], highest weight first.
  List<PolyglotMove> movesFor(Position position) {
    final key = polyglotKey(position);
    // Keys are unsigned in the file; compare as unsigned via a bias.
    int cmp(int a, int b) => (a ^ _signBit).compareTo(b ^ _signBit);
    var lo = 0, hi = length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (cmp(_key(mid), key) < 0) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    final out = <PolyglotMove>[];
    for (var i = lo; i < length && _key(i) == key; i++) {
      final raw = _data.getUint16(i * 16 + 8);
      final weight = _data.getUint16(i * 16 + 10);
      final uci = _decode(position, raw);
      if (uci != null) out.add(PolyglotMove(uci, weight));
    }
    out.sort((a, b) => b.weight.compareTo(a.weight));
    return out;
  }

  static const _signBit = 1 << 63;

  static String? _decode(Position position, int raw) {
    final to = Square(raw & 63);
    final from = Square((raw >> 6) & 63);
    final promo = (raw >> 12) & 7;
    const roles = [null, Role.knight, Role.bishop, Role.rook, Role.queen];
    final move = NormalMove(from: from, to: to, promotion: promo < roles.length ? roles[promo] : null);
    // Polyglot writes castling as king-takes-rook, as dartchess does.
    if (!position.isLegal(move)) return null;
    return standardUci(position, move);
  }

  /// Builds the book view a review needs for one game: a position after
  /// ply k is in book when the Polyglot book lists the played move from
  /// position k − 1. Opening names still come from [names].
  MemoryOpeningBook subsetForGame(ImportedGame game, OpeningBook names, {required int minGames}) {
    final games = <String, int>{};
    final moves = <String, List<BookMove>>{};
    final openings = <String, OpeningName>{};
    for (var k = 0; k <= game.plies.length; k++) {
      final pos = game.positions[k];
      final epd = epdOf(pos);
      final name = names.opening(epd);
      if (name != null) openings[epd] = name;
      final listed = movesFor(pos);
      if (listed.isEmpty) continue;
      moves[epd] = [
        for (final m in listed)
          BookMove(uci: m.uci, san: sanOfUci(pos, m.uci), games: m.weight),
      ];
      if (k < game.plies.length) {
        final played = game.plies[k].uci;
        final hit = listed.where((m) => m.uci == played && m.weight > 0).firstOrNull;
        if (hit != null) games[epdOf(game.positions[k + 1])] = minGames + hit.weight;
      }
    }
    return MemoryOpeningBook(games: games, openings: openings, moves: moves);
  }
}
