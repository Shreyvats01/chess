# Explain a trapped piece

**Size** M · **You need** Dart, chess

## Today

When a bishop goes to a7 and gets shut in by b6, the review says that the position got worse, or that a piece is lost some moves later. It never says "your bishop has no way out". The coach's training side already knows this pattern, the review doesn't.

## What to build

- A detector for both sides of it: "It lets Black trap the bishop on a7: every square it can go to is covered." and, for a chance you missed, "b6 was stronger, trapping the bishop on a7."

## Where to look

Paths start in `hindsight/`.

- `packages/review_core/lib/src/explain.dart`: `_Detectors`, and `fork()` as a model with its three cases (allowed, missed, played).
- `rust/coach_core/src/tagger.rs`: `trapped_piece` decides the same question for puzzles. Its tests have positions you can use.
- `packages/review_core/lib/src/tactics.dart`: `seeCapture` tells whether a piece can be taken at a profit.

## Watch out for

- A trapped piece is attacked, or will be next move, *and* loses material wherever it goes, *and* can't be defended or traded. Look at captures it could make too: a bishop that takes a pawn for itself is half trapped.
- A pinned piece can't move either. That is a pin, and has its own words.
- Pawns and kings don't count.
- Put it after the detectors that win at once (mate, hanging, missed material), so that the plainest reason comes first.
- `Motif` gets a new value. Check every `switch`, and map it in `_patterns` in `lib/play/position_judge.dart`, where the coach's name for it is `trapped`.

## Done when

- Tests cover a knight on the rim, a bishop shut in by pawns, a queen that went too far, and three positions where a piece only looks trapped.
- `packages/review_core/tool/list_reasons.dart` before and after is in the pull request.

## Before you start

Comment on this task's issue, so that no two people do the same work. Say how you would go about it if the task is an M or an L. [CONTRIBUTING.md](https://github.com/Shreyvats01/chess/blob/main/CONTRIBUTING.md) explains the setup, the checks and what a pull request needs. Questions are welcome at any point.
