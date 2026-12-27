# Say when a move ignored a threat

**Size** L · **You need** Dart, chess

## Today

The coach explains hanging pieces, forks, pins and more. It has no words for one of the most common mistakes of all: the opponent threatened something, and you played elsewhere. The comment then says that you left a piece hanging, which is true, but not that it was attacked by the move before.

## What to build

- A detector: the opponent's last move made a threat, the played move does nothing about it, and the opponent carries it out.
- The comment names both: "Black's last move attacked your bishop on c4, and this leaves it there; Black can take it with …". Follow the tone of the comments that are there.

## Where to look

Paths start in `hindsight/`.

- `packages/review_core/lib/src/explain.dart`: the detectors run in order in `explainMove`, and the first that fires wins. `x.previous` is the opponent's last move.
- `packages/review_core/lib/src/tactics.dart`: `hangingPieces`, `bestCaptureGain` and `see`. A threat is what the opponent could win if it were their move, and `_withTurn` gives you that position.
- `packages/review_core/tool/list_reasons.dart` prints the comment for every mistake in the fixture games.

## Watch out for

- The piece must have been safe before the opponent's move. Otherwise the threat isn't new.
- The threat must be what really happens: the engine's reply has to carry it out.
- A counter-threat that was bigger isn't ignoring anything.
- If you add a value to `Motif`, look at every `switch` over it, and at `_patterns` in `lib/play/position_judge.dart`. Keeping `Motif.hanging` with better words may be enough.
- No comment is better than a wrong one.

## Done when

- Tests in `packages/review_core/test` have at least five positions where it speaks and five close calls where it is silent.
- The pull request shows the output of `list_reasons.dart` before and after, and you read every line that changed.

## Before you start

Comment on this task's issue, so that no two people do the same work. Say how you would go about it if the task is an M or an L. [CONTRIBUTING.md](https://github.com/Shreyvats01/chess/blob/main/CONTRIBUTING.md) explains the setup, the checks and what a pull request needs. Questions are welcome at any point.
