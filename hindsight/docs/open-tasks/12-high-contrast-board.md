# A board for eyes that see less contrast or colour

**Size** M · **You need** Flutter, design

## Today

There are five board colours, all soft. The last move, the chosen piece and check are shown by tints, which some players can't tell from the square.

## What to build

- A sixth board, "High contrast", with squares clearly apart from each other and from both colours of pieces.
- With it, meaning also has a shape: the last move gets a frame, a chosen piece a thicker one, and a king in check a ring.

## Where to look

Paths start in `hindsight/`.

- `lib/design/board_theme.dart`: `BoardTheme` holds each board's colours.
- `lib/ui/widgets/board/chess_board.dart`: `_SquaresPainter` draws the squares, highlights, dots and check.
- `test/design_test.dart`: "text reads on every surface" checks contrast by numbers. Do the same for the board.
- `lib/ui/settings/settings_screen.dart`: the board sheet.

## Watch out for

- `_SquaresPainter` gets one colour for the last move, which a review replaces with the colour of the move's grade. The frame has to work there too.
- The settings store the board by its name. Keep the five names as they are, so that nobody's choice changes.
- Look at it in light and dark, and through a colour-blindness filter. Android has one under *Developer options*.

## Done when

- A test asserts a contrast of at least 3:1 between light and dark squares, and between each piece's outline and both squares.
- Screenshots show the last move, a chosen piece and a check, in both appearances and both piece sets.

## Before you start

Comment on this task's issue, so that no two people do the same work. Say how you would go about it if the task is an M or an L. [CONTRIBUTING.md](https://github.com/Shreyvats01/chess/blob/main/CONTRIBUTING.md) explains the setup, the checks and what a pull request needs. Questions are welcome at any point.
