import 'package:dartchess/dartchess.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:review_core/review_core.dart';

import '../data/book_repository.dart';
import '../providers.dart';
import 'coach_providers.dart';
import 'coach_service.dart';
import 'opening_advice.dart';
import 'repertoire.dart';

/// A move that could have been played, and how good it is.
class LessonOption {
  const LessonOption({required this.uci, required this.san, required this.label});
  final String uci, san;

  /// "Best", "About as good", "Book move".
  final String label;
}

/// One costly opening move of the player's, with what to play instead: from
/// one game, or from all games that went there.
class OpeningLesson {
  const OpeningLesson({
    required this.side,
    required this.position,
    required this.playedUci,
    required this.title,
    required this.kind,
    required this.text,
    required this.options,
    required this.reply,
    this.game,
    this.ply,
  });

  /// A move that costs points in game after game. [theory] has the book's
  /// moves in its position.
  factory OpeningLesson.leak(Side side, RepertoireLeak l, {Iterable<BookMove> theory = const []}) {
    final m = l.move;
    final known = {for (final b in theory) b.uci};
    final engine = [?m.best, ...m.accepted.where((u) => u != m.best)];
    final times = m.games == 1 ? 'once' : '${m.games} times';
    return OpeningLesson(
      side: side,
      position: l.position,
      playedUci: m.uci,
      title: l.text,
      kind: l.kind,
      text:
          'You have played ${m.san} here $times. It costs about ${(m.avgLoss * 100).round()}% of your expected score${m.games == 1 ? '' : ' each time'}.',
      options: [
        for (final (i, u) in engine.indexed)
          LessonOption(
            uci: u,
            san: sanOfUci(l.position, u),
            label: _label(i, looked: true, book: known.contains(u)),
          ),
        for (final b in mainMoves(theory))
          if (b.uci != m.uci && !engine.contains(b.uci))
            LessonOption(uci: b.uci, san: b.san, label: _label(1, looked: false, book: true)),
      ].take(_maxOptions).toList(),
      reply: m.reply,
      game: m.game,
      ply: m.ply,
    );
  }

  /// A mistake of one reviewed game, saved as [id].
  factory OpeningLesson.mistake(Side side, ImportedGame game, OpeningMistake m, {String? id}) => OpeningLesson(
    side: side,
    position: game.plies[m.ply - 1].before,
    playedUci: m.uci,
    title: m.san,
    kind: m.kind,
    text: m.text,
    options: [
      for (final (i, o) in m.options.indexed)
        LessonOption(
          uci: o.uci,
          san: o.san,
          label: _label(i, looked: o.loss != null, book: o.book),
        ),
    ],
    reply: m.reply,
    game: id,
    ply: m.ply,
  );

  static const _maxOptions = 4;

  static String _label(int i, {required bool looked, required bool book}) =>
      [if (looked) i == 0 ? 'Best' : 'About as good', if (book) looked ? 'book move' : 'Book move'].join('  ·  ');

  final Side side;

  /// Before the move.
  final Position position;
  final String playedUci;

  /// The move with its number, or with the whole line to it.
  final String title;
  final OpeningMistakeKind kind;
  final String text;

  /// What to play instead, the best first.
  final List<LessonOption> options;

  /// The engine's line after the move (UCI), the opponent's reply first.
  final List<String> reply;

  /// A game it was played in, and where.
  final String? game;
  final int? ply;

  String get playedSan => sanOfUci(position, playedUci);
}

/// The drill for [lesson]: its opening card, or the one its game made of the
/// same mistake. Null when there is none, as for a small loss.
Future<Drill?> lessonDrill(CoachService coach, OpeningLesson lesson) async {
  final opening = await coach.openingDrill(lesson.side, lesson.position.fen);
  if (opening != null || lesson.game == null) return opening;
  final at = epdOf(lesson.position);
  for (final d in await coach.gameDrills(lesson.game!)) {
    final p = d.puzzle;
    if (p == null || p.moves.isEmpty) continue;
    final before = Chess.fromSetup(Setup.parseFen(p.fen));
    final m = parseUciMove(before, p.moves.first);
    if (m != null && epdOf(before.play(m)) == at) return d;
  }
  return null;
}

/// The costly moves as one side, each with its book moves, in the order of
/// what they cost.
final openingLessonsProvider = FutureProvider.family<Map<RepertoireLeak, OpeningLesson>, Side>((ref, side) async {
  final books = ref.watch(bookRepositoryProvider);
  final leaks = (await ref.watch(repertoireProvider(side).future)).leaks;
  return {for (final l in leaks) l: OpeningLesson.leak(side, l, theory: await books.movesFrom(epdOf(l.position)))};
});

/// How players of about the player's level do after each move of a position,
/// by UCI. Empty when the book has no results.
final optionResultsProvider = FutureProvider.autoDispose.family<Map<String, String>, OpeningLesson>((
  ref,
  lesson,
) async {
  final band = resultBand(await ref.watch(playerRatingProvider.future));
  final after = {
    for (final u in [lesson.playedUci, for (final o in lesson.options) o.uci])
      if (parseUciMove(lesson.position, u) case final m?) u: epdOf(lesson.position.play(m)),
  };
  final results = await ref.watch(bookRepositoryProvider).resultsAt(after.values, band);
  return {
    for (final e in after.entries)
      if (results[e.value] case final r? when r.games >= minResultGames)
        e.key: '${(r.score(lesson.side) * 100).round()}%',
  };
});
