# Play on from a position in a review

**Size** M · **You need** Flutter

**First:** [Start a game from any position](03-start-from-a-position.md)

## Today

A review shows where the game turned, and lets you try one move again. You can't take the position and play it to the end, which is the best way to learn how to win a won position.

## What to build

- In the review's menu, "Play on from here". It opens the game setup with the position on the board filled in, you on the side you were reviewing, and everything else as in your last game.
- It also works on a position you reached by exploring your own moves.

## Where to look

Paths start in `hindsight/`.

- `lib/ui/review/review_screen.dart`: the `PopupMenuButton` with "Flip board", and `_Mode` for the different things the board can show.
- `lib/play/last_setup.dart` for the setup of the last game.
- `lib/ui/train/hand_over.dart` shows how another screen starts a game and gets back.

## Watch out for

- The review and the game share one engine. `PlayController` already pauses the review session; check that the analysis goes on after you come back.
- If a game is still unfinished, starting another replaces it. Ask first.
- Don't offer it when the game on the board is over.
- *Train › Play it out* already does this for chosen positions with a goal and a move limit. This is the free version: no goal, no card.

## Done when

- From any move of a review you can be in a game against the bot in two taps, and Back returns to the same move.
- A widget test covers the menu entry and the position the setup receives.

## Before you start

Comment on this task's issue, so that no two people do the same work. Say how you would go about it if the task is an M or an L. [CONTRIBUTING.md](https://github.com/Shreyvats01/chess/blob/main/CONTRIBUTING.md) explains the setup, the checks and what a pull request needs. Questions are welcome at any point.
