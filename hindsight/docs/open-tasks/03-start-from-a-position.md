# Start a game from any position

**Size** L · **You need** Flutter, chess rules

## Today

Every game begins at move one. You can't practise a middlegame from a book, or try an endgame that isn't in the list, against the bot.

## What to build

- In the game setup, a row "Start position", normally "The usual one". It opens a screen where you paste a FEN or put pieces on a board, choose who moves first, and set castling rights.
- An impossible position is explained in words ("Black is in check, but it is White's move"), and can't be started.
- The game is then played, saved and reviewed as usual.

## Where to look

Paths start in `hindsight/`.

- `lib/play/play_controller.dart`: `_begin` creates `GameRecord(Chess.initial)`. `GameRecord` takes any position, and `PlaySnapshot` already stores a `startFen`.
- `lib/play/play_setup.dart`: `PlaySetup` needs the start position, in its constructor, `copyWith`, `toJson` and `fromJson`.
- `lib/ui/play/game_screen.dart`: looking back to ply 0 shows `Chess.initial`. It has to show the game's own start.
- dartchess's `Setup.parseFen` and `Chess.fromSetup` tell you why a position is illegal.

## Watch out for

- `fromJson` has to read unfinished games saved by an older version, which have no start position.
- Bots use opening books and the player's own openings. Check each `Opponent` with a position that isn't in any book, and with Black to move first.
- The coach learns openings from games. A game from a set position must not count as an opening the player chose. Look at `openingPliesOf` in `lib/coach/game_digest.dart` and `isStandardStart` in `packages/review_core/lib/src/game.dart`.
- Please comment with a sketch of the position screen before you build it. The FEN part alone is a good first pull request, the board editor a second.

## Done when

- A game from a FEN can be played, left, resumed after a restart, and reviewed with the right move numbers.
- Tests in `test/play/play_controller_test.dart` cover starting from a FEN, resuming it, and reading a snapshot without the new field.

## Before you start

Comment on this task's issue, so that no two people do the same work. Say how you would go about it if the task is an M or an L. [CONTRIBUTING.md](https://github.com/Shreyvats01/chess/blob/main/CONTRIBUTING.md) explains the setup, the checks and what a pull request needs. Questions are welcome at any point.
