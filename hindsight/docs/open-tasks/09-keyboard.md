# Play and review with the keyboard

**Size** M · **You need** Flutter

## Today

On Linux, or a tablet with a keyboard, the left and right arrows step through a review and that is all. Games and training ignore the keyboard.

## What to build

- Review: Home and End for the start and end, up and down for the previous and next key move, `f` to flip.
- Game: left and right to look back, `f` to flip, Escape to return to the current position.
- Both: typing a move in SAN or UCI (`Nf3`, `e2e4`) plays it. What you typed is shown, and a move that doesn't exist is said to be one.
- `?` shows the list of keys.

## Where to look

Paths start in `hindsight/`.

- `lib/ui/review/review_screen.dart`: the `Focus` with `onKeyEvent`, and `_KeyStepper` for the key moves.
- `lib/ui/play/game_screen.dart`: `_view` is the move you are looking at.
- dartchess's `Position.parseSan`, and `parseUciMove` in `packages/review_core`.

## Watch out for

- `b` starts a pawn move and `B` a bishop move. A shortcut letter must not get in the way of a move being typed, so `f` needs some thought.
- The keys have to stay quiet while a text field has the focus.
- One shared widget for both screens is better than two copies of the handler.
- This can be two pull requests: the shortcuts first, typing moves second.

## Done when

- Widget tests send the keys and look at the board, in a review and in a game.
- Everything can still be reached without a keyboard.

## Before you start

Comment on this task's issue, so that no two people do the same work. Say how you would go about it if the task is an M or an L. [CONTRIBUTING.md](https://github.com/Shreyvats01/chess/blob/main/CONTRIBUTING.md) explains the setup, the checks and what a pull request needs. Questions are welcome at any point.
