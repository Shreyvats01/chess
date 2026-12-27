# Export a review as an annotated PGN

**Size** M · **You need** Dart, PGN

## Today

"Copy PGN" copies the game as it came in. The grades, the evaluations and the coach's explanations stay in the app, so you can't bring them to a trainer, a Lichess study or another program.

## What to build

- In the menu of the summary, "Copy PGN with comments" and "Save as a file".
- Each move gets its sign (`$2` for a mistake, `$4` for a blunder, and so on), its evaluation as `[%eval …]`, and its clock as `[%clk …]` if the game had one.
- Mistakes also get the coach's comment, and the better line as a variation.

## Where to look

Paths start in `hindsight/`.

- `packages/review_core/lib/src/review.dart`: `MoveReview` has the grade, both evaluations, the best move and the comment. The engine's lines are in `GameAnalysis`.
- `MoveClass.notation` in `classification.dart` for the signs.
- dartchess's `PgnGame` can write headers, NAGs, comments and variations.
- `lib/ui/summary/summary_screen.dart`: "Copy PGN". `lib/ui/plan/report_screen.dart` shows how a file is saved and how a test replaces the saving.

## Watch out for

- The writing belongs in `review_core`, which has no Flutter in it. It should be a plain function from a game and its review to a string.
- `}` inside a comment ends it. A comment must be escaped or have it removed.
- `[%eval]` is always from White's side, with mates as `#3` and `#-3`.
- Games that start from a position keep `SetUp` and `FEN`.
- Keep the comments that came with the original.

## Done when

- For each fixture game in `packages/review_core/test/fixtures`, the exported PGN imports again with the same moves, headers and clocks.
- You opened one in Lichess and one in another program, and say so in the pull request.

## Before you start

Comment on this task's issue, so that no two people do the same work. Say how you would go about it if the task is an M or an L. [CONTRIBUTING.md](https://github.com/Shreyvats01/chess/blob/main/CONTRIBUTING.md) explains the setup, the checks and what a pull request needs. Questions are welcome at any point.
