# Choose a promotion on the board, and always a queen if you like

**Size** M · **You need** Flutter

## Today

Promoting opens a dialog in the middle of the screen, over the position, and there is no way to skip it. In a fast game that costs seconds.

## What to build

- The four pieces appear on the promotion file itself, starting on the promotion square, as players know it from other boards. A tap elsewhere takes the move back.
- A setting "Always promote to a queen", off by default. With it on, a long press on the promotion square still offers the choice.

## Where to look

Paths start in `hindsight/`.

- `lib/ui/widgets/board/chess_board.dart`: `_tryMove` and `_askPromotion`.
- `lib/ui/widgets/board/pieces.dart`: `PieceView`.
- `lib/settings/settings.dart` for the setting.

## Watch out for

- Puzzles, endgames and retries have positions where a knight is the answer. The setting applies to games only, never to training.
- A flipped board, and Black promoting at the bottom: the column has to stay on the board.
- `onLongPress` flips the board today, so the long press must only be taken while a pawn can promote there.
- Each choice needs a spoken label, as now, and the focus has to move to the choices when a screen reader is on.

## Done when

- Widget tests cover both colours, a flipped board, cancelling, and the setting on and off.
- Screenshots in the pull request show both colours on a small phone.

## Before you start

Comment on this task's issue, so that no two people do the same work. Say how you would go about it if the task is an M or an L. [CONTRIBUTING.md](https://github.com/Shreyvats01/chess/blob/main/CONTRIBUTING.md) explains the setup, the checks and what a pull request needs. Questions are welcome at any point.
