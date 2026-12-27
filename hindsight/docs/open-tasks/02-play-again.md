# Play again from the result card

**Size** S · **You need** Flutter

## Today

When a game ends, the card offers "Done" and "Game review". For another game you leave the screen, go through the setup and start again.

## What to build

- A "Play again" button on the result card: same opponent, rating, clock and help, with the colours swapped.
- "Game review" stays the main button. Reviewing is what makes a player better, so the rematch must not push it aside.

## Where to look

Paths start in `hindsight/`.

- `lib/ui/play/game_screen.dart`: `_Result` (the card) and where it is built.
- `lib/play/play_controller.dart`: `PlayController.start(PlaySetup)`; the finished game's setup is in `PlayState.setup`, and `PlaySetup.copyWith(side: …)` swaps the colour.

## Watch out for

- The finished game is saved after the end (`state.reviewId` is null until then). Starting a new game must not lose it: keep the button disabled until it is saved, as "Game review" does.
- `GameScreen` keeps its own view state, such as looking back at a move and the board's orientation. It has to start fresh.
- A game that counts for the daily session is opened from `lib/ui/train/hand_over.dart`. Check that a second game doesn't confuse it.
- Three buttons in one row don't fit a small phone at text scale 1.6.

## Done when

- After "Play again" the board, clocks and moves are those of a new game, the player has the other colour, and the first game is in the Review tab.
- A widget test in `test/play/play_screens_test.dart` plays a short game to its end with the scripted `_Bot` and starts the next.

## Before you start

Comment on this task's issue, so that no two people do the same work. Say how you would go about it if the task is an M or an L. [CONTRIBUTING.md](https://github.com/Shreyvats01/chess/blob/main/CONTRIBUTING.md) explains the setup, the checks and what a pull request needs. Questions are welcome at any point.
