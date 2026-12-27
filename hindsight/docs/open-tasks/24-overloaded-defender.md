# Explain an overloaded or removed defender

**Size** L · **You need** Dart, chess tactics

## Today

"Rxf6 wins the knight" is what the review says when the real point is that the f6 knight was the only guard of h7. Players see the capture, and don't learn why it worked. This detector was planned and left out ([the plan](https://github.com/Shreyvats01/chess/blob/main/hindsight/docs/coach-upgrade-plan.md)).

## What to build

- A detector for a defender that is taken, lured away, or holds two things at once.
- Comments that name the defender and what it held: "Rxf6 takes the only defender of h7." or "The queen on d8 guarded both d5 and the back rank."

## Where to look

Paths start in `hindsight/`.

- `packages/review_core/lib/src/explain.dart` for the detectors, `tactics.dart` for attacks and exchanges (`attackersOf`, `see`).
- `rust/coach_core/src/tagger.rs`: `capturing_defender` and `deflection` do this for puzzles.
- The engine's best line is in `x.before.best?.pv`, and the reply to the played move in `x.after.best?.pv`. A removed defender shows in the first three moves of a line.

## Watch out for

- Work backwards from what was won: something is captured or mate is given on a square, and the piece that guarded that square has just been taken or moved. That gives far fewer false alarms than looking for "overloaded" pieces everywhere.
- Every exchange removes some defender. Only speak when the prize is worth more than the exchange.
- Start with "removed". Overloaded can be a second pull request.
- No comment is better than a wrong one.

## Done when

- At least six positions where it speaks and six where it stays silent, as tests.
- Every changed line of `packages/review_core/tool/list_reasons.dart` is in the pull request, with a word on whether it got better.

## Before you start

Comment on this task's issue, so that no two people do the same work. Say how you would go about it if the task is an M or an L. [CONTRIBUTING.md](https://github.com/Shreyvats01/chess/blob/main/CONTRIBUTING.md) explains the setup, the checks and what a pull request needs. Questions are welcome at any point.
