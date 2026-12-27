# A board you can use with a screen reader

**Size** L · **You need** Flutter semantics, TalkBack or VoiceOver

## Today

To a screen reader the board is one label, like "Game board, you play White". The pieces can't be found, and no move can be made. A blind player can't use Hindsight at all.

## What to build

- Each square is its own element, read as "e4, white pawn" or "e5, empty", in an order that makes sense (rank by rank, from the player's side).
- Double-tap chooses a piece, and says how many moves it has. Squares it can go to say so. Double-tap there plays the move.
- The bot's move is spoken when it comes: "Knight to f6". So are check and the end of the game.

## Where to look

Paths start in `hindsight/`.

- `lib/ui/widgets/board/chess_board.dart`: the single `Semantics` around the board, `_onTap`, `_targets`.
- `roleName` in `packages/review_core/lib/src/tactics.dart` for the names of pieces, and `spokenMove` in `explain.dart` for moves in words.
- `lib/ui/play/game_screen.dart`: `Semantics(liveRegion: true)` around the coach's comments shows how speech is triggered.

## Watch out for

- The board is redrawn often. Sixty-four elements must cost nothing while no screen reader is on, and must not steal taps from sighted players.
- Small boards in lists and cards are pictures. They keep one label.
- A single spoken summary of the whole position ("White: king g1, queen d1 …") is worth offering as an action on the board.
- If you use a screen reader yourself, your judgement counts for more than this list. Please say what is wrong with it.

## Done when

- A full game against the bot can be played on a phone with TalkBack or VoiceOver and the screen off. Say in the pull request which phone you did it on.
- Widget tests read the semantics tree: the squares' labels, choosing a piece, and playing a move through `SemanticsAction.tap`.

## Before you start

Comment on this task's issue, so that no two people do the same work. Say how you would go about it if the task is an M or an L. [CONTRIBUTING.md](https://github.com/Shreyvats01/chess/blob/main/CONTRIBUTING.md) explains the setup, the checks and what a pull request needs. Questions are welcome at any point.
