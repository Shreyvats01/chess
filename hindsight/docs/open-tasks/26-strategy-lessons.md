# More strategy lessons

**Size** M · **You need** positional chess (about 1800 or better), a little JSON

## Today

There are 12 strategy lessons, from weak pawns to making a plan. They are where Hindsight teaches ideas rather than tactics, and once you are through them there is nothing more.

## What to build

- Six new lessons. Suggestions: doubled pawns, rooks on the seventh rank, the exchange sacrifice, the minority attack, knight against bishop, prophylaxis, the king in the endgame.
- Each has a position with something said about it, at least two questions, and a "why" for every answer.
- The count on the Train tab is written into the code as "of 12". It should come from the lessons.

## Where to look

Paths start in `hindsight/`.

- `assets/lessons/strategy.json`. A step either says something (`say`) or asks (`ask`), with moves (`accepted`, `wrong`) or `choices`.
- `lib/coach/strategy.dart` describes every field.
- `lib/ui/train/train_screen.dart` for the count, and `test/coach/strategy_test.dart`, which also expects 12.

## Watch out for

- With Stockfish at hand, `test/coach/strategy_test.dart` checks that every accepted move is within 0.05 expected points of the best, and every wrong one at least 0.10 worse. Its first lines say how to run it. Quiet positions often fail this at first: choose another position rather than arguing with the engine.
- One idea per lesson, in short sentences. Read [Words in the app](https://github.com/Shreyvats01/chess/blob/main/CONTRIBUTING.md#what-we-look-for).
- Positions from your own head or from old games are fine, text and diagrams from a book are not.
- One lesson per pull request is welcome, and easier to review than six.

## Done when

- The strategy tests pass with the engine, and their output is in the pull request.
- You have gone through each lesson in the app on a small phone.

## Before you start

Comment on this task's issue, so that no two people do the same work. Say how you would go about it if the task is an M or an L. [CONTRIBUTING.md](https://github.com/Shreyvats01/chess/blob/main/CONTRIBUTING.md) explains the setup, the checks and what a pull request needs. Questions are welcome at any point.
