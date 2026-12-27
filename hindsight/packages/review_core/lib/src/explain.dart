import 'package:dartchess/dartchess.dart';

import 'analysis.dart';
import 'classification.dart';
import 'eval.dart';
import 'game.dart';
import 'reasons.dart';
import 'tactics.dart';

/// The pattern a coach comment is about, for training. Set when a detector
/// recognised one; the coach groups mistakes by it.
enum Motif {
  mate,
  hanging,
  missedMaterial,
  fork,
  pin,
  skewer,
  backRank,
  simplification;

  static Motif? parse(String? name) {
    for (final m in values) {
      if (m.name == name) return m;
    }
    return null;
  }
}

/// A coach comment for one move.
class Explanation {
  const Explanation({required this.headline, required this.detail, this.phrase, this.motif});

  /// "Nf3 is a blunder".
  final String headline;

  /// One or two sentences that say why.
  final String detail;

  /// Short past-tense phrase for summaries ("hung the knight"), if a
  /// detector produced one.
  final String? phrase;

  /// What the comment is about, if a detector named a pattern.
  final Motif? motif;

  String get text => detail.isEmpty ? '$headline.' : '$headline. $detail';
}

/// Inputs for [explainMove].
class ExplainInput {
  const ExplainInput({
    required this.ply,
    required this.moveClass,
    required this.before,
    required this.after,
    required this.evalBefore,
    required this.evalAfter,
    required this.epBefore,
    required this.epAfter,
    this.sacrifice,
    this.greatReason,
    this.previous,
    this.previousClass,
    this.openingName,
  });

  final GamePly ply;
  final MoveClass moveClass;

  /// Engine verdicts on the positions before and after the move.
  final PositionEval before;
  final PositionEval after;

  /// White's point of view.
  final Eval evalBefore, evalAfter;

  /// Mover's point of view.
  final double epBefore, epAfter;
  final Sacrifice? sacrifice;
  final String? greatReason;

  /// The opponent's previous move and its class.
  final GamePly? previous;
  final MoveClass? previousClass;

  /// Opening name at this point, for Book moves.
  final String? openingName;
}

String _piece(Role role, Square square) => '${roleName(role)} on ${square.name}';

String _list(List<String> items) {
  if (items.length <= 1) return items.join();
  return '${items.sublist(0, items.length - 1).join(', ')} and ${items.last}';
}

String _article(String word) => RegExp(r'^[aeiou]').hasMatch(word) ? 'an' : 'a';

/// Builds the coach comment: the first detector that fires wins (mate,
/// hanging piece, missed material, fork, pin/skewer, back rank,
/// simplification, what differs between the two lines, then a plain
/// description of the eval change).
Explanation explainMove(ExplainInput x) {
  final san = x.ply.san;
  final cls = x.moveClass;
  final headline = switch (cls) {
    MoveClass.forced => '$san is forced',
    MoveClass.brilliant => '$san is brilliant',
    _ => '$san is ${cls.article}',
  };

  if (cls == MoveClass.book) {
    final name = x.openingName;
    return Explanation(
      headline: name == null ? headline : '$headline in the $name',
      detail: '',
    );
  }
  if (cls == MoveClass.forced) {
    return Explanation(headline: headline, detail: 'It was the only legal move.');
  }

  final d = _Detectors(x);
  Motif? motif;
  (String, String?)? named(Motif m, (String, String?)? r) {
    if (r != null) motif = m;
    return r;
  }

  final found = named(Motif.mate, d.mate()) ??
      named(Motif.hanging, d.hanging()) ??
      named(Motif.missedMaterial, d.missedMaterial()) ??
      named(Motif.fork, d.fork()) ??
      named(Motif.pin, d.lineTactics()) ??
      named(Motif.backRank, d.backRank()) ??
      named(Motif.simplification, d.simplification()) ??
      d.comparison() ??
      d.fallback();
  // Line tactics are pins or skewers; the comment says which.
  if (motif == Motif.pin && !found.$1.contains('pin')) motif = Motif.skewer;
  return Explanation(headline: headline, detail: found.$1, phrase: found.$2, motif: motif);
}

class _Detectors {
  _Detectors(this.x)
    : mover = x.ply.side,
      opp = x.ply.side.opposite,
      bestUci = x.before.best?.uci,
      replyUci = x.after.best?.uci;

  final ExplainInput x;
  final Side mover, opp;
  final String? bestUci;
  final String? replyUci;

