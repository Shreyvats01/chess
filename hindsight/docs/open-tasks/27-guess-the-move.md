# Guess the move in classic games

**Size** L · **You need** Flutter, chess history

## Today

Playing through master games and guessing each move is an old and good way to train. It was planned for Hindsight and left out.

## What to build

- On the Train tab, "Classic games". You choose a game and a side, and guess each move from a given point on.
- After each guess: the move that was played, and what yours was worth beside it. A guess as good as the master's counts in full.
- At the end, the share of moves you found and the ones worth another look.
- A first set of about ten well-known games.

## Where to look

Paths start in `hindsight/`, apart from `.github` and `THIRD_PARTY_NOTICES.md`, which are in the root.

- `lib/coach/strategy.dart` and `lib/ui/train/strategy_screen.dart` show how lessons are loaded from a file and played on a board.
- `lib/play/position_judge.dart` rates a move with the engine.
- `packages/review_core/tool/analyse_game.dart` analyses a game on your computer. With the evaluations in the file, a guess that is among the engine's lines needs no waiting.

## Watch out for

- Moves are facts and free to use. Comments by an author are not, and neither is a publisher's collection. Take games from before 1950, write any words yourself, and note the source in `THIRD_PARTY_NOTICES.md`.
- "Not the master's move" is not "wrong". The score comes from the evaluation, with the same limits as a review.
- Skip the opening moves and moves without a choice.
- Leave the ratings alone. Whether this may move a skill is a question for later, with numbers.
- It is a lot for one pull request. Please comment with your plan. The loader with two games is a good first step.

## Done when

- A game can be left in the middle and taken up again.
- Tests check that every game in the file is legal, has a start point and evaluations for each position asked, and how a guess is scored.

## Before you start

Comment on this task's issue, so that no two people do the same work. Say how you would go about it if the task is an M or an L. [CONTRIBUTING.md](https://github.com/Shreyvats01/chess/blob/main/CONTRIBUTING.md) explains the setup, the checks and what a pull request needs. Questions are welcome at any point.
