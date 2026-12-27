# A trainer for the names of the squares

**Size** M · **You need** Flutter

## Today

The coach says "your knight on f6 is pinned", and strong players read that without looking. Beginners search for the square every time. Nothing in the app helps with it.

## What to build

- On the Train tab, "Squares". Two exercises: "Find e4" (tap it), and "What square is this?" (choose from four).
- A round has 20 squares, without a clock, or is a run of 30 seconds.
- Play as White, as Black, or both by turns. The best score for each is kept.
- Coordinates at the edge are hidden during a round.

## Where to look

Paths start in `hindsight/`.

- `lib/ui/train/train_screen.dart` for the entry.
- `lib/ui/widgets/board/chess_board.dart` draws the board, with `coordinates` and `marks`. It reports moves, not taps on empty squares, so it needs a small addition, such as `onSquareTap`.
- `lib/ui/train/rush.dart`: `RushClock` for a countdown that pauses with the app. Its length is fixed today.
- `lib/coach/coach_service.dart`: `setProfile` stores small values, as the best score of Puzzle Rush does.

## Watch out for

- Squares you got wrong or were slow on should come more often. A simple weight is enough.
- An empty board, or one with pieces: with pieces is closer to a game. Try both and tell us.
- With large text the four answers must still fit under the board.
- No XP and no rating at first.

## Done when

- The choice of the next square is a plain function with a seed, and has tests.
- Widget tests play a round from each side.

## Before you start

Comment on this task's issue, so that no two people do the same work. Say how you would go about it if the task is an M or an L. [CONTRIBUTING.md](https://github.com/Shreyvats01/chess/blob/main/CONTRIBUTING.md) explains the setup, the checks and what a pull request needs. Questions are welcome at any point.