  Position get before => x.ply.before;
  Position get after => x.ply.after;
  bool get playedBest => bestUci != null && bestUci == x.ply.uci;
  bool get isError => x.moveClass.isError;
  bool get isGood => const {
    MoveClass.brilliant,
    MoveClass.great,
    MoveClass.best,
    MoveClass.excellent,
  }.contains(x.moveClass);

  String? get bestSan => bestUci == null ? null : sanOfUci(before, bestUci!);
  String? get replySan => replyUci == null ? null : sanOfUci(after, replyUci!);

  /// Best line from the position before, numbered, up to [plies].
  String bestLine([int plies = 4]) =>
      numberedLine(before, sanLine(before, x.before.best?.pv ?? const [], max: plies));

  /// Opponent's best line after the played move.
  String replyLine([int plies = 4]) =>
      numberedLine(after, sanLine(after, x.after.best?.pv ?? const [], max: plies));

  // 1. Mate -----------------------------------------------------------------
  (String, String?)? mate() {
    if (after.isCheckmate) return ('It delivers checkmate.', 'delivered mate');
    final eb = x.evalBefore, ea = x.evalAfter;
    final oppMatesAfter = ea.isMate && ea.matingSide == opp;
    final oppMatedBefore = eb.isMate && eb.matingSide == opp;
    if (oppMatesAfter && !oppMatedBefore) {
      final n = ea.mate!.abs();
      final reply = replySan;
      if (n == 1 && reply != null) return ('It allows $reply.', 'allowed mate');
      return (
        'It allows a forced mate in $n${reply == null ? '' : ', starting with $reply'}.',
        'allowed mate',
      );
    }
    final moverMatesBefore = eb.isMate && eb.matingSide == mover && eb.mate != 0;
    final moverMatesAfter = ea.isMate && ea.matingSide == mover;
    if (moverMatesBefore && !moverMatesAfter) {
      final n = eb.mate!.abs();
      return ('It misses a forced mate in $n: ${bestLine(2 * n - 1)}.', 'missed mate');
    }
    if (moverMatesAfter && (isGood || playedBest)) {
      final n = ea.mate!.abs();
      if (n > 0 && n <= 6) {
        return ('It forces mate in $n.', null);
      }
    }
    return null;
  }

  // 2. Hanging piece ----------------------------------------------------------
  (String, String?)? hanging() {
    if (x.moveClass == MoveClass.brilliant && x.sacrifice != null) {
      final s = x.sacrifice!;
      final line = replyLine(5);
      return (
        'It sacrifices the ${_piece(s.role, s.square)}${line.isEmpty ? '' : '; the critical line is $line'}.',
        'sacrificed the ${roleName(s.role)}',
      );
    }
    if (!isError || replyUci == null) return null;
    final reply = parseUciMove(after, replyUci!);
    if (reply == null) return null;
    final victim = after.board.pieceAt(reply.to);
    if (victim == null || victim.color != mover || victim.role == Role.king) return null;
    final gain = seeCapture(after.board, reply.from, reply.to);
    if (gain <= 0) return null;
    final capturer = after.board.roleAt(reply.from)!;
    final exchange = victim.role == Role.rook &&
        (capturer == Role.knight || capturer == Role.bishop) &&
        gain <= 2;
    final phrase = exchange ? 'gave up the exchange' : 'hung the ${roleName(victim.role)}';
    final what = exchange
        ? 'It gives up the exchange: ${replySan!} wins the ${_piece(victim.role, reply.to)}.'
        : 'It leaves the ${_piece(victim.role, reply.to)} hanging; ${sideName(opp)} can take it with ${replySan!}.';
    return (what, phrase);
  }

  // 3. Missed win of material -------------------------------------------------
  (String, String?)? missedMaterial() {
    if (playedBest || bestUci == null) return null;
    final best = parseUciMove(before, bestUci!);
    if (best == null) return null;
    final victim = before.board.pieceAt(best.to);
    if (victim == null || victim.color != opp) return null;
    final gain = seeCapture(before.board, best.from, best.to);
    if (gain < 2) return null;
    final bs = bestSan!;
    final hungByOpponent = x.previous != null &&
        (x.previous!.move.to == best.to ||
            (x.previousClass?.isError ?? false));
    if (hungByOpponent && x.moveClass == MoveClass.miss) {
      return (
        '${sideName(opp)} just hung the ${roleName(victim.role)}; $bs wins it.',
        'missed $bs',
      );
    }
    if (!isError && x.moveClass != MoveClass.good) return null;
    return ('$bs was stronger, winning the ${_piece(victim.role, best.to)}.', 'missed $bs');
  }

