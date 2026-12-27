# Premoves

**Size** L · **You need** Flutter, state machines

## Today

While the bot thinks, the board does nothing. In 3 + 2 a player who knows their reply has to wait and loses seconds.

## What to build

- While it is the bot's turn, you can choose one move for one of your pieces. The two squares are marked in their own way.
- When the bot has moved, the premove is played if it is legal, and dropped without a word if not. A tap on an empty square takes it back.
- A switch in *Settings*, off by default.

## Where to look

Paths start in `hindsight/`.

- `lib/ui/widgets/board/chess_board.dart`: `_targets`, `_onTap` and `onPanStart` only accept pieces of the side to move. A premove needs a second, wider set of targets, as the piece may capture or recapture on squares that are not legal yet.
- `lib/play/play_controller.dart`: `move`, `_botTurn` and `_startClock`.
- `lib/settings/settings.dart` and `lib/settings/settings_controller.dart` for the switch.

## Watch out for

- The blunder check. A premove is played before anyone can warn you, so decide with us how the two work together. My suggestion: premoves are only there with coach help off, because a warning after the fact is no help.
- The clock: each move has to be pressed properly, with its increment, and never with negative time spent.
- Take-backs, resigning, the app going to the background, and looking back through the moves all have to drop the premove.
- Promotion by premove: a queen.
- About ten other screens use `ChessBoard`. None of them may change.

## Done when

- Tests in `test/play/play_controller_test.dart` cover a premove that is played, one that became illegal, one that was cancelled, and the clock after each.
- With the switch off, no behaviour changes.

## Before you start

Comment on this task's issue, so that no two people do the same work. Say how you would go about it if the task is an M or an L. [CONTRIBUTING.md](https://github.com/Shreyvats01/chess/blob/main/CONTRIBUTING.md) explains the setup, the checks and what a pull request needs. Questions are welcome at any point.
