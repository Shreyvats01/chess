# Draw your own arrows and circles

**Size** M · **You need** Flutter, gestures

## Today

The board draws the coach's arrows. A player who thinks "the knight goes there, then there" can't mark it, though most people know this from other boards.

## What to build

- With a mouse: a right-button drag draws an arrow, a right click circles a square, doing it again removes it, and a left click clears everything.
- On a phone: a "Draw" switch in the review's menu. While it is on, dragging draws and tapping circles.
- Drawings belong to the position. They go when you step to another move.

## Where to look

Paths start in `hindsight/`.

- `lib/ui/widgets/board/chess_board.dart`: `BoardArrow`, `marks`, `_ArrowPainter`, `_squareAt`, and the `GestureDetector` at the end of `build`.
- `lib/ui/review/review_screen.dart` for the menu.

## Watch out for

- The player's arrows have to look different from the coach's, and not by colour alone.
- Tapping, dragging pieces and the long press that flips the board have to work as before when "Draw" is off.
- `_ArrowPainter.shouldRepaint` always returns true. With drawings that change while a finger moves, it is worth comparing the arrows.
- Start with the review. Games and training can follow once it feels right.

## Done when

- Widget tests draw, remove and clear an arrow and a circle, with a mouse and with "Draw" on, on a normal and a flipped board.

## Before you start

Comment on this task's issue, so that no two people do the same work. Say how you would go about it if the task is an M or an L. [CONTRIBUTING.md](https://github.com/Shreyvats01/chess/blob/main/CONTRIBUTING.md) explains the setup, the checks and what a pull request needs. Questions are welcome at any point.