  // 4. Fork or double attack --------------------------------------------------
  (String, String?)? fork() {
    String describe(List<(Square, Role)> t) =>
        _list([for (final (sq, r) in t.take(2)) 'the ${_piece(r, sq)}']);

    if (isError && replyUci != null) {
      final reply = parseUciMove(after, replyUci!);
      if (reply != null) {
        final pos = after.play(reply);
        final targets = forkTargets(pos, reply.to);
        if (targets.isNotEmpty) {
          return ('It allows ${replySan!}, forking ${describe(targets)}.', 'allowed a fork');
        }
      }
    }
    if (!playedBest && bestUci != null && (isError || x.moveClass == MoveClass.good)) {
      final best = parseUciMove(before, bestUci!);
      if (best != null) {
        final pos = before.play(best);
        final targets = forkTargets(pos, best.to);
        if (targets.isNotEmpty) {
          return ('${bestSan!} was stronger, forking ${describe(targets)}.', 'missed a fork');
        }
      }
    }
    if (isGood) {
      final to = _landing(before, x.ply.move);
      final targets = forkTargets(after, to);
      if (targets.isNotEmpty) return ('It forks ${describe(targets)}.', null);
      final attacked = notableAttacks(after, to);
      if (attacked.length >= 2) {
        final names = [
          for (final (sq, r) in attacked.take(2))
            r == Role.pawn ? 'the weak ${sq.name} pawn' : 'the ${roleName(r)}',
        ];
        return ('It attacks ${_list(names)}.', null);
      }
    }
    return null;
  }

  // 5. Pin or skewer ----------------------------------------------------------
  (String, String?)? lineTactics() {
    String describe(LineTactic t) => t.isPin
        ? 'pinning the ${_piece(t.frontRole, t.front)} to the ${roleName(t.backRole)}'
        : 'skewering the ${_piece(t.frontRole, t.front)} and the ${roleName(t.backRole)} behind it';

    if (isError && replyUci != null) {
      final reply = parseUciMove(after, replyUci!);
      if (reply != null) {
        final t = lineTactic(after.play(reply), reply.to);
        if (t != null) return ('It allows ${replySan!}, ${describe(t)}.', 'allowed a ${t.isPin ? 'pin' : 'skewer'}');
      }
    }
    if (!playedBest && bestUci != null && (isError || x.moveClass == MoveClass.good)) {
      final best = parseUciMove(before, bestUci!);
      if (best != null) {
        final t = lineTactic(before.play(best), best.to);
        if (t != null) return ('${bestSan!} was stronger, ${describe(t)}.', 'missed a ${t.isPin ? 'pin' : 'skewer'}');
      }
    }
    if (isGood) {
      final t = lineTactic(after, _landing(before, x.ply.move));
      if (t != null) {
        final text = describe(t);
        return ('It ${text.replaceFirst('pinning', 'pins').replaceFirst('skewering', 'skewers')}.', null);
      }
    }
    return null;
  }

  // 6. Back-rank weakness -----------------------------------------------------
  (String, String?)? backRank() {
    if (isError) {
      final mateMove = _backRankMateIn(after, x.after.best?.pv ?? const []);
      if (mateMove != null) {
        return (
          'It weakens the back rank: ${sideName(opp)} can follow up with ${replyLine(6)}.',
          'neglected the back rank',
        );
      }
    }
    if (!playedBest && bestUci != null && !isGood) {
      final mateMove = _backRankMateIn(before, x.before.best?.pv ?? const []);
      if (mateMove != null) {
        return (
          '${sideName(opp)}\'s back rank was weak: ${bestLine(6)}.',
          'missed a back-rank mate',
        );
      }
    }
    return null;
  }

  String? _backRankMateIn(Position start, List<String> pv) {
    var p = start;
    for (final u in pv) {
      final m = parseUciMove(p, u);
      if (m == null) return null;
      p = p.play(m);
      if (isBackRankMate(p)) return u;
    }
    return null;
  }

  // 7. Simplification ---------------------------------------------------------
  (String, String?)? simplification() {
    final captured = capturedValue(before, x.ply.move);
    if (captured < 3 || replyUci == null) return null;
    final reply = parseUciMove(after, replyUci!);
    if (reply == null || reply.to != _landing(before, x.ply.move)) return null;
    final lost = pieceValue(after.board.roleAt(reply.to)!);
    if ((lost - captured).abs() > 1) return null;
    if (x.epBefore >= 0.70 && !isError) {
      return ('Trading pieces while ahead brings ${sideName(mover)} closer to a won endgame.', 'simplified');
    }
    if (x.epBefore <= 0.30) {
      return ('Trades help the side that is ahead; ${sideName(mover)} should avoid swapping pieces while behind.', 'traded while behind');
    }
    return null;
  }

  // 8. What is different at the end of the two lines --------------------------
  (String, String?)? comparison() {
    if ((!isError && x.moveClass != MoveClass.miss) || playedBest) return null;
    // It says why, not how much: the evaluation is beside it.
    final r = whyWorse(before, x.ply.move, x.after.best?.pv ?? const [], x.before.best?.pv ?? const []);
    return r == null ? null : (r.text, r.phrase);
  }

  // 9. Fallback -----------------------------------------------------------------
  (String, String?) fallback() {
    final change = '${formatEvalShort(x.evalBefore)} → ${formatEvalShort(x.evalAfter)}';
    final bs = bestSan;
    switch (x.moveClass) {
      case MoveClass.great:
        if (x.greatReason == 'turn') {
          final now = formatEvalShort(x.evalAfter);
          return x.epAfter > 0.65
              ? ('It puts ${sideName(mover)} on top ($now).', 'turned the game')
              : ('It brings ${sideName(mover)} back into the game ($now).', 'turned the game');
        }
        return ('It is the only move that holds the position; anything else loses ground.', null);
      case MoveClass.best:
        return ('It keeps the evaluation at ${formatEvalShort(x.evalAfter)}.', null);
      case MoveClass.excellent:
      case MoveClass.good:
        if (bs == null || playedBest) return ('The evaluation stays at ${formatEvalShort(x.evalAfter)}.', null);
        return ('$bs was slightly better.', null);
      case MoveClass.miss:
        final opponentError = x.previous == null
            ? ''
            : '${x.previous!.san} was ${x.previousClass?.article ?? 'an error'}, but ';
        return (
          '${opponentError}this lets ${sideName(opp)} off the hook ($change)${bs == null ? '' : '. $bs kept a winning advantage'}.',
          'missed a chance',
        );
      case MoveClass.inaccuracy:
      case MoveClass.mistake:
      case MoveClass.blunder:
        final what = _verdictWords();
        return (
          '$what ($change).${bs == null ? '' : ' $bs was better.'}',
          x.moveClass == MoveClass.blunder ? 'blundered' : 'slipped',
        );
      default:
        return ('', null);
    }
  }

  String _verdictWords() {
    final before = x.epBefore, after = x.epAfter;
    final m = sideName(mover);
    if (before > 0.65 && after < 0.35) return '$m throws away a winning position';
    if (before > 0.65 && after <= 0.65) return '$m lets most of the advantage slip';
    if (before >= 0.35 && after < 0.35) return '$m goes from a playable position to a losing one';
    if (before >= 0.35 && after < 0.45) return '$m gives the opponent the edge';
    if (before < 0.35) return '$m falls further behind';
    return 'The position gets worse for $m';
  }
}

/// Square where the moving piece lands (castling: the king's square).
Square _landing(Position before, NormalMove move) {
  final piece = before.board.pieceAt(move.from);
  final target = before.board.pieceAt(move.to);
  if (piece?.role == Role.king && target != null && target.color == piece!.color) {
    final file = move.to > move.from ? File.g : File.c;
    return Square.fromCoords(file, move.from.rank);
  }
  return move.to;
}

/// Screen-reader label: "Knight to f3, blunder" / "White castles kingside".
String spokenMove(GamePly ply, MoveClass? cls) {
  final san = ply.san;
  String text;
  if (san.startsWith('O-O-O')) {
    text = 'castles queenside';
  } else if (san.startsWith('O-O')) {
    text = 'castles kingside';
  } else {
    final move = ply.move;
    final role = ply.before.board.roleAt(move.from) ?? Role.pawn;
    final capture = san.contains('x');
    final piece = role == Role.pawn ? 'Pawn' : roleName(role)[0].toUpperCase() + roleName(role).substring(1);
    text = '$piece ${capture ? 'takes' : 'to'} ${move.to.name}';
    if (move.promotion != null) text += ', promotes to ${roleName(move.promotion!)}';
  }
  if (san.endsWith('#')) {
    text += ', checkmate';
  } else if (san.endsWith('+')) {
    text += ', check';
  }
  if (cls != null) text += ', ${cls.label.toLowerCase()}';
  return text[0].toUpperCase() + text.substring(1);
}

/// "a" or "an" for [word] (exported for UI text).
String indefiniteArticle(String word) => _article(word);
